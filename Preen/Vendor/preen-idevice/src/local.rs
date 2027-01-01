// SPDX-License-Identifier: GPL-3.0-or-later
//! The phone the app itself runs on.
//!
//! Inside an iPhone app there is no usbmuxd, but the phone's own lockdownd
//! listens on port 62078 of every network interface. With a classic Lockdown
//! pairing record, made once on a computer, the app opens a session with it
//! and installs apps and provisioning profiles on its own phone.
//!
//! Which way in is open depends on the iOS version and the network, so there
//! are three transports (see `Transport`), and on each of them a service is
//! reached either the classic way, started by lockdownd, or inside the tunnel
//! that the CoreDeviceProxy service offers. `preen_local_check_json` tries
//! everything and reports it; the other calls use the first route on which the
//! service they need really answers, and remember it.

use std::cell::Cell;
use std::collections::HashMap;
use std::ffi::CStr;
use std::future::Future;
use std::io;
use std::net::{Ipv4Addr, SocketAddr, SocketAddrV6};
use std::num::NonZeroU32;
use std::os::raw::c_char;
use std::path::Path;
use std::pin::Pin;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use idevice::{
    afc::{opcode::AfcFopenMode, AfcClient},
    core_device_proxy::CoreDeviceProxy,
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    misagent::MisagentClient,
    pairing_file::PairingFile,
    provider::IdeviceProvider,
    remote_pairing::RpPairingFile,
    rsd::RsdHandshake,
    tcp::handle::AdapterHandle,
    Idevice, IdeviceError, IdeviceService, RsdService,
};
use serde_json::{json, Value};
use socket2::{Domain, Protocol, Socket, Type};
use tokio::io::AsyncReadExt;
use tokio::net::{TcpSocket, TcpStream};

use crate::{
    block_on, browse_options, err_json, estr, ffi_guard, from_c, installed_app,
    installed_apps_json, open_link_through, trace::note, RemoteLink, HOST_LABEL, LIST_APPS_TIMEOUT,
};

/// Where a loopback VPN app hands connections back to the phone.
const VPN_ADDRESS: Ipv4Addr = Ipv4Addr::new(10, 7, 0, 1);
/// How long one step of reaching a service may take. Everything happens inside
/// the phone, so an answer that takes longer is not coming.
const STAGE_TIMEOUT: Duration = Duration::from_secs(6);
const PROFILE_TIMEOUT: Duration = Duration::from_secs(30);
/// For one part of an upload, not the whole.
const UPLOAD_TIMEOUT: Duration = Duration::from_secs(60);
const INSTALL_TIMEOUT: Duration = Duration::from_secs(600);
/// Without a report for this long, iOS waits for the calling app to quit.
const HANDOVER_QUIET: Duration = Duration::from_secs(3);
/// It may also wait without having reported anything. A package it refuses is
/// refused sooner than this.
const HANDOVER_SILENCE: Duration = Duration::from_secs(10);
const HANDOVER_POLL: Duration = Duration::from_millis(250);
const UNINSTALL_TIMEOUT: Duration = Duration::from_secs(120);
const UPLOAD_PART: usize = 1024 * 1024;

static RECORD: Mutex<Option<PairingFile>> = Mutex::new(None);
/// The route each service last answered on.
static ROUTES: OnceLock<Mutex<HashMap<&'static str, Route>>> = OnceLock::new();

fn routes() -> &'static Mutex<HashMap<&'static str, Route>> {
    ROUTES.get_or_init(|| Mutex::new(HashMap::new()))
}

// --- Interfaces -------------------------------------------------------------

/// One IPv4 address of a network interface.
#[derive(Clone, Debug, PartialEq)]
struct Interface {
    name: String,
    address: Ipv4Addr,
    netmask: Ipv4Addr,
    up: bool,
    loopback: bool,
    point_to_point: bool,
}

impl Interface {
    /// Whether lockdownd may be reachable at this address: Wi-Fi, Personal
    /// Hotspot and the like, but not mobile data or a VPN.
    fn is_candidate(&self) -> bool {
        self.up && !self.loopback && !self.point_to_point
    }
}

fn interfaces() -> io::Result<Vec<Interface>> {
    let mut list = std::ptr::null_mut();
    if unsafe { libc::getifaddrs(&mut list) } != 0 {
        return Err(io::Error::last_os_error());
    }
    let mut found = Vec::new();
    let mut next = list;
    // Every entry stays valid until the list is freed below.
    while let Some(entry) = unsafe { next.as_ref() } {
        next = entry.ifa_next;
        let Some(address) = (unsafe { ipv4(entry.ifa_addr) }) else {
            continue;
        };
        let has = |flag: libc::c_int| entry.ifa_flags & flag as libc::c_uint != 0;
        found.push(Interface {
            name: unsafe { CStr::from_ptr(entry.ifa_name) }
                .to_string_lossy()
                .into_owned(),
            address,
            netmask: unsafe { ipv4(entry.ifa_netmask) }.unwrap_or(Ipv4Addr::UNSPECIFIED),
            up: has(libc::IFF_UP),
            loopback: has(libc::IFF_LOOPBACK),
            point_to_point: has(libc::IFF_POINTOPOINT),
        });
    }
    unsafe { libc::freeifaddrs(list) };
    Ok(found)
}

/// Reads an IPv4 socket address; `None` for other families.
///
/// # Safety
/// `address` must be null or point to a valid socket address.
unsafe fn ipv4(address: *const libc::sockaddr) -> Option<Ipv4Addr> {
    if address.is_null() || i32::from(unsafe { (*address).sa_family }) != libc::AF_INET {
        return None;
    }
    let address = unsafe { address.cast::<libc::sockaddr_in>().read_unaligned() };
    Some(Ipv4Addr::from(u32::from_be(address.sin_addr.s_addr)))
}

fn loopback_index() -> Option<NonZeroU32> {
    NonZeroU32::new(unsafe { libc::if_nametoindex(c"lo0".as_ptr()) })
}

// --- Transports -------------------------------------------------------------

/// A way to open TCP connections to the phone's own services.
#[derive(Clone, Debug, PartialEq)]
enum Transport {
    /// Plain TCP to the phone's own address on `interface`.
    Direct {
        interface: String,
        address: Ipv4Addr,
    },
    /// The same address, but written as IPv6 and tied to the loopback
    /// interface, with that address as the source too. The connection then
    /// stays inside the phone whatever the routing table says.
    Scoped {
        interface: String,
        address: Ipv4Addr,
        loopback: NonZeroU32,
    },
    /// Plain TCP to the address a loopback VPN app answers on.
    Vpn,
}

impl Transport {
    fn name(&self) -> &'static str {
        match self {
            Self::Direct { .. } => "direct",
            Self::Scoped { .. } => "scoped",
            Self::Vpn => "vpn",
        }
    }

    fn source(&self) -> String {
        match self {
            Self::Direct { interface, address }
            | Self::Scoped {
                interface, address, ..
            } => format!("{interface} {address}"),
            Self::Vpn => VPN_ADDRESS.to_string(),
        }
    }

    async fn connect(&self, port: u16) -> io::Result<TcpStream> {
        let stream = match self {
            Self::Direct { address, .. } => TcpStream::connect((*address, port)).await?,
            Self::Vpn => TcpStream::connect((VPN_ADDRESS, port)).await?,
            Self::Scoped {
                address, loopback, ..
            } => {
                scoped_socket(*address, *loopback)?
                    .connect(mapped(*address, port))
                    .await?
            }
        };
        let _ = stream.set_nodelay(true);
        Ok(stream)
    }
}

/// `address` as an IPv4-mapped IPv6 address (`::ffff:a.b.c.d`).
fn mapped(address: Ipv4Addr, port: u16) -> SocketAddr {
    SocketAddrV6::new(address.to_ipv6_mapped(), port, 0, 0).into()
}

/// An IPv6 socket that also speaks IPv4, tied to the interface with the index
/// `loopback` and bound to `source`.
fn scoped_socket(source: Ipv4Addr, loopback: NonZeroU32) -> io::Result<TcpSocket> {
    let socket = Socket::new(Domain::IPV6, Type::STREAM, Some(Protocol::TCP))?;
    socket.set_only_v6(false)?;
    socket.bind_device_by_index_v6(Some(loopback))?;
    socket.bind(&mapped(source, 0).into())?;
    socket.set_nonblocking(true)?;
    Ok(TcpSocket::from_std_stream(socket.into()))
}

/// Every transport worth trying with these interfaces, the simplest first.
fn transports(interfaces: &[Interface], loopback: Option<NonZeroU32>) -> Vec<Transport> {
    let mut candidates = interfaces
        .iter()
        .filter(|interface| interface.is_candidate())
        .collect::<Vec<_>>();
    // Wi-Fi first, then Personal Hotspot, then whatever else there is.
    candidates.sort_by_key(|interface| match interface.name.as_str() {
        "en0" => 0,
        name if name.starts_with("bridge") => 1,
        _ => 2,
    });
    let direct = candidates.iter().map(|interface| Transport::Direct {
        interface: interface.name.clone(),
        address: interface.address,
    });
    let scoped = candidates.iter().filter_map(|interface| {
        Some(Transport::Scoped {
            interface: interface.name.clone(),
            address: interface.address,
            loopback: loopback?,
        })
    });
    direct.chain(scoped).chain([Transport::Vpn]).collect()
}

fn current_transports() -> Result<Vec<Transport>, String> {
    Ok(transports(&interfaces().map_err(estr)?, loopback_index()))
}

/// Opens lockdown and every service it starts over one transport.
#[derive(Clone)]
struct LocalProvider {
    transport: Transport,
    record: PairingFile,
}

/// Leaves out the pairing record: it holds private keys.
impl std::fmt::Debug for LocalProvider {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("LocalProvider")
            .field("transport", &self.transport)
            .finish_non_exhaustive()
    }
}

impl IdeviceProvider for LocalProvider {
    fn connect(
        &self,
        port: u16,
    ) -> Pin<Box<dyn Future<Output = Result<Idevice, IdeviceError>> + Send>> {
        let transport = self.transport.clone();
        Box::pin(async move {
            let stream = transport.connect(port).await?;
            Ok(Idevice::new(Box::new(stream), HOST_LABEL))
        })
    }

    fn label(&self) -> &str {
        HOST_LABEL
    }

    fn get_pairing_file(
        &self,
    ) -> Pin<Box<dyn Future<Output = Result<PairingFile, IdeviceError>> + Send>> {
        let record = self.record.clone();
        Box::pin(async move { Ok(record) })
    }
}

// --- Services ---------------------------------------------------------------

/// A service that is only trusted once it answered a harmless request: newer
/// systems start a service and then hang up as soon as it is spoken to.
trait LocalService: IdeviceService + RsdService {
    /// The name in reports; `TUNNEL_NAME` is the one for the tunnel.
    const NAME: &'static str;
    const TUNNEL_NAME: &'static str;

    /// Makes the request and says what came back.
    async fn probe(&mut self) -> Result<String, IdeviceError>;
}

impl LocalService for InstallationProxyClient {
    const NAME: &'static str = "installation_proxy";
    const TUNNEL_NAME: &'static str = "tunnel installation_proxy";

    async fn probe(&mut self) -> Result<String, IdeviceError> {
        let settings = vec!["com.apple.Preferences".to_string()];
        let apps = self.get_apps(Some("Any"), Some(settings)).await?;
        Ok(format!("looked up an app, {} found", apps.len()))
    }
}

impl LocalService for AfcClient {
    const NAME: &'static str = "afc";
    const TUNNEL_NAME: &'static str = "tunnel afc";

    async fn probe(&mut self) -> Result<String, IdeviceError> {
        let items = self.list_dir("/").await?;
        Ok(format!("listed the media folder, {} items", items.len()))
    }
}

impl LocalService for MisagentClient {
    const NAME: &'static str = "misagent";
    const TUNNEL_NAME: &'static str = "tunnel misagent";

    async fn probe(&mut self) -> Result<String, IdeviceError> {
        let profiles = self.copy_all().await?;
        Ok(format!("listed {} provisioning profiles", profiles.len()))
    }
}

/// What is being waited for, so a failure or timeout can name it.
struct Step(Cell<&'static str>);

impl Step {
    fn new() -> Self {
        Self(Cell::new("starting"))
    }

    fn at(&self, name: &'static str) {
        self.0.set(name);
    }
}

/// Runs one bounded step of reaching a service. Errors name the part that
/// failed.
async fn bounded<T>(
    step: &Step,
    work: impl Future<Output = Result<T, IdeviceError>>,
) -> Result<T, String> {
    match tokio::time::timeout(STAGE_TIMEOUT, work).await {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(error)) => Err(format!("{}: {}", step.0.get(), describe(&error))),
        Err(_) => Err(format!(
            "{}: no answer within {} seconds",
            step.0.get(),
            STAGE_TIMEOUT.as_secs()
        )),
    }
}

/// The error with its causes: the library's own text for a failed connection
/// does not say why it failed.
fn describe(error: &IdeviceError) -> String {
    let mut text = error.to_string();
    if let IdeviceError::InternalError(detail) = error {
        text = format!("{text}: {detail}");
    }
    let mut cause = std::error::Error::source(error);
    while let Some(error) = cause {
        let detail = error.to_string();
        if !text.contains(&detail) {
            text = format!("{text}: {detail}");
        }
        cause = error.source();
    }
    text
}

/// Has lockdownd start the service and connects to it.
async fn start_service<T: IdeviceService>(
    provider: &LocalProvider,
    step: &Step,
) -> Result<T, IdeviceError> {
    step.at("connecting to lockdown");
    let mut lockdown = LockdownClient::connect(provider).await?;
    step.at("starting the lockdown session");
    let legacy = lockdown.start_session(&provider.record).await?;
    step.at("asking lockdown for the service");
    let (port, secure) = lockdown.start_service(T::service_name()).await?;
    step.at("connecting to the service");
    let mut connection = provider.connect(port).await?;
    if secure {
        step.at("securing the service connection");
        connection.start_session(&provider.record, legacy).await?;
    }
    step.at("opening the service");
    <T as IdeviceService>::from_stream(connection).await
}

/// The CoreDeviceProxy tunnel with the list of services inside it.
struct Tunnel {
    handle: AdapterHandle,
    rsd: RsdHandshake,
}

impl Tunnel {
    async fn open(proxy: CoreDeviceProxy, step: &Step) -> Result<Self, IdeviceError> {
        step.at("setting up the tunnel");
        let port = proxy.tunnel_info().server_rsd_port;
        let mut handle = proxy.create_software_tunnel()?.to_async_handle();
        step.at("connecting to the service list in the tunnel");
        let stream = handle.connect(port).await?;
        step.at("reading the service list in the tunnel");
        let rsd = RsdHandshake::new(stream).await?;
        Ok(Self { handle, rsd })
    }

    async fn service<T: LocalService>(&mut self, step: &Step) -> Result<T, IdeviceError> {
        step.at("opening the service in the tunnel");
        self.rsd.connect::<T>(&mut self.handle).await
    }
}

/// Speaks to a service that was just opened; returns it with its answer.
async fn probed<T: LocalService>(mut service: T, step: &Step) -> Result<(T, String), IdeviceError> {
    step.at("waiting for the service to answer");
    let answer = service.probe().await?;
    Ok((service, answer))
}

// --- Choosing a route -------------------------------------------------------

#[derive(Clone, Debug, PartialEq)]
struct Route {
    transport: Transport,
    tunnel: bool,
}

impl Route {
    fn json(&self) -> Value {
        json!({
            "transport": self.transport.name(),
            "source": self.transport.source(),
            "service": self.service(),
        })
    }

    fn service(&self) -> &'static str {
        if self.tunnel {
            "tunnel"
        } else {
            "lockdown"
        }
    }

    fn describe(&self) -> String {
        format!(
            "{} ({}), {}",
            self.transport.name(),
            self.transport.source(),
            self.service()
        )
    }
}

/// An open service that has answered, and how it was reached.
struct Opened<T> {
    client: T,
    route: Route,
    _tunnel: Option<Tunnel>,
}

/// The order to try routes in: the one this service last answered on, those
/// other services answered on, then all the rest. Remembered routes over an
/// address the phone no longer has are left out, because another device on the
/// network may have it now.
fn route_order(
    transports: &[Transport],
    own: Option<&Route>,
    others: impl IntoIterator<Item = Route>,
) -> Vec<Route> {
    let remembered = own.cloned().into_iter().chain(others);
    let all = transports.iter().flat_map(|transport| {
        [false, true].map(|tunnel| Route {
            transport: transport.clone(),
            tunnel,
        })
    });
    let mut order = Vec::new();
    for route in remembered.chain(all) {
        if transports.contains(&route.transport) && !order.contains(&route) {
            order.push(route);
        }
    }
    order
}

/// Opens a service over the first route on which it answers.
async fn open<T: LocalService>() -> Result<Opened<T>, String> {
    let record = pairing_record()?;
    let order = {
        let known = routes().lock().map_err(estr)?;
        route_order(
            &current_transports()?,
            known.get(T::NAME),
            known.values().cloned(),
        )
    };

    let mut unreachable = Vec::new();
    let mut failures = Vec::new();
    for route in order {
        if unreachable.contains(&route.transport) {
            continue;
        }
        let provider = LocalProvider {
            transport: route.transport.clone(),
            record: record.clone(),
        };
        if let Err(error) = reach(&provider).await {
            failures.push(format!(
                "{} ({}): {error}",
                route.transport.name(),
                route.transport.source()
            ));
            unreachable.push(route.transport);
            continue;
        }
        match open_on::<T>(&provider, route.tunnel).await {
            Ok((client, tunnel)) => {
                note(format!("this phone: {} over {}", T::NAME, route.describe()));
                routes()
                    .lock()
                    .map_err(estr)?
                    .insert(T::NAME, route.clone());
                return Ok(Opened {
                    client,
                    route,
                    _tunnel: tunnel,
                });
            }
            Err(error) => failures.push(format!("{}: {error}", route.describe())),
        }
    }
    if let Ok(mut known) = routes().lock() {
        known.remove(T::NAME);
    }
    let failures = failures.join("; ");
    note(format!("this phone: {} unreachable: {failures}", T::NAME));
    Err(format!(
        "this phone's {} service could not be reached ({failures})",
        T::NAME
    ))
}

/// Whether anything listens on the lockdown port. Checked once per transport,
/// so that a dead one costs a single timeout.
async fn reach(provider: &LocalProvider) -> Result<(), String> {
    let step = Step::new();
    step.at("connecting to lockdown");
    let connection = provider.connect(LockdownClient::LOCKDOWND_PORT);
    bounded(&step, connection).await.map(drop)
}

async fn open_on<T: LocalService>(
    provider: &LocalProvider,
    in_tunnel: bool,
) -> Result<(T, Option<Tunnel>), String> {
    let step = Step::new();
    if !in_tunnel {
        let opened = bounded(&step, async {
            probed(start_service::<T>(provider, &step).await?, &step).await
        });
        return Ok((opened.await?.0, None));
    }
    let proxy = bounded(&step, start_service::<CoreDeviceProxy>(provider, &step)).await?;
    let mut tunnel = bounded(&step, Tunnel::open(proxy, &step)).await?;
    let (client, _) = bounded(&step, async {
        probed(tunnel.service::<T>(&step).await?, &step).await
    })
    .await?;
    Ok((client, Some(tunnel)))
}

fn pairing_record() -> Result<PairingFile, String> {
    RECORD
        .lock()
        .map_err(estr)?
        .clone()
        .ok_or_else(|| "no pairing record is loaded".to_string())
}

// --- Checking every route ---------------------------------------------------

/// The stages of one transport, in order.
#[derive(Default)]
struct Report(Vec<Value>);

impl Report {
    fn add(&mut self, name: &str, ok: bool, detail: &str, took: Duration) {
        note(format!(
            "this phone:   {name}: {} ({detail})",
            if ok { "ok" } else { "failed" }
        ));
        self.0.push(json!({
            "name": name,
            "ok": ok,
            "detail": detail,
            "ms": took.as_millis() as u64,
        }));
    }

    fn not_tried(&mut self, names: &[&str], reason: &str) {
        for name in names {
            self.add(name, false, &format!("not tried: {reason}"), Duration::ZERO);
        }
    }

    /// Runs a stage that yields a value and a line about it.
    async fn stage<T>(
        &mut self,
        name: &str,
        step: &Step,
        work: impl Future<Output = Result<(T, String), IdeviceError>>,
    ) -> Option<T> {
        let started = Instant::now();
        let result = bounded(step, work).await;
        let took = started.elapsed();
        match result {
            Ok((value, detail)) => {
                self.add(name, true, &detail, took);
                Some(value)
            }
            Err(detail) => {
                self.add(name, false, &detail, took);
                None
            }
        }
    }

    async fn service<T: LocalService>(&mut self, provider: &LocalProvider) {
        let step = Step::new();
        let work = async { probed(start_service::<T>(provider, &step).await?, &step).await };
        self.stage(T::NAME, &step, work).await;
    }

    async fn tunnel_service<T: LocalService>(&mut self, tunnel: &mut Tunnel) {
        let step = Step::new();
        let work = async { probed(tunnel.service::<T>(&step).await?, &step).await };
        self.stage(T::TUNNEL_NAME, &step, work).await;
    }
}

const PROXY_STAGE: &str = "CoreDeviceProxy";
const RSD_STAGE: &str = "tunnel RSD";
const TUNNEL_STAGES: [&str; 3] = [
    InstallationProxyClient::TUNNEL_NAME,
    AfcClient::TUNNEL_NAME,
    MisagentClient::TUNNEL_NAME,
];

async fn check() -> Result<Value, String> {
    let record = pairing_record()?;
    let mut attempts = Vec::new();
    for transport in current_transports()? {
        note(format!(
            "this phone: checking {} ({})",
            transport.name(),
            transport.source()
        ));
        let provider = LocalProvider {
            transport,
            record: record.clone(),
        };
        attempts.push(json!({
            "transport": provider.transport.name(),
            "source": provider.transport.source(),
            "stages": check_transport(&provider).await.0,
        }));
    }
    Ok(json!({ "ok": true, "attempts": attempts }))
}

async fn check_transport(provider: &LocalProvider) -> Report {
    let mut report = Report::default();
    let step = Step::new();

    step.at("connecting to lockdown");
    let connected = report
        .stage("tcp connect", &step, async {
            let connection = provider.connect(LockdownClient::LOCKDOWND_PORT).await?;
            Ok((connection, "connected to port 62078".to_string()))
        })
        .await;
    let Some(mut connection) = connected else {
        let names = [
            "QueryType",
            "TLS session",
            InstallationProxyClient::NAME,
            AfcClient::NAME,
            MisagentClient::NAME,
            PROXY_STAGE,
            RSD_STAGE,
        ];
        report.not_tried(&names, "no connection");
        report.not_tried(&TUNNEL_STAGES, "no connection");
        return report;
    };

    step.at("asking lockdown for its type");
    report
        .stage("QueryType", &step, async {
            let kind = connection.get_type().await?;
            Ok(((), format!("answered {kind}")))
        })
        .await;
    // The stages after this open connections of their own: one that timed out
    // may still deliver its late answer.
    drop(connection);

    report
        .stage("TLS session", &step, async {
            step.at("connecting to lockdown");
            let mut lockdown = LockdownClient::connect(provider).await?;
            step.at("starting the lockdown session");
            lockdown.start_session(&provider.record).await?;
            step.at("reading a value in the session");
            let version = lockdown.get_value(Some("ProductVersion"), None).await?;
            let version = version.as_string().unwrap_or("unknown").to_string();
            Ok(((), format!("session open, system version {version}")))
        })
        .await;

    report.service::<InstallationProxyClient>(provider).await;
    report.service::<AfcClient>(provider).await;
    report.service::<MisagentClient>(provider).await;

    let proxy = report
        .stage(PROXY_STAGE, &step, async {
            let proxy = start_service::<CoreDeviceProxy>(provider, &step).await?;
            let mtu = proxy.tunnel_info().mtu;
            Ok((proxy, format!("tunnel offered, MTU {mtu}")))
        })
        .await;
    let Some(proxy) = proxy else {
        report.not_tried(&[RSD_STAGE], "no CoreDeviceProxy");
        report.not_tried(&TUNNEL_STAGES, "no CoreDeviceProxy");
        return report;
    };

    let tunnel = report
        .stage(RSD_STAGE, &step, async {
            let tunnel = Tunnel::open(proxy, &step).await?;
            let count = tunnel.rsd.services.len();
            Ok((tunnel, format!("{count} services listed")))
        })
        .await;
    let Some(mut tunnel) = tunnel else {
        report.not_tried(&TUNNEL_STAGES, "no tunnel");
        return report;
    };

    report
        .tunnel_service::<InstallationProxyClient>(&mut tunnel)
        .await;
    report.tunnel_service::<AfcClient>(&mut tunnel).await;
    report.tunnel_service::<MisagentClient>(&mut tunnel).await;
    report
}

// --- Whose pairing record it is ---------------------------------------------

/// Asks lockdown who this phone is, in a session opened with the pairing
/// record. Fails with the kind "otherPhone" when lockdown answers but does not
/// know the record: it was made with another phone, or before this one was
/// erased or its trusted computers were reset.
async fn identity() -> Value {
    let record = match pairing_record() {
        Ok(record) => record,
        Err(error) => return identity_failure(false, &error),
    };
    let transports = match current_transports() {
        Ok(transports) => transports,
        Err(error) => return identity_failure(false, &error),
    };
    let mut refused = false;
    let mut failures = Vec::new();
    for transport in transports {
        let name = format!("{} ({})", transport.name(), transport.source());
        let provider = LocalProvider {
            transport,
            record: record.clone(),
        };
        if let Err(error) = reach(&provider).await {
            failures.push(format!("{name}: {error}"));
            continue;
        }
        let step = Step::new();
        match tokio::time::timeout(STAGE_TIMEOUT, ask_identity(&provider, &step)).await {
            Ok(Ok(values)) => return values,
            Ok(Err(error)) => {
                refused |= is_unknown_record(&error);
                failures.push(format!("{name}: {}: {}", step.0.get(), describe(&error)));
            }
            Err(_) => failures.push(format!("{name}: {}: no answer", step.0.get())),
        }
    }
    let failures = failures.join("; ");
    note(format!("this phone: identity unknown: {failures}"));
    identity_failure(refused, &failures)
}

async fn ask_identity(provider: &LocalProvider, step: &Step) -> Result<Value, IdeviceError> {
    step.at("connecting to lockdown");
    let mut lockdown = LockdownClient::connect(provider).await?;
    step.at("starting the lockdown session");
    lockdown.start_session(&provider.record).await?;
    step.at("asking lockdown who this is");
    let udid = lockdown.get_value(Some("UniqueDeviceID"), None).await?;
    let name = lockdown.get_value(Some("DeviceName"), None).await.ok();
    let class = lockdown.get_value(Some("DeviceClass"), None).await.ok();
    identity_json(&udid, name.as_ref(), class.as_ref())
        .ok_or_else(|| IdeviceError::UnexpectedResponse("no UniqueDeviceID".into()))
}

fn identity_json(
    udid: &plist::Value,
    name: Option<&plist::Value>,
    class: Option<&plist::Value>,
) -> Option<Value> {
    let udid = udid.as_string().filter(|udid| !udid.is_empty())?;
    let text = |value: Option<&plist::Value>| {
        value
            .and_then(|value| value.as_string())
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    };
    Some(json!({ "ok": true, "udid": udid, "name": text(name), "deviceClass": text(class) }))
}

fn identity_failure(refused: bool, error: &str) -> Value {
    json!({ "error": error, "kind": if refused { "otherPhone" } else { "unreachable" } })
}

/// Whether lockdown refused the record itself, not the connection.
fn is_unknown_record(error: &IdeviceError) -> bool {
    matches!(
        error,
        IdeviceError::InvalidHostID
            | IdeviceError::PairingDialogResponsePending
            | IdeviceError::UserDeniedPairing
    )
}

// --- Provisioning profiles --------------------------------------------------

#[derive(Debug, PartialEq)]
pub(crate) struct Profile {
    pub(crate) uuid: Option<String>,
    pub(crate) name: Option<String>,
    pub(crate) application_identifier: Option<String>,
    team_id: Option<String>,
    created_at: Option<String>,
    pub(crate) expires_at: Option<String>,
    /// Of the certificates an app signed for this profile may use, in
    /// uppercase hex without leading zeros.
    pub(crate) certificate_serials: Vec<String>,
    /// The UDIDs of the devices it is for.
    pub(crate) devices: Vec<String>,
    /// Everything an app signed for this profile may claim.
    pub(crate) entitlements: plist::Dictionary,
}

impl Profile {
    fn json(&self) -> Value {
        json!({
            "uuid": self.uuid,
            "name": self.name,
            "applicationIdentifier": self.application_identifier,
            "teamId": self.team_id,
            "createdAt": self.created_at,
            "expiresAt": self.expires_at,
            "certificateSerials": self.certificate_serials,
        })
    }
}

/// Reads a provisioning profile, a signed (CMS) message around a property
/// list. The signature is not checked; the system does that.
pub(crate) fn parse_profile(bytes: &[u8]) -> Option<Profile> {
    let value = plist::Value::from_reader_xml(io::Cursor::new(embedded_plist(bytes)?)).ok()?;
    let info = value.as_dictionary()?;
    let string = |dictionary: &plist::Dictionary, key: &str| {
        dictionary
            .get(key)
            .and_then(|value| value.as_string())
            .filter(|value| !value.is_empty())
            .map(str::to_owned)
    };
    let date = |key: &str| {
        info.get(key)
            .and_then(|value| value.as_date())
            .map(|date| date.to_xml_format())
    };
    let entitlements = info
        .get("Entitlements")
        .and_then(|value| value.as_dictionary());
    let team_id = info
        .get("TeamIdentifier")
        .and_then(|value| value.as_array())
        .and_then(|teams| teams.first())
        .and_then(|value| value.as_string())
        .map(str::to_owned)
        .or_else(|| entitlements.and_then(|e| string(e, "com.apple.developer.team-identifier")));
    let profile = Profile {
        uuid: string(info, "UUID"),
        name: string(info, "Name"),
        application_identifier: entitlements.and_then(|e| {
            // The second name is the one in macOS profiles.
            string(e, "application-identifier")
                .or_else(|| string(e, "com.apple.application-identifier"))
        }),
        team_id,
        created_at: date("CreationDate"),
        expires_at: date("ExpirationDate"),
        certificate_serials: info
            .get("DeveloperCertificates")
            .and_then(|value| value.as_array())
            .into_iter()
            .flatten()
            .filter_map(|value| certificate_serial(value.as_data()?))
            .collect(),
        devices: info
            .get("ProvisionedDevices")
            .and_then(|value| value.as_array())
            .into_iter()
            .flatten()
            .filter_map(|value| value.as_string().map(str::to_owned))
            .collect(),
        entitlements: entitlements.cloned().unwrap_or_default(),
    };
    // Any other property list would parse too.
    (profile.uuid.is_some() && profile.expires_at.is_some()).then_some(profile)
}

/// The serial number of an X.509 certificate in DER form. It is the first
/// integer of the signed part, after an optional version.
fn certificate_serial(certificate: &[u8]) -> Option<String> {
    const SEQUENCE: u8 = 0x30;
    const VERSION: u8 = 0xa0;
    const INTEGER: u8 = 0x02;
    let contents = |bytes, wanted| {
        let (tag, contents, _) = der_element(bytes)?;
        (tag == wanted).then_some(contents)
    };
    let mut signed_part = contents(contents(certificate, SEQUENCE)?, SEQUENCE)?;
    if let (VERSION, _, rest) = der_element(signed_part)? {
        signed_part = rest;
    }
    let digits = contents(signed_part, INTEGER)?
        .iter()
        .map(|byte| format!("{byte:02X}"))
        .collect::<String>();
    let serial = digits.trim_start_matches('0');
    (!serial.is_empty()).then(|| serial.to_string())
}

/// Splits `bytes` after its first DER element: the tag, the contents and what
/// follows.
fn der_element(bytes: &[u8]) -> Option<(u8, &[u8], &[u8])> {
    let (&[tag, first], rest) = bytes.split_first_chunk::<2>()?;
    let (length, rest) = if first < 0x80 {
        (usize::from(first), rest)
    } else {
        // The low bits say how many bytes the length takes.
        let (length, rest) = rest.split_at_checked(usize::from(first & 0x7f))?;
        if length.is_empty() || length.len() > 4 {
            return None;
        }
        let length = length
            .iter()
            .fold(0, |sum, byte| sum << 8 | usize::from(*byte));
        (length, rest)
    };
    let (contents, rest) = rest.split_at_checked(length)?;
    Some((tag, contents, rest))
}

/// The XML property list inside `bytes`. The message stores it unencoded and
/// in one piece, so its own first and last tags delimit it.
fn embedded_plist(bytes: &[u8]) -> Option<&[u8]> {
    const START: &[u8] = b"<?xml";
    const END: &[u8] = b"</plist>";
    let find = |bytes: &[u8], what: &[u8]| bytes.windows(what.len()).position(|part| part == what);
    let rest = &bytes[find(bytes, START)?..];
    Some(&rest[..find(rest, END)? + END.len()])
}

// --- Using the services -----------------------------------------------------

/// Bounds a request to a service that already answered once.
async fn within<T>(
    limit: Duration,
    what: &str,
    work: impl Future<Output = Result<T, IdeviceError>>,
) -> Result<T, String> {
    match tokio::time::timeout(limit, work).await {
        Ok(result) => result.map_err(|error| describe(&error)),
        Err(_) => Err(format!("{what} timed out")),
    }
}

async fn apps() -> Result<Value, String> {
    let mut proxy = open::<InstallationProxyClient>().await?;
    let browse = proxy.client.browse(Some(browse_options()));
    let mut apps = within(LIST_APPS_TIMEOUT, "listing the apps", browse)
        .await?
        .iter()
        .filter_map(|value| value.as_dictionary())
        .filter_map(installed_app)
        .collect::<Vec<_>>();
    apps.sort_by_key(|app| app.name.to_lowercase());
    let apps: Value = serde_json::from_str(&installed_apps_json(&apps)).map_err(estr)?;
    Ok(json!({ "ok": true, "route": proxy.route.json(), "apps": apps }))
}

async fn profiles() -> Result<Value, String> {
    let mut agent = open::<MisagentClient>().await?;
    let mut reply = list_profiles(&mut agent.client).await?;
    reply["route"] = agent.route.json();
    Ok(reply)
}

pub(crate) async fn list_profiles(agent: &mut MisagentClient) -> Result<Value, String> {
    let installed = within(
        PROFILE_TIMEOUT,
        "listing the provisioning profiles",
        agent.copy_all(),
    )
    .await?;
    let mut profiles = installed
        .iter()
        .filter_map(|bytes| parse_profile(bytes))
        .collect::<Vec<_>>();
    let unreadable = installed.len() - profiles.len();
    // The dates are all in the same UTC format, so they sort as text.
    profiles.sort_by(|a, b| a.expires_at.cmp(&b.expires_at));
    Ok(json!({
        "ok": true,
        "profiles": profiles.iter().map(Profile::json).collect::<Vec<_>>(),
        "unreadable": unreadable,
    }))
}

/// Reads a file that is about to be installed as a provisioning profile.
pub(crate) fn profile_file(path: &str) -> Result<Vec<u8>, String> {
    let bytes = std::fs::read(path).map_err(estr)?;
    if parse_profile(&bytes).is_none() {
        return Err("the file is not a provisioning profile".to_string());
    }
    Ok(bytes)
}

pub(crate) async fn add_profile(agent: &mut MisagentClient, bytes: Vec<u8>) -> Result<(), String> {
    within(
        PROFILE_TIMEOUT,
        "installing the provisioning profile",
        agent.install(bytes),
    )
    .await
}

async fn install_profile(path: String) -> Result<Value, String> {
    let bytes = profile_file(&path)?;
    let mut agent = open::<MisagentClient>().await?;
    add_profile(&mut agent.client, bytes).await?;
    note("this phone: provisioning profile installed");
    Ok(json!({ "ok": true, "route": agent.route.json() }))
}

/// How an install ends for the caller.
#[derive(Clone, Copy)]
enum Finish {
    Installed,
    /// iOS replaces a running app only once it has quit: it takes the package
    /// and then waits for that.
    WaitsForQuit,
}

async fn install_ipa(path: String, finish: Finish) -> Result<Value, String> {
    let mut file = tokio::fs::File::open(&path).await.map_err(estr)?;
    let name = Path::new(&path)
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("app.ipa");
    let staged = format!("PublicStaging/{name}");

    let mut afc = open::<AfcClient>().await?;
    let uploaded = upload(&mut afc.client, &mut file, &staged).await;
    let installed = match uploaded {
        Ok(()) => match finish {
            Finish::Installed => install_staged(&staged).await,
            Finish::WaitsForQuit => hand_over_staged(&staged).await,
        },
        Err(error) => Err(error),
    };
    // Whatever happened, the uploaded copy must not stay behind and use up the
    // phone's space. Fails when the installer has already taken it away. One
    // that waits may still need it; the next install replaces and removes it.
    if installed.is_err() || matches!(finish, Finish::Installed) {
        let _ = tokio::time::timeout(STAGE_TIMEOUT, afc.client.remove(&staged)).await;
    }
    Ok(json!({
        "ok": true,
        "route": installed?.json(),
        "uploadRoute": afc.route.json(),
    }))
}

/// Copies the package to the phone's staging folder a part at a time: an app
/// on a phone cannot hold a large package in memory.
async fn upload(
    afc: &mut AfcClient,
    file: &mut tokio::fs::File,
    staged: &str,
) -> Result<(), String> {
    let what = "uploading the app";
    // Fails when the folder is already there.
    let _ = tokio::time::timeout(STAGE_TIMEOUT, afc.mk_dir("PublicStaging")).await;
    let open = afc.open(staged, AfcFopenMode::WrOnly);
    let mut target = within(UPLOAD_TIMEOUT, what, open).await?;
    let mut part = Vec::with_capacity(UPLOAD_PART);
    let mut total = 0;
    loop {
        part.clear();
        let mut source = (&mut *file).take(UPLOAD_PART as u64);
        let count = source.read_to_end(&mut part).await.map_err(estr)?;
        if count == 0 {
            break;
        }
        within(UPLOAD_TIMEOUT, what, target.write_entire(&part)).await?;
        total += count;
    }
    // Only closing the file commits the upload; the installer rejects a
    // package that was left open.
    within(UPLOAD_TIMEOUT, what, target.close()).await?;
    note(format!("this phone: uploaded {total} bytes"));
    Ok(())
}

async fn install_staged(staged: &str) -> Result<Route, String> {
    let mut proxy = open::<InstallationProxyClient>().await?;
    within(
        INSTALL_TIMEOUT,
        "installing the app",
        proxy.client.install(staged, None),
    )
    .await?;
    note("this phone: app installed");
    Ok(proxy.route)
}

/// Whether iOS waits for the calling app to quit: `heard` is the time since its
/// last report, if there was one, and `asked` the time since the request.
fn waits_for_quit(heard: Option<Duration>, asked: Duration) -> bool {
    match heard {
        Some(quiet) => quiet >= HANDOVER_QUIET,
        None => asked >= HANDOVER_SILENCE,
    }
}

/// Starts the install of the calling app itself. Returns once iOS has gone
/// quiet, which is when it waits for the app to quit. The install goes on
/// without this connection, so only an answer of iOS is a failure: after
/// anything else the app has to quit too, and its next start sees the result.
async fn hand_over_staged(staged: &str) -> Result<Route, String> {
    let mut proxy = open::<InstallationProxyClient>().await?;
    let last: Arc<Mutex<Option<Instant>>> = Arc::default();
    let report = |(_, last): (u64, Arc<Mutex<Option<Instant>>>)| async move {
        *last.lock().unwrap_or_else(|error| error.into_inner()) = Some(Instant::now());
    };
    let started = Instant::now();
    let install = proxy
        .client
        .install_with_callback(staged, None, report, last.clone());
    let mut install = std::pin::pin!(install);
    loop {
        if let Ok(result) = tokio::time::timeout(HANDOVER_POLL, install.as_mut()).await {
            match result {
                Err(error @ IdeviceError::InstallationProxy(_)) => return Err(describe(&error)),
                Err(error) => note(format!("this phone: handing over ended: {}", describe(&error))),
                Ok(()) => {}
            }
            break;
        }
        let heard = *last.lock().unwrap_or_else(|error| error.into_inner());
        if waits_for_quit(heard.map(|at| at.elapsed()), started.elapsed()) {
            break;
        }
    }
    note("this phone: handed over the calling app");
    Ok(proxy.route)
}

/// Removes an app and its data.
async fn uninstall_app(bundle_id: String) -> Result<Value, String> {
    if bundle_id.is_empty() {
        return Err("no bundle identifier given".to_string());
    }
    let mut proxy = open::<InstallationProxyClient>().await?;
    within(
        UNINSTALL_TIMEOUT,
        "removing the app",
        proxy.client.uninstall(bundle_id, None),
    )
    .await?;
    note("this phone: app removed");
    Ok(json!({ "ok": true, "route": proxy.route.json() }))
}

// --- RemotePairing ----------------------------------------------------------

/// Where the phone's RemotePairing service may listen: it takes any free port
/// of the dynamic range and only announces it over Bonjour.
const REMOTE_PAIRING_PORTS: std::ops::RangeInclusive<u16> = 49152..=65535;

/// The dynamic ports of this phone that accept a connection over `way`. A
/// closed port is refused at once, so this takes a moment only; a transport
/// that does not answer at all is given up after the first port.
async fn listening_ports(way: &Transport) -> Vec<u16> {
    let mut open = Vec::new();
    for port in REMOTE_PAIRING_PORTS {
        match tokio::time::timeout(Duration::from_millis(500), way.connect(port)).await {
            Ok(Ok(_)) => open.push(port),
            Ok(Err(error)) if error.kind() == io::ErrorKind::ConnectionRefused => {}
            Ok(Err(error)) => {
                note(format!("this phone:   port {port}: {error}"));
                break;
            }
            Err(_) => break,
        }
    }
    open
}

/// Tries the RemotePairing service with the record at `path`, over the
/// loopback address and over every transport, and reports how far each got.
async fn remote_check(path: String) -> Result<Value, String> {
    let bytes = std::fs::read(&path).map_err(estr)?;
    let record = RpPairingFile::from_bytes(&bytes)
        .map_err(|_| "the file is not a RemotePairing record".to_string())?;
    let mut ways = vec![Transport::Direct {
        interface: "lo0".to_string(),
        address: Ipv4Addr::LOCALHOST,
    }];
    ways.extend(current_transports()?);

    let mut attempts = Vec::new();
    for way in ways {
        note(format!(
            "this phone: RemotePairing over {} ({})",
            way.name(),
            way.source()
        ));
        let started = Instant::now();
        let ports = listening_ports(&way).await;
        note(format!(
            "this phone:   listening: {ports:?}, {} ms",
            started.elapsed().as_millis()
        ));
        let mut stages = Vec::new();
        for port in ports {
            let started = Instant::now();
            let result = remote_services(&way, port, &mut record.clone()).await;
            let ok = result.is_ok();
            let detail = result.unwrap_or_else(|error| error);
            note(format!(
                "this phone:   port {port} {}: {detail}",
                if ok { "ok" } else { "failed" }
            ));
            stages.push(json!({
                "name": format!("RemotePairing on port {port}"),
                "ok": ok,
                "detail": detail,
                "ms": started.elapsed().as_millis() as u64,
            }));
        }
        attempts.push(json!({
            "transport": way.name(),
            "source": way.source(),
            "stages": stages,
        }));
    }
    Ok(json!({ "ok": true, "attempts": attempts }))
}

/// Opens the tunnel over `way` and asks each service we need a question.
async fn remote_services(
    way: &Transport,
    port: u16,
    record: &mut RpPairingFile,
) -> Result<String, String> {
    let open = open_link_through(record, port, |port| async move {
        way.connect(port)
            .await
            .map_err(|error| format!("port {port}: {error}"))
    });
    let mut link = within(STAGE_TIMEOUT, "opening the tunnel", async {
        Ok::<_, IdeviceError>(open.await)
    })
    .await??;
    let mut answers = Vec::new();
    answers.push(remote_probe::<InstallationProxyClient>(&mut link).await?);
    answers.push(remote_probe::<AfcClient>(&mut link).await?);
    answers.push(remote_probe::<MisagentClient>(&mut link).await?);
    Ok(answers.join("; "))
}

async fn remote_probe<T: LocalService>(link: &mut RemoteLink) -> Result<String, String> {
    let mut service = link
        .service::<T>()
        .await
        .map_err(|error| format!("{}: {error}", T::TUNNEL_NAME))?;
    within(STAGE_TIMEOUT, T::TUNNEL_NAME, service.probe()).await
}

// --- C interface ------------------------------------------------------------

/// Tries the phone's RemotePairing service with the record at `path`.
#[no_mangle]
pub extern "C" fn preen_local_remote_check_json(path: *const c_char) -> *mut c_char {
    let path = from_c(path);
    ffi_guard(|| respond(block_on(|| remote_check(path))))
}

fn respond(result: Result<Value, String>) -> String {
    match result {
        Ok(value) => value.to_string(),
        Err(error) => err_json(&error),
    }
}

/// Loads the classic Lockdown pairing record the other calls connect with.
#[no_mangle]
pub extern "C" fn preen_local_configure(pairing_record_path: *const c_char) -> *mut c_char {
    let path = from_c(pairing_record_path);
    ffi_guard(|| respond(configure(&path)))
}

fn configure(path: &str) -> Result<Value, String> {
    let bytes = std::fs::read(path).map_err(estr)?;
    let record = PairingFile::from_bytes(&bytes)
        .map_err(|_| "the file is not a Lockdown pairing record".to_string())?;
    *RECORD.lock().map_err(estr)? = Some(record);
    routes().lock().map_err(estr)?.clear();
    Ok(json!({ "ok": true }))
}

/// Lists the phone's IPv4 network interfaces.
#[no_mangle]
pub extern "C" fn preen_local_interfaces_json() -> *mut c_char {
    ffi_guard(|| respond(interfaces().map(interfaces_json).map_err(estr)))
}

fn interfaces_json(interfaces: Vec<Interface>) -> Value {
    let items = interfaces
        .iter()
        .map(|interface| {
            json!({
                "name": interface.name,
                "address": interface.address.to_string(),
                "netmask": interface.netmask.to_string(),
                "up": interface.up,
                "loopback": interface.loopback,
                "pointToPoint": interface.point_to_point,
            })
        })
        .collect::<Vec<_>>();
    json!({ "ok": true, "interfaces": items })
}

/// The UDID and name of this phone, to check a pairing record with.
#[no_mangle]
pub extern "C" fn preen_local_identity_json() -> *mut c_char {
    ffi_guard(|| respond(block_on(|| async { Ok(identity().await) })))
}

/// Tries every transport and service and reports each stage.
#[no_mangle]
pub extern "C" fn preen_local_check_json() -> *mut c_char {
    ffi_guard(|| respond(block_on(check)))
}

/// Lists the user-installed apps of this phone.
#[no_mangle]
pub extern "C" fn preen_local_apps_json() -> *mut c_char {
    ffi_guard(|| respond(block_on(apps)))
}

/// Lists the provisioning profiles installed on this phone.
#[no_mangle]
pub extern "C" fn preen_local_profiles_json() -> *mut c_char {
    ffi_guard(|| respond(block_on(profiles)))
}

/// Installs the provisioning profile at `path` on this phone.
#[no_mangle]
pub extern "C" fn preen_local_install_profile(path: *const c_char) -> *mut c_char {
    let path = from_c(path);
    ffi_guard(|| respond(block_on(|| install_profile(path))))
}

/// Installs the signed .ipa at `path` on this phone.
#[no_mangle]
pub extern "C" fn preen_local_install_ipa(path: *const c_char) -> *mut c_char {
    let path = from_c(path);
    ffi_guard(|| respond(block_on(|| install_ipa(path, Finish::Installed))))
}

/// Starts to install the signed .ipa at `path` over the calling app, which has
/// to quit once this returns.
#[no_mangle]
pub extern "C" fn preen_local_replace_self(path: *const c_char) -> *mut c_char {
    let path = from_c(path);
    ffi_guard(|| respond(block_on(|| install_ipa(path, Finish::WaitsForQuit))))
}

/// Removes the app `bundle_id` and its data from this phone.
#[no_mangle]
pub extern "C" fn preen_local_uninstall(bundle_id: *const c_char) -> *mut c_char {
    let bundle_id = from_c(bundle_id).trim().to_string();
    ffi_guard(|| respond(block_on(|| uninstall_app(bundle_id))))
}

#[cfg(test)]
mod tests {
    use std::net::IpAddr;

    use super::*;

    const PROFILE: &str = r#"<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CreationDate</key><date>2026-12-20T08:30:00Z</date>
	<key>ExpirationDate</key><date>2026-12-27T08:30:00Z</date>
	<key>Entitlements</key>
	<dict>
		<key>application-identifier</key><string>ABCDE12345.com.example.app</string>
		<key>get-task-allow</key><true/>
	</dict>
	<key>Name</key><string>Example &amp; Co</string>
	<key>TeamIdentifier</key><array><string>ABCDE12345</string></array>
	<key>UUID</key><string>11111111-2222-3333-4444-555555555555</string>
</dict>
</plist>"#;

    fn interface(name: &str, last: u8) -> Interface {
        Interface {
            name: name.to_string(),
            address: Ipv4Addr::new(192, 168, 1, last),
            netmask: Ipv4Addr::new(255, 255, 255, 0),
            up: true,
            loopback: false,
            point_to_point: false,
        }
    }

    #[test]
    fn a_refused_record_is_told_apart_from_a_lost_connection() {
        assert!(is_unknown_record(&IdeviceError::InvalidHostID));
        assert!(!is_unknown_record(&IdeviceError::Timeout));
        assert!(!is_unknown_record(&IdeviceError::SessionInactive));
        assert_eq!(identity_failure(true, "x")["kind"], "otherPhone");
        assert_eq!(identity_failure(false, "x")["kind"], "unreachable");
        assert_eq!(identity_failure(false, "x")["error"], "x");
    }

    #[test]
    fn a_silent_ios_waits_for_the_app_to_quit() {
        let seconds = Duration::from_secs;
        assert!(!waits_for_quit(None, seconds(5)));
        assert!(waits_for_quit(None, HANDOVER_SILENCE));
        assert!(!waits_for_quit(Some(seconds(1)), seconds(60)));
        assert!(waits_for_quit(Some(HANDOVER_QUIET), seconds(4)));
    }

    #[test]
    fn an_identity_needs_a_udid() {
        let text = |value: &str| plist::Value::String(value.to_string());
        let found = identity_json(&text("0000-1"), Some(&text("Phone")), None).unwrap();
        assert_eq!(found["udid"], "0000-1");
        assert_eq!(found["name"], "Phone");
        assert!(found["deviceClass"].is_null());
        assert!(identity_json(&text(""), None, None).is_none());
        assert!(identity_json(&plist::Value::Boolean(true), None, None).is_none());
    }

    fn direct(name: &str, last: u8) -> Transport {
        Transport::Direct {
            interface: name.to_string(),
            address: Ipv4Addr::new(192, 168, 1, last),
        }
    }

    /// One DER element: tag, length and contents.
    fn der(tag: u8, contents: &[u8]) -> Vec<u8> {
        let length = contents.len();
        let mut out = vec![tag];
        match length {
            0..=0x7f => out.push(length as u8),
            0x80..=0xff => out.extend([0x81, length as u8]),
            _ => out.extend([0x82, (length >> 8) as u8, length as u8]),
        }
        out.extend(contents);
        out
    }

    /// Wraps `contents` like a signed profile: ContentInfo > SignedData >
    /// encapsulated data, followed by bytes standing in for the signature.
    fn signed_message(contents: &[u8]) -> Vec<u8> {
        const SIGNED_DATA: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x02];
        const DATA: &[u8] = &[0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x07, 0x01];
        let data = [der(0x06, DATA), der(0xa0, &der(0x04, contents))].concat();
        let signed = [
            der(0x02, &[1]),
            der(0x31, &[]),
            der(0x30, &data),
            der(0x31, &[0xff, 0x00, 0xfe, b'<', b'?', 0x80]),
        ]
        .concat();
        der(
            0x30,
            &[der(0x06, SIGNED_DATA), der(0xa0, &der(0x30, &signed))].concat(),
        )
    }

    #[test]
    fn addresses_are_mapped_into_ipv6() {
        assert_eq!(
            mapped(Ipv4Addr::new(192, 168, 1, 20), 62078).to_string(),
            "[::ffff:192.168.1.20]:62078"
        );
    }

    #[test]
    fn only_local_networks_are_candidates() {
        let mut down = interface("en3", 3);
        down.up = false;
        let mut loopback = interface("lo0", 4);
        loopback.loopback = true;
        let mut mobile = interface("pdp_ip0", 5);
        mobile.point_to_point = true;
        let list = [
            interface("en2", 2),
            down,
            loopback,
            mobile,
            interface("bridge100", 6),
            interface("en0", 1),
        ];

        let lo0 = NonZeroU32::new(1);
        let found = transports(&list, lo0)
            .iter()
            .map(|t| format!("{} {}", t.name(), t.source()))
            .collect::<Vec<_>>();
        assert_eq!(
            found,
            [
                "direct en0 192.168.1.1",
                "direct bridge100 192.168.1.6",
                "direct en2 192.168.1.2",
                "scoped en0 192.168.1.1",
                "scoped bridge100 192.168.1.6",
                "scoped en2 192.168.1.2",
                "vpn 10.7.0.1",
            ]
        );
        assert_eq!(transports(&[], lo0), [Transport::Vpn]);
    }

    #[test]
    fn the_loopback_interface_is_listed() {
        let list = interfaces().unwrap();
        let loopback = list
            .iter()
            .find(|i| i.address == Ipv4Addr::LOCALHOST)
            .unwrap();
        assert_eq!(loopback.name, "lo0");
        assert_eq!(loopback.netmask, Ipv4Addr::new(255, 0, 0, 0));
        assert!(loopback.up && loopback.loopback && !loopback.is_candidate());
        assert!(loopback_index().is_some());
    }

    #[test]
    fn a_scoped_connection_reaches_an_ipv4_listener() {
        let source = crate::block_on(|| async {
            let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 0))
                .await
                .unwrap();
            let port = listener.local_addr().unwrap().port();
            let transport = Transport::Scoped {
                interface: "lo0".to_string(),
                address: Ipv4Addr::LOCALHOST,
                loopback: loopback_index().unwrap(),
            };
            let connected = transport.connect(port).await.unwrap();
            let (_, peer) = listener.accept().await.unwrap();
            drop(connected);
            peer
        });
        assert_eq!(source.ip(), IpAddr::V4(Ipv4Addr::LOCALHOST));
    }

    #[test]
    fn remembered_routes_come_first_while_their_address_exists() {
        let transports = [direct("en0", 1), Transport::Vpn];
        let route = |transport: &Transport, tunnel| Route {
            transport: transport.clone(),
            tunnel,
        };
        let own = route(&Transport::Vpn, true);
        let other = route(&transports[0], true);
        let gone = route(&direct("en0", 99), false);

        let order = route_order(&transports, Some(&own), [gone, other.clone(), own.clone()]);
        assert_eq!(
            order,
            [
                own.clone(),
                other,
                route(&transports[0], false),
                route(&Transport::Vpn, false),
            ]
        );
    }

    #[test]
    fn signed_profiles_are_read() {
        let expected = Profile {
            uuid: Some("11111111-2222-3333-4444-555555555555".to_string()),
            name: Some("Example & Co".to_string()),
            application_identifier: Some("ABCDE12345.com.example.app".to_string()),
            team_id: Some("ABCDE12345".to_string()),
            created_at: Some("2026-12-20T08:30:00Z".to_string()),
            expires_at: Some("2026-12-27T08:30:00Z".to_string()),
            certificate_serials: Vec::new(),
            devices: Vec::new(),
            entitlements: plist::Dictionary::from_iter([
                (
                    "application-identifier".to_string(),
                    plist::Value::from("ABCDE12345.com.example.app"),
                ),
                ("get-task-allow".to_string(), plist::Value::from(true)),
            ]),
        };
        let message = signed_message(PROFILE.as_bytes());
        assert_eq!(parse_profile(&message).as_ref(), Some(&expected));
        assert_eq!(parse_profile(PROFILE.as_bytes()), Some(expected));
    }

    /// The start of a certificate; the reader needs no more than the serial.
    fn certificate(version: bool, serial: &[u8]) -> Vec<u8> {
        let mut signed_part = Vec::new();
        if version {
            signed_part.extend(der(0xa0, &der(0x02, &[2])));
        }
        signed_part.extend(der(0x02, serial));
        signed_part.extend(der(0x30, &[0; 300]));
        der(
            0x30,
            &[der(0x30, &signed_part), der(0x03, &[0; 9])].concat(),
        )
    }

    #[test]
    fn certificate_serials_have_no_leading_zeros() {
        let serial = |version, serial: &[u8]| certificate_serial(&certificate(version, serial));
        assert_eq!(serial(true, &[0x00, 0xab, 0x0c]).as_deref(), Some("AB0C"));
        assert_eq!(serial(false, &[0x0a, 0xbc]).as_deref(), Some("ABC"));
        assert_eq!(serial(true, &[0x00]), None);

        let whole = certificate(true, &[0x12, 0x34]);
        for end in 0..whole.len() {
            assert_eq!(certificate_serial(&whole[..end]), None, "{end} bytes");
        }
        assert_eq!(certificate_serial(b"not a certificate"), None);
        assert_eq!(certificate_serial(&[0x30, 0x80, 0, 0]), None);
        assert_eq!(certificate_serial(&[0x30, 0x85, 1, 1, 1, 1, 1]), None);
    }

    #[test]
    fn profiles_list_their_certificates() {
        let mut info: plist::Dictionary = plist::from_bytes(PROFILE.as_bytes()).unwrap();
        let certificates = [
            certificate(true, &[0x00, 0xfe, 0x01]),
            b"garbage".to_vec(),
            certificate(true, &[0x07]),
        ];
        info.insert(
            "DeveloperCertificates".into(),
            plist::Value::Array(certificates.map(plist::Value::Data).to_vec()),
        );
        let mut xml = Vec::new();
        plist::to_writer_xml(&mut xml, &info).unwrap();
        let profile = parse_profile(&signed_message(&xml)).unwrap();
        assert_eq!(profile.certificate_serials, ["FE01", "7"]);
    }

    /// A profile service that gives one answer.
    fn agent_answering(answer: plist::Dictionary) -> MisagentClient {
        use tokio::io::AsyncWriteExt;
        let (near, mut far) = tokio::io::duplex(1 << 20);
        tokio::spawn(async move {
            let mut xml = Vec::new();
            plist::to_writer_xml(&mut xml, &answer).unwrap();
            far.write_u32(xml.len() as u32).await.unwrap();
            far.write_all(&xml).await.unwrap();
            // Takes the request until the client is done.
            tokio::io::copy(&mut far, &mut tokio::io::sink()).await
        });
        MisagentClient::new(idevice::Idevice::new(Box::new(near), ""))
    }

    #[test]
    fn any_device_lists_and_takes_profiles() {
        block_on(|| async {
            let later = PROFILE.replace("2026-12-27", "2027-01-03");
            let payload = [later.as_bytes(), b"garbage", PROFILE.as_bytes()]
                .map(|bytes| plist::Value::Data(bytes.to_vec()));
            let mut agent = agent_answering(plist::Dictionary::from_iter([(
                "Payload".to_string(),
                plist::Value::Array(payload.to_vec()),
            )]));
            let reply = list_profiles(&mut agent).await.unwrap();
            assert_eq!(reply["profiles"][0]["expiresAt"], "2026-12-27T08:30:00Z");
            assert_eq!(reply["profiles"][1]["expiresAt"], "2027-01-03T08:30:00Z");
            assert_eq!(reply["unreadable"], 1);

            let status = |status: u64| {
                plist::Dictionary::from_iter([("Status".to_string(), plist::Value::from(status))])
            };
            let mut agent = agent_answering(status(0));
            assert_eq!(add_profile(&mut agent, Vec::new()).await, Ok(()));
            // The phone app tells a refusal from a lost connection by this text.
            let mut agent = agent_answering(status(0xe800_8015));
            let refused = add_profile(&mut agent, Vec::new()).await.unwrap_err();
            assert!(refused.contains("misagent operation failed"), "{refused}");
        });
    }

    #[test]
    fn other_files_are_not_profiles() {
        assert_eq!(parse_profile(b""), None);
        assert_eq!(parse_profile(b"PK\x03\x04 an archive"), None);
        assert_eq!(parse_profile(b"<?xml version=\"1.0\"?><plist>"), None);
        let list = "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict/></plist>";
        assert_eq!(parse_profile(&signed_message(list.as_bytes())), None);
    }

    #[test]
    fn errors_name_the_step_and_the_cause() {
        let error = crate::block_on(|| async {
            let refused = io::Error::from(io::ErrorKind::ConnectionRefused);
            let step = Step::new();
            step.at("connecting to lockdown");
            bounded(&step, async { Err::<(), _>(IdeviceError::from(refused)) })
                .await
                .unwrap_err()
        });
        assert_eq!(
            error,
            "connecting to lockdown: device socket io failed: connection refused"
        );
    }

    #[test]
    fn a_file_that_is_no_pairing_record_is_refused() {
        let path = std::env::temp_dir().join(format!("preen-local-{}", std::process::id()));
        std::fs::write(&path, PROFILE).unwrap();
        let result = configure(path.to_str().unwrap());
        std::fs::remove_file(&path).unwrap();
        assert_eq!(
            result.unwrap_err(),
            "the file is not a Lockdown pairing record"
        );
        assert!(configure("/nonexistent/record.plist").is_err());
    }
}
