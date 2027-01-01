// SPDX-License-Identifier: GPL-3.0-or-later
//! Bonjour answers handed in by the app. iOS keeps raw multicast, which
//! `mdns-sd` needs, for apps with an entitlement of its own, so Preen on the
//! iPhone browses with the system's Bonjour API and passes what it finds here.
//! Which answer belongs to which paired device is still decided in this crate.
//! The Mac app never calls this and keeps browsing with `mdns-sd`.

use std::collections::HashMap;
use std::net::{IpAddr, SocketAddr, SocketAddrV6};
use std::os::raw::c_char;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use idevice::remote_pairing::PeerDevice;
use serde::Deserialize;

use crate::{err_json, estr, ffi_guard, from_c, AppleTvCandidate};

const MANUAL_PAIRING: &str = "_remotepairing-manual-pairing._tcp";
const REMOTE_PAIRING: &str = "_remotepairing._tcp";
/// The app starts browsing together with the call that needs the answer, and a
/// sleeping Apple TV takes a moment.
const WAIT: Duration = Duration::from_secs(8);
const POLL: Duration = Duration::from_millis(100);

#[derive(Clone, Debug, Deserialize, PartialEq)]
struct Address {
    ip: IpAddr,
    /// The interface of a link-local IPv6 address.
    #[serde(default)]
    scope: u32,
}

/// A resolved Bonjour service.
#[derive(Clone, Debug, Deserialize, PartialEq)]
struct Service {
    #[serde(rename = "type")]
    kind: String,
    name: String,
    port: u16,
    #[serde(default)]
    addresses: Vec<Address>,
    #[serde(default)]
    txt: HashMap<String, String>,
}

impl Service {
    fn is(&self, kind: &str) -> bool {
        self.kind.trim_end_matches('.') == kind
    }

    /// IPv4 first, like for the services the Mac finds.
    fn address(&self) -> Option<SocketAddr> {
        let address = self
            .addresses
            .iter()
            .find(|address| address.ip.is_ipv4())
            .or_else(|| self.addresses.first())?;
        Some(match address.ip {
            IpAddr::V6(ip) => SocketAddrV6::new(ip, self.port, 0, address.scope).into(),
            ip => SocketAddr::new(ip, self.port),
        })
    }
}

/// None until the app has passed something for the first time.
static SERVICES: Mutex<Option<Vec<Service>>> = Mutex::new(None);

/// Whether the app browses instead of this crate.
pub(crate) fn is_app_browsing() -> bool {
    cfg!(target_os = "ios") || SERVICES.lock().is_ok_and(|services| services.is_some())
}

fn current() -> Result<Vec<Service>, String> {
    Ok(SERVICES.lock().map_err(estr)?.clone().unwrap_or_default())
}

/// The Apple TVs in pairing mode, by name.
pub(crate) fn apple_tvs() -> Result<Vec<AppleTvCandidate>, String> {
    Ok(candidates(&current()?))
}

fn candidates(services: &[Service]) -> Vec<AppleTvCandidate> {
    let mut found = services
        .iter()
        .filter(|service| service.is(MANUAL_PAIRING))
        .filter_map(|service| {
            Some(AppleTvCandidate {
                id: format!("{}.{MANUAL_PAIRING}", service.name),
                name: service.txt.get("name").unwrap_or(&service.name).clone(),
                address: service.address()?,
            })
        })
        .collect::<Vec<_>>();
    found.sort_by_key(|candidate| candidate.name.to_lowercase());
    found
}

/// Waits until the device with this key answers.
pub(crate) async fn find(alt_irk: &[u8]) -> Result<Option<SocketAddr>, String> {
    let deadline = Instant::now() + WAIT;
    loop {
        let found = paired(&current()?, alt_irk);
        if found.is_some() || Instant::now() >= deadline {
            return Ok(found);
        }
        tokio::time::sleep(POLL).await;
    }
}

/// The address of the service whose tag was made with this device's key.
fn paired(services: &[Service], alt_irk: &[u8]) -> Option<SocketAddr> {
    services
        .iter()
        .filter(|service| service.is(REMOTE_PAIRING))
        .filter(
            |service| match (service.txt.get("identifier"), service.txt.get("authTag")) {
                (Some(identifier), Some(tag)) => {
                    PeerDevice::validate_auth_tag(alt_irk, identifier, tag)
                }
                _ => false,
            },
        )
        .find_map(Service::address)
}

/// Takes the services the app sees now, in place of the ones before:
/// `[{"type","name","port","addresses":[{"ip","scope"}],"txt":{}}]`.
/// Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_set_nearby_services(services: *const c_char) -> *mut c_char {
    let services = from_c(services);
    ffi_guard(|| {
        let result = serde_json::from_str::<Vec<Service>>(&services)
            .map_err(|error| format!("invalid service list: {error}"))
            .and_then(|list| {
                *SERVICES.lock().map_err(estr)? = Some(list);
                Ok(())
            });
        match result {
            Ok(()) => "{\"ok\":true}".to_string(),
            Err(error) => err_json(&error),
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The key, identifier and tag of the test in the idevice crate.
    const KEY: [u8; 16] = [
        0x32, 0x0a, 0x7a, 0x64, 0x63, 0xf3, 0x5c, 0xcd, 0xa4, 0xbb, 0xd6, 0xeb, 0xe3, 0xab, 0xec,
        0x8b,
    ];

    fn services() -> Vec<Service> {
        serde_json::from_str(
            r#"[
            {"type":"_remotepairing._tcp.","name":"other","port":1,
             "addresses":[{"ip":"192.168.1.5"}],
             "txt":{"identifier":"2BE6E510-0325-4365-923E-B14C6F57DB3A","authTag":"AAAAAAAA"}},
            {"type":"_remotepairing._tcp.","name":"without text","port":2,
             "addresses":[{"ip":"192.168.1.6"}]},
            {"type":"_remotepairing._tcp.","name":"paired","port":49152,
             "addresses":[{"ip":"fe80::1","scope":4},{"ip":"192.168.1.7"}],
             "txt":{"identifier":"2BE6E510-0325-4365-923E-B14C6F57DB3A","authTag":"kXjlTr2l"}},
            {"type":"_remotepairing-manual-pairing._tcp","name":"b","port":3,
             "addresses":[{"ip":"fe80::2","scope":7}],"txt":{"name":"Salon"}},
            {"type":"_remotepairing-manual-pairing._tcp","name":"Bedroom","port":4,
             "addresses":[{"ip":"192.168.1.8"}]},
            {"type":"_remotepairing-manual-pairing._tcp","name":"unresolved","port":5}
            ]"#,
        )
        .unwrap()
    }

    #[test]
    fn finds_the_paired_device_by_its_tag() {
        let found = paired(&services(), &KEY);
        assert_eq!(found, Some("192.168.1.7:49152".parse().unwrap()));
        assert_eq!(paired(&services(), &[0; 16]), None);
        assert_eq!(paired(&[], &KEY), None);
    }

    #[test]
    fn lists_only_devices_in_pairing_mode() {
        let found = candidates(&services());
        let names = found.iter().map(|tv| tv.name.as_str()).collect::<Vec<_>>();
        assert_eq!(names, ["Bedroom", "Salon"]);
        assert_eq!(found[0].id, "Bedroom._remotepairing-manual-pairing._tcp");
        // A link-local address is of no use without its interface.
        let SocketAddr::V6(address) = found[1].address else {
            panic!("not IPv6")
        };
        assert_eq!((address.scope_id(), address.port()), (7, 3));
    }

    #[test]
    fn refuses_a_list_it_cannot_read() {
        for text in ["", "{}", r#"[{"type":"a","name":"b","port":70000}]"#] {
            assert!(serde_json::from_str::<Vec<Service>>(text).is_err());
        }
    }
}
