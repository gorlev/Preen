// SPDX-License-Identifier: GPL-3.0-or-later
//! Apple ID sign-in and free-account provisioning, built on the `isideload`
//! crate.
//!
//! Sign-in runs on a worker thread as a small state machine that the UI polls
//! (start / status / submit code / request SMS / cancel), the same shape as the
//! Apple TV pairing flow. Once signed in, provisioning, account usage and
//! certificate revocation are blocking calls that only talk to Apple's
//! servers; none of them open a device connection.
//!
//! The password is used for the sign-in request and dropped afterwards; it is
//! never written anywhere. The anisette machine state (per anisette server)
//! and the certificate private key are stored, as owner-only files in the
//! directory the app configures. On the iPhone the session tokens are stored
//! there too, so the app can renew without asking for the password; on the Mac
//! they are only written when they are exported for a phone.

use std::future::Future;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use isideload::{
    anisette::{
        remote_v3::{RemoteV3AnisetteProvider, ANISETTE_STATE_KEY},
        AnisetteClientInfo,
    },
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{
        developer_session::{
            AppGroupsApi, AppId, AppIdsApi, CertificatesApi, DeveloperDeviceType, DeveloperSession,
            DeveloperTeam, DevicesApi, Profile,
        },
        device_type::dev_url,
        v1::{
            app_ids::V1AppIdsApi,
            capabilities::{CapabilitiesApi, Capability},
        },
    },
    sideload::{builder::MaxCertsBehavior, cert_identity::CertificateIdentity},
    util::{callbacks::MaxCertsCallbackBox, storage::SideloadingStorage},
    SideloadError,
};
use rootcause::prelude::*;
use rootcause::Report;
use rsa::{pkcs1::EncodeRsaPublicKey, pkcs8::DecodePrivateKey, RsaPrivateKey};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use tokio::sync::oneshot;
use x509_cert::{der::Decode, Certificate};

mod distribution;

use crate::{
    ffi_guard, from_c, panic_message,
    trace::{note, short},
};

/// Name shown next to the development certificate in Apple's portal.
const MACHINE_NAME: &str = "Preen";
/// A current macOS AuthKit client, as the anisette servers expect.
const CLIENT_INFO: &str =
    "<MacBookPro17,1> <Mac OS X;27.2.1;26B131> <com.apple.AuthKit/1 (com.apple.akd/1.0)>";
const CLIENT_USER_AGENT: &str = "akd/1.0 CFNetwork/3896.200.61 Darwin/27.2.0";
/// Used when the app passes no usable server list.
const DEFAULT_ANISETTE_SERVERS: [&str; 3] = [
    "https://mac-ani.jkcoxson.com",
    "https://ani.iloader.app",
    "https://new.ani.sidestore.io",
];

/// Sign-in fails if it makes no progress for this long while it is not
/// waiting for the user (the HTTP client itself has no timeout).
const LOGIN_STALL_TIMEOUT: Duration = Duration::from_secs(120);
/// How long the verification code request stays open.
const CODE_WAIT: Duration = Duration::from_secs(600);
const WATCHDOG_TICK: Duration = Duration::from_millis(250);
const PROVISION_TIMEOUT: Duration = Duration::from_secs(180);
const PORTAL_TIMEOUT: Duration = Duration::from_secs(60);
/// Apple's "Too Many Requests" retries (isideload retries immediately).
const RETRIES_ON_429: Option<u32> = Some(3);

// MARK: - Errors

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Kind {
    WrongPassword,
    /// Apple turned the sign-in down, and its code does not prove why.
    SignInRefused,
    WrongCode,
    Anisette,
    Locked,
    AppIdLimit,
    AppIdMissing,
    CertificateLimit,
    /// Apple allows the team no other distribution certificate.
    DistributionCertificateLimit,
    /// The stored key belongs to none of the team's certificates.
    CertificateMissing,
    /// Apple no longer accepts the session; only a new sign-in helps.
    SessionExpired,
    /// No session is stored.
    SessionMissing,
    Network,
    Other,
}

impl Kind {
    fn as_str(self) -> &'static str {
        match self {
            Kind::WrongPassword => "wrongPassword",
            Kind::SignInRefused => "signInRefused",
            Kind::WrongCode => "wrongCode",
            Kind::Anisette => "anisette",
            Kind::Locked => "locked",
            Kind::AppIdLimit => "appIDLimit",
            Kind::AppIdMissing => "appIDMissing",
            Kind::CertificateLimit => "certificateLimit",
            Kind::DistributionCertificateLimit => "distributionCertificateLimit",
            Kind::CertificateMissing => "certificateMissing",
            Kind::SessionExpired => "sessionExpired",
            Kind::SessionMissing => "sessionMissing",
            Kind::Network => "network",
            Kind::Other => "other",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
struct Failure {
    kind: Kind,
    code: Option<i64>,
    message: String,
}

impl Failure {
    fn new(kind: Kind, code: Option<i64>, message: impl Into<String>) -> Self {
        Failure {
            kind,
            code,
            message: message.into(),
        }
    }

    fn other(message: impl Into<String>) -> Self {
        Failure::new(Kind::Other, None, message)
    }

    fn fields(&self) -> serde_json::Map<String, Value> {
        let mut map = serde_json::Map::new();
        map.insert("kind".into(), Value::from(self.kind.as_str()));
        map.insert(
            "code".into(),
            self.code.map(Value::from).unwrap_or(Value::Null),
        );
        map.insert("message".into(), Value::from(self.message.clone()));
        map
    }

    /// `{"error":message,"kind":...,"code":...}`, matching the `{"error":...}`
    /// convention of the other FFI calls.
    fn to_error_json(&self) -> String {
        let mut map = self.fields();
        map.insert("error".into(), Value::from(self.message.clone()));
        Value::Object(map).to_string()
    }
}

/// A failure decided by this module, carried through isideload's reports.
#[derive(Debug)]
struct LocalFailure(Failure);

impl std::fmt::Display for LocalFailure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0.message)
    }
}

impl std::error::Error for LocalFailure {}

fn local(failure: Failure) -> Report {
    Report::from(LocalFailure(failure))
}

fn auth_failure(code: i64, message: &str) -> Failure {
    let kind = match code {
        -20101 | -22406 => Kind::WrongPassword,
        -21669 => Kind::WrongCode,
        -22421 | -80046 => Kind::Anisette,
        -20209 => Kind::Locked,
        // Among them -20970: "Your account information was entered
        // incorrectly", which an unknown address gets, but an outdated client
        // with the right password too.
        _ => Kind::SignInRefused,
    };
    Failure::new(kind, Some(code), message)
}

fn developer_failure(code: i64, message: &str) -> Failure {
    let kind = match code {
        9120 => Kind::AppIdLimit,
        7460 => Kind::CertificateLimit,
        _ => Kind::Other,
    };
    Failure::new(kind, Some(code), message)
}

/// Maps an isideload error report to a structured failure. Apple's own result
/// codes win; then anisette trouble, then plain network errors.
fn classify(report: &Report) -> Failure {
    for node in report.iter_reports() {
        if let Some(LocalFailure(failure)) = node.downcast_current_context::<LocalFailure>() {
            return failure.clone();
        }
        if let Some(error) = node.downcast_current_context::<SideloadError>() {
            match error {
                SideloadError::AuthWithMessage(code, message) => {
                    return auth_failure(*code, message)
                }
                SideloadError::DeveloperError(code, message) => {
                    return developer_failure(*code, message)
                }
                _ => {}
            }
        }
    }

    let contexts = report
        .iter_reports()
        .map(|node| node.format_current_context().to_string())
        .collect::<Vec<_>>();
    let summary = summarize(&contexts);
    let mentions = |needle: &str| {
        contexts
            .iter()
            .any(|context| context.to_lowercase().contains(needle))
    };

    if mentions("not enough available app ids") {
        return Failure::new(Kind::AppIdLimit, Some(9120), summary);
    }
    if mentions("anisette") || mentions("provisioning socket") {
        return Failure::new(Kind::Anisette, None, summary);
    }
    for node in report.iter_reports() {
        // Sending fails with the middleware's error, reading with the client's.
        let error = node
            .downcast_current_context::<reqwest::Error>()
            .or_else(
                || match node.downcast_current_context::<reqwest_middleware::Error>() {
                    Some(reqwest_middleware::Error::Reqwest(error)) => Some(error),
                    _ => None,
                },
            );
        if let Some(error) = error {
            if error.is_timeout() || error.is_connect() || error.is_request() {
                return Failure::new(Kind::Network, None, summary);
            }
        }
    }
    Failure::other(summary)
}

/// One line: the outermost context and the innermost cause.
fn summarize(contexts: &[String]) -> String {
    let clean = |text: &str| text.split_whitespace().collect::<Vec<_>>().join(" ");
    let first = contexts.first().map(|text| clean(text)).unwrap_or_default();
    let last = contexts.last().map(|text| clean(text)).unwrap_or_default();
    let mut message = if first == last || last.is_empty() {
        first
    } else if first.is_empty() {
        last
    } else {
        format!("{first}: {last}")
    };
    if message.is_empty() {
        message = "unknown error".to_string();
    }
    if message.chars().count() > 400 {
        message = message.chars().take(400).collect::<String>() + "…";
    }
    message
}

/// True when Apple rejected the developer token (it expires before the
/// sign-in itself does), so the call is worth retrying with a fresh token.
fn is_session_expired(report: &Report) -> bool {
    report.iter_reports().any(|node| {
        if let Some(SideloadError::DeveloperError(code, _)) =
            node.downcast_current_context::<SideloadError>()
        {
            return *code == 1100;
        }
        if let Some(error) = node.downcast_current_context::<reqwest::Error>() {
            return error.status().map(|status| status.as_u16()) == Some(401);
        }
        false
    })
}

/// Like `classify`, for calls that use a kept session instead of a password.
/// The only thing Apple can turn down there is the session, whatever code it
/// gives as the reason, unless the code names another cause.
fn classify_session(report: &Report) -> Failure {
    let failure = classify(report);
    if matches!(
        failure.kind,
        Kind::Anisette | Kind::Locked | Kind::Network | Kind::SessionExpired
    ) {
        return failure;
    }
    let rejected = is_session_expired(report)
        || report.iter_reports().any(|node| {
            matches!(
                node.downcast_current_context::<SideloadError>(),
                Some(SideloadError::AuthWithMessage(..))
            ) || node
                .format_current_context()
                .to_string()
                .starts_with("App token request failed with status code")
        });
    if rejected {
        Failure {
            kind: Kind::SessionExpired,
            ..failure
        }
    } else {
        failure
    }
}

// MARK: - Configuration, runtime and storage

#[derive(Clone)]
struct Config {
    storage: PathBuf,
    servers: Vec<String>,
}

static CONFIG: OnceLock<Mutex<Option<Config>>> = OnceLock::new();
static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();

fn guard<T>(mutex: &Mutex<T>) -> MutexGuard<'_, T> {
    // The guarded values stay consistent even if a holder panicked.
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn config() -> Option<Config> {
    guard(CONFIG.get_or_init(|| Mutex::new(None))).clone()
}

/// One long-lived runtime for all Apple ID work, so the HTTP clients kept in
/// the signed-in session never outlive the runtime their connections run on.
fn runtime() -> &'static tokio::runtime::Runtime {
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("preen-appleid")
            .enable_all()
            .build()
            .expect("failed to build the Apple ID runtime")
    })
}

/// Normalizes the server list: scheme added when missing, trailing slash
/// removed, http(s) only, duplicates dropped. Falls back to the defaults.
fn normalize_servers(raw: &[String]) -> Vec<String> {
    let mut servers: Vec<String> = Vec::new();
    for entry in raw {
        let trimmed = entry.trim().trim_end_matches('/');
        if trimmed.is_empty() {
            continue;
        }
        let url = if trimmed.contains("://") {
            trimmed.to_string()
        } else {
            format!("https://{trimmed}")
        };
        let lower = url.to_lowercase();
        let host = lower
            .strip_prefix("https://")
            .or_else(|| lower.strip_prefix("http://"));
        let valid = host.is_some_and(|host| {
            !host.is_empty()
                && host
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || ".-:/_".contains(c))
        });
        if valid
            && !servers
                .iter()
                .any(|existing| existing.to_lowercase() == lower)
        {
            servers.push(url);
        }
    }
    if servers.is_empty() {
        servers = DEFAULT_ANISETTE_SERVERS
            .iter()
            .map(|server| server.to_string())
            .collect();
    }
    servers
}

/// A file-name-safe tag for a server, so each server keeps its own anisette
/// machine state (state provisioned through one server is useless on another).
fn server_tag(server: &str) -> String {
    let host = server
        .split("://")
        .nth(1)
        .unwrap_or(server)
        .trim_end_matches('/');
    safe_file_name(host)
}

fn safe_file_name(raw: &str) -> String {
    let name = raw
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || c == '.' || c == '-' || c == '_' {
                c
            } else {
                '_'
            }
        })
        .collect::<String>();
    // Never "." or "..", and never a hidden file.
    let name = name.trim_start_matches('.').to_string();
    if name.is_empty() {
        "_".to_string()
    } else {
        name
    }
}

fn ensure_private_dir(directory: &Path) -> std::io::Result<()> {
    std::fs::create_dir_all(directory)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// Writes `bytes` owner-only (0600) and swaps the file in atomically.
pub(crate) fn write_private_file(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let file_name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("file");
    let temp = path.with_file_name(format!(".{file_name}.tmp"));
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options.open(&temp)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))?;
    }
    file.write_all(bytes)?;
    file.sync_all()?;
    drop(file);
    std::fs::rename(&temp, path)
}

/// Where the anisette machine state for `server` is kept.
fn anisette_storage(directory: &Path, server: &str) -> FileStorage {
    FileStorage::new(directory, &format!("anisette-{}-", server_tag(server)))
}

/// Where the certificate private keys are kept.
fn certificate_storage(directory: &Path) -> FileStorage {
    FileStorage::new(directory, "certificate-")
}

/// The key under which `CertificateIdentity::retrieve` keeps the private key
/// of the account with this e-mail address.
fn certificate_key_name(email: &str) -> String {
    let hash = Sha256::digest(email.as_bytes())
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>();
    format!("{hash}/key")
}

/// isideload's storage hook, backed by owner-only files in the app's
/// directory. Keys (which may contain '/') are flattened into file names.
struct FileStorage {
    directory: PathBuf,
    prefix: String,
}

impl FileStorage {
    fn new(directory: &Path, prefix: &str) -> Self {
        FileStorage {
            directory: directory.to_path_buf(),
            prefix: prefix.to_string(),
        }
    }

    fn path(&self, key: &str) -> PathBuf {
        self.directory
            .join(safe_file_name(&format!("{}{}", self.prefix, key)))
    }
}

impl SideloadingStorage for FileStorage {
    fn store(&self, key: &str, value: &str) -> Result<(), Report> {
        self.store_data(key, value.as_bytes())
    }

    fn retrieve(&self, key: &str) -> Result<Option<String>, Report> {
        Ok(self
            .retrieve_data(key)?
            .map(|data| String::from_utf8_lossy(&data).into_owned()))
    }

    fn store_data(&self, key: &str, value: &[u8]) -> Result<(), Report> {
        ensure_private_dir(&self.directory).context("Failed to create the Apple ID storage")?;
        write_private_file(&self.path(key), value)
            .context("Failed to write Apple ID storage file")?;
        Ok(())
    }

    fn retrieve_data(&self, key: &str) -> Result<Option<Vec<u8>>, Report> {
        match std::fs::read(self.path(key)) {
            Ok(data) if data.is_empty() => Ok(None),
            Ok(data) => Ok(Some(data)),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(error) => Err(report!(error)
                .context("Failed to read Apple ID storage file")
                .into()),
        }
    }

    fn delete(&self, key: &str) -> Result<bool, Report> {
        match std::fs::remove_file(self.path(key)) {
            Ok(()) => Ok(true),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
            Err(error) => Err(report!(error)
                .context("Failed to delete Apple ID storage file")
                .into()),
        }
    }
}

// MARK: - Sign-in state machine

#[derive(Clone, Debug, PartialEq, Eq)]
struct SmsNumber {
    id: u32,
    number: String,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct TeamInfo {
    id: String,
    name: String,
    is_free: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    team_type: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    status: Option<String>,
}

impl TeamInfo {
    fn developer_team(&self) -> DeveloperTeam {
        DeveloperTeam {
            name: Some(self.name.clone()),
            team_id: self.id.clone(),
            r#type: self.team_type.clone(),
            status: self.status.clone(),
        }
    }

    fn json(&self) -> Value {
        json!({"id": self.id, "name": self.name, "isFree": self.is_free})
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Phase {
    Idle,
    LoggingIn,
    NeedsCode {
        numbers: Vec<SmsNumber>,
        last_error: Option<String>,
        /// Apple refused the last method; the user must pick SMS (or devices).
        choose_method: bool,
    },
    LoggedIn {
        email: String,
        teams: Vec<TeamInfo>,
    },
    Failed(Failure),
}

struct LoginSession {
    generation: u64,
    phase: Phase,
    responder: Option<oneshot::Sender<TwoFactorCallbackResponse>>,
    /// Last time sign-in made visible progress; the stall watchdog's clock.
    last_activity: Instant,
}

static LOGIN_SESSION: OnceLock<Mutex<LoginSession>> = OnceLock::new();

fn login_session() -> MutexGuard<'static, LoginSession> {
    guard(LOGIN_SESSION.get_or_init(|| {
        Mutex::new(LoginSession {
            generation: 0,
            phase: Phase::Idle,
            responder: None,
            last_activity: Instant::now(),
        })
    }))
}

/// The signed-in account. `developer` is cloned out for each portal call;
/// `apple` is only locked to refresh an expired developer token.
#[derive(Clone)]
struct Account {
    email: String,
    apple: Arc<tokio::sync::Mutex<AppleAccount>>,
    developer: DeveloperSession,
    teams: Vec<TeamInfo>,
    /// The anisette server the session was made through.
    server: String,
    storage: PathBuf,
}

impl Account {
    fn phase(&self) -> Phase {
        Phase::LoggedIn {
            email: self.email.clone(),
            teams: self.teams.clone(),
        }
    }
}

static ACCOUNT: OnceLock<Mutex<Option<Account>>> = OnceLock::new();

fn account_slot() -> MutexGuard<'static, Option<Account>> {
    guard(ACCOUNT.get_or_init(|| Mutex::new(None)))
}

fn cancelled() -> Failure {
    Failure::other("Apple ID sign-in was cancelled")
}

fn is_valid_email(email: &str) -> bool {
    let Some((user, domain)) = email.split_once('@') else {
        return false;
    };
    !user.is_empty()
        && domain.contains('.')
        && !domain.starts_with('.')
        && !domain.ends_with('.')
        && email.len() <= 254
        && !email.chars().any(|c| c.is_whitespace() || c.is_control())
}

fn is_valid_code(code: &str) -> bool {
    code.len() == 6 && code.bytes().all(|byte| byte.is_ascii_digit())
}

fn is_valid_team_id(team_id: &str) -> bool {
    team_id.len() == 10
        && team_id
            .bytes()
            .all(|byte| byte.is_ascii_uppercase() || byte.is_ascii_digit())
}

/// Chooses ring for TLS, as the device library does. rustls marks it as
/// deprecated because it has no post-quantum key exchange; the replacement,
/// aws-lc-rs, would add a second cryptography library to the app.
#[allow(deprecated)]
fn install_tls_provider() {
    let _ = rustls::crypto::ring::default_provider().install_default();
}

fn is_valid_bundle_id(bundle_id: &str) -> bool {
    !bundle_id.is_empty()
        && bundle_id.len() <= 255
        && !bundle_id.starts_with('.')
        && !bundle_id.ends_with('.')
        && !bundle_id.contains("..")
        && bundle_id
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
}

/// Like a bundle id, or a wildcard: "*" or "com.example.*".
fn is_valid_app_id(app_id: &str) -> bool {
    match app_id.strip_suffix('*') {
        Some("") => true,
        Some(prefix) => prefix.strip_suffix('.').is_some_and(is_valid_bundle_id),
        None => is_valid_bundle_id(app_id),
    }
}

/// Free accounts cannot register someone else's identifier, so the app is
/// signed as `<original>.<TEAMID>` (left alone if it already ends that way).
fn rewritten_bundle_id(bundle_id: &str, team_id: &str) -> String {
    let suffix = format!(".{team_id}");
    if bundle_id.ends_with(&suffix) {
        bundle_id.to_string()
    } else {
        format!("{bundle_id}{suffix}")
    }
}

/// Configures the storage directory and the anisette server list. Call once
/// at launch; later calls replace the configuration.
#[no_mangle]
pub extern "C" fn preen_appleid_configure(
    directory: *const c_char,
    servers_json: *const c_char,
) -> *mut c_char {
    let directory = PathBuf::from(from_c(directory));
    let servers_json = from_c(servers_json);
    ffi_guard(|| {
        if directory.as_os_str().is_empty() {
            return Failure::other("Apple ID storage path is empty").to_error_json();
        }
        let raw = serde_json::from_str::<Vec<String>>(&servers_json).unwrap_or_default();
        if let Err(error) = ensure_private_dir(&directory) {
            return Failure::other(error.to_string()).to_error_json();
        }
        // reqwest is built without a bundled crypto provider; an earlier
        // install (by this call or anyone else) is fine.
        install_tls_provider();
        let _ = isideload::init();
        *guard(CONFIG.get_or_init(|| Mutex::new(None))) = Some(Config {
            storage: directory.clone(),
            servers: normalize_servers(&raw),
        });
        "{\"ok\":true}".to_string()
    })
}

/// Starts signing in on a worker thread and returns at once. Poll
/// `preen_appleid_login_status_json` for progress. Signing in replaces any
/// account that is already signed in.
#[no_mangle]
pub extern "C" fn preen_appleid_login_start(
    email: *const c_char,
    password: *const c_char,
) -> *mut c_char {
    let email = from_c(email).trim().to_lowercase();
    let password = from_c(password);
    ffi_guard(move || match start_login(email, password) {
        Ok(()) => "{\"ok\":true}".to_string(),
        Err(failure) => failure.to_error_json(),
    })
}

fn start_login(email: String, password: String) -> Result<(), Failure> {
    if !is_valid_email(&email) {
        return Err(Failure::other("the Apple ID must be an e-mail address"));
    }
    if password.is_empty() {
        return Err(Failure::new(
            Kind::WrongPassword,
            None,
            "the password is empty",
        ));
    }
    let (generation, config) = {
        let mut session = login_session();
        if matches!(session.phase, Phase::LoggingIn | Phase::NeedsCode { .. }) {
            return Err(Failure::other("an Apple ID sign-in is already in progress"));
        }
        let config =
            config().ok_or_else(|| Failure::other("Apple ID storage is not configured"))?;
        session.generation = session.generation.wrapping_add(1);
        session.phase = Phase::LoggingIn;
        session.responder = None;
        session.last_activity = Instant::now();
        // One account at a time: the new sign-in replaces the old one.
        *account_slot() = None;
        (session.generation, config)
    };

    let spawned = thread::Builder::new()
        .name("preen-appleid-login".to_string())
        .spawn(move || {
            let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                runtime().block_on(login_flow(&email, &password, generation, &config))
            }))
            .unwrap_or_else(|payload| Err(Failure::other(panic_message(payload.as_ref()))));
            drop(password);

            let mut session = login_session();
            if session.generation != generation {
                return;
            }
            session.responder = None;
            session.phase = match result {
                Ok(account) => {
                    let phase = account.phase();
                    #[cfg(target_os = "ios")]
                    keep_session(&account);
                    *account_slot() = Some(account);
                    phase
                }
                Err(failure) => Phase::Failed(failure),
            };
        });
    if let Err(error) = spawned {
        let failure = Failure::other(error.to_string());
        let mut session = login_session();
        if session.generation == generation {
            session.phase = Phase::Failed(failure.clone());
        }
        return Err(failure);
    }
    Ok(())
}

fn note_failure(step: &str, failure: &Failure) {
    note(format!(
        "{step}: FAILED ({}, code {:?}): {}",
        failure.kind.as_str(),
        failure.code,
        failure.message
    ));
}

/// Tries each anisette server in order. Only anisette failures move on to
/// the next server; a wrong password or code never resends the credentials.
async fn login_flow(
    email: &str,
    password: &str,
    generation: u64,
    config: &Config,
) -> Result<Account, Failure> {
    let mut last_failure = None;
    for (index, server) in config.servers.iter().enumerate() {
        note(format!("sign-in: starting with {server}"));
        let result = login_with_server(email, password, server, &config.storage, generation).await;
        match &result {
            Ok(account) => note(format!("sign-in: done, {} team(s)", account.teams.len())),
            Err(failure) => note_failure("sign-in", failure),
        }
        match result {
            Ok(account) => return Ok(account),
            Err(failure) if failure.kind == Kind::Anisette && index + 1 < config.servers.len() => {
                let mut session = login_session();
                if session.generation != generation {
                    return Err(cancelled());
                }
                session.phase = Phase::LoggingIn;
                session.responder = None;
                session.last_activity = Instant::now();
                last_failure = Some(failure);
            }
            Err(failure) => return Err(failure),
        }
    }
    Err(last_failure.unwrap_or_else(|| Failure::new(Kind::Anisette, None, "no anisette server")))
}

async fn login_with_server(
    email: &str,
    password: &str,
    server: &str,
    storage: &Path,
    generation: u64,
) -> Result<Account, Failure> {
    let work = async {
        let mut account = AppleAccount::builder(email)
            .anisette_provider(anisette_provider(server, storage)?)
            .err_429_retries(RETRIES_ON_429)
            .login(password, two_factor_callback(generation))
            .await?;
        let mut developer = DeveloperSession::from_account(&mut account).await?;
        let teams = list_teams(&mut developer).await?;
        Ok::<_, Report>((account, developer, teams))
    };
    let (account, developer, teams) = with_login_watchdog(generation, classify, work).await?;
    Ok(Account {
        email: email.to_string(),
        apple: Arc::new(tokio::sync::Mutex::new(account)),
        developer,
        teams,
        server: server.to_string(),
        storage: storage.to_path_buf(),
    })
}

fn anisette_provider(server: &str, storage: &Path) -> Result<RemoteV3AnisetteProvider, Report> {
    let storage = Box::new(anisette_storage(storage, server));
    Ok(
        RemoteV3AnisetteProvider::new(server, storage, "0".to_string())?.set_client_info_override(
            Some(AnisetteClientInfo {
                client_info: CLIENT_INFO.to_string(),
                user_agent: CLIENT_USER_AGENT.to_string(),
            }),
        ),
    )
}

/// Drives the sign-in future, stopping it when the session is cancelled or
/// when it stalls on the network (time spent waiting for the user's code does
/// not count).
async fn with_login_watchdog<T>(
    generation: u64,
    classify: fn(&Report) -> Failure,
    work: impl Future<Output = Result<T, Report>>,
) -> Result<T, Failure> {
    tokio::pin!(work);
    let mut tick = tokio::time::interval(WATCHDOG_TICK);
    loop {
        tokio::select! {
            result = &mut work => return result.map_err(|report| classify(&report)),
            _ = tick.tick() => {
                let session = login_session();
                if session.generation != generation {
                    return Err(cancelled());
                }
                if !matches!(session.phase, Phase::NeedsCode { .. })
                    && session.last_activity.elapsed() > LOGIN_STALL_TIMEOUT
                {
                    return Err(Failure::new(
                        Kind::Network,
                        None,
                        "Apple's servers did not respond in time",
                    ));
                }
            }
        }
    }
}

type TwoFactorFuture =
    Pin<Box<dyn Future<Output = Result<TwoFactorCallbackResponse, Report>> + Send>>;

/// Publishes the code request to the polled state and waits for the UI's
/// answer (a code or an SMS request) through a one-shot channel.
fn two_factor_callback(
    generation: u64,
) -> impl Fn(TwoFactorCallbackParams) -> TwoFactorFuture + Send + Sync {
    move |params: TwoFactorCallbackParams| -> TwoFactorFuture {
        Box::pin(async move {
            note("sign-in: Apple asks for a verification code");
            let (sender, receiver) = oneshot::channel();
            {
                let mut session = login_session();
                if session.generation != generation {
                    return Err(local(cancelled()));
                }
                session.phase = Phase::NeedsCode {
                    numbers: params
                        .numbers
                        .iter()
                        .map(|number| SmsNumber {
                            id: number.id,
                            number: number.number_with_dial_code.clone(),
                        })
                        .collect(),
                    last_error: params.last_error.clone(),
                    choose_method: params.unknown,
                };
                session.responder = Some(sender);
            }

            let response = match tokio::time::timeout(CODE_WAIT, receiver).await {
                Ok(Ok(response)) => response,
                // The sender is dropped only by cancel or logout.
                Ok(Err(_)) => return Err(local(cancelled())),
                Err(_) => {
                    return Err(local(Failure::new(
                        Kind::WrongCode,
                        None,
                        "no verification code was entered in time",
                    )))
                }
            };
            let mut session = login_session();
            if session.generation != generation {
                return Err(local(cancelled()));
            }
            session.phase = Phase::LoggingIn;
            session.responder = None;
            session.last_activity = Instant::now();
            Ok(response)
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct TeamRecord {
    name: Option<String>,
    team_id: String,
    r#type: Option<String>,
    status: Option<String>,
    #[serde(default)]
    memberships: Vec<MembershipRecord>,
}

#[derive(Deserialize)]
struct MembershipRecord {
    name: Option<String>,
}

/// Lists teams with their memberships (isideload's own team type drops
/// them). A free team has no program membership or only the "Xcode Free
/// Provisioning Program". Paid teams carry their program membership and can
/// carry that free one as well, so "any membership mentions free" is not
/// enough; company and in-house teams are always paid.
async fn list_teams(developer: &mut DeveloperSession) -> Result<Vec<TeamInfo>, Report> {
    let records: Vec<TeamRecord> = developer
        .send_dev_request(
            &dev_url("listTeams", DeveloperDeviceType::Any),
            None,
            "teams",
        )
        .await
        .context("Failed to list developer teams")?;
    Ok(records.into_iter().map(team_info).collect())
}

fn team_info(record: TeamRecord) -> TeamInfo {
    let is_free = is_free_team(record.r#type.as_deref(), &record.memberships);
    TeamInfo {
        name: record
            .name
            .filter(|name| !name.trim().is_empty())
            .unwrap_or_else(|| record.team_id.clone()),
        id: record.team_id,
        is_free,
        team_type: record.r#type,
        status: record.status,
    }
}

fn is_free_team(team_type: Option<&str>, memberships: &[MembershipRecord]) -> bool {
    let organization = team_type.is_some_and(|kind| {
        let kind = kind.to_lowercase();
        kind.contains("company") || kind.contains("organization") || kind.contains("in-house")
    });
    if organization {
        return false;
    }
    match memberships {
        // No program membership at all is how a free account can look too.
        [] => true,
        [only] => only
            .name
            .as_deref()
            .is_some_and(|name| name.to_lowercase().contains("free")),
        _ => false,
    }
}

fn status_json() -> String {
    let phase = login_session().phase.clone();
    let value = match phase {
        Phase::Idle => json!({"state": "idle"}),
        Phase::LoggingIn => json!({"state": "loggingIn"}),
        Phase::NeedsCode {
            numbers,
            last_error,
            choose_method,
        } => json!({
            "state": "needsCode",
            "smsNumbers": numbers
                .iter()
                .map(|number| json!({"id": number.id, "number": number.number}))
                .collect::<Vec<_>>(),
            "lastError": last_error,
            "chooseMethod": choose_method,
        }),
        Phase::LoggedIn { email, teams } => json!({
            "state": "loggedIn",
            "email": email,
            "teams": teams.iter().map(TeamInfo::json).collect::<Vec<_>>(),
        }),
        Phase::Failed(failure) => {
            let mut map = failure.fields();
            map.insert("state".into(), Value::from("failed"));
            Value::Object(map)
        }
    };
    value.to_string()
}

/// Returns `{"state":"idle|loggingIn|needsCode|loggedIn|failed",...}`. Cheap;
/// never touches the network.
#[no_mangle]
pub extern "C" fn preen_appleid_login_status_json() -> *mut c_char {
    ffi_guard(status_json)
}

fn respond(response: TwoFactorCallbackResponse) -> Result<(), Failure> {
    let sender = {
        let mut session = login_session();
        let choose_method = match &session.phase {
            Phase::NeedsCode { choose_method, .. } => *choose_method,
            _ => return Err(Failure::other("Apple ID sign-in is not waiting for a code")),
        };
        if choose_method && matches!(response, TwoFactorCallbackResponse::SubmitCode(_)) {
            return Err(Failure::other(
                "choose a phone number to receive the code by SMS first",
            ));
        }
        let Some(sender) = session.responder.take() else {
            return Err(Failure::other(
                "the verification code was already submitted",
            ));
        };
        session.phase = Phase::LoggingIn;
        session.last_activity = Instant::now();
        sender
    };
    sender
        .send(response)
        .map_err(|_| Failure::other("Apple ID sign-in ended before receiving the code"))
}

/// Submits the six-digit verification code.
#[no_mangle]
pub extern "C" fn preen_appleid_submit_code(code: *const c_char) -> *mut c_char {
    let code = from_c(code).trim().to_string();
    ffi_guard(move || {
        if !is_valid_code(&code) {
            return Failure::new(
                Kind::WrongCode,
                None,
                "the verification code must contain six digits",
            )
            .to_error_json();
        }
        match respond(TwoFactorCallbackResponse::SubmitCode(code)) {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(failure) => failure.to_error_json(),
        }
    })
}

/// Asks Apple to text the code to the trusted number with `number_id`.
#[no_mangle]
pub extern "C" fn preen_appleid_request_sms(number_id: u32) -> *mut c_char {
    ffi_guard(move || {
        let known = match &login_session().phase {
            Phase::NeedsCode { numbers, .. } => {
                numbers.is_empty() || numbers.iter().any(|number| number.id == number_id)
            }
            _ => true, // respond() reports the wrong state
        };
        if !known {
            return Failure::other("unknown trusted phone number").to_error_json();
        }
        match respond(TwoFactorCallbackResponse::SendSms(number_id)) {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(failure) => failure.to_error_json(),
        }
    })
}

/// Cancels a sign-in in progress (or clears a failed one). A signed-in
/// account is left alone. Safe to call repeatedly.
#[no_mangle]
pub extern "C" fn preen_appleid_cancel_login() -> *mut c_char {
    ffi_guard(|| {
        let mut session = login_session();
        if !matches!(session.phase, Phase::LoggedIn { .. }) {
            session.generation = session.generation.wrapping_add(1);
            session.responder = None;
            session.phase = Phase::Idle;
        }
        "{\"ok\":true}".to_string()
    })
}

/// Signs out: forgets the session, a stored one too (anisette state and the
/// certificate key stay on disk so the next sign-in reuses this computer's
/// certificate).
#[no_mangle]
pub extern "C" fn preen_appleid_logout() -> *mut c_char {
    ffi_guard(|| {
        let mut session = login_session();
        session.generation = session.generation.wrapping_add(1);
        session.responder = None;
        session.phase = Phase::Idle;
        *account_slot() = None;
        let removed = config().map_or(Ok(()), |config| remove_session(&config.storage));
        match removed {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(error) => Failure::other(format!("the stored session was not deleted: {error}"))
                .to_error_json(),
        }
    })
}

// MARK: - Stored session

const SESSION_FILE: &str = "session.plist";
const SESSION_VERSION: u32 = 1;
/// What a new developer token is requested with. The rest of Apple's answer to
/// a sign-in (the name, tokens for other services) is not stored.
const SESSION_KEYS: [&str; 4] = ["adsid", "GsIdmsToken", "sk", "c"];
const RESTORE_STACK: usize = 8 * 1024 * 1024;

/// A signed-in account as stored in `SESSION_FILE`. It opens the account, so
/// it has no `Debug` form that could end up in a log.
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct StoredSession {
    version: u32,
    email: String,
    /// The tokens are bound to the machine this server's state describes.
    server: String,
    spd: plist::Dictionary,
    teams: Vec<TeamInfo>,
}

impl StoredSession {
    fn new(
        email: &str,
        server: &str,
        spd: Option<&plist::Dictionary>,
        teams: &[TeamInfo],
    ) -> Result<Self, Failure> {
        let session = StoredSession {
            version: SESSION_VERSION,
            email: email.to_string(),
            server: server.to_string(),
            spd: spd
                .into_iter()
                .flatten()
                .filter(|(key, _)| SESSION_KEYS.contains(&key.as_str()))
                .map(|(key, value)| (key.clone(), value.clone()))
                .collect(),
            teams: teams.to_vec(),
        };
        if session.is_complete() {
            Ok(session)
        } else {
            Err(Failure::other("the session is incomplete; sign in again"))
        }
    }

    fn is_complete(&self) -> bool {
        self.version == SESSION_VERSION
            && is_valid_email(&self.email)
            && normalize_servers(std::slice::from_ref(&self.server)) == [self.server.as_str()]
            && SESSION_KEYS.iter().all(|key| self.spd.contains_key(key))
    }

    fn write(&self, directory: &Path) -> Result<(), Failure> {
        let mut bytes = Vec::new();
        plist::to_writer_xml(&mut bytes, self)
            .map_err(|_| Failure::other("the session could not be encoded"))?;
        ensure_private_dir(directory)
            .and_then(|()| write_private_file(&directory.join(SESSION_FILE), &bytes))
            .map_err(|error| Failure::other(format!("the session could not be stored: {error}")))
    }

    fn read(directory: &Path) -> Result<Self, Failure> {
        let missing = |message: &str| Failure::new(Kind::SessionMissing, None, message);
        let bytes = match std::fs::read(directory.join(SESSION_FILE)) {
            Ok(bytes) => bytes,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                return Err(missing("no Apple ID session is stored"));
            }
            Err(error) => {
                return Err(Failure::other(format!(
                    "the stored session could not be read: {error}"
                )))
            }
        };
        // The parser's own message could quote the contents.
        plist::from_bytes::<StoredSession>(&bytes)
            .ok()
            .filter(StoredSession::is_complete)
            .ok_or_else(|| missing("the stored Apple ID session is not usable"))
    }
}

fn remove_session(directory: &Path) -> std::io::Result<()> {
    match std::fs::remove_file(directory.join(SESSION_FILE)) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error),
        _ => Ok(()),
    }
}

/// Stores the session of an account that just signed in, for the next start of
/// the app. A failure only means that the password is needed again then.
#[cfg(target_os = "ios")]
fn keep_session(account: &Account) {
    let stored = account
        .apple
        .try_lock()
        .map_err(|_| Failure::other("the session is in use"))
        .and_then(|apple| {
            StoredSession::new(
                &account.email,
                &account.server,
                apple.spd.as_ref(),
                &account.teams,
            )
        })
        .and_then(|session| session.write(&account.storage));
    if let Err(failure) = stored {
        note_failure("sign-in: storing the session", &failure);
        // One of an earlier account must not come back instead.
        let _ = remove_session(&account.storage);
    }
}

/// Copies the anisette state of the session's server and the account's
/// certificate key from `source` to `directory` and writes the session last,
/// so an interrupted export has none.
fn export_files(session: &StoredSession, source: &Path, directory: &Path) -> Result<(), Failure> {
    let failed = |report: Report| classify(&report);
    let state = anisette_storage(source, &session.server)
        .retrieve_data(ANISETTE_STATE_KEY)
        .map_err(failed)?
        .ok_or_else(|| {
            Failure::new(
                Kind::Anisette,
                None,
                "the anisette state of the session is missing; sign in again",
            )
        })?;
    // There is none before the account signed its first app.
    let key_name = certificate_key_name(&session.email);
    let key = certificate_storage(source)
        .retrieve_data(&key_name)
        .map_err(failed)?;

    remove_session(directory)
        .map_err(|error| Failure::other(format!("the old session was not deleted: {error}")))?;
    anisette_storage(directory, &session.server)
        .store_data(ANISETTE_STATE_KEY, &state)
        .map_err(failed)?;
    if let Some(key) = key {
        certificate_storage(directory)
            .store_data(&key_name, &key)
            .map_err(failed)?;
    }
    session.write(directory)
}

fn export_session(directory: &Path) -> Result<(), Failure> {
    if directory.as_os_str().is_empty() {
        return Err(Failure::other("the output folder is empty"));
    }
    let account = current_account()?;
    let session = runtime().block_on(async {
        // Held while an expired developer token is replaced.
        let apple = tokio::time::timeout(PORTAL_TIMEOUT, account.apple.lock())
            .await
            .map_err(|_| Failure::other("the session is in use"))?;
        StoredSession::new(
            &account.email,
            &account.server,
            apple.spd.as_ref(),
            &account.teams,
        )
    })?;
    export_files(&session, &account.storage, directory)
}

/// Writes the signed-in account's session, without the password, into
/// `directory` with the anisette state and certificate key it belongs to.
#[no_mangle]
pub extern "C" fn preen_appleid_export_session(directory: *const c_char) -> *mut c_char {
    let directory = PathBuf::from(from_c(directory));
    ffi_guard(move || match export_session(&directory) {
        Ok(()) => {
            note("session export: done");
            "{\"ok\":true}".to_string()
        }
        Err(failure) => {
            note_failure("session export", &failure);
            failure.to_error_json()
        }
    })
}

/// Signs in with the stored session. An account that is signed in already
/// stays signed in when this fails.
fn restore_session() -> Result<Account, Failure> {
    let config = config().ok_or_else(|| Failure::other("Apple ID storage is not configured"))?;
    let stored = StoredSession::read(&config.storage)?;
    let (generation, previous) = {
        let mut session = login_session();
        if matches!(session.phase, Phase::LoggingIn | Phase::NeedsCode { .. }) {
            return Err(Failure::other("an Apple ID sign-in is already in progress"));
        }
        session.generation = session.generation.wrapping_add(1);
        session.phase = Phase::LoggingIn;
        session.responder = None;
        session.last_activity = Instant::now();
        (session.generation, account_slot().take())
    };
    note("session restore: starting");

    // The caller's thread may have a small stack; see `DEVICE_CALL_STACK`.
    let result = thread::scope(|scope| {
        thread::Builder::new()
            .name("preen-appleid-restore".to_string())
            .stack_size(RESTORE_STACK)
            .spawn_scoped(scope, || {
                runtime().block_on(restore_account(&stored, &config.storage, generation))
            })
            .map_err(|error| Failure::other(error.to_string()))?
            .join()
            .unwrap_or_else(|payload| Err(Failure::other(panic_message(payload.as_ref()))))
    });

    let mut session = login_session();
    if session.generation != generation {
        return Err(cancelled());
    }
    let account = result.as_ref().ok().cloned().or(previous);
    session.phase = account.as_ref().map_or(Phase::Idle, Account::phase);
    *account_slot() = account;
    result
}

async fn restore_account(
    stored: &StoredSession,
    storage: &Path,
    generation: u64,
) -> Result<Account, Failure> {
    let work = async {
        let mut account = AppleAccount::builder(&stored.email)
            .anisette_provider(anisette_provider(&stored.server, storage)?)
            .err_429_retries(RETRIES_ON_429)
            .build()
            .await?;
        account.spd = Some(stored.spd.clone());
        let mut developer = DeveloperSession::from_account(&mut account).await?;
        let teams = list_teams(&mut developer).await?;
        Ok::<_, Report>((account, developer, teams))
    };
    let (account, developer, teams) =
        with_login_watchdog(generation, classify_session, work).await?;
    Ok(Account {
        email: stored.email.clone(),
        apple: Arc::new(tokio::sync::Mutex::new(account)),
        developer,
        teams,
        server: stored.server.clone(),
        storage: storage.to_path_buf(),
    })
}

/// Signs in with the stored session instead of a password. Blocking. Returns
/// `{"ok":true,"email":"...","teams":[...]}` or an error.
#[no_mangle]
pub extern "C" fn preen_appleid_restore_session() -> *mut c_char {
    ffi_guard(|| match restore_session() {
        Ok(account) => {
            note(format!(
                "session restore: done, {} team(s)",
                account.teams.len()
            ));
            json!({
                "ok": true,
                "email": account.email,
                "teams": account.teams.iter().map(TeamInfo::json).collect::<Vec<_>>(),
            })
            .to_string()
        }
        Err(failure) => {
            note_failure("session restore", &failure);
            failure.to_error_json()
        }
    })
}

// MARK: - Developer portal calls

fn current_account() -> Result<Account, Failure> {
    account_slot()
        .clone()
        .ok_or_else(|| Failure::other("not signed in to an Apple ID"))
}

fn team(account: &Account, team_id: &str) -> Result<DeveloperTeam, Failure> {
    if !is_valid_team_id(team_id) {
        return Err(Failure::other("invalid team identifier"));
    }
    account
        .teams
        .iter()
        .find(|team| team.id == team_id)
        .map(TeamInfo::developer_team)
        .ok_or_else(|| Failure::other("the team is not part of the signed-in account"))
}

/// Runs a portal call, retrying it once with a fresh developer token if
/// Apple says the token expired.
async fn with_developer<T, F, Fut>(account: &Account, operation: F) -> Result<T, Report>
where
    F: Fn(DeveloperSession) -> Fut,
    Fut: Future<Output = Result<T, Report>>,
{
    match operation(account.developer.clone()).await {
        Err(report) if is_session_expired(&report) => {
            let developer = {
                let mut apple = account.apple.lock().await;
                DeveloperSession::from_account(&mut apple)
                    .await
                    .context("The Apple ID session expired; sign in again")?
            };
            if let Some(current) = account_slot().as_mut() {
                if Arc::ptr_eq(&current.apple, &account.apple) {
                    current.developer = developer.clone();
                }
            }
            operation(developer).await
        }
        result => result,
    }
}

fn run_blocking<T>(
    timeout: Duration,
    work: impl Future<Output = Result<T, Report>>,
) -> Result<T, Failure> {
    run_blocking_classified(timeout, classify, work)
}

fn run_blocking_classified<T>(
    timeout: Duration,
    classify: fn(&Report) -> Failure,
    work: impl Future<Output = Result<T, Report>>,
) -> Result<T, Failure> {
    runtime().block_on(async {
        match tokio::time::timeout(timeout, work).await {
            Ok(result) => result.map_err(|report| classify(&report)),
            Err(_) => Err(Failure::new(
                Kind::Network,
                None,
                "Apple's servers did not respond in time",
            )),
        }
    })
}

#[derive(Clone)]
struct ProvisionRequest {
    team: DeveloperTeam,
    udid: String,
    device_name: String,
    apple_tv: bool,
    bundle_id: String,
    /// Sign under this App ID, which the team already has, and leave the
    /// bundle id as it is. Without it the app gets an App ID of its own.
    existing_app_id: Option<String>,
    app_name: String,
    /// What the app and its extensions need beyond what every profile allows.
    /// Empty for most apps, and always for a free team, which cannot have it.
    capabilities: Vec<BundleCapabilities>,
    /// Set for an app that `needs_distribution`, once the certificate is known.
    distribution: Option<distribution::DistributionCertificate>,
    output: PathBuf,
}

/// What one bundle of an app needs its App ID to allow.
#[derive(Clone, Debug, Deserialize, PartialEq, Eq)]
struct BundleCapabilities {
    /// What follows the app's bundle id: "" for the app itself, ".tunnel" for
    /// an extension. An extension listed here gets an App ID and a profile of
    /// its own; others are signed with the app's.
    suffix: String,
    entitlements: Vec<String>,
}

/// Reads the list the app passes; empty text means none.
fn parse_capabilities(raw: &str) -> Result<Vec<BundleCapabilities>, Failure> {
    if raw.trim().is_empty() {
        return Ok(Vec::new());
    }
    let list: Vec<BundleCapabilities> = serde_json::from_str(raw)
        .map_err(|error| Failure::other(format!("invalid capability list: {error}")))?;
    let is_valid = |suffix: &str| {
        suffix.is_empty() || suffix.strip_prefix('.').is_some_and(is_valid_bundle_id)
    };
    if list.iter().any(|item| !is_valid(&item.suffix)) {
        return Err(Failure::other("invalid extension identifier"));
    }
    Ok(list)
}

/// What to ask Apple for. A free team cannot have any of it.
fn requested_capabilities(
    teams: &[TeamInfo],
    team_id: &str,
    raw: &str,
) -> Result<Vec<BundleCapabilities>, Failure> {
    let list = parse_capabilities(raw)?;
    let is_free = teams.iter().any(|team| team.id == team_id && team.is_free);
    Ok(if is_free { Vec::new() } else { list })
}

impl ProvisionRequest {
    fn app_entitlements(&self) -> &[String] {
        self.capabilities
            .iter()
            .find(|item| item.suffix.is_empty())
            .map(|item| item.entitlements.as_slice())
            .unwrap_or_default()
    }

    /// Push notifications come from the app's own servers, which know it by its
    /// original bundle id and use the production environment. So the app keeps
    /// the id, and gets an Ad Hoc profile for an App ID of the team.
    fn needs_distribution(&self) -> bool {
        !self.apple_tv
            && self
                .app_entitlements()
                .iter()
                .any(|name| name == distribution::PUSH)
    }

    /// Under its own App ID an app may get capabilities and an app group. For
    /// notifications that is also the one an earlier install was signed under,
    /// as the bundle id does not tell the two apart.
    fn uses_own_app_id(&self) -> bool {
        self.existing_app_id.as_ref().is_none_or(|existing| {
            self.needs_distribution()
                && *existing == rewritten_bundle_id(&self.bundle_id, &self.team.team_id)
        })
    }

    fn extensions(&self) -> impl Iterator<Item = &BundleCapabilities> {
        self.capabilities
            .iter()
            .filter(|item| !item.suffix.is_empty())
    }

    /// Checks and tidies what the caller passed; `output` must be a folder.
    #[allow(clippy::too_many_arguments)]
    fn new(
        account: &Account,
        team_id: &str,
        udid: &str,
        device_name: &str,
        apple_tv: bool,
        bundle_id: &str,
        existing_app_id: Option<&str>,
        app_name: &str,
        capabilities: &str,
        output: &Path,
    ) -> Result<Self, Failure> {
        let team = team(account, team_id)?;
        let capabilities = requested_capabilities(&account.teams, team_id, capabilities)?;
        if udid.is_empty() || !udid.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
            return Err(Failure::other("invalid device identifier"));
        }
        if !is_valid_bundle_id(bundle_id) || existing_app_id.is_some_and(|id| !is_valid_app_id(id))
        {
            return Err(Failure::other("invalid bundle identifier"));
        }
        if !output.is_dir() {
            return Err(Failure::other("the output folder does not exist"));
        }
        let or = |text: &str, fallback: &str| {
            let text = text.trim();
            if text.is_empty() { fallback } else { text }.to_string()
        };
        Ok(ProvisionRequest {
            team,
            udid: udid.to_string(),
            device_name: or(device_name, udid),
            apple_tv,
            bundle_id: bundle_id.to_string(),
            existing_app_id: existing_app_id.map(str::to_string),
            app_name: or(app_name, bundle_id),
            capabilities,
            distribution: None,
            output: output.to_path_buf(),
        })
    }
}

struct Provisioned {
    p12_path: PathBuf,
    p12_password: String,
    profile_path: PathBuf,
    profiles: AppProfiles,
    team_id: String,
    certificate_serial: String,
}

/// Registers the device, ensures the certificate, App ID and app group, and
/// writes the .p12 and .mobileprovision into `output_dir` (which must exist).
/// Extensions are meant to be signed with the same profile ("reuse main"),
/// so each app uses a single App ID, which matters for free accounts. Only the
/// extensions named in `capabilities` get an App ID and profile of their own.
///
/// `capabilities` (may be NULL or empty) is a JSON list of
/// `{"suffix","entitlements"}`, see `BundleCapabilities`. On a paid team the
/// matching capabilities are turned on when the profile lacks them; what it
/// still lacks afterwards is in "missingEntitlements".
///
/// With `existing_app_id` (may be NULL or empty) the profile is for that App
/// ID and the bundle id stays as given. A copy signed under the same App ID is
/// then replaced in place, with its data. The App ID itself is never created
/// or changed here: changing it would invalidate the team's other profiles.
#[no_mangle]
pub extern "C" fn preen_appleid_provision(
    team_id: *const c_char,
    device_udid: *const c_char,
    device_name: *const c_char,
    device_kind: *const c_char,
    bundle_id: *const c_char,
    existing_app_id: *const c_char,
    app_name: *const c_char,
    capabilities: *const c_char,
    output_dir: *const c_char,
) -> *mut c_char {
    let team_id = from_c(team_id);
    let udid = from_c(device_udid);
    let device_name = from_c(device_name);
    let device_kind = from_c(device_kind);
    let bundle_id = from_c(bundle_id).trim().to_string();
    let existing_app_id =
        Some(from_c(existing_app_id).trim().to_string()).filter(|id| !id.is_empty());
    let app_name = from_c(app_name);
    let capabilities = from_c(capabilities);
    let output = PathBuf::from(from_c(output_dir));
    ffi_guard(move || {
        let result = (|| {
            let account = current_account()?;
            let request = ProvisionRequest::new(
                &account,
                &team_id,
                &udid,
                &device_name,
                device_kind == "appletv",
                &bundle_id,
                existing_app_id.as_deref(),
                &app_name,
                &capabilities,
                &output,
            )?;
            run_blocking(
                PROVISION_TIMEOUT,
                with_developer(&account, |developer| {
                    provision(developer, &request, &account.email, &account.storage)
                }),
            )
        })();
        match result {
            Ok(done) => json!({
                "p12Path": done.p12_path.to_string_lossy(),
                "p12Password": done.p12_password,
                "profilePath": done.profile_path.to_string_lossy(),
                "bundleIdentifier": done.profiles.bundle_id,
                "appGroupIdentifier": done.profiles.app_group,
                "expiresAt": done.profiles.expires_at(),
                "extensions": done.profiles.extensions_json(),
                "missingEntitlements": done.profiles.missing,
                "teamID": done.team_id,
                "certificateSerial": done.certificate_serial,
            })
            .to_string(),
            Err(failure) => {
                note_failure("provisioning", &failure);
                failure.to_error_json()
            }
        }
    })
}

async fn provision(
    mut developer: DeveloperSession,
    request: &ProvisionRequest,
    email: &str,
    storage: &Path,
) -> Result<Provisioned, Report> {
    let team = &request.team;
    note(format!(
        "provisioning: registering {}",
        short(&request.udid)
    ));
    register_device(&mut developer, request).await?;

    let mut request = request.clone();
    let identity = if request.needs_distribution() {
        let keys = distribution::signing_keys(storage, email)?;
        let (identity, certificate) = distribution::identity(&mut developer, team, &keys).await?;
        request.distribution = Some(certificate);
        identity
    } else {
        note("provisioning: certificate");
        // A full certificate list is an error the UI resolves by letting the
        // user revoke one; nothing is revoked automatically.
        CertificateIdentity::retrieve(
            MACHINE_NAME,
            email,
            &mut developer,
            team,
            &certificate_storage(storage),
            &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
        )
        .await?
    };
    let request = &request;

    let profiles = requested_profiles(&mut developer, request).await?;

    let password = random_password();
    let p12 = identity.as_p12(&password).await?;
    let p12_path = request.output.join("certificate.p12");
    write_private_file(&p12_path, &p12).context("Failed to write the certificate")?;
    let profile_path = write_profile(request, &profiles.bundle_id, &profiles.app)?;

    note("provisioning: done");
    Ok(Provisioned {
        p12_path,
        p12_password: password,
        profile_path,
        profiles,
        team_id: team.team_id.clone(),
        certificate_serial: identity.get_serial_number(),
    })
}

/// Like `preen_appleid_provision`, for Preen on the iPhone, which signs with
/// the certificate it shares with the Mac: that one is only looked up. When its
/// key is not stored or Apple no longer has the certificate, the call fails
/// with "certificateMissing" before anything was changed. No certificate is
/// ever revoked and no key is created. Only an app with push notifications may
/// get a new one, a distribution certificate for the stored key.
///
/// `device_kind` is "appletv" for an app that goes to an Apple TV.
///
/// The result has "applicationIdentifier" and "certificateSerials" of the
/// profile in addition.
#[no_mangle]
pub extern "C" fn preen_appleid_provision_shared(
    team_id: *const c_char,
    device_udid: *const c_char,
    device_name: *const c_char,
    device_kind: *const c_char,
    bundle_id: *const c_char,
    existing_app_id: *const c_char,
    app_name: *const c_char,
    capabilities: *const c_char,
    output_dir: *const c_char,
) -> *mut c_char {
    let team_id = from_c(team_id);
    let udid = from_c(device_udid);
    let device_name = from_c(device_name);
    let device_kind = from_c(device_kind);
    let bundle_id = from_c(bundle_id).trim().to_string();
    let existing_app_id =
        Some(from_c(existing_app_id).trim().to_string()).filter(|id| !id.is_empty());
    let app_name = from_c(app_name);
    let capabilities = from_c(capabilities);
    let output = PathBuf::from(from_c(output_dir));
    ffi_guard(move || {
        let result = current_account().and_then(|account| {
            let request = ProvisionRequest::new(
                &account,
                &team_id,
                &udid,
                &device_name,
                device_kind == "appletv",
                &bundle_id,
                existing_app_id.as_deref(),
                &app_name,
                &capabilities,
                &output,
            )?;
            // Checked first, so nobody is asked to sign in for nothing.
            let keys = stored_keys(&account.storage)?;
            run_blocking_classified(
                PROVISION_TIMEOUT,
                classify_session,
                with_developer(&account, |developer| {
                    provision_shared(developer, &request, &keys)
                }),
            )
        });
        match result {
            Ok(value) => value.to_string(),
            Err(failure) => {
                note_failure("provisioning", &failure);
                failure.to_error_json()
            }
        }
    })
}

async fn provision_shared(
    mut developer: DeveloperSession,
    request: &ProvisionRequest,
    keys: &[RsaPrivateKey],
) -> Result<Value, Report> {
    let team = &request.team;
    let mut request = request.clone();
    let identity = if request.needs_distribution() {
        let (identity, certificate) = distribution::identity(&mut developer, team, keys).await?;
        request.distribution = Some(certificate);
        identity
    } else {
        note("provisioning: the shared certificate");
        let certificates = developer
            .list_ios_certs(team)
            .await?
            .into_iter()
            .filter_map(|listed| Certificate::from_der(listed.cert_content?.as_ref()).ok());
        let (certificate, key) =
            matching_certificate(certificates, keys).ok_or_else(|| local(certificate_missing()))?;
        CertificateIdentity {
            machine_id: String::new(),
            machine_name: MACHINE_NAME.to_string(),
            private_key: key.clone(),
            certificate,
        }
    };
    let request = &request;

    register_device(&mut developer, request).await?;
    let profiles = requested_profiles(&mut developer, request).await?;
    let contents = read_profile(&profiles.app)?;

    let password = random_password();
    let p12 = identity.as_p12(&password).await?;
    let p12_path = request.output.join("certificate.p12");
    write_private_file(&p12_path, &p12).context("Failed to write the certificate")?;
    let profile_path = write_profile(request, &profiles.bundle_id, &profiles.app)?;
    note("provisioning: done");
    Ok(json!({
        "p12Path": p12_path.to_string_lossy(),
        "p12Password": password,
        "profilePath": profile_path.to_string_lossy(),
        "bundleIdentifier": profiles.bundle_id,
        "appGroupIdentifier": profiles.app_group,
        "expiresAt": profiles.expires_at(),
        "extensions": profiles.extensions_json(),
        "missingEntitlements": profiles.missing,
        "teamID": team.team_id,
        "certificateSerial": identity.get_serial_number(),
        "applicationIdentifier": contents.application_identifier,
        "certificateSerials": contents.certificate_serials,
    }))
}

fn certificate_missing() -> Failure {
    Failure::new(
        Kind::CertificateMissing,
        None,
        "the certificate shared by the Mac is not available",
    )
}

/// Makes a signing certificate for the team, for a phone that no computer
/// shares one with. When a stored key already belongs to one of the team's
/// certificates, that one is kept and nothing is requested. Nothing is ever
/// revoked: with the account's limit reached the call fails with
/// "certificateLimit". Blocking. Returns `{"certificateSerial","created"}`.
#[no_mangle]
pub extern "C" fn preen_appleid_create_certificate(team_id: *const c_char) -> *mut c_char {
    let team_id = from_c(team_id);
    ffi_guard(move || {
        let result = current_account().and_then(|account| {
            let team = team(&account, &team_id)?;
            run_blocking_classified(
                PROVISION_TIMEOUT,
                classify_session,
                with_developer(&account, |developer| {
                    create_certificate(developer, &team, &account.email, &account.storage)
                }),
            )
        });
        match result {
            Ok(value) => value.to_string(),
            Err(failure) => {
                note_failure("new certificate", &failure);
                failure.to_error_json()
            }
        }
    })
}

async fn create_certificate(
    mut developer: DeveloperSession,
    team: &DeveloperTeam,
    email: &str,
    storage: &Path,
) -> Result<Value, Report> {
    // Looked up here first: `retrieve` takes a list it could not load for one
    // without a match and would request a second certificate.
    let keys = readable_keys(storage).map_err(local)?;
    let certificates = developer
        .list_ios_certs(team)
        .await?
        .into_iter()
        .filter_map(|listed| Certificate::from_der(listed.cert_content?.as_ref()).ok());
    if let Some((certificate, _)) = matching_certificate(certificates, &keys) {
        note("new certificate: a stored key has one already");
        return Ok(json!({ "certificateSerial": serial_of(&certificate), "created": false }));
    }
    note("new certificate: requesting");
    let identity = CertificateIdentity::retrieve(
        MACHINE_NAME,
        email,
        &mut developer,
        team,
        &certificate_storage(storage),
        &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
    )
    .await?;
    note("new certificate: done");
    Ok(json!({ "certificateSerial": identity.get_serial_number(), "created": true }))
}

/// In uppercase hex without leading zeros.
fn serial_of(certificate: &Certificate) -> String {
    let digits = certificate
        .tbs_certificate
        .serial_number
        .as_bytes()
        .iter()
        .map(|byte| format!("{byte:02X}"))
        .collect::<String>();
    digits.trim_start_matches('0').to_string()
}

/// The stored certificate keys, none if there are none yet. A key file that
/// cannot be read is an error: its certificate may be the one to use.
fn readable_keys(directory: &Path) -> Result<Vec<RsaPrivateKey>, Failure> {
    let unreadable = |error: std::io::Error| {
        Failure::other(format!("the stored keys could not be read: {error}"))
    };
    let prefix = certificate_storage(directory).prefix;
    let entries = match std::fs::read_dir(directory) {
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        entries => entries.map_err(unreadable)?,
    };
    let mut keys = Vec::new();
    for entry in entries {
        let entry = entry.map_err(unreadable)?;
        if entry.file_name().to_string_lossy().starts_with(&prefix) {
            let bytes = std::fs::read(entry.path()).map_err(unreadable)?;
            keys.extend(RsaPrivateKey::from_pkcs8_der(&bytes).ok());
        }
    }
    Ok(keys)
}

/// Every certificate key in the storage folder. They are named by the e-mail
/// address as it was typed, so a later sign-in may have spelled it differently.
fn stored_keys(directory: &Path) -> Result<Vec<RsaPrivateKey>, Failure> {
    let prefix = certificate_storage(directory).prefix;
    let keys = std::fs::read_dir(directory)
        .map_err(|_| certificate_missing())?
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().starts_with(&prefix))
        .filter_map(|entry| std::fs::read(entry.path()).ok())
        .filter_map(|bytes| RsaPrivateKey::from_pkcs8_der(&bytes).ok())
        .collect::<Vec<_>>();
    if keys.is_empty() {
        return Err(certificate_missing());
    }
    Ok(keys)
}

/// The first certificate that one of the keys belongs to.
fn matching_certificate(
    certificates: impl IntoIterator<Item = Certificate>,
    keys: &[RsaPrivateKey],
) -> Option<(Certificate, &RsaPrivateKey)> {
    let public_keys = keys
        .iter()
        .filter_map(|key| Some((key.to_public_key().to_pkcs1_der().ok()?, key)))
        .collect::<Vec<_>>();
    certificates.into_iter().find_map(|certificate| {
        let info = &certificate.tbs_certificate.subject_public_key_info;
        let public_key = info.subject_public_key.as_bytes()?;
        let (_, key) = public_keys
            .iter()
            .find(|(known, _)| known.as_bytes() == public_key)?;
        Some((certificate, *key))
    })
}

/// The App ID to get the profile for, with the bundle id to sign and the app
/// group's identifier, which is empty under an existing App ID.
async fn requested_app_id(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
) -> Result<(AppId, String, String), Report> {
    match &request.existing_app_id {
        Some(existing) if !request.uses_own_app_id() => {
            note("provisioning: the App ID of the installed copy");
            let app_id = find_app_id(developer, &request.team, existing).await?;
            Ok((app_id, request.bundle_id.clone(), String::new()))
        }
        _ => own_app_id(developer, request).await,
    }
}

/// The profiles one app is signed with.
struct AppProfiles {
    app: Profile,
    bundle_id: String,
    /// Empty under an existing App ID.
    app_group: String,
    extensions: Vec<ExtensionProfile>,
    /// Requested entitlements that a profile does not have.
    missing: Vec<String>,
}

struct ExtensionProfile {
    bundle_id: String,
    path: PathBuf,
    application_identifier: Option<String>,
    certificate_serials: Vec<String>,
    expires_at: f64,
}

impl AppProfiles {
    /// The app works for as long as all of its profiles do.
    fn expires_at(&self) -> f64 {
        self.extensions
            .iter()
            .map(|extension| extension.expires_at)
            .fold(expiry_seconds(&self.app), f64::min)
    }

    fn extensions_json(&self) -> Value {
        self.extensions
            .iter()
            .map(|extension| {
                json!({
                    "bundleIdentifier": extension.bundle_id,
                    "profilePath": extension.path.to_string_lossy(),
                    "applicationIdentifier": extension.application_identifier,
                    "certificateSerials": extension.certificate_serials,
                    "expiresAt": extension.expires_at,
                })
            })
            .collect()
    }
}

fn read_profile(profile: &Profile) -> Result<crate::local::Profile, Report> {
    crate::local::parse_profile(profile.encoded_profile.as_ref())
        .ok_or_else(|| local(Failure::other("Apple sent a profile that cannot be read")))
}

/// Gets the App IDs ready and downloads the profile of the app, and those of
/// the extensions that need one of their own.
async fn requested_profiles(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
) -> Result<AppProfiles, Report> {
    let team = &request.team;
    let (app_id, bundle_id, app_group) = requested_app_id(developer, request).await?;
    note("provisioning: profile");
    let is_own = request.uses_own_app_id();
    let (app, mut missing) = profile_allowing(
        developer,
        request,
        &app_id,
        request.app_entitlements(),
        is_own,
        Some(app_group.as_str()).filter(|group| !group.is_empty()),
    )
    .await?;

    // App and extension share their files through the group the app has.
    let shared_group = if !app_group.is_empty() {
        Some(app_group.clone())
    } else if request.extensions().next().is_some() {
        first_app_group(&read_profile(&app)?.entitlements)
    } else {
        None
    };
    let mut extensions = Vec::new();
    // A wildcard has no extensions to name.
    for extension in request
        .extensions()
        .filter(|_| is_valid_bundle_id(&app_id.identifier))
    {
        let identifier = format!("{}{}", app_id.identifier, extension.suffix);
        let extension_bundle_id = format!("{bundle_id}{}", extension.suffix);
        note(format!(
            "provisioning: App ID of the extension {}",
            extension.suffix
        ));
        let name = format!(
            "{} {}",
            request.app_name,
            extension.suffix.trim_start_matches('.')
        );
        let (extension_id, is_new) = ensure_app_id(developer, team, &name, &identifier).await?;
        let may_change = is_own || is_new;
        let group = shared_group.as_deref().filter(|_| may_change);
        if let Some(group) = group {
            join_app_group(developer, request, extension_id.clone(), group).await?;
        }
        let (profile, lacking) = profile_allowing(
            developer,
            request,
            &extension_id,
            &extension.entitlements,
            may_change,
            group,
        )
        .await?;
        missing.extend(lacking);
        let contents = read_profile(&profile)?;
        extensions.push(ExtensionProfile {
            path: write_profile(request, &extension_bundle_id, &profile)?,
            bundle_id: extension_bundle_id,
            application_identifier: contents.application_identifier,
            certificate_serials: contents.certificate_serials,
            expires_at: expiry_seconds(&profile),
        });
    }
    missing.sort();
    missing.dedup();
    Ok(AppProfiles {
        app,
        bundle_id,
        app_group,
        extensions,
        missing,
    })
}

const NETWORK_EXTENSION: &str = "com.apple.developer.networking.networkextension";
const WIFI_INFO: &str = "com.apple.developer.networking.wifi-info";

/// The profile of an App ID, and which of the `wanted` entitlements it lacks.
/// Capabilities are only turned on when something is missing, because every
/// change makes the App ID's earlier profiles invalid in Apple's portal, and
/// only when the App ID `may_change`. `group` is the app group it has to keep.
async fn profile_allowing(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
    app_id: &AppId,
    wanted: &[String],
    may_change: bool,
    group: Option<&str>,
) -> Result<(Profile, Vec<String>), Report> {
    /// Apple may need a moment until a profile has a new capability.
    const ATTEMPTS: u32 = 3;
    let mut profile = download_profile(developer, request, app_id, wanted).await?;
    if wanted.is_empty() {
        return Ok((profile, Vec::new()));
    }
    let mut missing = missing_entitlements(&read_profile(&profile)?.entitlements, wanted);
    if missing.is_empty() || !may_change {
        return Ok((profile, missing));
    }

    note("provisioning: turning on capabilities");
    match enable_capabilities(developer, &request.team, app_id, &missing).await {
        Ok(true) => {}
        Ok(false) => return Ok((profile, missing)),
        // An app can do without the name of the Wi-Fi network.
        Err(report)
            if missing.iter().all(|name| name == WIFI_INFO) && !is_session_expired(&report) =>
        {
            note(format!(
                "provisioning: capability refused: {}",
                classify(&report).message
            ));
            return Ok((profile, missing));
        }
        Err(report) => return Err(report),
    }
    if let Some(group) = group {
        let current = find_app_id(developer, &request.team, &app_id.identifier).await?;
        join_app_group(developer, request, current, group).await?;
    }
    for attempt in 1..=ATTEMPTS {
        profile = download_profile(developer, request, app_id, wanted).await?;
        missing = missing_entitlements(&read_profile(&profile)?.entitlements, wanted);
        if missing.is_empty() {
            break;
        }
        if attempt < ATTEMPTS {
            tokio::time::sleep(Duration::from_secs(2)).await;
        }
    }
    Ok((profile, missing))
}

/// Turns on the capabilities that `entitlements` belong to; the others of the
/// App ID stay as they are. False when Apple lists none for them.
async fn enable_capabilities(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    app_id: &AppId,
    entitlements: &[String],
) -> Result<bool, Report> {
    let offered = developer.v1_list_capabilities(team).await?.data;
    let ids = capability_ids(&offered, entitlements);
    if ids.is_empty() {
        return Ok(false);
    }
    developer.v1_update_app_id(team, app_id, ids).await?;
    Ok(true)
}

/// Which of the capabilities Apple offers give an app these entitlements.
/// Several can name the same one, also some that Apple grants only on request,
/// so the public one is taken when it is among them.
fn capability_ids(offered: &[Capability], entitlements: &[String]) -> Vec<String> {
    let mut ids = Vec::new();
    for name in entitlements {
        let matching = offered
            .iter()
            .filter(|capability| {
                capability
                    .attributes
                    .entitlements
                    .iter()
                    .flatten()
                    .any(|entitlement| entitlement.profile_key == *name)
            })
            .map(|capability| capability.id.as_str())
            .collect::<Vec<_>>();
        // As in Apple's App Store Connect API documentation, CapabilityType.
        let public = match name.as_str() {
            NETWORK_EXTENSION => "NETWORK_EXTENSIONS",
            WIFI_INFO => "ACCESS_WIFI_INFORMATION",
            distribution::PUSH => "PUSH_NOTIFICATIONS",
            _ => "",
        };
        if matching.contains(&public) {
            ids.push(public.to_string());
        } else {
            ids.extend(matching.into_iter().map(str::to_string));
        }
    }
    ids.sort();
    ids.dedup();
    ids
}

/// The `wanted` entitlements that a profile does not allow.
fn missing_entitlements(allowed: &plist::Dictionary, wanted: &[String]) -> Vec<String> {
    wanted
        .iter()
        .filter(|name| match allowed.get(name) {
            Some(plist::Value::Array(values)) => values.is_empty(),
            Some(plist::Value::Boolean(value)) => !value,
            Some(_) => false,
            None => true,
        })
        .cloned()
        .collect()
}

/// The first app group of a profile that is not a pattern.
fn first_app_group(entitlements: &plist::Dictionary) -> Option<String> {
    entitlements
        .get("com.apple.security.application-groups")?
        .as_array()?
        .iter()
        .filter_map(plist::Value::as_string)
        .find(|group| !group.contains('*'))
        .map(str::to_string)
}

fn write_profile(
    request: &ProvisionRequest,
    identifier: &str,
    profile: &Profile,
) -> Result<PathBuf, Report> {
    let path = request
        .output
        .join(format!("{}.mobileprovision", safe_file_name(identifier)));
    write_private_file(&path, profile.encoded_profile.as_ref())
        .context("Failed to write the provisioning profile")?;
    Ok(path)
}

fn expiry_seconds(profile: &Profile) -> f64 {
    SystemTime::from(profile.date_expire)
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_secs_f64())
        .unwrap_or(0.0)
}

/// Fetches a fresh profile for an app that is already installed and writes it
/// into `output_dir` (which must exist). The certificates are left alone: the
/// caller compares `certificateSerials` with the one the app is signed with.
/// Returns `{"profilePath","bundleIdentifier","expiresAt","teamID",
/// "profileUUID","applicationIdentifier","certificateSerials":[...],
/// "extensions":[...],"missingEntitlements":[...]}`. The profiles of the
/// extensions named in `capabilities` are fetched with it. `device_kind` is as
/// for `preen_appleid_provision_shared`.
#[no_mangle]
pub extern "C" fn preen_appleid_renew_profile(
    team_id: *const c_char,
    device_udid: *const c_char,
    device_name: *const c_char,
    device_kind: *const c_char,
    bundle_id: *const c_char,
    existing_app_id: *const c_char,
    app_name: *const c_char,
    capabilities: *const c_char,
    output_dir: *const c_char,
) -> *mut c_char {
    let team_id = from_c(team_id);
    let udid = from_c(device_udid);
    let device_name = from_c(device_name);
    let device_kind = from_c(device_kind);
    let bundle_id = from_c(bundle_id).trim().to_string();
    let existing_app_id =
        Some(from_c(existing_app_id).trim().to_string()).filter(|id| !id.is_empty());
    let app_name = from_c(app_name);
    let capabilities = from_c(capabilities);
    let output = PathBuf::from(from_c(output_dir));
    ffi_guard(move || {
        let result = current_account().and_then(|account| {
            let request = ProvisionRequest::new(
                &account,
                &team_id,
                &udid,
                &device_name,
                device_kind == "appletv",
                &bundle_id,
                existing_app_id.as_deref(),
                &app_name,
                &capabilities,
                &output,
            )?;
            run_blocking_classified(
                PROVISION_TIMEOUT,
                classify_session,
                with_developer(&account, |developer| {
                    renew(developer, &request, &account.storage)
                }),
            )
        });
        match result {
            Ok(value) => value.to_string(),
            Err(failure) => {
                note_failure("profile renewal", &failure);
                failure.to_error_json()
            }
        }
    })
}

async fn renew(
    mut developer: DeveloperSession,
    request: &ProvisionRequest,
    storage: &Path,
) -> Result<Value, Report> {
    note(format!(
        "profile renewal: checking {}",
        short(&request.udid)
    ));
    let mut request = request.clone();
    if request.needs_distribution() {
        let keys = stored_keys(storage).map_err(local)?;
        let certificate =
            distribution::existing_certificate(&mut developer, &request.team, &keys).await?;
        request.distribution = Some(certificate);
    }
    let request = &request;
    register_device(&mut developer, request).await?;
    let profiles = requested_profiles(&mut developer, request).await?;
    let contents = read_profile(&profiles.app)?;
    let path = write_profile(request, &profiles.bundle_id, &profiles.app)?;
    note("profile renewal: done");
    Ok(json!({
        "profilePath": path.to_string_lossy(),
        "bundleIdentifier": profiles.bundle_id,
        "expiresAt": profiles.expires_at(),
        "extensions": profiles.extensions_json(),
        "missingEntitlements": profiles.missing,
        "teamID": request.team.team_id,
        "profileUUID": contents.uuid,
        "applicationIdentifier": contents.application_identifier,
        "certificateSerials": contents.certificate_serials,
    }))
}

/// The App ID an app gets for itself, with its app group: returns it with the
/// bundle id to sign and the group's identifier.
async fn own_app_id(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
) -> Result<(AppId, String, String), Report> {
    let team = &request.team;
    let identifier = rewritten_bundle_id(&request.bundle_id, &team.team_id);
    note("provisioning: App ID and app group");
    let (app_id, _) = ensure_app_id(developer, team, &request.app_name, &identifier).await?;
    let app_group_id = format!("group.{identifier}");
    let app_id = join_app_group(developer, request, app_id, &app_group_id).await?;
    let bundle_id = if request.needs_distribution() {
        request.bundle_id.clone()
    } else {
        identifier
    };
    Ok((app_id, bundle_id, app_group_id))
}

/// Gives an App ID the app group, which is created if needed.
async fn join_app_group(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
    mut app_id: AppId,
    app_group_id: &str,
) -> Result<AppId, Report> {
    let team = &request.team;
    ensure_app_group_feature(developer, team, &mut app_id).await?;
    let group = developer
        .ensure_app_group(team, &request.app_name, app_group_id, None)
        .await?;
    developer
        .assign_app_group(team, &group, &app_id, None)
        .await?;
    Ok(app_id)
}

/// What a request about a device or its profile says for an Apple TV. Apple has
/// no tvOS addresses of its own: every request goes to the iOS ones, and these
/// fields make the difference. App IDs and certificates are shared.
fn platform_fields(apple_tv: bool) -> plist::Dictionary {
    let mut fields = plist::Dictionary::new();
    if apple_tv {
        fields.insert("DTDK_Platform".to_string(), "tvos".into());
        fields.insert("subPlatform".to_string(), "tvOS".into());
    }
    fields
}

/// Adds the device to the team unless it is there. The list has devices of
/// every kind.
async fn register_device(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
) -> Result<(), Report> {
    /// Apple's code for a device the team already has.
    const ALREADY_REGISTERED: i64 = 35;
    let devices = developer.list_devices(&request.team, None).await?;
    if devices
        .iter()
        .any(|device| device.device_number.eq_ignore_ascii_case(&request.udid))
    {
        return Ok(());
    }
    let mut body = platform_fields(request.apple_tv);
    body.insert("teamId".to_string(), request.team.team_id.clone().into());
    body.insert("name".to_string(), request.device_name.clone().into());
    body.insert("deviceNumber".to_string(), request.udid.clone().into());
    let added = developer
        .send_dev_request_no_response(&dev_url("addDevice", None), body)
        .await
        .context("Failed to add developer device");
    if let Err(report) = added {
        let report: Report = report.into();
        if classify(&report).code != Some(ALREADY_REGISTERED) {
            return Err(report);
        }
    }
    Ok(())
}

async fn download_profile(
    developer: &mut DeveloperSession,
    request: &ProvisionRequest,
    app_id: &AppId,
    wanted: &[String],
) -> Result<Profile, Report> {
    if let Some(certificate) = &request.distribution {
        return distribution::profile(developer, request, certificate, app_id, wanted).await;
    }
    let mut body = platform_fields(request.apple_tv);
    body.insert("teamId".to_string(), request.team.team_id.clone().into());
    body.insert("appIdId".to_string(), app_id.app_id_id.clone().into());
    Ok(developer
        .send_dev_request(
            &dev_url("downloadTeamProvisioningProfile", None),
            body,
            "provisioningProfile",
        )
        .await
        .context("Failed to download provisioning profile")?)
}

/// An App ID the team already has. It is only looked up, never created.
async fn find_app_id(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    identifier: &str,
) -> Result<AppId, Report> {
    developer
        .list_app_ids(team, None)
        .await?
        .app_ids
        .into_iter()
        .find(|app_id| app_id.identifier == identifier)
        .ok_or_else(|| {
            local(Failure::new(
                Kind::AppIdMissing,
                None,
                format!("the App ID {identifier} is not registered with this team"),
            ))
        })
}

/// The team's App ID with this identifier, and whether it is new.
async fn ensure_app_id(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    app_name: &str,
    identifier: &str,
) -> Result<(AppId, bool), Report> {
    let list = developer.list_app_ids(team, None).await?;
    if let Some(existing) = list
        .app_ids
        .into_iter()
        .find(|app_id| app_id.identifier == identifier)
    {
        return Ok((existing, false));
    }
    if list
        .available_quantity
        .is_some_and(|available| available == 0)
    {
        return Err(local(Failure::new(
            Kind::AppIdLimit,
            Some(9120),
            "no App IDs are available on this account right now",
        )));
    }
    let added = developer
        .add_app_id(team, app_name, identifier, None)
        .await?;
    Ok((added, true))
}

/// isideload's version fails when Apple omits the feature key; treat a
/// missing key as "off".
async fn ensure_app_group_feature(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    app_id: &mut AppId,
) -> Result<(), Report> {
    const APP_GROUPS: &str = "APG3427HIY";
    let enabled = app_id
        .features
        .get(APP_GROUPS)
        .and_then(plist::Value::as_boolean)
        .unwrap_or(false);
    if !enabled {
        let mut features = plist::Dictionary::new();
        features.insert(APP_GROUPS.to_string(), plist::Value::Boolean(true));
        let updated = developer
            .update_app_id(team, app_id, features, None)
            .await?;
        app_id.features = updated.features;
    }
    Ok(())
}

fn random_password() -> String {
    use rand::RngExt;
    rand::rng()
        .sample_iter(&rand::distr::Alphanumeric)
        .take(24)
        .map(char::from)
        .collect()
}

fn unix_seconds(date: Option<plist::Date>) -> Value {
    date.and_then(|date| SystemTime::from(date).duration_since(UNIX_EPOCH).ok())
        .map(|duration| Value::from(duration.as_secs_f64()))
        .unwrap_or(Value::Null)
}

/// Returns `{"appIDsAvailable":N|null,"appIDsUsed":N,"devices":N,
/// "certificates":[{"serial","name","machineName","expires"}],
/// "appIDs":[{"identifier","name","expires"}]}`, App IDs that expire soonest
/// first.
#[no_mangle]
pub extern "C" fn preen_appleid_usage_json(team_id: *const c_char) -> *mut c_char {
    let team_id = from_c(team_id);
    ffi_guard(move || {
        let result = current_account().and_then(|account| {
            let team = team(&account, &team_id)?;
            run_blocking(
                PORTAL_TIMEOUT,
                with_developer(&account, |developer| usage(developer, &team)),
            )
        });
        match result {
            Ok(value) => value.to_string(),
            Err(failure) => failure.to_error_json(),
        }
    })
}

async fn usage(mut developer: DeveloperSession, team: &DeveloperTeam) -> Result<Value, Report> {
    let app_ids = developer.list_app_ids(team, None).await?;
    let devices = developer.list_devices(team, None).await?;
    let certificates = developer.list_all_development_certs(team, None).await?;
    let used = match (app_ids.max_quantity, app_ids.available_quantity) {
        (Some(max), Some(available)) if available >= 0 => (max as i64 - available).max(0) as usize,
        _ => app_ids.app_ids.len(),
    };
    let app_id_list = app_id_values(app_ids.app_ids);
    let certificates = certificates
        .into_iter()
        .filter_map(|certificate| {
            let serial = certificate.serial_number?;
            Some(json!({
                "serial": serial,
                "name": certificate.name.unwrap_or_default(),
                "machineName": certificate.machine_name,
                "expires": unix_seconds(certificate.expiration_date),
            }))
        })
        .collect::<Vec<_>>();
    Ok(json!({
        "appIDsAvailable": app_ids.available_quantity.map(|available| available.max(0)),
        "appIDsUsed": used,
        "devices": devices.len(),
        "certificates": certificates,
        "appIDs": app_id_list,
    }))
}

/// The App IDs as JSON: the one that expires soonest first, ones without a
/// date last.
fn app_id_values(mut app_ids: Vec<AppId>) -> Vec<Value> {
    app_ids.sort_by_cached_key(|app_id| {
        let expires = app_id.expiration_date.map(SystemTime::from);
        (expires.is_none(), expires, app_id.name.to_lowercase())
    });
    app_ids
        .into_iter()
        .map(|app_id| {
            json!({
                "identifier": app_id.identifier,
                "name": app_id.name,
                "expires": unix_seconds(app_id.expiration_date),
            })
        })
        .collect()
}

/// Revokes the development certificate with `serial`.
#[no_mangle]
pub extern "C" fn preen_appleid_revoke_certificate(
    team_id: *const c_char,
    serial: *const c_char,
) -> *mut c_char {
    let team_id = from_c(team_id);
    let serial = from_c(serial).trim().to_string();
    ffi_guard(move || {
        let result = current_account().and_then(|account| {
            let team = team(&account, &team_id)?;
            if serial.is_empty() || !serial.chars().all(|c| c.is_ascii_hexdigit()) {
                return Err(Failure::other("invalid certificate serial number"));
            }
            run_blocking(
                PORTAL_TIMEOUT,
                with_developer(&account, |mut developer| {
                    let team = team.clone();
                    let serial = serial.clone();
                    async move {
                        developer
                            .revoke_development_cert(&team, &serial, None)
                            .await
                    }
                }),
            )
        });
        match result {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(failure) => failure.to_error_json(),
        }
    })
}

/// Releases the strings returned by the functions above (same allocator as
/// `preen_string_free`; kept for symmetry in tests).
#[cfg(test)]
fn take(ptr: *mut c_char) -> String {
    let text = unsafe { std::ffi::CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned();
    unsafe { crate::preen_string_free(ptr) };
    text
}

#[cfg(test)]
mod tests {
    use super::*;

    fn membership(name: &str) -> MembershipRecord {
        MembershipRecord {
            name: Some(name.to_string()),
        }
    }

    #[test]
    fn only_a_lone_free_membership_makes_a_free_team() {
        let free = [membership("Xcode Free Provisioning Program")];
        assert!(is_free_team(Some("Individual"), &free));
        let paid = [membership("Apple Developer Program")];
        assert!(!is_free_team(Some("Individual"), &paid));
        // A paid account that also lists the free program is still paid.
        let both = [
            membership("Apple Developer Program"),
            membership("Xcode Free Provisioning Program"),
        ];
        assert!(!is_free_team(Some("Individual"), &both));
        assert!(!is_free_team(Some("Company/Organization"), &free));
        assert!(is_free_team(Some("Individual"), &[]));
    }
    use std::ffi::CString;

    fn parse(ptr: *mut c_char) -> Value {
        serde_json::from_str(&take(ptr)).expect("valid JSON")
    }

    fn temp_dir(name: &str) -> PathBuf {
        let dir = std::env::temp_dir().join(format!("preen-appleid-{name}-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        dir
    }

    #[test]
    fn input_validation() {
        assert!(is_valid_email("someone@example.com"));
        assert!(!is_valid_email("someone"));
        assert!(!is_valid_email("some one@example.com"));
        assert!(!is_valid_email("@example.com"));
        assert!(!is_valid_email("a@b"));
        assert!(is_valid_code("012345"));
        assert!(!is_valid_code("12345"));
        assert!(!is_valid_code("１２３４５６"));
        assert!(is_valid_team_id("AB12CD34EF"));
        assert!(!is_valid_team_id("ab12cd34ef"));
        assert!(!is_valid_team_id("AB12CD34E"));
        assert!(is_valid_bundle_id("com.example.app-1"));
        assert!(!is_valid_bundle_id("com..example"));
        assert!(!is_valid_bundle_id("com.example/../x"));
        assert!(!is_valid_bundle_id(""));
        assert!(!is_valid_bundle_id("*"));
        for app_id in ["*", "com.example.*", "com.example.app"] {
            assert!(is_valid_app_id(app_id), "{app_id}");
        }
        // Apple has no tvOS addresses, so only these tell an Apple TV apart.
        assert!(platform_fields(false).is_empty());
        let apple_tv = platform_fields(true);
        assert_eq!(apple_tv["DTDK_Platform"].as_string(), Some("tvos"));
        assert_eq!(apple_tv["subPlatform"].as_string(), Some("tvOS"));
        assert!(dev_url("addDevice", None).contains("/ios/addDevice.action"));
        for app_id in ["", "**", ".*", "com.example*", "com.*.app", "com..*"] {
            assert!(!is_valid_app_id(app_id), "{app_id}");
        }
    }

    #[test]
    fn bundle_id_gets_team_suffix_once() {
        assert_eq!(
            rewritten_bundle_id("com.example.app", "AB12CD34EF"),
            "com.example.app.AB12CD34EF"
        );
        assert_eq!(
            rewritten_bundle_id("com.example.app.AB12CD34EF", "AB12CD34EF"),
            "com.example.app.AB12CD34EF"
        );
    }

    #[test]
    fn capability_lists_are_checked() {
        assert_eq!(parse_capabilities("").unwrap(), Vec::new());
        let list = parse_capabilities(
            r#"[{"suffix":"","entitlements":["a"]},{"suffix":".tunnel","entitlements":[]}]"#,
        )
        .unwrap();
        assert_eq!(list.len(), 2);
        assert_eq!(list[1].suffix, ".tunnel");
        for suffix in ["tunnel", ".", "..a", ".a/b", ".*"] {
            let raw = json!([{ "suffix": suffix, "entitlements": [] }]).to_string();
            assert!(parse_capabilities(&raw).is_err(), "{suffix}");
        }
        assert!(parse_capabilities("{").is_err());
    }

    #[test]
    fn capabilities_come_from_apples_list() {
        // The shape of Apple's answer: capabilities without entitlements too.
        let offered: Vec<Capability> = serde_json::from_value(json!([
            {"id": "GAME_CENTER", "attributes": {}},
            {"id": "SOME_MANAGED_ONE", "attributes": {"entitlements": [
                {"profileKey": NETWORK_EXTENSION}]}},
            {"id": "NETWORK_EXTENSIONS", "attributes": {"entitlements": [
                {"profileKey": NETWORK_EXTENSION}]}},
            {"id": "PUSH_NOTIFICATIONS", "attributes": {"entitlements": [
                {"profileKey": distribution::PUSH}]}},
            {"id": "ACCESS_WIFI_INFORMATION", "attributes": {"entitlements": [
                {"profileKey": WIFI_INFO}]}},
            {"id": "OTHER", "attributes": {"entitlements": [{"profileKey": "other"}]}},
        ]))
        .unwrap();
        let ids = |names: &[&str]| {
            let names = names
                .iter()
                .map(|name| name.to_string())
                .collect::<Vec<_>>();
            capability_ids(&offered, &names)
        };
        assert_eq!(ids(&[NETWORK_EXTENSION]), ["NETWORK_EXTENSIONS"]);
        assert_eq!(
            ids(&[WIFI_INFO, NETWORK_EXTENSION]),
            ["ACCESS_WIFI_INFORMATION", "NETWORK_EXTENSIONS"]
        );
        assert_eq!(ids(&[distribution::PUSH]), ["PUSH_NOTIFICATIONS"]);
        assert_eq!(ids(&["other"]), ["OTHER"]);
        assert!(ids(&["unknown"]).is_empty());
    }

    #[test]
    fn profiles_are_checked_for_entitlements() {
        let mut allowed = plist::Dictionary::new();
        let wanted = [NETWORK_EXTENSION.to_string(), WIFI_INFO.to_string()];
        assert_eq!(missing_entitlements(&allowed, &wanted), wanted);
        allowed.insert(NETWORK_EXTENSION.into(), plist::Value::Array(vec![]));
        allowed.insert(WIFI_INFO.into(), true.into());
        assert_eq!(missing_entitlements(&allowed, &wanted), wanted[..1]);
        allowed.insert(
            NETWORK_EXTENSION.into(),
            plist::Value::Array(vec!["packet-tunnel-provider".into()]),
        );
        assert!(missing_entitlements(&allowed, &wanted).is_empty());

        assert_eq!(first_app_group(&allowed), None);
        allowed.insert(
            "com.apple.security.application-groups".into(),
            plist::Value::Array(vec!["TEAM.*".into(), "group.a".into(), "group.b".into()]),
        );
        assert_eq!(first_app_group(&allowed).as_deref(), Some("group.a"));
    }

    #[test]
    fn free_teams_ask_for_no_capabilities() {
        let team = |id: &str, is_free| TeamInfo {
            id: id.to_string(),
            name: String::new(),
            is_free,
            team_type: None,
            status: None,
        };
        let teams = [team("AAAAAAAAAA", true), team("BBBBBBBBBB", false)];
        let list = r#"[{"suffix":"","entitlements":["a"]}]"#;
        assert!(requested_capabilities(&teams, "AAAAAAAAAA", list)
            .unwrap()
            .is_empty());
        assert_eq!(
            requested_capabilities(&teams, "BBBBBBBBBB", list)
                .unwrap()
                .len(),
            1
        );
    }

    #[test]
    fn server_list_is_normalized() {
        let servers = normalize_servers(&[
            " ani.iloader.app/ ".to_string(),
            "https://ANI.iloader.app".to_string(),
            "ftp://bad.example".to_string(),
            "http://local.test:8080".to_string(),
            "".to_string(),
        ]);
        assert_eq!(
            servers,
            vec!["https://ani.iloader.app", "http://local.test:8080"]
        );
        assert_eq!(normalize_servers(&[]).len(), DEFAULT_ANISETTE_SERVERS.len());
        assert_eq!(
            server_tag("https://mac-ani.jkcoxson.com"),
            "mac-ani.jkcoxson.com"
        );
        assert_eq!(server_tag("http://local.test:8080/"), "local.test_8080");
    }

    #[test]
    fn storage_is_private_and_contained() {
        let dir = temp_dir("storage");
        let storage = FileStorage::new(&dir, "certificate-");
        assert_eq!(
            storage.path("../../abc/key"),
            dir.join("certificate-.._.._abc_key")
        );
        assert_eq!(FileStorage::new(&dir, "").path(".."), dir.join("_"));
        assert!(storage.retrieve_data("abc/key").unwrap().is_none());
        storage.store_data("abc/key", b"secret").unwrap();
        assert_eq!(
            storage.retrieve_data("abc/key").unwrap().unwrap(),
            b"secret"
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = |path: &Path| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
            assert_eq!(mode(&storage.path("abc/key")), 0o600);
            assert_eq!(mode(&dir), 0o700);
        }
        storage.delete("abc/key").unwrap();
        assert!(storage.retrieve_data("abc/key").unwrap().is_none());
        storage.delete("abc/key").unwrap();
        let _ = std::fs::remove_dir_all(&dir);
    }

    #[test]
    fn app_ids_are_listed_by_expiry_then_name() {
        let app_id = |name: &str, expires: Option<u64>| AppId {
            app_id_id: "ID".into(),
            identifier: format!("com.example.{name}"),
            name: name.into(),
            features: Default::default(),
            expiration_date: expires
                .map(|seconds| (UNIX_EPOCH + Duration::from_secs(seconds)).into()),
        };
        let list = app_id_values(vec![
            app_id("undated", None),
            app_id("late", Some(300)),
            app_id("Beta", Some(200)),
            app_id("alpha", Some(200)),
        ]);
        let names = list
            .iter()
            .map(|item| item["name"].as_str().unwrap())
            .collect::<Vec<_>>();
        assert_eq!(names, ["alpha", "Beta", "late", "undated"]);
        assert_eq!(
            list[2],
            json!({"identifier": "com.example.late", "name": "late", "expires": 300.0})
        );
        assert!(list[3]["expires"].is_null());
        assert!(app_id_values(Vec::new()).is_empty());
    }

    #[test]
    fn errors_map_to_kinds() {
        let auth = |code| {
            classify(
                &<Report>::from(SideloadError::AuthWithMessage(code, "msg".into()))
                    .context("Failed to log in to Apple ID")
                    .into_dynamic(),
            )
        };
        assert_eq!(auth(-20101).kind, Kind::WrongPassword);
        assert_eq!(auth(-22406).kind, Kind::WrongPassword);
        assert_eq!(auth(-20970).kind, Kind::SignInRefused);
        assert_eq!(auth(-21669).kind, Kind::WrongCode);
        assert_eq!(auth(-22421).kind, Kind::Anisette);
        assert_eq!(auth(-80046).kind, Kind::Anisette);
        assert_eq!(auth(-20209).kind, Kind::Locked);
        assert_eq!(auth(-1).kind, Kind::SignInRefused);
        assert_eq!(auth(-20101).code, Some(-20101));
        assert_eq!(auth(-20101).message, "msg");

        let developer = |code| {
            classify(&<Report>::from(SideloadError::DeveloperError(
                code,
                "dev".into(),
            )))
        };
        assert_eq!(developer(9120).kind, Kind::AppIdLimit);
        assert_eq!(developer(7460).kind, Kind::CertificateLimit);
        assert_eq!(developer(1102).kind, Kind::Other);
        assert_eq!(developer(1102).code, Some(1102));

        let anisette = classify(
            &rootcause::report!("Failed to connect to provisioning socket")
                .context("Failed to get anisette data for login")
                .into_dynamic(),
        );
        assert_eq!(anisette.kind, Kind::Anisette);
        assert_eq!(
            anisette.message,
            "Failed to get anisette data for login: Failed to connect to provisioning socket"
        );
        assert_eq!(
            classify(&rootcause::report!(
                "Not enough available app IDs. 1 is required"
            ))
            .kind,
            Kind::AppIdLimit
        );
        assert_eq!(classify(&local(cancelled())), cancelled());

        let expired = <Report>::from(SideloadError::DeveloperError(1100, "expired".into()));
        assert!(is_session_expired(&expired));
        assert!(!is_session_expired(&<Report>::from(
            SideloadError::DeveloperError(7460, "x".into())
        )));

        let json: Value = serde_json::from_str(
            &Failure::new(Kind::Locked, Some(-20209), "locked").to_error_json(),
        )
        .unwrap();
        assert_eq!(json["error"], "locked");
        assert_eq!(json["kind"], "locked");
        assert_eq!(json["code"], -20209);
    }

    #[test]
    fn a_rejected_session_is_told_apart() {
        let auth = |code| {
            classify_session(
                &<Report>::from(SideloadError::AuthWithMessage(code, "msg".into()))
                    .context("Failed to get xcode token from Apple account")
                    .into_dynamic(),
            )
        };
        for code in [-22406, -20101, -20970, -1] {
            assert_eq!(auth(code).kind, Kind::SessionExpired);
            assert_eq!(auth(code).code, Some(code));
        }
        assert_eq!(auth(-22421).kind, Kind::Anisette);
        assert_eq!(auth(-20209).kind, Kind::Locked);

        let developer =
            |code| classify_session(&SideloadError::DeveloperError(code, "dev".into()).into());
        assert_eq!(developer(1100).kind, Kind::SessionExpired);
        assert_eq!(developer(9120).kind, Kind::AppIdLimit);
        assert_eq!(developer(1102).kind, Kind::Other);

        let status = rootcause::report!("App token request failed with status code {}", 401)
            .context("Failed to get xcode token from Apple account");
        assert_eq!(
            classify_session(&status.into_dynamic()).kind,
            Kind::SessionExpired
        );
        let missing = local(Failure::new(Kind::AppIdMissing, None, "x"));
        assert_eq!(classify_session(&missing).kind, Kind::AppIdMissing);
    }

    #[test]
    fn an_unreachable_server_is_a_network_failure() {
        use isideload::auth::grandslam::GrandSlam;
        install_tls_provider();
        let failure = runtime().block_on(async {
            let client = GrandSlam::build_reqwest_client(false, None).unwrap();
            let error = client
                .get("http://127.0.0.1:1/")
                .send()
                .await
                .context("Failed to send grandslam request")
                .unwrap_err();
            classify_session(&error.into())
        });
        assert_eq!(failure.kind, Kind::Network, "{}", failure.message);
    }

    fn stored_session() -> StoredSession {
        let spd = plist::Dictionary::from_iter([
            ("adsid", plist::Value::from("000000-00-adsid")),
            ("GsIdmsToken", "example-token".into()),
            ("sk", plist::Value::Data(vec![1; 32])),
            ("c", plist::Value::Data(vec![2; 16])),
            ("fn", "First name".into()),
            ("t", plist::Dictionary::new().into()),
        ]);
        let teams = [TeamInfo {
            id: "AB12CD34EF".into(),
            name: "Team".into(),
            is_free: true,
            team_type: Some("Individual".into()),
            status: None,
        }];
        StoredSession::new(
            "someone@example.com",
            "https://ani.example.com",
            Some(&spd),
            &teams,
        )
        .unwrap()
    }

    fn kind_of<T>(result: Result<T, Failure>) -> Option<Kind> {
        result.err().map(|failure| failure.kind)
    }

    #[test]
    fn sessions_survive_storage() {
        let dir = temp_dir("session");
        let read = || StoredSession::read(&dir);
        assert_eq!(kind_of(read()), Some(Kind::SessionMissing));

        let session = stored_session();
        session.write(&dir).unwrap();
        let loaded = read().unwrap_or_else(|failure| panic!("{}", failure.message));
        assert_eq!(loaded.email, session.email);
        assert_eq!(loaded.server, session.server);
        assert_eq!(loaded.teams, session.teams);
        assert!(loaded.spd == session.spd);
        // Only what a token request needs is kept.
        let mut keys = loaded.spd.keys().map(String::as_str).collect::<Vec<_>>();
        keys.sort_unstable();
        assert_eq!(keys, ["GsIdmsToken", "adsid", "c", "sk"]);
        {
            use std::os::unix::fs::PermissionsExt;
            let file = std::fs::metadata(dir.join(SESSION_FILE)).unwrap();
            assert_eq!(file.permissions().mode() & 0o777, 0o600);
        }

        for broken in ["", "not a property list", "<plist><dict/></plist>"] {
            std::fs::write(dir.join(SESSION_FILE), broken).unwrap();
            assert_eq!(kind_of(read()), Some(Kind::SessionMissing));
        }
        let mut incomplete = stored_session();
        incomplete.spd.remove("sk");
        incomplete.write(&dir).unwrap();
        assert_eq!(kind_of(read()), Some(Kind::SessionMissing));

        remove_session(&dir).unwrap();
        remove_session(&dir).unwrap();
        assert!(!dir.join(SESSION_FILE).exists());
        let _ = std::fs::remove_dir_all(&dir);

        assert!(StoredSession::new("someone@example.com", "https://a.b", None, &[]).is_err());
    }

    #[test]
    fn an_export_has_only_this_account_and_server() {
        let source = temp_dir("export-from");
        let target = temp_dir("export-to");
        let session = stored_session();
        let export = || export_files(&session, &source, &target);
        let names = || {
            let mut names = std::fs::read_dir(&target)
                .unwrap()
                .map(|entry| entry.unwrap().file_name().into_string().unwrap())
                .collect::<Vec<_>>();
            names.sort_unstable();
            names
        };
        // A session is useless without the machine it is bound to.
        assert_eq!(kind_of(export()), Some(Kind::Anisette));

        let state = |server: &str, value: &[u8]| {
            anisette_storage(&source, server)
                .store_data(ANISETTE_STATE_KEY, value)
                .unwrap();
        };
        state(&session.server, b"state");
        state("https://other.example.com", b"other");
        export().unwrap();
        let state_file = "anisette-ani.example.com-ani_state_3";
        assert_eq!(names(), [state_file, SESSION_FILE]);

        let keys = certificate_storage(&source);
        let key_name = certificate_key_name(&session.email);
        keys.store_data(&key_name, b"key").unwrap();
        keys.store_data(&certificate_key_name("other@example.com"), b"other")
            .unwrap();
        export().unwrap();
        assert_eq!(names().len(), 3);
        assert_eq!(
            certificate_storage(&target)
                .retrieve_data(&key_name)
                .unwrap()
                .unwrap(),
            b"key"
        );
        assert_eq!(std::fs::read(target.join(state_file)).unwrap(), b"state");
        let _ = std::fs::remove_dir_all(&source);
        let _ = std::fs::remove_dir_all(&target);
    }

    #[test]
    fn certificate_keys_are_named_by_the_address_hash() {
        assert_eq!(
            certificate_key_name("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad/key"
        );
    }

    /// A self-signed certificate for `key`, as Apple's list would have it.
    fn certificate(key: &RsaPrivateKey) -> Certificate {
        use rsa::pkcs8::{EncodePrivateKey, LineEnding};
        let pem = key.to_pkcs8_pem(LineEnding::LF).unwrap();
        let pair =
            rcgen::KeyPair::from_pkcs8_pem_and_sign_algo(&pem, &rcgen::PKCS_RSA_SHA256).unwrap();
        let made = rcgen::CertificateParams::new(vec![])
            .unwrap()
            .self_signed(&pair)
            .unwrap();
        Certificate::from_der(made.der()).unwrap()
    }

    #[test]
    fn only_the_shared_certificate_is_used() {
        use rsa::{pkcs8::EncodePrivateKey, rand_core::OsRng};
        let key = || RsaPrivateKey::new(&mut OsRng, 2048).unwrap();
        let (shared, other) = (key(), key());

        let directory = temp_dir("shared-key");
        std::fs::create_dir_all(&directory).unwrap();
        let missing = stored_keys(&directory).unwrap_err();
        assert_eq!(missing.kind, Kind::CertificateMissing);
        assert_eq!(std::fs::read_dir(&directory).unwrap().count(), 0);

        certificate_storage(&directory)
            .store_data(
                &certificate_key_name("Someone@Example.com"),
                shared.to_pkcs8_der().unwrap().as_bytes(),
            )
            .unwrap();
        std::fs::write(directory.join("certificate-broken"), b"no key").unwrap();
        let keys = stored_keys(&directory).unwrap();
        assert_eq!(keys.len(), 1);

        let (mine, theirs) = (certificate(&shared), certificate(&other));
        let (found, key) = matching_certificate([theirs.clone(), mine.clone()], &keys).unwrap();
        assert_eq!((&found, key), (&mine, &shared));
        assert!(matching_certificate([theirs], &keys).is_none());
        assert!(matching_certificate([], &keys).is_none());
        let _ = std::fs::remove_dir_all(&directory);
    }

    #[test]
    fn unreadable_keys_stop_a_new_certificate() {
        use rsa::{pkcs8::EncodePrivateKey, rand_core::OsRng};
        let directory = temp_dir("new-certificate");
        assert!(readable_keys(&directory).unwrap().is_empty());

        // A key that came from another folder has a name of its own.
        std::fs::create_dir_all(&directory).unwrap();
        let key = RsaPrivateKey::new(&mut OsRng, 2048).unwrap();
        std::fs::write(
            directory.join("certificate-kept-0123"),
            key.to_pkcs8_der().unwrap().as_bytes(),
        )
        .unwrap();
        assert_eq!(
            readable_keys(&directory).unwrap(),
            std::slice::from_ref(&key)
        );
        assert_eq!(stored_keys(&directory).unwrap(), std::slice::from_ref(&key));
        let made = certificate(&key);
        assert!(!serial_of(&made).is_empty());
        assert!(!serial_of(&made).starts_with('0'));

        // A folder in the place of a key file cannot be read.
        std::fs::create_dir(directory.join("certificate-folder")).unwrap();
        assert_eq!(readable_keys(&directory).unwrap_err().kind, Kind::Other);
        let _ = std::fs::remove_dir_all(&directory);
    }

    #[test]
    fn free_team_detection() {
        let record = |memberships: Vec<&str>| TeamRecord {
            name: Some("Team".into()),
            team_id: "AB12CD34EF".into(),
            r#type: Some("Individual".into()),
            status: None,
            memberships: memberships
                .into_iter()
                .map(|name| MembershipRecord {
                    name: Some(name.into()),
                })
                .collect(),
        };
        assert!(team_info(record(vec!["Xcode Free Provisioning Program"])).is_free);
        assert!(team_info(record(vec![])).is_free);
        assert!(!team_info(record(vec!["Apple Developer Program"])).is_free);
    }

    /// The whole polled state machine without the network: validation,
    /// states, code / SMS hand-off, cancel and logout. Runs as one test since
    /// the session is process-wide.
    #[test]
    fn login_state_machine() {
        let status = || parse(preen_appleid_login_status_json());
        let email = CString::new("someone@example.com").unwrap();
        let empty = CString::new("").unwrap();
        let password = CString::new("not-a-real-password").unwrap();

        assert_eq!(status()["state"], "idle");

        // Input checks come before anything else.
        let bad = CString::new("not-an-email").unwrap();
        let reply = parse(preen_appleid_login_start(bad.as_ptr(), password.as_ptr()));
        assert_eq!(reply["kind"], "other");
        let reply = parse(preen_appleid_login_start(email.as_ptr(), empty.as_ptr()));
        assert_eq!(reply["kind"], "wrongPassword");
        assert_eq!(status()["state"], "idle");

        // Code and SMS calls are refused while no code is requested.
        let code = CString::new("123456").unwrap();
        assert!(parse(preen_appleid_submit_code(code.as_ptr()))["error"].is_string());
        assert!(parse(preen_appleid_request_sms(1))["error"].is_string());
        let short = CString::new("12a").unwrap();
        assert_eq!(
            parse(preen_appleid_submit_code(short.as_ptr()))["kind"],
            "wrongCode"
        );

        // Simulate the worker reaching the code request.
        let (sender, mut receiver) = oneshot::channel();
        {
            let mut session = login_session();
            session.generation += 1;
            session.phase = Phase::NeedsCode {
                numbers: vec![SmsNumber {
                    id: 2,
                    number: "+90 ••• ••• •• 12".into(),
                }],
                last_error: Some("-21669 - Incorrect verification code.".into()),
                choose_method: false,
            };
            session.responder = Some(sender);
        }
        let request = status();
        assert_eq!(request["state"], "needsCode");
        assert_eq!(request["smsNumbers"][0]["id"], 2);
        assert_eq!(
            request["lastError"],
            "-21669 - Incorrect verification code."
        );
        // A second sign-in cannot start while one is active.
        let reply = parse(preen_appleid_login_start(email.as_ptr(), password.as_ptr()));
        assert!(reply["error"].as_str().unwrap().contains("in progress"));
        // Unknown numbers are rejected; a valid code goes to the worker.
        assert!(parse(preen_appleid_request_sms(9))["error"].is_string());
        assert_eq!(parse(preen_appleid_submit_code(code.as_ptr()))["ok"], true);
        assert!(matches!(
            receiver.try_recv(),
            Ok(TwoFactorCallbackResponse::SubmitCode(ref value)) if value == "123456"
        ));
        assert_eq!(status()["state"], "loggingIn");
        assert!(parse(preen_appleid_submit_code(code.as_ptr()))["error"].is_string());

        // SMS request and the "choose a method" state.
        let (sender, mut receiver) = oneshot::channel();
        {
            let mut session = login_session();
            session.phase = Phase::NeedsCode {
                numbers: vec![SmsNumber {
                    id: 2,
                    number: "x".into(),
                }],
                last_error: None,
                choose_method: true,
            };
            session.responder = Some(sender);
        }
        assert!(parse(preen_appleid_submit_code(code.as_ptr()))["error"].is_string());
        assert_eq!(parse(preen_appleid_request_sms(2))["ok"], true);
        assert!(matches!(
            receiver.try_recv(),
            Ok(TwoFactorCallbackResponse::SendSms(2))
        ));

        // Cancel drops the responder (the worker sees the channel close) and
        // returns to idle; a stale worker result is ignored.
        let (sender, mut receiver) = oneshot::channel::<TwoFactorCallbackResponse>();
        let stale_generation = {
            let mut session = login_session();
            session.phase = Phase::NeedsCode {
                numbers: vec![],
                last_error: None,
                choose_method: false,
            };
            session.responder = Some(sender);
            session.generation
        };
        assert_eq!(parse(preen_appleid_cancel_login())["ok"], true);
        assert!(receiver.try_recv().is_err());
        assert_eq!(status()["state"], "idle");
        assert_ne!(login_session().generation, stale_generation);

        // Failed state reports the structured error; cancel clears it.
        login_session().phase =
            Phase::Failed(Failure::new(Kind::WrongPassword, Some(-20101), "bad"));
        let failed = status();
        assert_eq!(failed["state"], "failed");
        assert_eq!(failed["kind"], "wrongPassword");
        assert_eq!(failed["code"], -20101);
        preen_appleid_cancel_login();
        assert_eq!(status()["state"], "idle");

        // Portal calls need an account; logout is always safe.
        let team = CString::new("AB12CD34EF").unwrap();
        let reply = parse(preen_appleid_export_session(empty.as_ptr()));
        assert!(reply["error"].is_string());
        assert_eq!(parse(preen_appleid_restore_session())["kind"], "other");
        assert!(parse(preen_appleid_usage_json(team.as_ptr()))["error"]
            .as_str()
            .unwrap()
            .contains("not signed in"));
        assert_eq!(parse(preen_appleid_logout())["ok"], true);
        assert_eq!(status()["state"], "idle");
    }

    /// Network check (run with `--ignored`): provisions an anisette machine
    /// through the first default server and fetches headers.
    #[test]
    #[ignore]
    fn remote_anisette_provisioning() {
        use isideload::anisette::{AnisetteDataResponse, AnisetteProvider};
        use isideload::auth::grandslam::GrandSlam;
        install_tls_provider();
        let dir = temp_dir("anisette");
        let server = std::env::var("PREEN_ANISETTE").unwrap_or(DEFAULT_ANISETTE_SERVERS[0].into());
        runtime().block_on(async {
            let info = AnisetteClientInfo {
                client_info: CLIENT_INFO.into(),
                user_agent: CLIENT_USER_AGENT.into(),
            };
            let grandslam = Arc::new(GrandSlam::new(info.clone(), false, None).await.unwrap());
            let mut provider = RemoteV3AnisetteProvider::new(
                &server,
                Box::new(FileStorage::new(&dir, "anisette-")),
                "0".into(),
            )
            .unwrap()
            .set_client_info_override(Some(info));
            let started = Instant::now();
            provider.provision(&grandslam, false).await.unwrap();
            let data = provider.get_anisette_data().await.unwrap();
            let ok = matches!(data, AnisetteDataResponse::Data(_));
            eprintln!(
                "anisette via {server}: provisioned and headers ok={ok} in {:?}",
                started.elapsed()
            );
            assert!(ok);
        });
        // The library names the file; what counts is that the state was kept.
        assert!(std::fs::read_dir(&dir).unwrap().flatten().any(|file| {
            file.file_name()
                .to_string_lossy()
                .starts_with("anisette-ani")
        }));
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Network check (run with `--ignored`): cancelling while the worker is
    /// talking to Apple returns to idle at once and the late result is dropped.
    #[test]
    #[ignore]
    fn cancel_during_sign_in() {
        let dir = temp_dir("cancel-login");
        let dir_c = CString::new(dir.to_string_lossy().as_bytes()).unwrap();
        let servers = CString::new("[]").unwrap();
        preen_appleid_configure(dir_c.as_ptr(), servers.as_ptr());
        let email = CString::new("nobody@example.invalid").unwrap();
        let password = CString::new("dummy-password-123").unwrap();
        assert_eq!(
            parse(preen_appleid_login_start(email.as_ptr(), password.as_ptr()))["ok"],
            true
        );
        assert_eq!(
            parse(preen_appleid_login_status_json())["state"],
            "loggingIn"
        );
        preen_appleid_cancel_login();
        for _ in 0..40 {
            assert_eq!(parse(preen_appleid_login_status_json())["state"], "idle");
            thread::sleep(Duration::from_millis(250));
        }
        let _ = std::fs::remove_dir_all(&dir);
    }

    /// Network check (run with `--ignored`): a sign-in with an address that
    /// cannot exist must end in a structured failure, not a hang or panic.
    #[test]
    #[ignore]
    fn fake_account_fails_cleanly() {
        let dir = temp_dir("fake-login");
        let dir_c = CString::new(dir.to_string_lossy().as_bytes()).unwrap();
        let servers = CString::new(std::env::var("PREEN_SERVERS").unwrap_or("[]".into())).unwrap();
        assert_eq!(
            parse(preen_appleid_configure(dir_c.as_ptr(), servers.as_ptr()))["ok"],
            true
        );
        let email = CString::new("nobody@example.invalid").unwrap();
        let password = CString::new("dummy-password-123").unwrap();
        assert_eq!(
            parse(preen_appleid_login_start(email.as_ptr(), password.as_ptr()))["ok"],
            true
        );
        let started = Instant::now();
        let mut seen = Vec::new();
        loop {
            let status = parse(preen_appleid_login_status_json());
            let state = status["state"].as_str().unwrap().to_string();
            if seen.last() != Some(&state) {
                seen.push(state.clone());
            }
            if state == "failed" || state == "loggedIn" || state == "needsCode" {
                eprintln!(
                    "states {seen:?}; final {status} after {:?}",
                    started.elapsed()
                );
                assert_eq!(state, "failed");
                break;
            }
            assert!(started.elapsed() < Duration::from_secs(200));
            thread::sleep(Duration::from_millis(250));
        }
        preen_appleid_cancel_login();
        let _ = std::fs::remove_dir_all(&dir);
    }
}
