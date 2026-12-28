// SPDX-License-Identifier: GPL-3.0-or-later
//! Saves this Mac's Lockdown pairing record of an iPhone or iPad to a file,
//! for the calls in `src/local.rs` that run on the device itself.
//!
//! ```text
//! cargo run --release --example export_pairing -- <UDID> <output path>
//! ```
//!
//! The device must have trusted this Mac before; it does not have to be
//! connected. The file holds private keys that open the device, so only its
//! owner may read it, and nothing from it is printed.

use std::fs::{self, OpenOptions};
use std::io::Write;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use idevice::usbmuxd::UsbmuxdConnection;

#[tokio::main]
async fn main() -> ExitCode {
    let arguments = std::env::args().skip(1).collect::<Vec<_>>();
    let [udid, output] = arguments.as_slice() else {
        eprintln!("usage: export_pairing <UDID> <output path>");
        return ExitCode::from(2);
    };
    match export(udid, Path::new(output)).await {
        Ok(()) => {
            println!("Saved the pairing record to {output}");
            ExitCode::SUCCESS
        }
        Err(error) => {
            eprintln!("The pairing record could not be saved: {error}");
            ExitCode::FAILURE
        }
    }
}

async fn export(udid: &str, output: &Path) -> Result<(), String> {
    let mut usbmuxd = UsbmuxdConnection::default().await.map_err(text)?;
    let mut record = usbmuxd.get_pair_record(udid).await.map_err(text)?;
    match &record.udid {
        Some(found) if found != udid => {
            return Err("the record belongs to another device".to_string());
        }
        // The record itself may not say which device it is for.
        _ => record.udid = Some(udid.to_string()),
    }
    write_private(output, &record.serialize().map_err(text)?).map_err(text)
}

/// Writes through a new file next to `output`, so the record never sits in a
/// file that others may read, even when `output` already exists.
fn write_private(output: &Path, bytes: &[u8]) -> std::io::Result<()> {
    let mut name = output.as_os_str().to_owned();
    name.push(".partial");
    let partial = PathBuf::from(name);
    let _ = fs::remove_file(&partial);
    let written = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&partial)
        .and_then(|mut file| file.write_all(bytes).and_then(|()| file.sync_all()))
        .and_then(|()| fs::rename(&partial, output));
    if written.is_err() {
        let _ = fs::remove_file(&partial);
    }
    written
}

fn text(error: impl std::fmt::Display) -> String {
    error.to_string()
}
