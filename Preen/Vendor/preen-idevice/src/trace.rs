// SPDX-License-Identifier: GPL-3.0-or-later
//! Log lines for the app's own log. The app registers a handler; without one
//! nothing is recorded. Lines never hold credentials or full UDIDs.

use std::ffi::CString;
use std::os::raw::c_char;
use std::sync::OnceLock;

type Handler = extern "C" fn(*const c_char);

static HANDLER: OnceLock<Handler> = OnceLock::new();

/// Registers the function that receives log lines. It is called from any
/// thread and must copy the text. Only the first call has an effect.
#[no_mangle]
pub extern "C" fn preen_set_log_handler(handler: Option<Handler>) {
    if let Some(handler) = handler {
        let _ = HANDLER.set(handler);
    }
}

pub(crate) fn note(message: impl AsRef<str>) {
    let Some(handler) = HANDLER.get() else {
        return;
    };
    if let Ok(text) = CString::new(message.as_ref()) {
        handler(text.as_ptr());
    }
}

/// The last four characters of a UDID, never more.
pub(crate) fn short(udid: &str) -> String {
    let start = udid.char_indices().rev().nth(3).map_or(0, |(at, _)| at);
    format!("…{}", &udid[start..])
}

#[cfg(test)]
mod tests {
    use super::short;

    #[test]
    fn udids_are_shortened() {
        assert_eq!(short("00008101-000A1B2C3D4E001F"), "…001F");
        assert_eq!(short("ab"), "…ab");
        assert_eq!(short(""), "…");
    }
}
