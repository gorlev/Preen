// SPDX-License-Identifier: GPL-3.0-or-later
//! Live device syslog: one streaming session at a time.
//!
//! A worker thread owns the device connection and pushes records into a
//! bounded, mutex-guarded queue. The FFI read call only drains that queue, so
//! the UI can poll it cheaply from any thread without touching the device.

use std::collections::VecDeque;
use std::os::raw::c_char;
use std::sync::mpsc;
use std::sync::{Mutex, MutexGuard, OnceLock};
use std::thread;
use std::time::Duration;

use idevice::{
    syslog_relay::SyslogRelayClient,
    usbmuxd::{UsbmuxdAddr, UsbmuxdConnection},
    IdeviceService,
};
use tokio::sync::oneshot;

use crate::{
    err_json, estr, ffi_guard, from_c, json_str, open_remote_link, panic_message, remote_devices,
    RemoteLink,
};

/// Records kept while the reader is ahead of the UI; older ones are dropped.
const MAX_PENDING_LINES: usize = 20_000;
/// Bounds the usbmuxd + lockdown handshake and the RSD service checkin.
const SYSLOG_CONNECT_TIMEOUT: Duration = Duration::from_secs(15);
/// How long the start call waits for the worker to report the handshake
/// result. The worker's own timeouts normally fire well before this.
const START_WAIT: Duration = Duration::from_secs(60);

struct SyslogSession {
    generation: u64,
    lines: VecDeque<String>,
    dropped: u64,
    running: bool,
    error: Option<String>,
    stop: Option<oneshot::Sender<()>>,
}

static SYSLOG_SESSION: OnceLock<Mutex<SyslogSession>> = OnceLock::new();

fn session() -> MutexGuard<'static, SyslogSession> {
    let mutex = SYSLOG_SESSION.get_or_init(|| {
        Mutex::new(SyslogSession {
            generation: 0,
            lines: VecDeque::new(),
            dropped: 0,
            running: false,
            error: None,
            stop: None,
        })
    });
    // The guarded state stays consistent even if a holder panicked, so keep
    // serving it rather than failing every later call.
    mutex
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Runs `body` on the session state only if `generation` is still current.
fn with_current(generation: u64, body: impl FnOnce(&mut SyslogSession)) {
    let mut state = session();
    if state.generation == generation {
        body(&mut state);
    }
}

fn push_line(state: &mut SyslogSession, line: String) {
    if state.lines.len() >= MAX_PENDING_LINES {
        state.lines.pop_front();
        state.dropped = state.dropped.saturating_add(1);
    }
    state.lines.push_back(line);
}

/// Starts streaming the syslog of the device with `udid`, replacing any
/// previous session. Blocks until the connection is established or fails.
/// Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_syslog_start(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| match start(udid) {
        Ok(()) => "{\"ok\":true}".to_string(),
        Err(e) => err_json(&e),
    })
}

/// Drains up to `max_lines` buffered records without blocking on the device.
/// Returns `{"lines":[...],"dropped":N,"running":bool,"error":"..."?}`, where
/// `dropped` counts records discarded since the previous read.
#[no_mangle]
pub extern "C" fn preen_idevice_syslog_read(max_lines: u32) -> *mut c_char {
    ffi_guard(|| read(max_lines as usize))
}

/// Stops the current session, if any. Records already buffered stay readable
/// until the next start. Returns `{"ok":true}`.
#[no_mangle]
pub extern "C" fn preen_idevice_syslog_stop() -> *mut c_char {
    ffi_guard(|| {
        stop_locked(&mut session());
        "{\"ok\":true}".to_string()
    })
}

fn stop_locked(state: &mut SyslogSession) {
    state.generation = state.generation.wrapping_add(1);
    if let Some(stop) = state.stop.take() {
        let _ = stop.send(());
    }
    state.running = false;
}

fn start(udid: String) -> Result<(), String> {
    if udid.is_empty() {
        return Err("device identifier is missing".to_string());
    }

    let (stop_sender, stop_receiver) = oneshot::channel();
    let generation = {
        let mut state = session();
        stop_locked(&mut state);
        state.lines.clear();
        state.dropped = 0;
        state.error = None;
        state.stop = Some(stop_sender);
        state.generation
    };

    let (ready_sender, ready_receiver) = mpsc::channel::<Result<(), String>>();
    let spawned = thread::Builder::new()
        .name("preen-syslog".to_string())
        .spawn(move || run_worker(udid, generation, stop_receiver, ready_sender));
    if let Err(error) = spawned {
        let message = estr(error);
        fail(generation, &message);
        return Err(message);
    }

    match ready_receiver.recv_timeout(START_WAIT) {
        Ok(result) => result,
        Err(mpsc::RecvTimeoutError::Timeout) => {
            let message = "connection to the device log timed out".to_string();
            with_current(generation, |state| {
                stop_locked(state);
                state.error = Some(message.clone());
            });
            Err(message)
        }
        // The worker exits without reporting only when it was stopped or
        // replaced while connecting.
        Err(mpsc::RecvTimeoutError::Disconnected) => {
            Err("device log session was stopped".to_string())
        }
    }
}

fn fail(generation: u64, message: &str) {
    with_current(generation, |state| {
        state.running = false;
        state.stop = None;
        state.error = Some(message.to_string());
    });
}

fn run_worker(
    udid: String,
    generation: u64,
    stop_receiver: oneshot::Receiver<()>,
    ready: mpsc::Sender<Result<(), String>>,
) {
    let outcome = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .map_err(estr)?;
        runtime.block_on(async {
            tokio::select! {
                result = stream(&udid, generation, &ready) => result,
                // Stopped or replaced: the caller already updated the state.
                _ = stop_receiver => Ok(()),
            }
        })
    }))
    .unwrap_or_else(|payload| Err(panic_message(payload.as_ref())));

    if let Err(message) = outcome {
        fail(generation, &message);
        // No-op once the handshake was reported; otherwise unblocks start.
        let _ = ready.send(Err(message));
    }
}

/// Connects, reports the handshake result, then reads until the device
/// disconnects. Returns the reason the stream ended.
async fn stream(
    udid: &str,
    generation: u64,
    ready: &mpsc::Sender<Result<(), String>>,
) -> Result<(), String> {
    // The tunnel behind an Apple TV relay must outlive the client.
    let (mut client, _link) = connect(udid).await?;
    with_current(generation, |state| state.running = true);
    let _ = ready.send(Ok(()));

    loop {
        let record = client
            .next()
            .await
            .map_err(|e| format!("device log connection ended: {e}"))?;
        let line = decode_vis(record.trim_end_matches(['\n', '\r', '\0']));
        if line.is_empty() {
            continue;
        }
        let mut state = session();
        if state.generation != generation {
            return Ok(());
        }
        push_line(&mut state, line);
    }
}

async fn connect(udid: &str) -> Result<(SyslogRelayClient, Option<RemoteLink>), String> {
    let remote = remote_devices().lock().map_err(estr)?.get(udid).cloned();
    if let Some(mut device) = remote {
        let mut link = open_remote_link(&mut device.pairing_file).await?;
        let client =
            match tokio::time::timeout(SYSLOG_CONNECT_TIMEOUT, link.service::<SyslogRelayClient>())
                .await
            {
                Ok(result) => result?,
                Err(_) => return Err("starting the Apple TV log service timed out".to_string()),
            };
        return Ok((client, Some(link)));
    }

    match tokio::time::timeout(SYSLOG_CONNECT_TIMEOUT, connect_usbmuxd(udid)).await {
        Ok(result) => result.map(|client| (client, None)),
        Err(_) => Err("connection to the device log timed out".to_string()),
    }
}

async fn connect_usbmuxd(udid: &str) -> Result<SyslogRelayClient, String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let device = usbmuxd.get_device(udid).await.map_err(estr)?;
    let provider = device.to_provider(UsbmuxdAddr::default(), "preen");
    SyslogRelayClient::connect(&provider).await.map_err(estr)
}

fn read(max_lines: usize) -> String {
    let (lines, dropped, running, error) = {
        let mut state = session();
        let count = max_lines.min(state.lines.len());
        let lines = state.lines.drain(..count).collect::<Vec<_>>();
        let dropped = std::mem::take(&mut state.dropped);
        (lines, dropped, state.running, state.error.clone())
    };

    let capacity = lines.iter().map(|line| line.len() + 3).sum::<usize>() + 64;
    let mut json = String::with_capacity(capacity);
    json.push_str("{\"lines\":[");
    for (index, line) in lines.iter().enumerate() {
        if index > 0 {
            json.push(',');
        }
        json.push_str(&json_str(line));
    }
    json.push_str(&format!("],\"dropped\":{dropped},\"running\":{running}"));
    if let Some(error) = error {
        json.push_str(",\"error\":");
        json.push_str(&json_str(&error));
    }
    json.push('}');
    json
}

/// Undoes the BSD `vis` meta encoding the relay applies to non-ASCII bytes
/// (`\M-x` and `\M^x`), so UTF-8 text such as "ü" reads normally again.
/// Control-character escapes (`\^x`) are left as they are.
fn decode_vis(raw: &str) -> String {
    if !raw.contains("\\M") {
        return raw.to_string();
    }
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut index = 0;
    while index < bytes.len() {
        if index + 3 < bytes.len() && bytes[index] == b'\\' && bytes[index + 1] == b'M' {
            let value = bytes[index + 3];
            let decoded = match bytes[index + 2] {
                b'-' if (0x20..0x7f).contains(&value) => Some(value | 0x80),
                b'^' if (0x3f..0x60).contains(&value) => Some((value ^ 0x40) | 0x80),
                _ => None,
            };
            if let Some(byte) = decoded {
                out.push(byte);
                index += 4;
                continue;
            }
        }
        out.push(bytes[index]);
        index += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn vis_meta_sequences_decode_to_utf8() {
        assert_eq!(decode_vis("Merhaba d\\M-C\\M-<nya"), "Merhaba dünya");
        assert_eq!(decode_vis("a \\M-b\\M^@\\M^S b"), "a \u{2013} b");
        assert_eq!(decode_vis("plain \\^[ text"), "plain \\^[ text");
        assert_eq!(decode_vis("trailing \\M"), "trailing \\M");
    }

    #[test]
    fn queue_drops_oldest_when_full() {
        let mut state = SyslogSession {
            generation: 0,
            lines: VecDeque::new(),
            dropped: 0,
            running: true,
            error: None,
            stop: None,
        };
        for index in 0..MAX_PENDING_LINES + 5 {
            push_line(&mut state, index.to_string());
        }
        assert_eq!(state.lines.len(), MAX_PENDING_LINES);
        assert_eq!(state.dropped, 5);
        assert_eq!(state.lines.front().map(String::as_str), Some("5"));
    }
}
