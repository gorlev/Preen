// SPDX-License-Identifier: GPL-3.0-or-later
//! iPhones and iPads over Wi-Fi without usbmuxd.
//!
//! Recent macOS versions reach wireless iPhones through RemotePairing, and
//! usbmuxd often no longer lists them, so Finder shows a device that the
//! usbmuxd-based listing cannot see. A device with Wi-Fi sync turned on still
//! answers the classic lockdown protocol on port 62078 and advertises itself
//! as `_apple-mobdev2._tcp`. The Mac's pairing record for it (kept by macOS
//! and handed out by usbmuxd per UDID) opens a lockdown session over plain
//! TCP, and every service Preen uses works over that session.
//!
//! The advertisement does not name the device (the MAC address in it is often
//! iOS's private Wi-Fi address), so a device is recognised by trying the
//! pairing records of devices Preen has seen over USB: only the right record
//! opens a session. Those UDIDs are remembered in the app's storage folder.

use std::collections::{HashMap, HashSet};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::{Mutex, Once, OnceLock};
use std::thread;
use std::time::{Duration, Instant};

use idevice::{
    lockdown::LockdownClient, pairing_file::PairingFile, provider::TcpProvider,
    usbmuxd::UsbmuxdConnection, IdeviceService,
};
use mdns_sd::{ScopedIp, ServiceDaemon, ServiceEvent};

use crate::trace::{note, short};

const WIFI_SYNC_SERVICE: &str = "_apple-mobdev2._tcp.local.";
const BROWSE_WINDOW: Duration = Duration::from_secs(3);
const SCAN_INTERVAL: Duration = Duration::from_secs(10);
const CONNECT_TIMEOUT: Duration = Duration::from_secs(4);
/// A device counts as connected while it was seen this recently; one missed
/// Bonjour answer must not make it flicker offline.
const GRACE: Duration = Duration::from_secs(35);
const KNOWN_FILE: &str = "known-devices.txt";

/// A device found on the network, with what is needed to reach it.
#[derive(Clone)]
pub(crate) struct WifiDevice {
    pub udid: String,
    pub name: String,
    pub product_type: String,
    pub product_version: String,
    addr: IpAddr,
    scope_id: Option<u32>,
    pairing_file: PairingFile,
    seen: Instant,
}

impl WifiDevice {
    pub(crate) fn provider(&self) -> TcpProvider {
        TcpProvider {
            addr: self.addr,
            scope_id: self.scope_id,
            pairing_file: self.pairing_file.clone(),
            label: "preen".to_string(),
        }
    }
}

static STORAGE: OnceLock<PathBuf> = OnceLock::new();
static KNOWN: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
static FOUND: OnceLock<Mutex<HashMap<String, WifiDevice>>> = OnceLock::new();
/// UDIDs usbmuxd listed in the last device listing; those need no Wi-Fi path.
static VIA_USBMUXD: OnceLock<Mutex<HashSet<String>>> = OnceLock::new();
static MONITOR: Once = Once::new();

fn known() -> &'static Mutex<HashSet<String>> {
    KNOWN.get_or_init(|| Mutex::new(load_known()))
}

fn found() -> &'static Mutex<HashMap<String, WifiDevice>> {
    FOUND.get_or_init(|| Mutex::new(HashMap::new()))
}

fn via_usbmuxd() -> &'static Mutex<HashSet<String>> {
    VIA_USBMUXD.get_or_init(|| Mutex::new(HashSet::new()))
}

/// Sets the folder that keeps the list of known devices (the app's storage
/// folder; called once at start).
pub(crate) fn configure(directory: PathBuf) {
    let _ = STORAGE.set(directory);
}

fn known_path() -> Option<PathBuf> {
    STORAGE.get().map(|dir| dir.join(KNOWN_FILE))
}

fn load_known() -> HashSet<String> {
    known_path()
        .and_then(|path| std::fs::read_to_string(path).ok())
        .map(|text| {
            text.lines()
                .map(str::trim)
                .filter(|line| is_udid(line))
                .map(str::to_owned)
                .collect()
        })
        .unwrap_or_default()
}

/// Real UDIDs are hex with an optional dash; anything else (Bonjour pseudo
/// ids, stray text) is ignored.
fn is_udid(value: &str) -> bool {
    (24..=40).contains(&value.len()) && value.chars().all(|c| c.is_ascii_hexdigit() || c == '-')
}

/// Records the devices usbmuxd listed: they are remembered for later Wi-Fi
/// use, and need no Wi-Fi path while usbmuxd reaches them.
pub(crate) fn note_usbmuxd_devices(udids: &[String]) {
    if let Ok(mut current) = via_usbmuxd().lock() {
        let listed: HashSet<String> = udids.iter().cloned().collect();
        for udid in listed.difference(&current).filter(|u| is_udid(u)) {
            note(format!("usbmuxd now lists {}", short(udid)));
        }
        for udid in current.difference(&listed).filter(|u| is_udid(u)) {
            note(format!("usbmuxd no longer lists {}", short(udid)));
        }
        *current = listed;
    }
    let mut changed = false;
    if let Ok(mut set) = known().lock() {
        for udid in udids.iter().filter(|u| is_udid(u)) {
            changed |= set.insert(udid.clone());
        }
        if changed {
            if let Some(path) = known_path() {
                let mut lines = set.iter().cloned().collect::<Vec<_>>();
                lines.sort();
                let _ = std::fs::write(path, lines.join("\n") + "\n");
            }
        }
    }
    let has_known = known().lock().map(|set| !set.is_empty()).unwrap_or(false);
    if has_known {
        start_monitor();
    }
}

/// Whether usbmuxd listed `udid` in the last device listing.
pub(crate) fn listed_by_usbmuxd(udid: &str) -> bool {
    via_usbmuxd()
        .lock()
        .map(|set| set.contains(udid))
        .unwrap_or(false)
}

/// Devices reachable over Wi-Fi right now that usbmuxd does not list.
pub(crate) fn devices() -> Vec<WifiDevice> {
    let skip = via_usbmuxd().lock().map(|s| s.clone()).unwrap_or_default();
    found()
        .lock()
        .map(|map| {
            map.values()
                .filter(|d| d.seen.elapsed() < GRACE && !skip.contains(&d.udid))
                .cloned()
                .collect()
        })
        .unwrap_or_default()
}

/// The Wi-Fi device with `udid`, if it was seen lately.
pub(crate) fn device(udid: &str) -> Option<WifiDevice> {
    found()
        .lock()
        .ok()
        .and_then(|map| map.get(udid).cloned())
        .filter(|d| d.seen.elapsed() < GRACE)
}

fn start_monitor() {
    MONITOR.call_once(|| {
        let _ = thread::Builder::new()
            .name("preen-wifi-devices".into())
            .spawn(|| {
                let runtime = match tokio::runtime::Builder::new_current_thread()
                    .enable_all()
                    .build()
                {
                    Ok(runtime) => runtime,
                    Err(_) => return,
                };
                loop {
                    let addresses = browse();
                    runtime.block_on(refresh(addresses));
                    thread::sleep(SCAN_INTERVAL);
                }
            });
    });
}

/// One Bonjour look-up: the addresses of devices advertising Wi-Fi sync.
/// A fresh daemon each time, so only live answers count.
fn browse() -> Vec<(IpAddr, Option<u32>)> {
    let Ok(daemon) = ServiceDaemon::new() else {
        return Vec::new();
    };
    let Ok(receiver) = daemon.browse(WIFI_SYNC_SERVICE) else {
        let _ = daemon.shutdown();
        return Vec::new();
    };
    let deadline = Instant::now() + BROWSE_WINDOW;
    let mut addresses = Vec::new();
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        match receiver.recv_timeout(left) {
            Ok(ServiceEvent::ServiceResolved(service)) => {
                // IPv4 first: link-local IPv6 needs the right interface scope.
                let mut ips = service.addresses.iter().collect::<Vec<_>>();
                ips.sort_by_key(|ip| !matches!(ip, ScopedIp::V4(_)));
                for ip in ips {
                    let entry = match ip {
                        ScopedIp::V6(v6) => (IpAddr::V6(*v6.addr()), Some(v6.scope_id().index)),
                        other => (other.to_ip_addr(), None),
                    };
                    if !addresses.contains(&entry) {
                        addresses.push(entry);
                    }
                }
            }
            Ok(_) => {}
            Err(_) => break,
        }
    }
    let _ = daemon.stop_browse(WIFI_SYNC_SERVICE);
    let _ = daemon.shutdown();
    addresses
}

/// Marks known devices still at their address as seen, and matches new
/// addresses with the remembered devices that have not been found yet.
async fn refresh(addresses: Vec<(IpAddr, Option<u32>)>) {
    let now = Instant::now();
    let mut claimed = HashSet::new();
    if let Ok(mut map) = found().lock() {
        for device in map.values_mut() {
            if addresses.iter().any(|(ip, _)| *ip == device.addr) {
                device.seen = now;
                claimed.insert(device.addr);
            }
        }
    }

    let skip = via_usbmuxd().lock().map(|s| s.clone()).unwrap_or_default();
    let mut candidates = known()
        .lock()
        .map(|set| {
            set.iter()
                .filter(|u| !skip.contains(*u))
                .cloned()
                .collect::<Vec<_>>()
        })
        .unwrap_or_default();
    candidates.retain(|udid| device(udid).is_none());
    let open = addresses
        .into_iter()
        .filter(|(ip, _)| !claimed.contains(ip))
        .collect::<Vec<_>>();
    if candidates.is_empty() || open.is_empty() {
        return;
    }

    let Ok(mut usbmuxd) = UsbmuxdConnection::default().await else {
        return;
    };
    for udid in candidates {
        let Ok(pairing_file) = usbmuxd.get_pair_record(&udid).await else {
            continue;
        };
        for &(addr, scope_id) in &open {
            if claimed.contains(&addr) {
                continue;
            }
            let attempt = tokio::time::timeout(
                CONNECT_TIMEOUT * 2,
                identify(&udid, addr, scope_id, &pairing_file),
            )
            .await;
            if let Ok(Some(device)) = attempt {
                claimed.insert(addr);
                if let Ok(mut map) = found().lock() {
                    map.insert(udid.clone(), device);
                }
                break;
            }
        }
    }
}

/// Opens a lockdown session at `addr` with the pairing record of `udid`.
/// Only the device the record belongs to accepts it.
async fn identify(
    udid: &str,
    addr: IpAddr,
    scope_id: Option<u32>,
    pairing_file: &PairingFile,
) -> Option<WifiDevice> {
    let provider = TcpProvider {
        addr,
        scope_id,
        pairing_file: pairing_file.clone(),
        label: "preen".to_string(),
    };
    let mut lockdown = tokio::time::timeout(CONNECT_TIMEOUT, LockdownClient::connect(&provider))
        .await
        .ok()?
        .ok()?;
    lockdown.start_session(pairing_file).await.ok()?;
    if string_value(&mut lockdown, "UniqueDeviceID")
        .await
        .as_deref()
        != Some(udid)
    {
        return None;
    }
    let name = string_value(&mut lockdown, "DeviceName")
        .await
        .unwrap_or_else(|| udid.to_string());
    let product_type = string_value(&mut lockdown, "ProductType")
        .await
        .unwrap_or_default();
    let product_version = string_value(&mut lockdown, "ProductVersion")
        .await
        .unwrap_or_default();
    Some(WifiDevice {
        udid: udid.to_string(),
        name,
        product_type,
        product_version,
        addr,
        scope_id,
        pairing_file: pairing_file.clone(),
        seen: Instant::now(),
    })
}

async fn string_value(lockdown: &mut LockdownClient, key: &str) -> Option<String> {
    lockdown
        .get_value(Some(key), None)
        .await
        .ok()
        .and_then(|v| v.as_string().map(str::to_owned))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_real_udids_are_remembered() {
        assert!(is_udid("00008120-001A2B3C4D5E6F70"));
        assert!(is_udid("0123456789abcdef0123456789abcdef01234567"));
        assert!(!is_udid("ea:4a:12:e4:39:f0"));
        assert!(!is_udid("short"));
        assert!(!is_udid("../../etc/passwd-0000000000000000"));
    }
}
