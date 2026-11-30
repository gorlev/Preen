// SPDX-License-Identifier: GPL-3.0-or-later
//! Opening an installed app with JIT (just-in-time compilation) allowed.
//!
//! iOS lets a process map memory that is both written and executed only
//! while a debugger has been attached to it. So the app is launched
//! suspended, the device's debug server attaches to it, and detaches again:
//! the app then runs on its own with the permission kept. This needs a
//! development-signed app (`get-task-allow`), Developer Mode, and the
//! Developer Disk Image, which carries the debug server. The image is taken
//! from the folder Xcode installs it in and is personalized for the device by
//! Apple's signing server; nothing is downloaded from anywhere else.
//!
//! On chips with a Trusted Execution Monitor (A15, M2 and later) running
//! iOS 26 or later, attaching is not enough: every executable region has to
//! be prepared through the debug connection, at the app's request. Apps ask
//! with a breakpoint instruction (`brk #0xf00d`, the request number in x16),
//! the convention StikDebug's "universal" script established. On those
//! devices the debugger stays attached and serves the requests until the app
//! says it is done; an app that never asks cannot use JIT there.
//!
//! The developer services are reached through an RSD tunnel: the
//! RemotePairing link for devices paired over the network, CoreDeviceProxy
//! through lockdown otherwise (iOS 17.4 and later).

use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::time::Duration;

use idevice::{
    core_device_proxy::CoreDeviceProxy,
    cryptexd::{self, Cryptex1Assets},
    debug_proxy::DebugProxyClient,
    dvt::{process_control::ProcessControlClient, remote_server::RemoteServerClient},
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    mobile_image_mounter::ImageMounter,
    remote_pairing::{RemotePairingClient, RpPairingSocket},
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
    IdeviceError, IdeviceService, ReadWrite, RsdService,
};
use tokio::net::TcpStream;

use crate::{
    estr, ffi_guard, from_c, into_c, json_str, lockdown_provider, open_remote_link, remote_device,
    RemoteLink,
};

const DEFAULT_IMAGE_ROOT: &str = "/Library/Developer/DeveloperDiskImages";
const TUNNEL_TIMEOUT: Duration = Duration::from_secs(30);
const QUERY_TIMEOUT: Duration = Duration::from_secs(15);
/// Mounting uploads the image and asks Apple's signing server for a ticket.
const MOUNT_TIMEOUT: Duration = Duration::from_secs(180);
/// How long the new services may take to show after the image is mounted.
const SERVICES_TIMEOUT: Duration = Duration::from_secs(20);
const LAUNCH_TIMEOUT: Duration = Duration::from_secs(15);
const LAUNCH_ATTEMPTS: usize = 2;
const COMMAND_TIMEOUT: Duration = Duration::from_secs(15);
/// How long the debugger stays attached without a request from the app
/// before it gives up and lets the app run on.
const REQUEST_IDLE_TIMEOUT: Duration = Duration::from_secs(600);
const CANCEL_POLL: Duration = Duration::from_millis(250);

/// The first chip with a Trusted Execution Monitor is the A15 (0x8110); every
/// later iPhone, iPad and Apple TV chip has a higher identifier.
const FIRST_MONITORED_CHIP: u64 = 0x8110;
/// The system version from which the monitor guards executable memory.
const FIRST_MONITORED_SYSTEM: u32 = 26;
/// From this version the image is installed as a cryptex by `cryptexd`.
const CRYPTEX_SINCE: (u32, u32) = (26, 4);

const JIT_PAGE_SIZE: u64 = 16384;
/// Page commands sent before their answers are read.
const PAGES_PER_BATCH: usize = 128;
/// `brk` immediates apps use to talk to the debugger.
const BRK_REQUEST: u32 = 0xf00d;
const BRK_LEGACY_REGION: u32 = 0x69;
const BRK_SCRIPT: u32 = 0x68;
const REQUEST_DETACH: u64 = 0;
const REQUEST_PREPARE_REGION: u64 = 1;
const SIGSTOP: u8 = 0x11;

struct JitError {
    /// What went wrong, for the app to explain in the user's language:
    /// `imageMissing`, `developerModeOff`, `deviceLocked`, `notDebuggable`,
    /// `appMissing`, `unsupportedSystem`, `launchTimeout`, `network`, `busy`,
    /// `cancelled` or `other`.
    kind: &'static str,
    message: String,
}

impl JitError {
    fn new(kind: &'static str, message: impl Into<String>) -> Self {
        Self {
            kind,
            message: message.into(),
        }
    }

    fn other(message: impl Into<String>) -> Self {
        Self::new("other", message)
    }

    fn json(&self) -> String {
        format!(
            "{{\"error\":{},\"kind\":{}}}",
            json_str(&self.message),
            json_str(self.kind)
        )
    }
}

impl From<String> for JitError {
    fn from(message: String) -> Self {
        Self::new(kind_of_message(&message), message)
    }
}

impl From<IdeviceError> for JitError {
    fn from(error: IdeviceError) -> Self {
        let kind = match &error {
            IdeviceError::DeviceLocked => "deviceLocked",
            IdeviceError::DeveloperModeNotEnabled => "developerModeOff",
            other => kind_of_message(&other.to_string()),
        };
        Self::new(kind, error.to_string())
    }
}

/// Devices describe the same refusals in more than one wording, depending on
/// the service that answers.
fn kind_of_message(message: &str) -> &'static str {
    let lower = message.to_lowercase();
    if lower.contains("locked") {
        "deviceLocked"
    } else if lower.contains("developer mode") || lower.contains("developermode") {
        "developerModeOff"
    } else {
        "other"
    }
}

#[derive(Clone, Copy, PartialEq)]
enum Stage {
    Idle,
    Connecting,
    Mounting,
    Launching,
    Attaching,
    Waiting,
}

impl Stage {
    fn name(self) -> &'static str {
        match self {
            Stage::Idle => "idle",
            Stage::Connecting => "connecting",
            Stage::Mounting => "mounting",
            Stage::Launching => "launching",
            Stage::Attaching => "attaching",
            Stage::Waiting => "waiting",
        }
    }
}

struct Progress {
    stage: Stage,
    requests: u64,
}

static PROGRESS: OnceLock<Mutex<Progress>> = OnceLock::new();
/// Held for the length of a session: one runs at a time.
static SESSION: Mutex<()> = Mutex::new(());
static CANCELLED: AtomicBool = AtomicBool::new(false);

fn progress() -> MutexGuard<'static, Progress> {
    PROGRESS
        .get_or_init(|| {
            Mutex::new(Progress {
                stage: Stage::Idle,
                requests: 0,
            })
        })
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

fn set_stage(stage: Stage) {
    progress().stage = stage;
}

fn cancelled() -> bool {
    CANCELLED.load(Ordering::Relaxed)
}

fn check_cancelled() -> Result<(), JitError> {
    if cancelled() {
        Err(JitError::new("cancelled", "cancelled"))
    } else {
        Ok(())
    }
}

/// Launches the app with `bundle_id` on the device with `udid` and lets it
/// use JIT. `image_root` is the folder holding Xcode's Developer Disk Images
/// (empty: `/Library/Developer/DeveloperDiskImages`). Blocks until the app
/// runs on its own; see the header for the result.
#[no_mangle]
pub extern "C" fn preen_idevice_enable_jit(
    udid: *const c_char,
    bundle_id: *const c_char,
    image_root: *const c_char,
) -> *mut c_char {
    let udid = from_c(udid);
    let bundle_id = from_c(bundle_id);
    let image_root = from_c(image_root);
    ffi_guard(|| {
        let Ok(_session) = SESSION.try_lock() else {
            return JitError::new("busy", "another app is being opened with JIT").json();
        };
        CANCELLED.store(false, Ordering::Relaxed);
        {
            let mut state = progress();
            state.stage = Stage::Connecting;
            state.requests = 0;
        }
        let root = if image_root.is_empty() {
            PathBuf::from(DEFAULT_IMAGE_ROOT)
        } else {
            PathBuf::from(image_root)
        };
        let result = crate::runtime().block_on(enable_jit(&udid, &bundle_id, &root));
        let requests = progress().requests;
        set_stage(Stage::Idle);
        match result {
            Ok(session) => format!(
                "{{\"ok\":true,\"pid\":{},\"needsAppSupport\":{},\"requests\":{},\"outcome\":{}}}",
                session.pid,
                session.monitored,
                requests,
                json_str(session.outcome.name()),
            ),
            Err(error) => error.json(),
        }
    })
}

/// Reports how far the running `preen_idevice_enable_jit` call is.
#[no_mangle]
pub extern "C" fn preen_idevice_jit_status_json() -> *mut c_char {
    let state = progress();
    into_c(format!(
        "{{\"stage\":{},\"requests\":{}}}",
        json_str(state.stage.name()),
        state.requests
    ))
}

/// Ends the running `preen_idevice_enable_jit` call: the debugger detaches
/// and the app keeps running. Safe to call at any time.
#[no_mangle]
pub extern "C" fn preen_idevice_cancel_jit() -> *mut c_char {
    CANCELLED.store(true, Ordering::Relaxed);
    into_c("{\"ok\":true}".to_string())
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Outcome {
    /// The debugger attached and detached; nothing more was needed, or the
    /// app said it had what it needs.
    Detached,
    /// The app never asked for a region (or stopped asking) and the wait ran
    /// out; it runs on, most likely without JIT.
    Unanswered,
    /// The wait was ended by the user.
    Cancelled,
    /// The app quit while the debugger was attached.
    Exited,
}

impl Outcome {
    fn name(self) -> &'static str {
        match self {
            Outcome::Detached => "detached",
            Outcome::Unanswered => "unanswered",
            Outcome::Cancelled => "cancelled",
            Outcome::Exited => "exited",
        }
    }
}

struct Session {
    pid: u64,
    monitored: bool,
    outcome: Outcome,
}

/// The tunnel to a device's developer services and their current list.
struct DeveloperLink {
    handle: AdapterHandle,
    rsd: RsdHandshake,
    rsd_port: u16,
    /// A RemotePairing tunnel lives as long as its control connection.
    _control: Option<RemotePairingClient<RpPairingSocket<TcpStream>>>,
}

impl DeveloperLink {
    async fn service<T: RsdService>(&mut self) -> Result<T, JitError> {
        match tokio::time::timeout(QUERY_TIMEOUT, self.rsd.connect::<T>(&mut self.handle)).await {
            Ok(result) => result.map_err(JitError::from),
            Err(_) => Err(JitError::other("the device did not answer in time")),
        }
    }

    fn has<T: RsdService>(&self) -> bool {
        self.rsd
            .services
            .contains_key(T::rsd_service_name().as_ref())
    }

    /// Reads the service list again: mounting the image adds services.
    async fn refresh(&mut self) -> Result<(), JitError> {
        let stream = self.handle.connect(self.rsd_port).await.map_err(estr)?;
        self.rsd = RsdHandshake::new(stream).await?;
        Ok(())
    }
}

async fn open_developer_link(udid: &str) -> Result<DeveloperLink, JitError> {
    if let Some(mut device) = remote_device(udid)? {
        let RemoteLink {
            handle,
            rsd,
            rsd_port,
            _control,
        } = open_remote_link(&mut device.pairing_file).await?;
        return Ok(DeveloperLink {
            handle,
            rsd,
            rsd_port,
            _control: Some(_control),
        });
    }

    let provider = lockdown_provider(udid).await?;
    match tokio::time::timeout(TUNNEL_TIMEOUT, open_lockdown_tunnel(&*provider)).await {
        Ok(result) => result,
        Err(_) => Err(JitError::other(
            "opening the developer tunnel to the device timed out",
        )),
    }
}

/// The tunnel lockdown offers from iOS 17.4 on. Older systems either need a
/// different transport (17.0 to 17.3) or have no RSD services at all.
async fn open_lockdown_tunnel(
    provider: &dyn idevice::provider::IdeviceProvider,
) -> Result<DeveloperLink, JitError> {
    let proxy = CoreDeviceProxy::connect(provider).await.map_err(|error| {
        let kind = match kind_of_message(&error.to_string()) {
            "other" => "unsupportedSystem",
            kind => kind,
        };
        JitError::new(
            kind,
            format!("the device offers no developer tunnel (iOS 17.4 or later is needed): {error}"),
        )
    })?;
    let rsd_port = proxy.tunnel_info().server_rsd_port;
    let mut handle = proxy.create_software_tunnel()?.to_async_handle();
    let rsd = RsdHandshake::new(handle.connect(rsd_port).await.map_err(estr)?).await?;
    Ok(DeveloperLink {
        handle,
        rsd,
        rsd_port,
        _control: None,
    })
}

struct DeviceFacts {
    product_type: String,
    version: (u32, u32),
    chip: u64,
    unique_chip: u64,
}

impl DeviceFacts {
    /// Whether executable memory is guarded so that attaching alone does not
    /// allow JIT (see the module description).
    fn monitored(&self) -> bool {
        self.chip >= FIRST_MONITORED_CHIP && self.version.0 >= FIRST_MONITORED_SYSTEM
    }

    fn image_folder(&self) -> &'static str {
        if self.product_type.starts_with("AppleTV") {
            "tvOS_DDI"
        } else if self.product_type.starts_with("RealityDevice") {
            "xrOS_DDI"
        } else {
            "iOS_DDI"
        }
    }
}

async fn device_facts(link: &mut DeveloperLink) -> Result<DeviceFacts, JitError> {
    let mut lockdown = link.service::<LockdownClient>().await?;
    let facts = async {
        let string = |value: plist::Value| value.as_string().unwrap_or_default().to_owned();
        let number = |value: plist::Value| value.as_unsigned_integer().unwrap_or(0);
        Ok::<_, IdeviceError>(DeviceFacts {
            product_type: string(lockdown.get_value(Some("ProductType"), None).await?),
            version: system_version(&string(
                lockdown.get_value(Some("ProductVersion"), None).await?,
            )),
            chip: number(lockdown.get_value(Some("ChipID"), None).await?),
            unique_chip: number(lockdown.get_value(Some("UniqueChipID"), None).await?),
        })
    };
    match tokio::time::timeout(QUERY_TIMEOUT, facts).await {
        Ok(result) => Ok(result?),
        Err(_) => Err(JitError::other("the device did not answer in time")),
    }
}

fn system_version(product_version: &str) -> (u32, u32) {
    let mut parts = product_version
        .split('.')
        .map(|part| part.parse::<u32>().unwrap_or(0));
    (parts.next().unwrap_or(0), parts.next().unwrap_or(0))
}

async fn enable_jit(udid: &str, bundle_id: &str, image_root: &Path) -> Result<Session, JitError> {
    let mut link = open_developer_link(udid).await?;
    check_cancelled()?;
    let facts = device_facts(&mut link).await?;
    if facts.version.0 < 17 {
        return Err(JitError::new(
            "unsupportedSystem",
            "opening apps with JIT needs iOS 17.4 or later",
        ));
    }
    require_debuggable(&mut link, bundle_id).await?;

    if !link.has::<DebugProxyClient<Box<dyn ReadWrite>>>() {
        check_cancelled()?;
        set_stage(Stage::Mounting);
        match tokio::time::timeout(MOUNT_TIMEOUT, mount_image(&mut link, &facts, image_root)).await
        {
            Ok(result) => result?,
            Err(_) => {
                return Err(JitError::other(
                    "mounting the Developer Disk Image timed out",
                ))
            }
        }
        wait_for_debug_service(&mut link).await?;
    }

    check_cancelled()?;
    set_stage(Stage::Launching);
    // The app is started suspended, so no code of it runs before the
    // debugger is attached. A copy that is already running is replaced: the
    // permission can only be given to a process the debugger attaches to.
    let (mut instruments, pid) = launch_suspended(&mut link, bundle_id).await?;
    // Stays open while the debugger works: the process belongs to it.
    let mut launcher = ProcessControlClient::new(&mut instruments).await?;

    set_stage(Stage::Attaching);
    let mut debugger = Debugger {
        client: link
            .service::<DebugProxyClient<Box<dyn ReadWrite>>>()
            .await?,
    };
    debugger.start().await?;
    let attached = debugger.command(&format!("vAttach;{pid:x}")).await?;
    if !attached.starts_with('T') {
        // A failed attach leaves the suspended process behind.
        let _ = launcher.kill_app(pid).await;
        return Err(JitError::new(
            "notDebuggable",
            format!("the debugger could not attach to the app ({attached})"),
        ));
    }
    // Emulators and other JIT users often need more memory than the default
    // limit of an app allows; without a debugger staying attached, this is
    // the only moment the limit can be lifted. Not essential.
    let _ = tokio::time::timeout(COMMAND_TIMEOUT, launcher.disable_memory_limit(pid)).await;

    let monitored = facts.monitored();
    let outcome = if monitored {
        set_stage(Stage::Waiting);
        debugger.serve_requests().await?
    } else {
        debugger.detach().await;
        Outcome::Detached
    };
    Ok(Session {
        pid,
        monitored,
        outcome,
    })
}

/// Starts the app suspended and returns its process id with the connection
/// that started it. A device that was asleep sometimes never answers the
/// first request, which wakes it, so the launch is tried once more on a new
/// connection; a process the first try left behind is replaced by the second.
async fn launch_suspended(
    link: &mut DeveloperLink,
    bundle_id: &str,
) -> Result<(RemoteServerClient<Box<dyn ReadWrite>>, u64), JitError> {
    for _ in 0..LAUNCH_ATTEMPTS {
        check_cancelled()?;
        let mut instruments = link
            .service::<RemoteServerClient<Box<dyn ReadWrite>>>()
            .await?;
        let launch = async {
            let mut launcher = ProcessControlClient::new(&mut instruments).await?;
            launcher.launch_app(bundle_id, None, None, true, true).await
        };
        if let Ok(result) = tokio::time::timeout(LAUNCH_TIMEOUT, launch).await {
            return Ok((instruments, result?));
        }
    }
    Err(JitError::new(
        "launchTimeout",
        "the app did not start in time; unlock the device and try again",
    ))
}

/// Only an app signed for development (`get-task-allow`) accepts a debugger.
/// Asking first gives a clear answer instead of a failed attach.
async fn require_debuggable(link: &mut DeveloperLink, bundle_id: &str) -> Result<(), JitError> {
    let mut apps = link.service::<InstallationProxyClient>().await?;
    let lookup = apps.get_apps(Some("Any"), Some(vec![bundle_id.to_string()]));
    let found = match tokio::time::timeout(QUERY_TIMEOUT, lookup).await {
        Ok(result) => result?,
        Err(_) => return Err(JitError::other("the device did not answer in time")),
    };
    let Some(info) = found.get(bundle_id).and_then(|value| value.as_dictionary()) else {
        return Err(JitError::new(
            "appMissing",
            "the app is not installed on the device",
        ));
    };
    let debuggable = info
        .get("Entitlements")
        .and_then(|value| value.as_dictionary())
        .and_then(|entitlements| entitlements.get("get-task-allow"))
        .and_then(|value| value.as_boolean())
        .unwrap_or(false);
    if debuggable {
        Ok(())
    } else {
        Err(JitError::new(
            "notDebuggable",
            "the app is not signed for development (get-task-allow is missing)",
        ))
    }
}

async fn mount_image(
    link: &mut DeveloperLink,
    facts: &DeviceFacts,
    image_root: &Path,
) -> Result<(), JitError> {
    let restore = image_root.join(facts.image_folder()).join("Restore");
    let manifest_path = restore.join("BuildManifest.plist");
    if !manifest_path.is_file() {
        return Err(JitError::new(
            "imageMissing",
            format!(
                "no Developer Disk Image in {}: install Xcode and open it once",
                image_root.display()
            ),
        ));
    }

    let mut mounter = link.service::<ImageMounter>().await?;
    if !mounter.query_developer_mode_status().await.unwrap_or(true) {
        return Err(JitError::new(
            "developerModeOff",
            "Developer Mode is turned off on the device",
        ));
    }

    if facts.version >= CRYPTEX_SINCE && link.has::<cryptexd::CryptexdClient<Box<dyn ReadWrite>>>()
    {
        let assets = Cryptex1Assets::load(&restore)
            .await
            .map_err(|error| JitError::new("imageMissing", error.to_string()))?;
        cryptexd::install_ddi(&mut link.handle, &mut link.rsd, &assets)
            .await
            .map_err(signing_error)?;
        return Ok(());
    }

    let manifest = std::fs::read(&manifest_path).map_err(estr)?;
    let (image, trust_cache) = personalized_image_paths(&manifest).ok_or_else(|| {
        JitError::new(
            "imageMissing",
            "the Developer Disk Image has no image for this system version",
        )
    })?;
    let image = std::fs::read(restore.join(image)).map_err(estr)?;
    let trust_cache = std::fs::read(restore.join(trust_cache)).map_err(estr)?;
    mounter
        .mount_personalized_rsd(
            &mut link.handle,
            &mut link.rsd,
            image,
            trust_cache,
            &manifest,
            None,
            facts.unique_chip,
        )
        .await
        .map_err(signing_error)
}

/// Mounting is the one step that needs the internet (Apple signs the image
/// for the device), so a transport failure there is most likely the Mac
/// being offline.
fn signing_error(error: IdeviceError) -> JitError {
    let mut error = JitError::from(error);
    let lower = error.message.to_lowercase();
    if error.kind == "other"
        && ["http", "dns", "resolve", "connect", "network"]
            .iter()
            .any(|word| lower.contains(word))
    {
        error.kind = "network";
    }
    error
}

/// Where the image mounted by the image mounter (before cryptexes) and its
/// trust cache are, relative to the `Restore` folder. Every build identity
/// names the same two files.
fn personalized_image_paths(manifest: &[u8]) -> Option<(PathBuf, PathBuf)> {
    let manifest: plist::Dictionary = plist::from_bytes(manifest).ok()?;
    let path = |identity: &plist::Dictionary, key: &str| {
        identity
            .get("Manifest")?
            .as_dictionary()?
            .get(key)?
            .as_dictionary()?
            .get("Info")?
            .as_dictionary()?
            .get("Path")?
            .as_string()
            .map(PathBuf::from)
    };
    manifest
        .get("BuildIdentities")?
        .as_array()?
        .iter()
        .filter_map(|identity| identity.as_dictionary())
        .find_map(|identity| {
            Some((
                path(identity, "PersonalizedDMG")?,
                path(identity, "LoadableTrustCache")?,
            ))
        })
}

async fn wait_for_debug_service(link: &mut DeveloperLink) -> Result<(), JitError> {
    let deadline = tokio::time::Instant::now() + SERVICES_TIMEOUT;
    loop {
        link.refresh().await?;
        if link.has::<DebugProxyClient<Box<dyn ReadWrite>>>() {
            return Ok(());
        }
        if tokio::time::Instant::now() >= deadline {
            return Err(JitError::other(
                "the Developer Disk Image was mounted, but the device does not offer its debug service",
            ));
        }
        tokio::time::sleep(Duration::from_secs(1)).await;
    }
}

/// A stop the debug server reports: the signal, the thread it happened on
/// and the registers the requests use.
#[derive(Debug, PartialEq)]
struct Stop {
    signal: u8,
    thread: String,
    pc: u64,
    x0: u64,
    x1: u64,
    x16: u64,
}

/// Reads a stop reply (`T05thread:1f03;00:…;01:…;10:…;20:…;`). Registers are
/// numbered in hex (0x10 is x16, 0x20 the program counter) and sent as bytes
/// in memory order.
fn parse_stop(reply: &str) -> Option<Stop> {
    let rest = reply.strip_prefix('T')?;
    let signal = u8::from_str_radix(rest.get(..2)?, 16).ok()?;
    let mut thread = None;
    let mut registers = [None::<u64>; 4];
    for field in rest.get(2..)?.split(';') {
        let Some((key, value)) = field.split_once(':') else {
            continue;
        };
        let slot = match key {
            "thread" => {
                thread = Some(value.to_string());
                continue;
            }
            "00" => 0,
            "01" => 1,
            "10" => 2,
            "20" => 3,
            _ => continue,
        };
        registers[slot] = register_value(value);
    }
    Some(Stop {
        signal,
        thread: thread?,
        x0: registers[0].unwrap_or(0),
        x1: registers[1].unwrap_or(0),
        x16: registers[2]?,
        pc: registers[3]?,
    })
}

/// A register as the debug server sends it: 16 hex digits, lowest byte
/// first. Only the low 40 bits are kept, which drops pointer signatures and
/// tags from the addresses.
fn register_value(hex: &str) -> Option<u64> {
    if hex.len() != 16 || !hex.is_ascii() {
        return None;
    }
    let mut value = 0u64;
    for index in (0..5).rev() {
        let byte = u8::from_str_radix(&hex[index * 2..index * 2 + 2], 16).ok()?;
        value = (value << 8) | u64::from(byte);
    }
    Some(value)
}

fn register_hex(value: u64) -> String {
    value
        .to_le_bytes()
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect()
}

/// The `brk` immediate of an instruction read from memory (eight hex digits,
/// lowest byte first), if it is a `brk`.
fn brk_immediate(memory: &str) -> Option<u32> {
    if memory.len() != 8 || !memory.is_ascii() {
        return None;
    }
    let mut bytes = [0u8; 4];
    for (index, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&memory[index * 2..index * 2 + 2], 16).ok()?;
    }
    let instruction = u32::from_le_bytes(bytes);
    (instruction & 0xFFE0_001F == 0xD420_0000).then_some((instruction >> 5) & 0xFFFF)
}

fn packet(data: &str) -> Vec<u8> {
    let checksum = data.bytes().fold(0u8, |sum, byte| sum.wrapping_add(byte));
    format!("${data}#{checksum:02x}").into_bytes()
}

/// One page-preparing command per 16 KB page of a region: the debug server
/// writing a byte into a page is what makes the monitor accept it as
/// executable.
fn page_commands(address: u64, length: u64) -> Vec<Vec<u8>> {
    let pages = length.div_ceil(JIT_PAGE_SIZE);
    (0..pages)
        .map(|page| packet(&format!("M{:x},1:69", address + page * JIT_PAGE_SIZE)))
        .collect()
}

enum Resumed {
    Stopped(String),
    /// Nothing happened for as long as the debugger waits.
    Idle,
    Cancelled,
}

struct Debugger {
    client: DebugProxyClient<Box<dyn ReadWrite>>,
}

impl Debugger {
    /// Turns off the per-packet acknowledgements, which only slow down a
    /// connection that is already reliable.
    async fn start(&mut self) -> Result<(), JitError> {
        self.client.send_ack().await?;
        self.command("QStartNoAckMode").await?;
        self.client.set_ack_mode(false);
        Ok(())
    }

    async fn command(&mut self, data: &str) -> Result<String, JitError> {
        self.client.send_raw(&packet(data)).await?;
        self.answer().await
    }

    async fn answer(&mut self) -> Result<String, JitError> {
        match tokio::time::timeout(COMMAND_TIMEOUT, self.client.read_response()).await {
            Ok(result) => Ok(result?.unwrap_or_default()),
            Err(_) => Err(JitError::other("the debug server did not answer in time")),
        }
    }

    /// Lets the app run (`data` is a continue command) until it stops again.
    async fn resume(&mut self, data: &str) -> Result<Resumed, JitError> {
        self.client.send_raw(&packet(data)).await?;
        let deadline = tokio::time::Instant::now() + REQUEST_IDLE_TIMEOUT;
        let stop = self.client.read_response();
        tokio::pin!(stop);
        loop {
            tokio::select! {
                reply = &mut stop => return Ok(Resumed::Stopped(reply?.unwrap_or_default())),
                _ = tokio::time::sleep(CANCEL_POLL) => {
                    if cancelled() {
                        return Ok(Resumed::Cancelled);
                    }
                    if tokio::time::Instant::now() >= deadline {
                        return Ok(Resumed::Idle);
                    }
                }
            }
        }
    }

    /// Detaches from a stopped app, which then runs on. Best effort: the
    /// device also detaches when the connection closes.
    async fn detach(&mut self) {
        let _ = self.command("D").await;
    }

    /// Stops the running app for a moment so that it can be detached from.
    async fn interrupt_and_detach(&mut self) {
        if self.client.send_raw(&[0x03]).await.is_ok() {
            let _ = self.answer().await;
        }
        self.detach().await;
    }

    /// Serves the app's requests until it says it is done.
    async fn serve_requests(&mut self) -> Result<Outcome, JitError> {
        let mut next = "c".to_string();
        loop {
            let reply = match self.resume(&next).await? {
                Resumed::Stopped(reply) => reply,
                Resumed::Idle => {
                    self.interrupt_and_detach().await;
                    return Ok(Outcome::Unanswered);
                }
                Resumed::Cancelled => {
                    self.interrupt_and_detach().await;
                    return Ok(Outcome::Cancelled);
                }
            };
            next = "c".to_string();
            if reply.starts_with('W') || reply.starts_with('X') {
                return Ok(Outcome::Exited);
            }
            let Some(stop) = parse_stop(&reply) else {
                continue;
            };
            let instruction = self.command(&format!("m{:x},4", stop.pc)).await?;
            match brk_immediate(&instruction) {
                Some(BRK_REQUEST) => {
                    self.skip_instruction(&stop).await?;
                    match stop.x16 {
                        REQUEST_DETACH => {
                            self.detach().await;
                            return Ok(Outcome::Detached);
                        }
                        REQUEST_PREPARE_REGION => self.prepare_region(&stop, true).await?,
                        // Other requests ask the debugger to run a script
                        // the app sends, which this debugger cannot do.
                        _ => {}
                    }
                }
                // The older convention: one region, already mapped by the
                // app, and the debugger leaves right after it.
                Some(BRK_LEGACY_REGION) => {
                    self.prepare_region(&stop, false).await?;
                    self.skip_instruction(&stop).await?;
                    self.detach().await;
                    return Ok(Outcome::Detached);
                }
                Some(BRK_SCRIPT) => self.skip_instruction(&stop).await?,
                // Anything else is the app's own business (a crash, a signal
                // it handles): hand it back the way it would arrive without
                // a debugger. A stop signal is only the debugger's doing.
                _ => {
                    if stop.signal != 0 && stop.signal != SIGSTOP {
                        next = format!("vCont;S{:02x}:{}", stop.signal, stop.thread);
                    }
                }
            }
        }
    }

    async fn skip_instruction(&mut self, stop: &Stop) -> Result<(), JitError> {
        let moved = format!("P20={};thread:{};", register_hex(stop.pc + 4), stop.thread);
        self.command(&moved).await.map(|_| ())
    }

    /// Makes the region at x0 (x1 bytes long) usable for generated code. An
    /// app that passes no address gets a fresh region from the debug server;
    /// with `returns_address`, the region's address is handed back in x0.
    async fn prepare_region(&mut self, stop: &Stop, returns_address: bool) -> Result<(), JitError> {
        let length = stop.x1;
        if length == 0 {
            return Ok(());
        }
        let mut address = stop.x0;
        if address == 0 {
            if !returns_address {
                return Ok(());
            }
            let allocated = self.command(&format!("_M{length:x},rx")).await?;
            address = u64::from_str_radix(&allocated, 16).map_err(|_| {
                JitError::other(format!(
                    "the debug server could not allocate memory for the app ({allocated})"
                ))
            })?;
        }

        for batch in page_commands(address, length).chunks(PAGES_PER_BATCH) {
            self.client.send_raw(&batch.concat()).await?;
            for _ in batch {
                self.answer().await?;
            }
        }
        if returns_address {
            let result = format!("P0={};thread:{};", register_hex(address), stop.thread);
            self.command(&result).await?;
        }
        progress().requests += 1;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stop_replies_give_the_thread_and_request_registers() {
        let reply = "T05thread:1a2b3c;threads:1a2b3c,1a2b3d;00:0000000000000000;01:0000100000000000;10:0100000000000000;20:8c7a0b0401000000;metype:6;";
        assert_eq!(
            parse_stop(reply),
            Some(Stop {
                signal: 5,
                thread: "1a2b3c".into(),
                pc: 0x1_040b_7a8c,
                x0: 0,
                x1: 0x10_0000,
                x16: 1,
            })
        );
        assert_eq!(parse_stop("W00"), None);
        assert_eq!(parse_stop("T05thread:1;"), None);
    }

    #[test]
    fn registers_keep_only_the_address_bits() {
        assert_eq!(register_value("8c7a0b04010080ff"), Some(0x1_040b_7a8c));
        assert_eq!(register_value("8c7a"), None);
        assert_eq!(register_hex(0x1_040b_7a90), "907a0b0401000000");
    }

    #[test]
    fn only_brk_instructions_carry_a_request() {
        // brk #0xf00d, brk #0x69, and `mov x16, #1`.
        assert_eq!(brk_immediate("a0013ed4"), Some(0xf00d));
        assert_eq!(brk_immediate("200d20d4"), Some(0x69));
        assert_eq!(brk_immediate("300080d2"), None);
        assert_eq!(brk_immediate("E01"), None);
    }

    #[test]
    fn packets_carry_their_checksum() {
        assert_eq!(packet("D"), b"$D#44".to_vec());
        assert_eq!(packet("vAttach;1f"), b"$vAttach;1f#9d".to_vec());
    }

    #[test]
    fn a_region_is_prepared_page_by_page() {
        let commands = page_commands(0x1_0000_0000, 0x8001);
        assert_eq!(commands.len(), 3);
        assert_eq!(commands[0], packet("M100000000,1:69"));
        assert_eq!(commands[2], packet("M100008000,1:69"));
        assert!(page_commands(0x1_0000_0000, 0).is_empty());
    }

    /// Plays the debug server: answers each expected packet in turn.
    async fn debug_server(mut stream: tokio::io::DuplexStream, script: Vec<(String, String)>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        for (expected, answer) in script {
            let mut received = Vec::new();
            let mut byte = [0u8; 1];
            loop {
                stream.read_exact(&mut byte).await.unwrap();
                received.push(byte[0]);
                if byte[0] == b'#' {
                    let mut checksum = [0u8; 2];
                    stream.read_exact(&mut checksum).await.unwrap();
                    received.extend_from_slice(&checksum);
                    break;
                }
            }
            assert_eq!(received, packet(&expected));
            stream.write_all(&packet(&answer)).await.unwrap();
        }
    }

    fn stop_reply(x0: u64, x1: u64, x16: u64, pc: u64) -> String {
        format!(
            "T05thread:2f;00:{};01:{};10:{};20:{};",
            register_hex(x0),
            register_hex(x1),
            register_hex(x16),
            register_hex(pc)
        )
    }

    async fn serve(script: &[(&str, String)]) -> Outcome {
        let (ours, theirs) = tokio::io::duplex(4096);
        let script = script
            .iter()
            .map(|(expected, answer)| (expected.to_string(), answer.clone()))
            .collect();
        let server = tokio::spawn(debug_server(theirs, script));
        let mut client = DebugProxyClient::new(Box::new(ours) as Box<dyn ReadWrite>);
        client.set_ack_mode(false);
        let outcome = Debugger { client }.serve_requests().await;
        server.await.unwrap();
        outcome.map_err(|error| error.message).unwrap()
    }

    #[tokio::test]
    async fn a_region_is_allocated_prepared_and_returned_before_the_app_detaches() {
        let ok = || "OK".to_string();
        let before = progress().requests;
        let outcome = serve(&[
            ("c", stop_reply(0, 0x8000, 1, 0x1_0400_0000)),
            ("m104000000,4", "a0013ed4".into()),
            ("P20=0400000401000000;thread:2f;", ok()),
            ("_M8000,rx", "110000000".into()),
            ("M110000000,1:69", ok()),
            ("M110004000,1:69", ok()),
            ("P0=0000001001000000;thread:2f;", ok()),
            ("c", stop_reply(0, 0, 0, 0x1_0400_0010)),
            ("m104000010,4", "a0013ed4".into()),
            ("P20=1400000401000000;thread:2f;", ok()),
            ("D", ok()),
        ])
        .await;
        assert_eq!(outcome, Outcome::Detached);
        assert!(progress().requests > before);
    }

    #[tokio::test]
    async fn stops_that_are_not_requests_go_back_to_the_app() {
        let outcome = serve(&[
            // A stop signal from attaching is swallowed.
            (
                "c",
                "T11thread:2f;10:0000000000000000;20:0000000401000000;".into(),
            ),
            ("m104000000,4", "300080d2".into()),
            // A crash is delivered, and the app dies of it.
            (
                "c",
                "T0bthread:2f;10:0000000000000000;20:0000000401000000;".into(),
            ),
            ("m104000000,4", "300080d2".into()),
            ("vCont;S0b:2f", "X0b".into()),
        ])
        .await;
        assert_eq!(outcome, Outcome::Exited);
    }

    #[tokio::test]
    async fn the_older_convention_prepares_one_mapped_region_and_leaves() {
        let ok = || "OK".to_string();
        let outcome = serve(&[
            ("c", stop_reply(0x1_2000_0000, 0x4000, 0, 0x1_0400_0000)),
            ("m104000000,4", "200d20d4".into()),
            ("M120000000,1:69", ok()),
            ("P20=0400000401000000;thread:2f;", ok()),
            ("D", ok()),
        ])
        .await;
        assert_eq!(outcome, Outcome::Detached);
    }

    #[test]
    fn newer_chips_on_newer_systems_need_the_apps_cooperation() {
        let facts = |chip, version| DeviceFacts {
            product_type: "iPhone15,2".into(),
            version,
            chip,
            unique_chip: 0,
        };
        assert!(facts(0x8120, (27, 0)).monitored());
        assert!(facts(0x8110, (26, 0)).monitored());
        assert!(!facts(0x8120, (18, 5)).monitored());
        assert!(!facts(0x8101, (26, 1)).monitored());
        assert!(!facts(0x8103, (27, 0)).monitored());
    }

    #[test]
    fn the_image_folder_follows_the_device_family() {
        let facts = |product_type: &str| DeviceFacts {
            product_type: product_type.into(),
            version: (27, 0),
            chip: 0,
            unique_chip: 0,
        };
        assert_eq!(facts("iPhone15,2").image_folder(), "iOS_DDI");
        assert_eq!(facts("iPad14,1").image_folder(), "iOS_DDI");
        assert_eq!(facts("AppleTV14,1").image_folder(), "tvOS_DDI");
    }

    #[test]
    fn the_personalized_image_is_found_in_the_manifest() {
        let manifest = br#"<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>BuildIdentities</key><array>
<dict><key>Manifest</key><dict>
<key>Cryptex1,GenericDmg</key><dict><key>Info</key><dict><key>Path</key><string>a.dmg</string></dict></dict>
</dict></dict>
<dict><key>Manifest</key><dict>
<key>PersonalizedDMG</key><dict><key>Info</key><dict><key>Path</key><string>b.dmg</string></dict></dict>
<key>LoadableTrustCache</key><dict><key>Info</key><dict><key>Path</key><string>Firmware/b.dmg.trustcache</string></dict></dict>
</dict></dict>
</array></dict></plist>"#;
        assert_eq!(
            personalized_image_paths(manifest),
            Some((
                PathBuf::from("b.dmg"),
                PathBuf::from("Firmware/b.dmg.trustcache")
            ))
        );
        assert_eq!(personalized_image_paths(b"not a plist"), None);
    }

    #[test]
    fn refusals_are_recognised_in_any_wording() {
        assert_eq!(kind_of_message("DeviceLocked"), "deviceLocked");
        assert_eq!(
            kind_of_message("Developer Mode is not enabled"),
            "developerModeOff"
        );
        assert_eq!(kind_of_message("connection reset"), "other");
    }
}
