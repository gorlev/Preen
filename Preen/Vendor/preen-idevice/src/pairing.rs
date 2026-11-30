// SPDX-License-Identifier: GPL-3.0-or-later
//! RemotePairing records for iPhones and iPads.
//!
//! From iOS 26.4 on, a device reached over Wi-Fi with the classic lockdown
//! pairing record only streams its log: the services that install and list
//! apps hang up as soon as they are spoken to. Over Wi-Fi those services are
//! only reachable through the RemotePairing tunnel, the way an Apple TV is
//! reached, and that needs a RemotePairing record of Preen's own (macOS keeps
//! its records to itself). On iOS 27 the device starts the pairing: Preen
//! advertises itself as a pairable host, the user picks it on the device under
//! Settings > Privacy & Security > Developer Mode > Devices and types the code
//! Preen shows. The device then sits next to the paired Apple TVs and is used
//! through the same tunnel.

use std::net::{Ipv4Addr, Ipv6Addr};
use std::os::raw::c_char;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::Duration;

use idevice::remote_pairing::{
    PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket, PAIRABLE_HOST_SERVICE_TYPE,
};
use mdns_sd::{ServiceDaemon, ServiceInfo};
use tokio::net::TcpListener;

use crate::{
    err_json, estr, from_c, into_c, pairing_session, panic_message, register_remote_device,
    runtime, PairingPhase, RemoteDevice, HOST_LABEL,
};

/// How long Preen stays visible on the device's list of computers.
const ADVERTISING_TIMEOUT: Duration = Duration::from_secs(300);
const CANCEL_POLL: Duration = Duration::from_millis(300);
const CANCELLED: &str = "pairing was cancelled";

/// Makes this Mac show up on iPhones and iPads (iOS 27 and later) under
/// Settings > Privacy & Security > Developer Mode > Devices, and pairs with
/// the device whose user picks it. `host_name` is the name shown there.
/// Progress comes from `preen_idevice_apple_tv_pairing_status_json`: the state
/// is "advertising" until a device connects, then "showingCode" with the
/// "code" to type on the device, then "paired" or "error".
#[no_mangle]
pub extern "C" fn preen_idevice_start_device_pairing(host_name: *const c_char) -> *mut c_char {
    let mut host_name = from_c(host_name).trim().to_string();
    if host_name.is_empty() {
        host_name = HOST_LABEL.to_string();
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
        session.phase = PairingPhase::Advertising {
            name: host_name.clone(),
        };
        session.pin_sender = None;
        session.generation
    };

    thread::spawn(move || {
        let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            runtime().block_on(async {
                match tokio::time::timeout(
                    ADVERTISING_TIMEOUT,
                    accept_device(&host_name, generation),
                )
                .await
                {
                    Ok(result) => result,
                    Err(_) => Err("no device asked to pair in time".to_string()),
                }
            })
        }))
        .unwrap_or_else(|payload| Err(panic_message(payload.as_ref())));

        if let Ok(mut session) = pairing_session().lock() {
            if session.generation != generation {
                return;
            }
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

fn is_current(generation: u64) -> bool {
    pairing_session()
        .lock()
        .map(|session| session.generation == generation)
        .unwrap_or(false)
}

async fn until_cancelled(generation: u64) {
    while is_current(generation) {
        tokio::time::sleep(CANCEL_POLL).await;
    }
}

/// The Bonjour record that makes this Mac a pairing target; gone when dropped.
struct Advertisement {
    daemon: ServiceDaemon,
    fullname: String,
}

impl Advertisement {
    fn start(info: &PairableHostInfo, identifier: &str, port: u16) -> Result<Self, String> {
        let records = info.mdns_txt_records(identifier);
        let properties = records
            .iter()
            .map(|(key, value)| (key.as_str(), value.as_str()))
            .collect::<Vec<_>>();
        let daemon = ServiceDaemon::new().map_err(estr)?;
        // The service type is longer than the 15 characters DNS-SD allows by default.
        daemon.set_service_name_len_max(30).map_err(estr)?;
        let short = identifier.get(..8).unwrap_or(identifier).to_lowercase();
        let service = ServiceInfo::new(
            PAIRABLE_HOST_SERVICE_TYPE,
            identifier,
            &format!("preen-{short}.local."),
            "",
            port,
            &properties[..],
        )
        .map_err(estr)?
        .enable_addr_auto();
        let fullname = service.get_fullname().to_string();
        daemon.register(service).map_err(estr)?;
        Ok(Self { daemon, fullname })
    }
}

impl Drop for Advertisement {
    fn drop(&mut self) {
        if let Ok(receiver) = self.daemon.unregister(&self.fullname) {
            let _ = receiver.recv_timeout(Duration::from_secs(1));
        }
        let _ = self.daemon.shutdown();
    }
}

async fn accept_device(host_name: &str, generation: u64) -> Result<RemoteDevice, String> {
    let listener = match TcpListener::bind((Ipv6Addr::UNSPECIFIED, 0)).await {
        Ok(listener) => listener,
        Err(_) => TcpListener::bind((Ipv4Addr::UNSPECIFIED, 0))
            .await
            .map_err(estr)?,
    };
    let port = listener.local_addr().map_err(estr)?.port();

    // A fresh identity for every session: a device that paired before simply
    // sees a new computer and pairs again.
    let identity = RpPairingFile::generate(HOST_LABEL);
    let info = PairableHostInfo::generate(host_name, mac_model());
    let _advertisement = Advertisement::start(&info, identity.identifier(), port)?;

    let mut waiting = None;
    loop {
        let stream = match waiting.take() {
            Some(stream) => stream,
            None => tokio::select! {
                accepted = listener.accept() => accepted.map_err(estr)?.0,
                _ = until_cancelled(generation) => return Err(CANCELLED.to_string()),
            },
        };

        let mut pairing_file = identity.clone();
        let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info.clone());
        let code_shown = Arc::new(AtomicBool::new(false));
        let shown = code_shown.clone();
        let outcome = {
            let exchange = host.accept(&mut pairing_file, move |code| async move {
                shown.store(true, Ordering::SeqCst);
                if let Ok(mut session) = pairing_session().lock() {
                    if session.generation == generation {
                        session.phase = PairingPhase::ShowingCode { code };
                    }
                }
            });
            tokio::pin!(exchange);
            loop {
                tokio::select! {
                    outcome = &mut exchange => break Some(outcome),
                    newer = listener.accept() => match newer {
                        // A silent connection must not keep the device that
                        // really wants to pair waiting; once a code is on
                        // screen that exchange is the one that counts.
                        Ok((newer, _)) if !code_shown.load(Ordering::SeqCst) => {
                            waiting = Some(newer);
                            break None;
                        }
                        Ok(_) => {}
                        Err(_) => tokio::time::sleep(CANCEL_POLL).await,
                    },
                    _ = until_cancelled(generation) => return Err(CANCELLED.to_string()),
                }
            }
        };

        match outcome {
            None => continue,
            Some(Ok(peer)) => {
                let device = RemoteDevice {
                    udid: peer.remotepairing_udid,
                    name: peer.name,
                    model: peer.model,
                    product_version: String::new(),
                    pairing_file,
                };
                return register_remote_device(device).await;
            }
            // A connection that ends before a code is on screen (a device
            // only looking, a port scan) must not end the session.
            Some(Err(_)) if !code_shown.load(Ordering::SeqCst) => continue,
            Some(Err(error)) => return Err(estr(error)),
        }
    }
}

/// This Mac's model identifier ("Mac16,1"); the device lists the computer
/// with a matching picture.
fn mac_model() -> String {
    std::process::Command::new("/usr/sbin/sysctl")
        .args(["-n", "hw.model"])
        .output()
        .ok()
        .and_then(|output| String::from_utf8(output.stdout).ok())
        .map(|model| model.trim().to_string())
        .filter(|model| {
            !model.is_empty() && model.chars().all(|c| c.is_ascii_alphanumeric() || c == ',')
        })
        .unwrap_or_else(|| "Mac17,7".to_string())
}

/// Whether a device with this system version needs a RemotePairing record to
/// install and list apps over Wi-Fi (iOS 26.4 and later; before that the
/// lockdown record is enough).
pub(crate) fn wifi_needs_pairing(product_version: &str) -> bool {
    version(product_version) >= (26, 4)
}

fn version(product_version: &str) -> (u32, u32) {
    let mut parts = product_version
        .split('.')
        .map(|part| part.parse::<u32>().unwrap_or(0));
    (parts.next().unwrap_or(0), parts.next().unwrap_or(0))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wifi_needs_a_pairing_from_ios_26_4() {
        assert!(wifi_needs_pairing("26.4"));
        assert!(wifi_needs_pairing("27.0.1"));
        assert!(!wifi_needs_pairing("26.3.1"));
        assert!(!wifi_needs_pairing("18.6"));
    }

    #[test]
    fn the_mac_model_is_an_identifier() {
        let model = mac_model();
        assert!(!model.is_empty());
        assert!(!model.contains(' '));
    }
}
