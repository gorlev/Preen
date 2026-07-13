// SPDX-License-Identifier: GPL-3.0-or-later
//! C FFI over the `idevice` crate: list USB/network devices and install a
//! signed .ipa. Consumed by Preen's Swift layer through `preen_idevice.h`.

use std::ffi::{CStr, CString};
use std::os::raw::c_char;

use idevice::{
    afc::{opcode::AfcFopenMode, AfcClient},
    installation_proxy::InstallationProxyClient,
    lockdown::LockdownClient,
    provider::IdeviceProvider,
    usbmuxd::{Connection, UsbmuxdAddr, UsbmuxdConnection},
    IdeviceService,
};

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_multi_thread()
        .enable_all()
        .build()
        .expect("failed to build tokio runtime")
}

fn into_c(s: String) -> *mut c_char {
    CString::new(s).unwrap_or_default().into_raw()
}

fn from_c(ptr: *const c_char) -> String {
    if ptr.is_null() {
        return String::new();
    }
    unsafe { CStr::from_ptr(ptr) }.to_string_lossy().into_owned()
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
#[no_mangle]
pub extern "C" fn preen_string_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)) };
    }
}

/// Returns a JSON array of connected devices, or `{"error":"..."}`.
/// The caller owns the returned string and must free it with `preen_string_free`.
#[no_mangle]
pub extern "C" fn preen_idevice_list_json() -> *mut c_char {
    match runtime().block_on(list_devices()) {
        Ok(json) => into_c(json),
        Err(e) => into_c(err_json(&e)),
    }
}

/// Installs the signed .ipa at `ipa_path` onto the device with `udid`.
/// Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_install(udid: *const c_char, ipa_path: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    let path = from_c(ipa_path);
    match runtime().block_on(install(udid, path)) {
        Ok(()) => into_c("{\"ok\":true}".to_string()),
        Err(e) => into_c(err_json(&e)),
    }
}

/// Enables Wi-Fi (network) visibility for the device with `udid`, so it shows
/// up over the network after being unplugged. Requires a USB-trusted device.
#[no_mangle]
pub extern "C" fn preen_idevice_enable_wifi(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    match runtime().block_on(enable_wifi(udid)) {
        Ok(()) => into_c("{\"ok\":true}".to_string()),
        Err(e) => into_c(err_json(&e)),
    }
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
pub extern "C" fn preen_idevice_uninstall(udid: *const c_char, bundle_id: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    let bundle_id = from_c(bundle_id);
    match runtime().block_on(uninstall(udid, bundle_id)) {
        Ok(()) => into_c("{\"ok\":true}".to_string()),
        Err(e) => into_c(err_json(&e)),
    }
}

async fn uninstall(udid: String, bundle_id: String) -> Result<(), String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let dev = usbmuxd.get_device(&udid).await.map_err(estr)?;
    let provider = dev.to_provider(UsbmuxdAddr::default(), "preen");
    let mut inst = InstallationProxyClient::connect(&provider).await.map_err(estr)?;
    inst.uninstall(bundle_id, None).await.map_err(estr)?;
    Ok(())
}

async fn list_devices() -> Result<String, String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let devices = usbmuxd.get_devices().await.map_err(estr)?;

    let mut items: Vec<String> = Vec::new();
    for dev in devices {
        let connection = match &dev.connection_type {
            Connection::Usb => "usb",
            Connection::Network(_) => "network",
            Connection::Unknown(_) => "unknown",
        };
        let provider = dev.to_provider(UsbmuxdAddr::default(), "preen");
        let (name, product_type, product_version) = device_info(&provider).await;
        items.push(format!(
            "{{\"udid\":{},\"connection\":{},\"name\":{},\"productType\":{},\"productVersion\":{}}}",
            json_str(&dev.udid),
            json_str(connection),
            json_str(&name.unwrap_or_else(|| dev.udid.clone())),
            json_str(&product_type.unwrap_or_default()),
            json_str(&product_version.unwrap_or_default()),
        ));
    }
    Ok(format!("[{}]", items.join(",")))
}

/// Best-effort lockdown query for display fields. Requires the device to be
/// paired/trusted; any failure is non-fatal and yields `None`.
async fn device_info<P: IdeviceProvider>(provider: &P) -> (Option<String>, Option<String>, Option<String>) {
    let mut lockdown = match LockdownClient::connect(provider).await {
        Ok(client) => client,
        Err(_) => return (None, None, None),
    };
    // `get_value` yields a plist::Value; `.as_string()` resolves via method lookup.
    let name = lockdown.get_value(Some("DeviceName"), None).await
        .ok().and_then(|v| v.as_string().map(str::to_owned));
    let product_type = lockdown.get_value(Some("ProductType"), None).await
        .ok().and_then(|v| v.as_string().map(str::to_owned));
    let product_version = lockdown.get_value(Some("ProductVersion"), None).await
        .ok().and_then(|v| v.as_string().map(str::to_owned));
    (name, product_type, product_version)
}

async fn install(udid: String, ipa_path: String) -> Result<(), String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
    let dev = usbmuxd.get_device(&udid).await.map_err(estr)?;
    let provider = dev.to_provider(UsbmuxdAddr::default(), "preen");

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
    let mut afc = AfcClient::connect(&provider).await.map_err(estr)?;
    let _ = afc.mk_dir("PublicStaging").await; // ignore "already exists"
    let mut fd = afc.open(&remote, AfcFopenMode::WrOnly).await.map_err(estr)?;
    fd.write_entire(&bytes).await.map_err(estr)?;
    fd.close().await.map_err(estr)?;

    // Ask installd to install the staged package.
    let mut inst = InstallationProxyClient::connect(&provider).await.map_err(estr)?;
    inst.install_with_callback(remote, None, |(_progress, _state): (u64, ())| async {}, ())
        .await
        .map_err(estr)?;
    Ok(())
}

fn estr<E: std::fmt::Display>(e: E) -> String {
    e.to_string()
}
