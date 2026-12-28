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
//! never written anywhere. Only the anisette machine state (per anisette
//! server) and the certificate private key are stored, as owner-only files in
//! the directory the app configures.

use std::future::Future;
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::{Arc, Mutex, MutexGuard, OnceLock};
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use isideload::{
    anisette::{remote_v3::RemoteV3AnisetteProvider, AnisetteClientInfo},
    auth::apple_account::{AppleAccount, TwoFactorCallbackParams, TwoFactorCallbackResponse},
    dev::{
        developer_session::{
            AppGroupsApi, AppId, AppIdsApi, CertificatesApi, DeveloperDeviceType, DeveloperSession,
            DeveloperTeam, DevicesApi, Profile,
        },
        device_type::dev_url,
    },
    sideload::{builder::MaxCertsBehavior, cert_identity::CertificateIdentity},
    util::{callbacks::MaxCertsCallbackBox, storage::SideloadingStorage},
    SideloadError,
};
use rootcause::prelude::*;
use rootcause::Report;
use serde::Deserialize;
use serde_json::{json, Value};
use tokio::sync::oneshot;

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
    WrongCode,
    Anisette,
    Locked,
    AppIdLimit,
    AppIdMissing,
    CertificateLimit,
    Network,
    Other,
}

impl Kind {
    fn as_str(self) -> &'static str {
        match self {
            Kind::WrongPassword => "wrongPassword",
            Kind::WrongCode => "wrongCode",
            Kind::Anisette => "anisette",
            Kind::Locked => "locked",
            Kind::AppIdLimit => "appIDLimit",
            Kind::AppIdMissing => "appIDMissing",
            Kind::CertificateLimit => "certificateLimit",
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
        // -20970: "Your account information was entered incorrectly" (also
        // what an unknown address gets).
        -20101 | -22406 | -20970 => Kind::WrongPassword,
        -21669 => Kind::WrongCode,
        -22421 | -80046 => Kind::Anisette,
        -20209 => Kind::Locked,
        _ => Kind::Other,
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
        if let Some(error) = node.downcast_current_context::<reqwest::Error>() {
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
fn write_private_file(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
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

#[derive(Clone, Debug, PartialEq, Eq)]
struct TeamInfo {
    id: String,
    name: String,
    is_free: bool,
    team_type: Option<String>,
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
    storage: PathBuf,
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
                    let phase = Phase::LoggedIn {
                        email: account.email.clone(),
                        teams: account.teams.clone(),
                    };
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
        let anisette_storage =
            FileStorage::new(storage, &format!("anisette-{}-", server_tag(server)));
        let provider =
            RemoteV3AnisetteProvider::new(server, Box::new(anisette_storage), "0".to_string())?
                .set_client_info_override(Some(AnisetteClientInfo {
                    client_info: CLIENT_INFO.to_string(),
                    user_agent: CLIENT_USER_AGENT.to_string(),
                }));
        let mut account = AppleAccount::builder(email)
            .anisette_provider(provider)
            .err_429_retries(RETRIES_ON_429)
            .login(password, two_factor_callback(generation))
            .await?;
        let mut developer = DeveloperSession::from_account(&mut account).await?;
        let teams = list_teams(&mut developer).await?;
        Ok::<_, Report>((account, developer, teams))
    };
    let (account, developer, teams) = with_login_watchdog(generation, work).await?;
    Ok(Account {
        email: email.to_string(),
        apple: Arc::new(tokio::sync::Mutex::new(account)),
        developer,
        teams,
        storage: storage.to_path_buf(),
    })
}

/// Drives the sign-in future, stopping it when the session is cancelled or
/// when it stalls on the network (time spent waiting for the user's code does
/// not count).
async fn with_login_watchdog<T>(
    generation: u64,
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

/// Signs out: forgets the session (anisette state and the certificate key
/// stay on disk so the next sign-in reuses this Mac's certificate).
#[no_mangle]
pub extern "C" fn preen_appleid_logout() -> *mut c_char {
    ffi_guard(|| {
        let mut session = login_session();
        session.generation = session.generation.wrapping_add(1);
        session.responder = None;
        session.phase = Phase::Idle;
        *account_slot() = None;
        "{\"ok\":true}".to_string()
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
    output: PathBuf,
}

struct Provisioned {
    p12_path: PathBuf,
    p12_password: String,
    profile_path: PathBuf,
    bundle_id: String,
    app_group: String,
    expires_at: f64,
    team_id: String,
    certificate_serial: String,
}

/// Registers the device, ensures the certificate, App ID and app group, and
/// writes the .p12 and .mobileprovision into `output_dir` (which must exist).
/// Extensions are meant to be signed with the same profile ("reuse main"),
/// so each app uses a single App ID.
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
    let output = PathBuf::from(from_c(output_dir));
    ffi_guard(move || {
        let result = (|| {
            let account = current_account()?;
            let team = team(&account, &team_id)?;
            if udid.is_empty() || !udid.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
                return Err(Failure::other("invalid device identifier"));
            }
            if !is_valid_bundle_id(&bundle_id)
                || existing_app_id
                    .as_deref()
                    .is_some_and(|id| !is_valid_app_id(id))
            {
                return Err(Failure::other("invalid bundle identifier"));
            }
            if !output.is_dir() {
                return Err(Failure::other("the output folder does not exist"));
            }
            let request = ProvisionRequest {
                team,
                udid: udid.clone(),
                device_name: if device_name.trim().is_empty() {
                    udid.clone()
                } else {
                    device_name.trim().to_string()
                },
                apple_tv: device_kind == "appletv",
                bundle_id: bundle_id.clone(),
                existing_app_id: existing_app_id.clone(),
                app_name: if app_name.trim().is_empty() {
                    bundle_id.clone()
                } else {
                    app_name.trim().to_string()
                },
                output: output.clone(),
            };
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
                "bundleIdentifier": done.bundle_id,
                "appGroupIdentifier": done.app_group,
                "expiresAt": done.expires_at,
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

    let key_storage = FileStorage::new(storage, "certificate-");
    note("provisioning: certificate");
    // A full certificate list is an error the UI resolves by letting the
    // user revoke one; nothing is revoked automatically.
    let identity = CertificateIdentity::retrieve(
        MACHINE_NAME,
        email,
        &mut developer,
        team,
        &key_storage,
        &MaxCertsBehavior::<MaxCertsCallbackBox>::Error,
    )
    .await?;

    let (app_id, identifier, app_group_id) = match &request.existing_app_id {
        Some(existing) => {
            note("provisioning: the App ID of the installed copy");
            let app_id = find_app_id(&mut developer, team, existing).await?;
            (app_id, request.bundle_id.clone(), String::new())
        }
        None => own_app_id(&mut developer, request).await?,
    };
    note("provisioning: profile");
    let profile = download_profile(&mut developer, request, &app_id).await?;

    let password = random_password();
    let p12 = identity.as_p12(&password).await?;
    let p12_path = request.output.join("certificate.p12");
    let profile_path = request
        .output
        .join(format!("{}.mobileprovision", safe_file_name(&identifier)));
    write_private_file(&p12_path, &p12).context("Failed to write the certificate")?;
    write_private_file(&profile_path, profile.encoded_profile.as_ref())
        .context("Failed to write the provisioning profile")?;

    let expires: SystemTime = profile.date_expire.into();
    note("provisioning: done");
    Ok(Provisioned {
        p12_path,
        p12_password: password,
        profile_path,
        bundle_id: identifier,
        app_group: app_group_id,
        expires_at: expires
            .duration_since(UNIX_EPOCH)
            .map(|duration| duration.as_secs_f64())
            .unwrap_or(0.0),
        team_id: team.team_id.clone(),
        certificate_serial: identity.get_serial_number(),
    })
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
    let mut app_id = ensure_app_id(developer, team, &request.app_name, &identifier).await?;
    ensure_app_group_feature(developer, team, &mut app_id).await?;
    let app_group_id = format!("group.{identifier}");
    let group = developer
        .ensure_app_group(team, &request.app_name, &app_group_id, None)
        .await?;
    developer
        .assign_app_group(team, &group, &app_id, None)
        .await?;
    Ok((app_id, identifier, app_group_id))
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
) -> Result<Profile, Report> {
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

async fn ensure_app_id(
    developer: &mut DeveloperSession,
    team: &DeveloperTeam,
    app_name: &str,
    identifier: &str,
) -> Result<AppId, Report> {
    let list = developer.list_app_ids(team, None).await?;
    if let Some(existing) = list
        .app_ids
        .into_iter()
        .find(|app_id| app_id.identifier == identifier)
    {
        return Ok(existing);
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
    developer.add_app_id(team, app_name, identifier, None).await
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
        assert_eq!(auth(-20970).kind, Kind::WrongPassword);
        assert_eq!(auth(-21669).kind, Kind::WrongCode);
        assert_eq!(auth(-22421).kind, Kind::Anisette);
        assert_eq!(auth(-80046).kind, Kind::Anisette);
        assert_eq!(auth(-20209).kind, Kind::Locked);
        assert_eq!(auth(-1).kind, Kind::Other);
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
