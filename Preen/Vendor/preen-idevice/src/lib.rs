// SPDX-License-Identifier: GPL-3.0-or-later
//! C FFI over the `idevice` crate: list USB/network devices, install a
//! signed .ipa, stream the device syslog, enable JIT for an installed app,
//! back up and restore an app's data and sign in with an Apple ID for
//! free-account provisioning. `local` does the installing from inside an
//! iPhone app, on the phone the app runs on. Consumed by Preen's Swift layer
//! through `preen_idevice.h`.

use std::collections::HashMap;
use std::ffi::{CStr, CString};
use std::net::{IpAddr, SocketAddr, SocketAddrV6};
use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, Once, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

use idevice::{
    afc::{opcode::AfcFopenMode, AfcClient},
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    misagent::MisagentClient,
    provider::IdeviceProvider,
    remote_pairing::{
        connect_tls_psk_tunnel_native, PeerDevice, RemotePairingClient, RpPairingFile,
        RpPairingSocket,
    },
    rsd::RsdHandshake,
    tcp::{adapter::Adapter, handle::AdapterHandle},
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
    IdeviceService, RsdService,
};
use mdns_sd::{ResolvedService, ScopedIp, ServiceDaemon, ServiceEvent};
use tokio::net::TcpStream;
use tokio::sync::oneshot;

use trace::{note, short};

mod appdata;
mod appleid;
mod jit;
mod local;
mod nearby;
mod pairing;
mod phone;
mod syslog;
mod trace;
mod wifi;

const HOST_LABEL: &str = "Preen";
const MANUAL_PAIRING_SERVICE: &str = "_remotepairing-manual-pairing._tcp.local.";
const REMOTE_PAIRING_SERVICE: &str = "_remotepairing._tcp.local.";
const DISCOVERY_TIMEOUT: Duration = Duration::from_secs(3);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(5);
const PAIRING_TIMEOUT: Duration = Duration::from_secs(120);
const LINK_TIMEOUT: Duration = Duration::from_secs(30);
const INFO_TIMEOUT: Duration = Duration::from_secs(5);
const LIST_APPS_TIMEOUT: Duration = Duration::from_secs(30);
/// How often paired Apple TVs are looked for on the network.
const PRESENCE_INTERVAL: Duration = Duration::from_secs(8);
/// A paired Apple TV counts as connected while it answered a look-up this
/// recently. Long enough that one missed Bonjour answer does not make it
/// flicker offline, short enough that a switched-off TV shows as offline soon.
const PRESENCE_GRACE: Duration = Duration::from_secs(25);

#[derive(Clone)]
struct RemoteDevice {
    udid: String,
    name: String,
    model: String,
    product_version: String,
    pairing_file: RpPairingFile,
}

#[derive(Clone)]
struct AppleTvCandidate {
    id: String,
    name: String,
    address: SocketAddr,
}

static REMOTE_DEVICES: OnceLock<Mutex<HashMap<String, RemoteDevice>>> = OnceLock::new();
static REMOTE_STORAGE: OnceLock<PathBuf> = OnceLock::new();
static PAIRING_SESSION: OnceLock<Mutex<PairingSession>> = OnceLock::new();

#[derive(Clone)]
enum PairingPhase {
    Idle,
    Connecting {
        name: String,
    },
    /// Waiting for a device to pick this Mac (device-started pairing).
    Advertising {
        name: String,
    },
    /// The device waits for this code to be typed on it.
    ShowingCode {
        code: String,
    },
    AwaitingPin {
        name: String,
    },
    Pairing {
        name: String,
    },
    Paired {
        name: String,
        udid: String,
    },
    Error {
        message: String,
    },
}

impl PairingPhase {
    fn is_active(&self) -> bool {
        !matches!(
            self,
            PairingPhase::Idle | PairingPhase::Paired { .. } | PairingPhase::Error { .. }
        )
    }
}

struct PairingSession {
    generation: u64,
    phase: PairingPhase,
    pin_sender: Option<oneshot::Sender<String>>,
}

fn pairing_session() -> &'static Mutex<PairingSession> {
    PAIRING_SESSION.get_or_init(|| {
        Mutex::new(PairingSession {
            generation: 0,
            phase: PairingPhase::Idle,
            pin_sender: None,
        })
    })
}

fn remote_devices() -> &'static Mutex<HashMap<String, RemoteDevice>> {
    REMOTE_DEVICES.get_or_init(|| Mutex::new(HashMap::new()))
}

/// When each paired Apple TV (by UDID) last answered on the network.
static PRESENCE: OnceLock<Mutex<HashMap<String, Instant>>> = OnceLock::new();
static PRESENCE_MONITOR: Once = Once::new();

fn presence() -> &'static Mutex<HashMap<String, Instant>> {
    PRESENCE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Paired Apple TVs are kept as pairing records, so they would always look
/// connected. A background thread looks for them on the network instead, so
/// listing devices stays fast and never waits on Bonjour.
fn start_presence_monitor() {
    PRESENCE_MONITOR.call_once(|| {
        let _ = thread::Builder::new()
            .name("preen-appletv-presence".into())
            .spawn(|| {
                let mut answered: HashMap<String, bool> = HashMap::new();
                loop {
                    let keys = remote_devices()
                        .lock()
                        .map(|devices| {
                            devices
                                .values()
                                .filter_map(|d| {
                                    d.pairing_file.alt_irk.clone().map(|k| (d.udid.clone(), k))
                                })
                                .collect::<Vec<_>>()
                        })
                        .unwrap_or_default();
                    if !keys.is_empty() {
                        if let Ok(found) = scan_remote_presence(&keys) {
                            let now = Instant::now();
                            // Only changes, or a switched-off TV would fill the log.
                            for (udid, _) in &keys {
                                let answers = found.contains(udid);
                                if answered.insert(udid.clone(), answers) != Some(answers) {
                                    note(format!(
                                        "presence: {} {}",
                                        short(udid),
                                        if answers {
                                            "answers"
                                        } else {
                                            "does NOT answer"
                                        }
                                    ));
                                }
                            }
                            if let Ok(mut seen) = presence().lock() {
                                for udid in found {
                                    seen.insert(udid, now);
                                }
                            }
                        }
                    }
                    thread::sleep(PRESENCE_INTERVAL);
                }
            });
    });
}

/// One Bonjour look-up: the UDIDs of the paired Apple TVs that answered.
/// A fresh daemon each time, so only live answers count, not cached ones.
fn scan_remote_presence(keys: &[(String, Vec<u8>)]) -> Result<Vec<String>, String> {
    let daemon = ServiceDaemon::new().map_err(estr)?;
    let receiver = daemon.browse(REMOTE_PAIRING_SERVICE).map_err(estr)?;
    let deadline = Instant::now() + DISCOVERY_TIMEOUT;
    let mut found: Vec<String> = Vec::new();
    while found.len() < keys.len() {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        match receiver.recv_timeout(left) {
            Ok(ServiceEvent::ServiceResolved(service)) => {
                let identifier = service.get_property_val_str("identifier");
                let auth_tag = service.get_property_val_str("authTag");
                if let (Some(identifier), Some(auth_tag)) = (identifier, auth_tag) {
                    for (udid, irk) in keys {
                        if !found.contains(udid)
                            && PeerDevice::validate_auth_tag(irk, identifier, auth_tag)
                        {
                            found.push(udid.clone());
                        }
                    }
                }
            }
            Ok(_) => {}
            Err(_) => break,
        }
    }
    let _ = daemon.stop_browse(REMOTE_PAIRING_SERVICE);
    let _ = daemon.shutdown();
    Ok(found)
}

fn is_present(udid: &str) -> bool {
    presence()
        .lock()
        .ok()
        .and_then(|seen| seen.get(udid).map(|at| at.elapsed() < PRESENCE_GRACE))
        .unwrap_or(false)
}

/// Stack for the thread that runs a device call. Swift calls in from its
/// concurrency threads, whose stacks are only 512 KB, and the device protocols
/// build deep futures (a tunnel, RSD services, the debug server) that overflow
/// them; the operating system only reserves what is touched.
const DEVICE_CALL_STACK: usize = 32 * 1024 * 1024;

/// Runs the future that `make` returns to completion on a thread of its own
/// with a large stack, and returns its output. The future is created on that
/// thread, so it never has to move between threads. Panics reach the caller,
/// so `ffi_guard` still reports them.
pub(crate) fn block_on<M, F>(make: M) -> F::Output
where
    M: FnOnce() -> F + Send,
    F: std::future::Future,
    F::Output: Send,
{
    thread::scope(|scope| {
        thread::Builder::new()
            .name("preen-device-call".into())
            .stack_size(DEVICE_CALL_STACK)
            .spawn_scoped(scope, || runtime().block_on(make()))
            .expect("failed to start a device thread")
            .join()
            .unwrap_or_else(|panic| std::panic::resume_unwind(panic))
    })
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .expect("failed to build tokio runtime")
}

fn into_c(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_default().into_raw()
}

/// Runs an FFI body and converts a panic into an error payload, so no unwind
/// reaches the C caller (which would abort the whole app).
fn ffi_guard(body: impl FnOnce() -> String) -> *mut c_char {
    match std::panic::catch_unwind(std::panic::AssertUnwindSafe(body)) {
        Ok(json) => into_c(json),
        Err(payload) => into_c(err_json(&panic_message(payload.as_ref()))),
    }
}

fn panic_message(payload: &(dyn std::any::Any + Send)) -> String {
    let detail = payload
        .downcast_ref::<&str>()
        .map(|s| s.to_string())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "unknown panic".to_string());
    format!("device backend failed unexpectedly: {detail}")
}

fn from_c(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr) }
        .to_string_lossy()
        .into_owned()
}

fn err_json(e: &str) -> String {
    format!("{{\"error\":{}}}", json_str(e))
}

/// Minimal JSON string escaping (avoids pulling in serde for a few fields).
fn json_str(s: &str) -> String {
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if (c as u32) < 0x20 => out.push_str(&format!("\\u{:04x}", c as u32)),
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// Frees a string previously returned by this library.
///
/// # Safety
/// `ptr` must be null or a pointer returned by this library, freed only once.
#[no_mangle]
pub unsafe extern "C" fn preen_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)) };
    }
}

/// Returns a JSON array of connected devices, or `{"error":"..."}`.
/// The caller owns the returned string and must free it with `preen_string_free`.
#[no_mangle]
pub extern "C" fn preen_idevice_list_json() -> *mut c_char {
    ffi_guard(|| match block_on(list_devices) {
        Ok(json) => json,
        Err(e) => err_json(&e),
    })
}

/// Configures the app-owned directory used to persist Apple TV RemotePairing
/// records, then restores any records created by an earlier launch.
#[no_mangle]
pub extern "C" fn preen_idevice_configure_remote_storage(directory: *const c_char) -> *mut c_char {
    let path = PathBuf::from(from_c(directory));
    if path.as_os_str().is_empty() {
        return into_c(err_json("remote pairing storage path is empty"));
    }
    ffi_guard(|| {
        let configured = REMOTE_STORAGE.get_or_init(|| path);
        wifi::configure(configured.clone());
        match load_remote_devices(configured) {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(e) => err_json(&e),
        }
    })
}

/// Returns Apple TVs advertising manual RemotePairing mode on the local
/// network. The caller presents these candidates before asking for the PIN.
#[no_mangle]
pub extern "C" fn preen_idevice_discover_apple_tvs_json() -> *mut c_char {
    ffi_guard(|| match block_on(discover_apple_tvs) {
        Ok(devices) => {
            let items = devices
                .iter()
                .map(|device| {
                    format!(
                        "{{\"id\":{},\"name\":{}}}",
                        json_str(&device.id),
                        json_str(&device.name)
                    )
                })
                .collect::<Vec<_>>();
            format!("[{}]", items.join(","))
        }
        Err(e) => err_json(&e),
    })
}

/// Starts PIN-based RemotePairing in a worker thread. Connecting first is
/// essential: tvOS does not display its code until the protocol reaches the PIN
/// callback. The UI polls status and submits the code in a second FFI call.
#[no_mangle]
pub extern "C" fn preen_idevice_start_apple_tv_pairing(candidate_id: *const c_char) -> *mut c_char {
    let candidate_id = from_c(candidate_id);
    if candidate_id.is_empty() {
        return into_c(err_json("Apple TV pairing candidate is missing"));
    }

    let generation = {
        let mut session = match pairing_session().lock() {
            Ok(session) => session,
            Err(error) => return into_c(err_json(&error.to_string())),
        };
        if session.phase.is_active() {
            return into_c(err_json("a pairing session is already active"));
        }
        session.generation = session.generation.wrapping_add(1);
        session.phase = PairingPhase::Connecting {
            name: "Apple TV".to_string(),
        };
        session.pin_sender = None;
        session.generation
    };

    thread::spawn(move || {
        // A panic here would otherwise leave the phase stuck in an active state
        // and block every later pairing attempt.
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            block_on(|| async {
                match tokio::time::timeout(
                    PAIRING_TIMEOUT,
                    pair_apple_tv_interactive(&candidate_id, generation),
                )
                .await
                {
                    Ok(result) => result,
                    Err(_) => Err("Apple TV pairing timed out".to_string()),
                }
            })
        }))
        .unwrap_or_else(|payload| Err(panic_message(payload.as_ref())));

        if let Ok(mut session) = pairing_session().lock() {
            if session.generation != generation {
                return;
            }
            session.pin_sender = None;
            session.phase = match result {
                Ok(device) => PairingPhase::Paired {
                    name: device.name,
                    udid: device.udid,
                },
                Err(message) => PairingPhase::Error { message },
            };
        }
    });

    into_c("{\"ok\":true}".to_string())
}

/// Reports progress for the active RemotePairing exchange.
#[no_mangle]
pub extern "C" fn preen_idevice_apple_tv_pairing_status_json() -> *mut c_char {
    let phase = match pairing_session().lock() {
        Ok(session) => session.phase.clone(),
        Err(error) => return into_c(err_json(&error.to_string())),
    };
    let json = match phase {
        PairingPhase::Idle => "{\"state\":\"idle\"}".to_string(),
        PairingPhase::Connecting { name } => {
            format!("{{\"state\":\"connecting\",\"name\":{}}}", json_str(&name))
        }
        PairingPhase::Advertising { name } => {
            format!("{{\"state\":\"advertising\",\"name\":{}}}", json_str(&name))
        }
        PairingPhase::ShowingCode { code } => {
            format!("{{\"state\":\"showingCode\",\"code\":{}}}", json_str(&code))
        }
        PairingPhase::AwaitingPin { name } => {
            format!("{{\"state\":\"awaitingPin\",\"name\":{}}}", json_str(&name))
        }
        PairingPhase::Pairing { name } => {
            format!("{{\"state\":\"pairing\",\"name\":{}}}", json_str(&name))
        }
        PairingPhase::Paired { name, udid } => format!(
            "{{\"state\":\"paired\",\"name\":{},\"udid\":{}}}",
            json_str(&name),
            json_str(&udid)
        ),
        PairingPhase::Error { message } => {
            format!("{{\"state\":\"error\",\"message\":{}}}", json_str(&message))
        }
    };
    into_c(json)
}

/// Delivers the tvOS-displayed PIN to the already connected pairing task.
#[no_mangle]
pub extern "C" fn preen_idevice_submit_apple_tv_pairing_pin(pin: *const c_char) -> *mut c_char {
    let pin = from_c(pin);
    if !is_valid_pairing_pin(&pin) {
        return into_c(err_json("Apple TV pairing code must contain six digits"));
    }

    let sender = {
        let mut session = match pairing_session().lock() {
            Ok(session) => session,
            Err(error) => return into_c(err_json(&error.to_string())),
        };
        let name = match &session.phase {
            PairingPhase::AwaitingPin { name } => name.clone(),
            _ => return into_c(err_json("Apple TV is not waiting for a pairing code")),
        };
        let Some(sender) = session.pin_sender.take() else {
            return into_c(err_json("Apple TV pairing code was already submitted"));
        };
        session.phase = PairingPhase::Pairing { name };
        sender
    };
    if sender.send(pin).is_err() {
        return into_c(err_json(
            "Apple TV pairing session ended before receiving the code",
        ));
    }
    into_c("{\"ok\":true}".to_string())
}

/// Cancels by invalidating the worker generation and dropping its PIN channel.
#[no_mangle]
pub extern "C" fn preen_idevice_cancel_apple_tv_pairing() -> *mut c_char {
    if let Ok(mut session) = pairing_session().lock() {
        session.generation = session.generation.wrapping_add(1);
        session.pin_sender = None;
        session.phase = PairingPhase::Idle;
    }
    into_c("{\"ok\":true}".to_string())
}

fn is_valid_pairing_pin(pin: &str) -> bool {
    pin.len() == 6 && pin.bytes().all(|byte| byte.is_ascii_digit())
}

async fn discover_apple_tvs() -> Result<Vec<AppleTvCandidate>, String> {
    if nearby::is_app_browsing() {
        return nearby::apple_tvs();
    }
    let daemon = ServiceDaemon::new().map_err(estr)?;
    let receiver = daemon.browse(MANUAL_PAIRING_SERVICE).map_err(estr)?;
    let deadline = tokio::time::Instant::now() + DISCOVERY_TIMEOUT;
    let mut found = HashMap::new();

    loop {
        match tokio::time::timeout_at(deadline, receiver.recv_async()).await {
            Ok(Ok(ServiceEvent::ServiceResolved(service))) => {
                if let Some(address) = service_address(&service) {
                    let id = service.fullname.clone();
                    let name = service
                        .get_property_val_str("name")
                        .unwrap_or_else(|| service.fullname.split('.').next().unwrap_or("Apple TV"))
                        .to_string();
                    found.insert(id.clone(), AppleTvCandidate { id, name, address });
                }
            }
            Ok(Ok(_)) => {}
            Ok(Err(error)) => {
                let _ = daemon.shutdown();
                return Err(estr(error));
            }
            Err(_) => break,
        }
    }

    let _ = daemon.stop_browse(MANUAL_PAIRING_SERVICE);
    let _ = daemon.shutdown();
    let mut devices = found.into_values().collect::<Vec<_>>();
    devices.sort_by_key(|item| item.name.to_lowercase());
    Ok(devices)
}

/// What a device will know this computer or phone by. The identifier is made
/// from the name given here, and a device keeps one pairing per identifier:
/// with the same name everywhere, pairing the iPhone with an Apple TV would
/// end the Mac's pairing.
pub(crate) fn new_identity() -> RpPairingFile {
    RpPairingFile::generate(&format!("{HOST_LABEL} {:032x}", rand::random::<u128>()))
}

async fn pair_apple_tv_interactive(
    candidate_id: &str,
    generation: u64,
) -> Result<RemoteDevice, String> {
    // Re-resolve the advertised service rather than treating the UI-provided ID
    // as an arbitrary socket address.
    let candidate = discover_apple_tvs()
        .await?
        .into_iter()
        .find(|candidate| candidate.id == candidate_id)
        .ok_or_else(|| "Apple TV is no longer advertising pairing mode".to_string())?;

    let stream = connect(candidate.address).await?;
    let mut pairing_file = new_identity();
    let mut client = RemotePairingClient::new(RpPairingSocket::new(stream), HOST_LABEL);
    update_pairing_name(generation, &candidate.name)?;
    let (pin_sender, pin_receiver) = oneshot::channel();
    {
        let mut session = pairing_session().lock().map_err(estr)?;
        if session.generation != generation {
            return Err("Apple TV pairing was cancelled".to_string());
        }
        session.pin_sender = Some(pin_sender);
    }
    let pin_receiver = std::sync::Arc::new(tokio::sync::Mutex::new(Some(pin_receiver)));
    let candidate_name = candidate.name.clone();
    client
        .connect(&mut pairing_file, move || {
            let pin_receiver = pin_receiver.clone();
            let candidate_name = candidate_name.clone();
            async move {
                if let Ok(mut session) = pairing_session().lock() {
                    if session.generation == generation {
                        session.phase = PairingPhase::AwaitingPin {
                            name: candidate_name,
                        };
                    }
                }
                let receiver = pin_receiver.lock().await.take();
                match receiver {
                    Some(receiver) => receiver.await.unwrap_or_default(),
                    None => String::new(),
                }
            }
        })
        .await
        .map_err(estr)?;

    let peer = client.paired_peer_device().map_err(estr)?.clone();
    register_remote_device(RemoteDevice {
        udid: peer.remotepairing_udid,
        name: peer.name,
        model: peer.model,
        product_version: String::new(),
        pairing_file,
    })
    .await
}

/// Keeps a freshly paired device: in memory, on disk, and with its system
/// version once the device answers through the tunnel.
async fn register_remote_device(mut device: RemoteDevice) -> Result<RemoteDevice, String> {
    // Store the record as soon as the exchange succeeds, so a slow or failing
    // follow-up query cannot lose a pairing the device already accepted.
    remote_devices()
        .lock()
        .map_err(estr)?
        .insert(device.udid.clone(), device.clone());
    if let Some(directory) = REMOTE_STORAGE.get() {
        persist_remote_device(&device, directory)?;
    }
    if !device.product_version.is_empty() {
        return Ok(device);
    }

    // After pairing, the device moves to its authenticated RemotePairing
    // service. Ask it best-effort; the pairing itself remains valid if that
    // service takes longer to show.
    if let Ok(mut link) = open_remote_link(&mut device.pairing_file).await {
        if let Ok(Ok(mut lockdown)) =
            tokio::time::timeout(INFO_TIMEOUT, link.service::<LockdownClient>()).await
        {
            if let Ok(Ok(value)) = tokio::time::timeout(
                INFO_TIMEOUT,
                lockdown.get_value(Some("ProductVersion"), None),
            )
            .await
            {
                device.product_version = value.as_string().unwrap_or_default().to_owned();
            }
        }
    }
    if !device.product_version.is_empty() {
        remote_devices()
            .lock()
            .map_err(estr)?
            .insert(device.udid.clone(), device.clone());
        if let Some(directory) = REMOTE_STORAGE.get() {
            let _ = persist_remote_device(&device, directory);
        }
    }
    Ok(device)
}

fn update_pairing_name(generation: u64, name: &str) -> Result<(), String> {
    let mut session = pairing_session().lock().map_err(estr)?;
    if session.generation != generation {
        return Err("Apple TV pairing was cancelled".to_string());
    }
    session.phase = PairingPhase::Connecting {
        name: name.to_string(),
    };
    Ok(())
}

fn service_address(service: &ResolvedService) -> Option<SocketAddr> {
    // Prefer IPv4: the set is unordered and may hold IPv6 addresses that are
    // not routable from this Mac.
    service
        .addresses
        .iter()
        .find(|ip| matches!(ip, ScopedIp::V4(_)))
        .or_else(|| service.addresses.iter().next())
        .map(|ip| match ip {
            ScopedIp::V6(v6) => SocketAddr::V6(SocketAddrV6::new(
                *v6.addr(),
                service.port,
                0,
                v6.scope_id().index,
            )),
            ip => SocketAddr::new(ip.to_ip_addr(), service.port),
        })
}

async fn connect(address: SocketAddr) -> Result<TcpStream, String> {
    match tokio::time::timeout(CONNECT_TIMEOUT, TcpStream::connect(address)).await {
        Ok(Ok(stream)) => Ok(stream),
        Ok(Err(error)) => Err(estr(error)),
        Err(_) => Err(format!("connection to {address} timed out")),
    }
}

async fn find_remote_pairing(alt_irk: &[u8]) -> Result<SocketAddr, String> {
    if nearby::is_app_browsing() {
        return nearby::find(alt_irk).await?.ok_or_else(not_on_network);
    }
    let daemon = ServiceDaemon::new().map_err(estr)?;
    let receiver = daemon.browse(REMOTE_PAIRING_SERVICE).map_err(estr)?;
    let started = Instant::now();
    let deadline = tokio::time::Instant::now() + DISCOVERY_TIMEOUT;
    let mut found = None;
    let mut others = 0;

    loop {
        match tokio::time::timeout_at(deadline, receiver.recv_async()).await {
            Ok(Ok(ServiceEvent::ServiceResolved(service))) => {
                others += 1;
                let identifier = service.get_property_val_str("identifier");
                let auth_tag = service.get_property_val_str("authTag");
                if let (Some(identifier), Some(auth_tag)) = (identifier, auth_tag) {
                    if PeerDevice::validate_auth_tag(alt_irk, identifier, auth_tag) {
                        found = service_address(&service);
                        break;
                    }
                }
            }
            Ok(Ok(_)) => {}
            Ok(Err(error)) => {
                let _ = daemon.shutdown();
                return Err(estr(error));
            }
            Err(_) => break,
        }
    }

    let _ = daemon.stop_browse(REMOTE_PAIRING_SERVICE);
    let _ = daemon.shutdown();
    note(format!(
        "wireless look-up: {} after {} ms, {others} answer(s)",
        if found.is_some() {
            "found"
        } else {
            "NOT found"
        },
        started.elapsed().as_millis()
    ));
    found.ok_or_else(not_on_network)
}

fn not_on_network() -> String {
    "the paired device was not found on the local network".to_string()
}

struct RemoteLink {
    handle: AdapterHandle,
    rsd: RsdHandshake,
    /// Where the service list is served inside the tunnel; it is read again
    /// after a change on the device adds services.
    rsd_port: u16,
    _control: RemotePairingClient<RpPairingSocket<TcpStream>>,
}

impl RemoteLink {
    async fn service<T: IdeviceService + RsdService>(&mut self) -> Result<T, String> {
        self.rsd.connect::<T>(&mut self.handle).await.map_err(estr)
    }
}

async fn open_remote_link(pairing_file: &mut RpPairingFile) -> Result<RemoteLink, String> {
    // Every step after the TCP connect waits on the device; bound the whole
    // handshake so a stalled device cannot hang the caller forever.
    match tokio::time::timeout(LINK_TIMEOUT, open_remote_link_inner(pairing_file)).await {
        Ok(result) => result,
        Err(_) => Err("connection to the paired device timed out".to_string()),
    }
}

async fn open_remote_link_inner(pairing_file: &mut RpPairingFile) -> Result<RemoteLink, String> {
    let alt_irk = pairing_file
        .alt_irk
        .as_ref()
        .ok_or_else(|| "remote pairing record has no identity key".to_string())?;
    let address = find_remote_pairing(alt_irk).await?;
    open_link_through(pairing_file, address.port(), |port| {
        let mut target = address;
        target.set_port(port);
        connect(target)
    })
    .await
}

/// Verifies the pairing on `port` and opens the tunnel, making every
/// connection with `dial`.
async fn open_link_through<F>(
    pairing_file: &mut RpPairingFile,
    port: u16,
    dial: impl Fn(u16) -> F,
) -> Result<RemoteLink, String>
where
    F: std::future::Future<Output = Result<TcpStream, String>>,
{
    let mut control =
        RemotePairingClient::new(RpPairingSocket::new(dial(port).await?), HOST_LABEL);
    note("wireless link: connected, verifying the pairing");
    control.attempt_pair_verify().await.map_err(estr)?;
    control.validate_pairing(pairing_file).await.map_err(estr)?;
    note("wireless link: pairing accepted, opening the tunnel");

    let tunnel_port = control.create_tcp_listener().await.map_err(estr)?;
    let tunnel =
        connect_tls_psk_tunnel_native(dial(tunnel_port).await?, control.encryption_key())
            .await
            .map_err(estr)?;

    let client_ip: IpAddr = tunnel.info.client_address.parse().map_err(estr)?;
    let server_ip: IpAddr = tunnel.info.server_address.parse().map_err(estr)?;
    let mtu = tunnel.info.mtu as usize;
    let rsd_port = tunnel.info.server_rsd_port;
    let mut adapter = Adapter::new(Box::new(tunnel.into_inner()), client_ip, server_ip);
    adapter.set_mss(mtu.saturating_sub(60));
    let mut handle = adapter.to_async_handle();
    let rsd = RsdHandshake::new(handle.connect(rsd_port).await.map_err(estr)?)
        .await
        .map_err(estr)?;
    note("wireless link: tunnel ready");
    Ok(RemoteLink {
        handle,
        rsd,
        rsd_port,
        _control: control,
    })
}

fn persist_remote_device(device: &RemoteDevice, directory: &Path) -> Result<(), String> {
    std::fs::create_dir_all(directory).map_err(estr)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))
            .map_err(estr)?;
    }

    let mut record = plist::Dictionary::new();
    record.insert("UDID".into(), device.udid.clone().into());
    record.insert("Name".into(), device.name.clone().into());
    record.insert("Model".into(), device.model.clone().into());
    record.insert(
        "ProductVersion".into(),
        device.product_version.clone().into(),
    );
    record.insert(
        "PairingData".into(),
        plist::Value::Data(device.pairing_file.to_bytes()),
    );
    let path = remote_record_path(directory, &device.udid);
    // The record holds a private key: create it owner-only from the start and
    // swap it in atomically so an interrupted write cannot corrupt a pairing.
    let temp = path.with_extension("preenpairing.tmp");
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(&temp).map_err(estr)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        file.set_permissions(std::fs::Permissions::from_mode(0o600))
            .map_err(estr)?;
    }
    plist::to_writer_xml(&file, &plist::Value::Dictionary(record)).map_err(estr)?;
    file.sync_all().map_err(estr)?;
    drop(file);
    std::fs::rename(&temp, &path).map_err(estr)?;
    Ok(())
}

fn load_remote_devices(directory: &Path) -> Result<(), String> {
    std::fs::create_dir_all(directory).map_err(estr)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(directory, std::fs::Permissions::from_mode(0o700))
            .map_err(estr)?;
    }
    let entries = std::fs::read_dir(directory).map_err(estr)?;
    let mut loaded = HashMap::new();
    for entry in entries.flatten() {
        let path = entry.path();
        if path.extension().and_then(|value| value.to_str()) != Some("preenpairing") {
            continue;
        }
        let Ok(value) = plist::Value::from_file(&path) else {
            continue;
        };
        let Some(record) = value.as_dictionary() else {
            continue;
        };
        let string = |key: &str| {
            record
                .get(key)
                .and_then(|value| value.as_string())
                .map(str::to_owned)
        };
        let Some(udid) = string("UDID") else { continue };
        let Some(name) = string("Name") else { continue };
        let Some(model) = string("Model") else {
            continue;
        };
        let Some(pairing_data) = record.get("PairingData").and_then(|value| value.as_data()) else {
            continue;
        };
        let Ok(pairing_file) = RpPairingFile::from_bytes(pairing_data) else {
            continue;
        };
        loaded.insert(
            udid.clone(),
            RemoteDevice {
                udid,
                name,
                model,
                product_version: string("ProductVersion").unwrap_or_default(),
                pairing_file,
            },
        );
    }
    remote_devices().lock().map_err(estr)?.extend(loaded);
    Ok(())
}

fn remote_record_path(directory: &Path, udid: &str) -> PathBuf {
    let safe = udid
        .chars()
        .map(|character| {
            if character.is_ascii_alphanumeric() || character == '-' || character == '_' {
                character
            } else {
                '_'
            }
        })
        .collect::<String>();
    directory.join(format!("{safe}.preenpairing"))
}

/// Returns the Apple TVs with a pairing record, by name:
/// `[{"udid","name","model","productVersion"}]`, or `{"error":"..."}`. It does
/// not look for them on the network. "productVersion" is empty when the Apple
/// TV could not be asked after pairing.
#[no_mangle]
pub extern "C" fn preen_idevice_paired_apple_tvs_json() -> *mut c_char {
    ffi_guard(|| match remote_devices().lock() {
        Ok(devices) => paired_apple_tvs(devices.values()),
        Err(error) => err_json(&error.to_string()),
    })
}

fn paired_apple_tvs<'a>(devices: impl Iterator<Item = &'a RemoteDevice>) -> String {
    let mut tvs = devices
        .filter(|device| device.model.starts_with("AppleTV"))
        .collect::<Vec<_>>();
    tvs.sort_by_key(|device| device.name.to_lowercase());
    let items = tvs
        .iter()
        .map(|device| {
            format!(
                "{{\"udid\":{},\"name\":{},\"model\":{},\"productVersion\":{}}}",
                json_str(&device.udid),
                json_str(&device.name),
                json_str(&device.model),
                json_str(&device.product_version)
            )
        })
        .collect::<Vec<_>>();
    format!("[{}]", items.join(","))
}

/// Deletes the pairing record of the device with `udid`, here only: the device
/// keeps this computer or phone in its own list. Returns `{"ok":true}`, also
/// without a record, or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_forget_remote_device(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| {
        let result = forget_remote_device(&udid, REMOTE_STORAGE.get().map(PathBuf::as_path));
        match result {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(error) => err_json(&error),
        }
    })
}

fn forget_remote_device(udid: &str, directory: Option<&Path>) -> Result<(), String> {
    // The file first: one that stays would bring the record back.
    if let Some(directory) = directory {
        match std::fs::remove_file(remote_record_path(directory, udid)) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => return Err(estr(error)),
            _ => {}
        }
    }
    remote_devices().lock().map_err(estr)?.remove(udid);
    Ok(())
}

/// Installs the signed .ipa at `ipa_path` onto the device with `udid`.
/// Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_install(
    udid: *const c_char,
    ipa_path: *const c_char,
) -> *mut c_char {
    let udid = from_c(udid);
    let path = from_c(ipa_path);
    ffi_guard(|| {
        note(format!("install: starting on {}", short(&udid)));
        match block_on(|| install(udid, path)) {
            Ok(()) => {
                note("install: done");
                "{\"ok\":true}".to_string()
            }
            Err(e) => {
                note(format!("install: FAILED: {e}"));
                err_json(&e)
            }
        }
    })
}

/// Enables Wi-Fi (network) visibility for the device with `udid`, so it shows
/// up over the network after being unplugged. Requires a USB-trusted device.
#[no_mangle]
pub extern "C" fn preen_idevice_enable_wifi(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| match block_on(|| enable_wifi(udid)) {
        Ok(()) => "{\"ok\":true}".to_string(),
        Err(e) => err_json(&e),
    })
}

async fn enable_wifi(udid: String) -> Result<(), String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let dev = usbmuxd.get_device(&udid).await.map_err(estr)?;
    let provider = dev.to_provider(UsbmuxdAddr::default(), "preen");

    let mut lockdown = LockdownClient::connect(&provider).await.map_err(estr)?;
    let pairing = provider.get_pairing_file().await.map_err(estr)?;
    lockdown.start_session(&pairing).await.map_err(estr)?;
    lockdown
        .set_value(
            "EnableWifiConnections",
            true.into(),
            Some("com.apple.mobile.wireless_lockdown"),
        )
        .await
        .map_err(estr)?;
    Ok(())
}

/// Uninstalls the app with `bundle_id` from the device with `udid`.
#[no_mangle]
pub extern "C" fn preen_idevice_uninstall(
    udid: *const c_char,
    bundle_id: *const c_char,
) -> *mut c_char {
    let udid = from_c(udid);
    let bundle_id = from_c(bundle_id);
    ffi_guard(|| match block_on(|| uninstall(udid, bundle_id)) {
        Ok(()) => "{\"ok\":true}".to_string(),
        Err(e) => err_json(&e),
    })
}

async fn uninstall(udid: String, bundle_id: String) -> Result<(), String> {
    let remote = remote_device(&udid)?;
    if let Some(mut device) = remote {
        let mut link = open_remote_link(&mut device.pairing_file).await?;
        let mut inst = link.service::<InstallationProxyClient>().await?;
        return inst.uninstall(bundle_id, None).await.map_err(estr);
    }

    let provider = lockdown_provider(&udid).await?;
    let mut inst = InstallationProxyClient::connect(&*provider)
        .await
        .map_err(estr)?;
    inst.uninstall(bundle_id, None)
        .await
        .map_err(|error| wifi_error(&udid, error))?;
    Ok(())
}

/// Lists the provisioning profiles on the paired Apple TV with `udid`, in the
/// format of `preen_local_profiles_json` without "route".
#[no_mangle]
pub extern "C" fn preen_idevice_profiles_json(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| match block_on(|| profiles(udid)) {
        Ok(reply) => reply.to_string(),
        Err(e) => err_json(&e),
    })
}

async fn profiles(udid: String) -> Result<serde_json::Value, String> {
    // The services end with the link.
    let (_link, mut agent) = profile_service(&udid).await?;
    local::list_profiles(&mut agent).await
}

/// Installs the provisioning profile at `path` on the paired Apple TV with
/// `udid`. The ones it has stay.
#[no_mangle]
pub extern "C" fn preen_idevice_install_profile(
    udid: *const c_char,
    path: *const c_char,
) -> *mut c_char {
    let udid = from_c(udid);
    let path = from_c(path);
    ffi_guard(|| match block_on(|| install_profile(udid, path)) {
        Ok(()) => "{\"ok\":true}".to_string(),
        Err(e) => err_json(&e),
    })
}

async fn install_profile(udid: String, path: String) -> Result<(), String> {
    let bytes = local::profile_file(&path)?;
    let (_link, mut agent) = profile_service(&udid).await?;
    local::add_profile(&mut agent, bytes).await?;
    note(format!("{}: provisioning profile installed", short(&udid)));
    Ok(())
}

async fn profile_service(udid: &str) -> Result<(RemoteLink, MisagentClient), String> {
    let mut device =
        remote_device(udid)?.ok_or_else(|| "the device has no wireless pairing".to_string())?;
    let mut link = open_remote_link(&mut device.pairing_file).await?;
    match tokio::time::timeout(LINK_TIMEOUT, link.service::<MisagentClient>()).await {
        // Named, so that the phone app can tell a missing service apart.
        Ok(agent) => Ok((link, agent.map_err(|error| format!("misagent: {error}"))?)),
        Err(_) => Err("opening the profile service timed out".to_string()),
    }
}

/// Returns a JSON array of the user-installed apps on the device with `udid`
/// (USB and Wi-Fi devices through usbmuxd, paired Apple TVs through the
/// RemotePairing tunnel): `[{"bundleId","name","version","build",
/// "sideloaded","debuggable","teamId","appId"}]`, sorted by name, or
/// `{"error":"..."}`. "appId" is the signed `application-identifier`.
#[no_mangle]
pub extern "C" fn preen_idevice_installed_apps_json(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| match block_on(|| installed_apps(udid)) {
        Ok(apps) => installed_apps_json(&apps),
        Err(e) => err_json(&e),
    })
}

/// Attributes asked of installation_proxy. Without a list it returns every
/// Info.plist key of every app, which is slow on a device with many apps.
const APP_ATTRIBUTES: &[&str] = &[
    "CFBundleIdentifier",
    "CFBundleDisplayName",
    "CFBundleName",
    "CFBundleShortVersionString",
    "CFBundleVersion",
    "SignerIdentity",
    "ProfileValidated",
    "ApplicationDSID",
    "Entitlements",
    "CFBundleURLTypes",
];

#[derive(Debug, PartialEq)]
struct InstalledApp {
    bundle_id: String,
    name: String,
    version: String,
    build: String,
    /// Installed with a provisioning profile (development, ad hoc, enterprise
    /// or free account) rather than from the App Store or TestFlight.
    sideloaded: bool,
    /// Signed with `get-task-allow` (a development profile): only these apps
    /// accept a debugger, and so only these can be opened with JIT.
    debuggable: bool,
    team_id: Option<String>,
    /// The signed `application-identifier`. iOS lets another copy replace this
    /// one only when it is signed with the same value.
    app_id: Option<String>,
    /// The URL schemes that open the app.
    url_schemes: Vec<String>,
}

async fn installed_apps(udid: String) -> Result<Vec<InstalledApp>, String> {
    let remote = remote_device(&udid)?;
    let values = if let Some(mut device) = remote {
        let mut link = open_remote_link(&mut device.pairing_file).await?;
        let mut inst = link.service::<InstallationProxyClient>().await?;
        match tokio::time::timeout(LIST_APPS_TIMEOUT, inst.browse(Some(browse_options()))).await {
            Ok(result) => result.map_err(estr)?,
            Err(_) => return Err("listing the apps on the device timed out".to_string()),
        }
    } else {
        match tokio::time::timeout(LIST_APPS_TIMEOUT, browse_usbmuxd(&udid)).await {
            Ok(result) => result?,
            Err(_) => return Err("listing the apps on the device timed out".to_string()),
        }
    };
    let mut apps = values
        .iter()
        .filter_map(|value| value.as_dictionary())
        .filter_map(installed_app)
        .collect::<Vec<_>>();
    apps.sort_by_key(|item| item.name.to_lowercase());
    Ok(apps)
}

async fn browse_usbmuxd(udid: &str) -> Result<Vec<plist::Value>, String> {
    let provider = lockdown_provider(udid).await?;
    let mut inst = InstallationProxyClient::connect(&*provider)
        .await
        .map_err(estr)?;
    inst.browse(Some(browse_options()))
        .await
        .map_err(|error| wifi_error(udid, error))
}

fn browse_options() -> plist::Value {
    let mut options = plist::Dictionary::new();
    options.insert("ApplicationType".into(), "User".into());
    options.insert(
        "ReturnAttributes".into(),
        plist::Value::Array(APP_ATTRIBUTES.iter().map(|key| (*key).into()).collect()),
    );
    plist::Value::Dictionary(options)
}

/// Reads one Browse entry. Whether an app was sideloaded is not reported
/// directly, so it is inferred: a validated provisioning profile, a
/// development or distribution signer, or `get-task-allow` mean a profile
/// install; an App Store or TestFlight install carries the buyer's DSID and
/// Apple's own signer. Apps with neither (for example installed by tools that
/// skip profiles) count as sideloaded, so they are never hidden.
fn installed_app(info: &plist::Dictionary) -> Option<InstalledApp> {
    let string = |key: &str| {
        info.get(key)
            .and_then(|value| value.as_string())
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    };
    let bundle_id = string("CFBundleIdentifier")?;
    let name = string("CFBundleDisplayName")
        .or_else(|| string("CFBundleName"))
        .unwrap_or_else(|| bundle_id.clone());
    let entitlements = info
        .get("Entitlements")
        .and_then(|value| value.as_dictionary());
    let signer = string("SignerIdentity").unwrap_or_default();

    let profile_validated = info
        .get("ProfileValidated")
        .and_then(|value| value.as_boolean())
        .unwrap_or(false);
    let developer_signer = [
        "Apple Development",
        "iPhone Developer",
        "Apple Distribution",
        "iPhone Distribution",
    ]
    .iter()
    .any(|prefix| signer.starts_with(prefix));
    let debuggable = entitlements
        .and_then(|e| e.get("get-task-allow"))
        .and_then(|value| value.as_boolean())
        .unwrap_or(false);
    let store_install = info.contains_key("ApplicationDSID")
        || signer.starts_with("Apple iPhone OS Application Signing");
    let sideloaded = profile_validated || developer_signer || debuggable || !store_install;

    let app_id = entitlements
        .and_then(|e| e.get("application-identifier"))
        .and_then(|value| value.as_string())
        .filter(|id| !id.is_empty())
        .map(str::to_owned);
    let team_id = entitlements.and_then(|e| {
        e.get("com.apple.developer.team-identifier")
            .and_then(|value| value.as_string())
            .map(str::to_owned)
            .or_else(|| {
                e.get("application-identifier")
                    .and_then(|value| value.as_string())
                    .and_then(|id| id.split_once('.'))
                    .map(|(team, _)| team.to_owned())
            })
            .filter(|team| !team.is_empty())
    });

    let url_schemes = info
        .get("CFBundleURLTypes")
        .and_then(|value| value.as_array())
        .into_iter()
        .flatten()
        .filter_map(|kind| kind.as_dictionary()?.get("CFBundleURLSchemes")?.as_array())
        .flatten()
        .filter_map(|scheme| scheme.as_string().map(str::to_owned))
        .collect();

    Some(InstalledApp {
        bundle_id,
        name,
        version: string("CFBundleShortVersionString").unwrap_or_default(),
        build: string("CFBundleVersion").unwrap_or_default(),
        sideloaded,
        debuggable,
        team_id,
        app_id,
        url_schemes,
    })
}

fn installed_apps_json(apps: &[InstalledApp]) -> String {
    let items = apps
        .iter()
        .map(|app| {
            format!(
                "{{\"bundleId\":{},\"name\":{},\"version\":{},\"build\":{},\"sideloaded\":{},\"debuggable\":{},\"teamId\":{},\"appId\":{},\"urlSchemes\":[{}]}}",
                json_str(&app.bundle_id),
                json_str(&app.name),
                json_str(&app.version),
                json_str(&app.build),
                app.sideloaded,
                app.debuggable,
                app.team_id
                    .as_deref()
                    .map(json_str)
                    .unwrap_or_else(|| "null".to_string()),
                app.app_id
                    .as_deref()
                    .map(json_str)
                    .unwrap_or_else(|| "null".to_string()),
                app.url_schemes
                    .iter()
                    .map(|scheme| json_str(scheme))
                    .collect::<Vec<_>>()
                    .join(","),
            )
        })
        .collect::<Vec<_>>();
    format!("[{}]", items.join(","))
}

async fn list_devices() -> Result<String, String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let devices = usbmuxd.get_devices().await.map_err(estr)?;

    let mut items: Vec<String> = Vec::new();
    wifi::note_usbmuxd_devices(&devices.iter().map(|d| d.udid.clone()).collect::<Vec<_>>());
    let remote = remote_devices()
        .lock()
        .map_err(estr)?
        .values()
        .cloned()
        .collect::<Vec<_>>();
    // A device with a RemotePairing record is listed once, from that record.
    for device in wifi::devices()
        .into_iter()
        .filter(|device| !remote.iter().any(|paired| paired.udid == device.udid))
    {
        items.push(format!(
            "{{\"udid\":{},\"connection\":\"network\",\"connected\":true,\"needsPairing\":{},\"name\":{},\"productType\":{},\"productVersion\":{}}}",
            json_str(&device.udid),
            pairing::wifi_needs_pairing(&device.product_version),
            json_str(&device.name),
            json_str(&device.product_type),
            json_str(&device.product_version),
        ));
    }
    for dev in devices {
        let connection = match &dev.connection_type {
            Connection::Usb => "usb",
            Connection::Network(_) => "network",
            Connection::Unknown(_) => "unknown",
        };
        let provider = dev.to_provider(UsbmuxdAddr::default(), "preen");
        // A sleeping Wi-Fi device can stall lockdown; keep the listing responsive.
        let (name, product_type, product_version) =
            tokio::time::timeout(INFO_TIMEOUT, device_info(&provider))
                .await
                .unwrap_or((None, None, None));
        items.push(format!(
            "{{\"udid\":{},\"connection\":{},\"connected\":true,\"name\":{},\"productType\":{},\"productVersion\":{}}}",
            json_str(&dev.udid),
            json_str(connection),
            json_str(&name.unwrap_or_else(|| dev.udid.clone())),
            json_str(&product_type.unwrap_or_default()),
            json_str(&product_version.unwrap_or_default()),
        ));
    }
    if !remote.is_empty() {
        start_presence_monitor();
    }
    for device in remote
        .into_iter()
        .filter(|device| !wifi::listed_by_usbmuxd(&device.udid))
    {
        items.push(format!(
            "{{\"udid\":{},\"connection\":\"network\",\"connected\":{},\"name\":{},\"productType\":{},\"productVersion\":{}}}",
            json_str(&device.udid),
            is_present(&device.udid),
            json_str(&device.name),
            json_str(&device.model),
            json_str(&device.product_version),
        ));
    }
    Ok(format!("[{}]", items.join(",")))
}

/// Best-effort lockdown query for display fields. Requires the device to be
/// paired/trusted; any failure is non-fatal and yields `None`.
async fn device_info<P: IdeviceProvider>(
    provider: &P,
) -> (Option<String>, Option<String>, Option<String>) {
    let mut lockdown = match LockdownClient::connect(provider).await {
        Ok(client) => client,
        Err(_) => return (None, None, None),
    };
    // `get_value` yields a plist::Value; `.as_string()` resolves via method lookup.
    let name = lockdown
        .get_value(Some("DeviceName"), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(str::to_owned));
    let product_type = lockdown
        .get_value(Some("ProductType"), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(str::to_owned));
    let product_version = lockdown
        .get_value(Some("ProductVersion"), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(str::to_owned));
    (name, product_type, product_version)
}

async fn install(udid: String, ipa_path: String) -> Result<(), String> {
    let remote = remote_device(&udid)?;
    if let Some(mut device) = remote {
        return install_remote(&mut device.pairing_file, &ipa_path).await;
    }

    let provider = lockdown_provider(&udid).await?;

    let bytes = std::fs::read(&ipa_path).map_err(estr)?;
    let file_name = std::path::Path::new(&ipa_path)
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("app.ipa")
        .to_string();
    let remote = format!("PublicStaging/{file_name}");

    // Upload the IPA into the device's public staging area over AFC. The file
    // descriptor must be closed explicitly so AFC commits the upload — dropping
    // it leaves the staged file incomplete and installd rejects it.
    note(format!("install: uploading {} bytes", bytes.len()));
    let mut afc = AfcClient::connect(&*provider).await.map_err(estr)?;
    let _ = afc.mk_dir("PublicStaging").await; // ignore "already exists"
    let mut fd = afc
        .open(&remote, AfcFopenMode::WrOnly)
        .await
        .map_err(|error| wifi_error(&udid, error))?;
    fd.write_entire(&bytes).await.map_err(estr)?;
    fd.close().await.map_err(estr)?;

    // Ask installd to install the staged package.
    note("install: uploaded, asking the device to install");
    let mut inst = InstallationProxyClient::connect(&*provider)
        .await
        .map_err(estr)?;
    inst.install_with_callback(remote, None, |(_progress, _state): (u64, ())| async {}, ())
        .await
        .map_err(estr)?;
    Ok(())
}

async fn install_remote(pairing_file: &mut RpPairingFile, ipa_path: &str) -> Result<(), String> {
    let bytes = std::fs::read(ipa_path).map_err(estr)?;
    let file_name = Path::new(ipa_path)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("app.ipa");
    let remote = format!("PublicStaging/{file_name}");
    let mut link = open_remote_link(pairing_file).await?;

    note(format!("install: uploading {} bytes", bytes.len()));
    let mut afc = link.service::<AfcClient>().await?;
    let _ = afc.mk_dir("PublicStaging").await;
    let mut fd = afc
        .open(&remote, AfcFopenMode::WrOnly)
        .await
        .map_err(estr)?;
    fd.write_entire(&bytes).await.map_err(estr)?;
    fd.close().await.map_err(estr)?;

    note("install: uploaded, asking the device to install");
    let mut inst = link.service::<InstallationProxyClient>().await?;
    inst.install_with_callback(remote, None, |(_progress, _state): (u64, ())| async {}, ())
        .await
        .map_err(estr)
}

/// The RemotePairing record to reach `udid` with, if that is how to reach it:
/// a device usbmuxd lists right now (a cable, mostly) is used through usbmuxd
/// even when it also has a record.
fn remote_device(udid: &str) -> Result<Option<RemoteDevice>, String> {
    if wifi::listed_by_usbmuxd(udid) {
        note(format!("route to {}: usbmuxd (last listing)", short(udid)));
        return Ok(None);
    }
    let device = remote_devices().lock().map_err(estr)?.get(udid).cloned();
    note(format!(
        "route to {}: {}",
        short(udid),
        if device.is_some() {
            "wireless pairing"
        } else {
            "lockdown over Wi-Fi"
        }
    ));
    Ok(device)
}

/// How to reach an iPhone or iPad: through usbmuxd (USB, or Wi-Fi where
/// usbmuxd still lists it), or else directly over Wi-Fi (see `wifi`).
async fn lockdown_provider(udid: &str) -> Result<Box<dyn IdeviceProvider>, String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    match usbmuxd.get_device(udid).await {
        Ok(dev) => {
            note(format!(
                "usbmuxd has {}: {:?}",
                short(udid),
                dev.connection_type
            ));
            Ok(Box::new(dev.to_provider(UsbmuxdAddr::default(), "preen")))
        }
        Err(error) => {
            let device = wifi::device(udid);
            note(format!(
                "usbmuxd does not have {}: {error}; seen on Wi-Fi: {}",
                short(udid),
                device.is_some()
            ));
            match device {
                Some(device) => Ok(Box::new(device.provider())),
                None => Err(estr(error)),
            }
        }
    }
}

/// The message for a failed request to a device: one that is only reached
/// over Wi-Fi with its lockdown record refuses these requests on newer
/// systems, and the way out is to pair it.
fn wifi_error<E: std::fmt::Display>(udid: &str, error: E) -> String {
    let unpaired = !wifi::listed_by_usbmuxd(udid)
        && wifi::device(udid).is_some_and(|d| pairing::wifi_needs_pairing(&d.product_version));
    if unpaired {
        format!(
            "this device has to be paired with Preen before it can be used over Wi-Fi: pair it in Preen's Devices page ({error})"
        )
    } else {
        estr(error)
    }
}

fn estr<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn pairing_pin_requires_exactly_six_ascii_digits() {
        assert!(is_valid_pairing_pin("012345"));
        assert!(!is_valid_pairing_pin("12345"));
        assert!(!is_valid_pairing_pin("1234567"));
        assert!(!is_valid_pairing_pin("１２３４５６"));
        assert!(!is_valid_pairing_pin("12345a"));
    }

    #[test]
    fn pairing_record_name_cannot_escape_storage_directory() {
        let directory = Path::new("/tmp/preen-pairing-test");
        assert_eq!(
            remote_record_path(directory, "../../tv:living-room"),
            directory.join("______tv_living-room.preenpairing")
        );
    }

    #[test]
    fn every_pairing_has_an_identifier_of_its_own() {
        assert_ne!(new_identity().identifier(), new_identity().identifier());
    }

    fn remote(udid: &str, name: &str, model: &str) -> RemoteDevice {
        RemoteDevice {
            udid: udid.into(),
            name: name.into(),
            model: model.into(),
            product_version: "18.2".into(),
            pairing_file: RpPairingFile::generate(HOST_LABEL),
        }
    }

    #[test]
    fn lists_paired_apple_tvs_only() {
        let devices = [
            remote("2", "salon", "AppleTV14,1"),
            remote("3", "Headset", "RealityDevice14,1"),
            remote("1", "Bedroom", "AppleTV11,1"),
        ];
        let list: serde_json::Value =
            serde_json::from_str(&paired_apple_tvs(devices.iter())).unwrap();
        let ids = list.as_array().unwrap().iter().map(|tv| &tv["udid"]);
        assert_eq!(ids.collect::<Vec<_>>(), ["1", "2"]);
        assert_eq!(list[0]["productVersion"], "18.2");
    }

    #[test]
    fn a_forgotten_device_does_not_come_back() {
        let directory =
            std::env::temp_dir().join(format!("preen-forget-test-{}", std::process::id()));
        let device = remote("forget-test", "Salon", "AppleTV14,1");
        persist_remote_device(&device, &directory).unwrap();
        load_remote_devices(&directory).unwrap();
        let is_known = || remote_devices().lock().unwrap().contains_key("forget-test");
        assert!(is_known());
        forget_remote_device("forget-test", Some(&directory)).unwrap();
        // Also when there is nothing left to forget.
        forget_remote_device("forget-test", Some(&directory)).unwrap();
        load_remote_devices(&directory).unwrap();
        assert!(!is_known());
        std::fs::remove_dir_all(&directory).unwrap();
    }

    #[test]
    fn only_profiles_go_to_a_paired_device() {
        let file = std::env::temp_dir().join(format!("preen-profile-test-{}", std::process::id()));
        std::fs::write(&file, "text").unwrap();
        let path = file.to_string_lossy().to_string();
        let refused = block_on(|| install_profile("nobody".to_string(), path));
        assert_eq!(
            refused.unwrap_err(),
            "the file is not a provisioning profile"
        );
        std::fs::remove_file(&file).unwrap();
        let unpaired = block_on(|| profiles("nobody".to_string()));
        assert_eq!(unpaired.unwrap_err(), "the device has no wireless pairing");
    }

    fn app_info(entries: &[(&str, plist::Value)]) -> plist::Dictionary {
        let mut info = plist::Dictionary::new();
        for (key, value) in entries {
            info.insert((*key).into(), value.clone());
        }
        info
    }

    #[test]
    fn store_apps_are_not_sideloaded() {
        let info = app_info(&[
            ("CFBundleIdentifier", "com.example.store".into()),
            ("CFBundleDisplayName", "Store".into()),
            ("ApplicationDSID", plist::Value::Integer(12345.into())),
            (
                "SignerIdentity",
                "Apple iPhone OS Application Signing".into(),
            ),
        ]);
        let app = installed_app(&info).unwrap();
        assert!(!app.sideloaded);
        assert_eq!(app.name, "Store");
    }

    #[test]
    fn profile_installs_are_sideloaded_with_their_team() {
        let mut entitlements = plist::Dictionary::new();
        entitlements.insert(
            "application-identifier".into(),
            "A1B2C3D4E5.com.example.app.A1B2C3D4E5".into(),
        );
        entitlements.insert("get-task-allow".into(), true.into());
        let mut kind = plist::Dictionary::new();
        kind.insert(
            "CFBundleURLSchemes".into(),
            plist::Value::Array(vec!["app".into(), "app-two".into()]),
        );
        // A type without schemes, as some apps have, is skipped.
        let kinds = vec![
            plist::Value::Dictionary(plist::Dictionary::new()),
            plist::Value::Dictionary(kind),
        ];
        let info = app_info(&[
            ("CFBundleIdentifier", "com.example.app.A1B2C3D4E5".into()),
            ("CFBundleURLTypes", plist::Value::Array(kinds)),
            ("CFBundleName", "App".into()),
            ("CFBundleShortVersionString", "1.2".into()),
            ("ProfileValidated", true.into()),
            ("Entitlements", plist::Value::Dictionary(entitlements)),
        ]);
        let app = installed_app(&info).unwrap();
        assert!(app.sideloaded);
        assert_eq!(app.team_id.as_deref(), Some("A1B2C3D4E5"));
        assert_eq!(app.version, "1.2");
        assert_eq!(
            installed_apps_json(&[app]),
            "[{\"bundleId\":\"com.example.app.A1B2C3D4E5\",\"name\":\"App\",\"version\":\"1.2\",\"build\":\"\",\"sideloaded\":true,\"debuggable\":true,\"teamId\":\"A1B2C3D4E5\",\"appId\":\"A1B2C3D4E5.com.example.app.A1B2C3D4E5\",\"urlSchemes\":[\"app\",\"app-two\"]}]"
        );
    }

    #[test]
    fn apps_without_a_bundle_id_are_skipped() {
        assert_eq!(
            installed_app(&app_info(&[("CFBundleName", "X".into())])),
            None
        );
    }

    #[test]
    fn json_fields_are_safely_escaped() {
        assert_eq!(json_str("Salon \"TV\"\n"), "\"Salon \\\"TV\\\"\\n\"");
    }
}
