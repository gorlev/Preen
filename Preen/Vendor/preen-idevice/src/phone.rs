// SPDX-License-Identifier: GPL-3.0-or-later
//! Hands files to Preen on the iPhone and reads its state back, through the
//! phone app's container.
//!
//! A transfer carries this computer's Lockdown pairing record, whose private
//! keys open the phone. It goes from usbmuxd to the phone without touching
//! this computer's disk, and nothing from it is logged.

use std::os::raw::c_char;
use std::path::{Path, PathBuf};
use std::time::Duration;

use idevice::{usbmuxd::UsbmuxdConnection, IdeviceError};
use serde_json::json;

use crate::{
    appdata::{make_folder, AfcFiles, AppFiles, Connection, FileError, FileKind, Scope, CHUNK},
    appleid::write_private_file,
    block_on, enable_wifi, err_json, estr, ffi_guard, from_c,
    trace::{note, short},
};

const PAIRING_NAME: &str = "pairing.plist";
/// Added to the last file while it is written.
const PARTIAL_SUFFIX: &str = ".partial";
const USBMUXD_TIMEOUT: Duration = Duration::from_secs(10);
const WIFI_TIMEOUT: Duration = Duration::from_secs(15);

// --- Paths ------------------------------------------------------------------

/// Accepts only a path that stays inside the container and names something in
/// it: relative, without empty, "." or ".." parts.
fn check_container_path(path: &str) -> Result<(), String> {
    let inside = path.split('/').all(|part| !matches!(part, "" | "." | ".."));
    if inside {
        Ok(())
    } else {
        Err("the path inside the app's container is not valid".to_string())
    }
}

/// `path` and the folders above it, outermost first.
fn with_parents(path: &str) -> impl Iterator<Item = &str> {
    path.match_indices('/')
        .map(|(end, _)| &path[..end])
        .chain(std::iter::once(path))
}

// --- Push -------------------------------------------------------------------

/// What a folder on this computer holds, with paths relative to it.
#[derive(Debug, Default, PartialEq)]
struct Contents {
    /// Every folder comes before what is in it.
    folders: Vec<String>,
    files: Vec<String>,
}

/// Lists `directory` completely before the phone is touched. The file
/// `last_file` has to be directly in it and is left out of the list.
fn read_contents(directory: &Path, last_file: &str) -> Result<Contents, String> {
    let failed = |error: std::io::Error| format!("could not read the folder to copy: {error}");
    if last_file.contains('/') || check_container_path(last_file).is_err() {
        return Err("the name of the last file is not valid".to_string());
    }
    let mut contents = Contents::default();
    let mut found_last = false;
    let mut open = vec![String::new()];
    while let Some(folder) = open.pop() {
        for entry in std::fs::read_dir(directory.join(&folder)).map_err(failed)? {
            let entry = entry.map_err(failed)?;
            let name = entry
                .file_name()
                .into_string()
                .map_err(|_| "the folder to copy has a name that is not UTF-8".to_string())?;
            let path = if folder.is_empty() {
                name
            } else {
                format!("{folder}/{name}")
            };
            let kind = entry.file_type().map_err(failed)?;
            if kind.is_dir() {
                contents.folders.push(path.clone());
                open.push(path);
            } else if !kind.is_file() {
                return Err(format!("\"{path}\" is neither a file nor a folder"));
            } else if path == last_file {
                found_last = true;
            } else {
                contents.files.push(path);
            }
        }
    }
    if !found_last {
        return Err(format!("the folder to copy has no \"{last_file}\""));
    }
    let taken = |name: &String| name == PAIRING_NAME;
    if last_file == PAIRING_NAME
        || contents.files.iter().any(taken)
        || contents.folders.iter().any(taken)
    {
        return Err(format!(
            "the folder to copy already has a \"{PAIRING_NAME}\""
        ));
    }
    contents.folders.sort_unstable();
    contents.files.sort_unstable();
    Ok(contents)
}

fn write_failure(path: &str) -> impl Fn(FileError) -> String + '_ {
    move |error| format!("could not write \"/{path}\": {error}")
}

async fn remove_if_there(files: &mut impl AppFiles, path: &str) -> Result<(), String> {
    let removed = match files.info(path).await {
        Ok(info) => files.remove(path, info.kind).await,
        Err(error) => Err(error),
    };
    match removed {
        Ok(()) | Err(FileError::NotFound) => Ok(()),
        Err(error) => Err(format!("could not remove \"/{path}\": {error}")),
    }
}

async fn write_file(files: &mut impl AppFiles, path: &str, bytes: &[u8]) -> Result<(), String> {
    let handle = files.open_write(path).await.map_err(write_failure(path))?;
    let mut written = Ok(());
    for part in bytes.chunks(CHUNK) {
        written = files.write(handle, part).await;
        if written.is_err() {
            break;
        }
    }
    // The device only commits a file that is closed.
    let closed = files.close(handle).await;
    written.and(closed).map_err(write_failure(path))
}

/// Replaces `target` in the container with `contents` and the pairing record.
/// The last file marks a complete copy, so the old one goes before anything
/// else is changed and the new one appears, whole, after everything else.
async fn write_transfer(
    files: &mut impl AppFiles,
    directory: &Path,
    contents: &Contents,
    pairing_record: &[u8],
    target: &str,
    last_file: &str,
) -> Result<(), String> {
    let read = |path: &str| {
        std::fs::read(directory.join(path))
            .map_err(|error| format!("could not read \"{path}\": {error}"))
    };
    let marker = format!("{target}/{last_file}");
    let marker_bytes = read(last_file)?;

    remove_if_there(files, &marker).await?;
    remove_if_there(files, target).await?;
    for folder in with_parents(target) {
        make_folder(files, folder)
            .await
            .map_err(write_failure(folder))?;
    }
    for folder in &contents.folders {
        let folder = format!("{target}/{folder}");
        make_folder(files, &folder)
            .await
            .map_err(write_failure(&folder))?;
    }
    for file in &contents.files {
        write_file(files, &format!("{target}/{file}"), &read(file)?).await?;
    }
    write_file(files, &format!("{target}/{PAIRING_NAME}"), pairing_record).await?;

    let partial = format!("{marker}{PARTIAL_SUFFIX}");
    write_file(files, &partial, &marker_bytes).await?;
    files
        .rename(&partial, &marker)
        .await
        .map_err(write_failure(&marker))
}

/// This computer's pairing record of the phone, as a property list that names
/// the phone.
async fn pairing_record(udid: &str) -> Result<Vec<u8>, String> {
    let request = async {
        let mut usbmuxd = UsbmuxdConnection::default().await.map_err(estr)?;
        let mut record = usbmuxd
            .get_pair_record(udid)
            .await
            .map_err(|error| match error {
                // The answer had no usable record; anything else is a failure
                // to ask for it.
                IdeviceError::UnexpectedResponse(_) => format!("no pairing record: {error}"),
                error => estr(error),
            })?;
        match &record.udid {
            Some(found) if !found.eq_ignore_ascii_case(udid) => {
                return Err("no pairing record: it belongs to another device".to_string());
            }
            // The record itself may not say which device it is for.
            _ => record.udid = Some(udid.to_string()),
        }
        record
            .serialize()
            .map_err(|_| "the pairing record could not be encoded".to_string())
    };
    tokio::time::timeout(USBMUXD_TIMEOUT, request)
        .await
        .map_err(|_| "reading the pairing record timed out".to_string())?
}

async fn push(
    udid: &str,
    bundle_id: &str,
    directory: &Path,
    target: &str,
    last_file: &str,
) -> Result<(), String> {
    check_container_path(target)?;
    let contents = read_contents(directory, last_file)?;
    let record = pairing_record(udid).await?;

    let mut connection = Connection::open(udid).await?;
    let (afc, _) = connection
        .vend_first(udid, bundle_id, &[Scope::Container])
        .await?;
    let mut files = AfcFiles::new(afc, udid);
    write_transfer(&mut files, directory, &contents, &record, target, last_file).await?;

    // Often on already, and the user can turn it on elsewhere too.
    let wifi = tokio::time::timeout(WIFI_TIMEOUT, enable_wifi(udid.to_string()))
        .await
        .unwrap_or_else(|_| Err("timed out".to_string()));
    if let Err(error) = wifi {
        note(format!("phone transfer: Wi-Fi was not enabled: {error}"));
    }
    Ok(())
}

// --- Pull -------------------------------------------------------------------

/// The contents of the file at `path`, or `None` when it is not there.
async fn read_file(files: &mut impl AppFiles, path: &str) -> Result<Option<Vec<u8>>, String> {
    let failed = |error: FileError| format!("could not read \"/{path}\": {error}");
    match files.info(path).await {
        Ok(info) if info.kind == FileKind::File => {}
        Ok(_) => return Err(format!("\"/{path}\" is not a file")),
        Err(FileError::NotFound) => return Ok(None),
        Err(error) => return Err(failed(error)),
    }
    let handle = match files.open_read(path).await {
        Ok(handle) => handle,
        Err(FileError::NotFound) => return Ok(None),
        Err(error) => return Err(failed(error)),
    };
    let mut bytes = Vec::new();
    let result = loop {
        // A short answer is not the end of the file, only an empty one is.
        match files.read(handle).await {
            Ok(part) if part.is_empty() => break Ok(()),
            Ok(part) => bytes.extend(part),
            Err(error) => break Err(failed(error)),
        }
    };
    let closed = files.close(handle).await;
    result?;
    closed.map_err(failed)?;
    Ok(Some(bytes))
}

async fn pull(udid: &str, bundle_id: &str, path: &str, output: &Path) -> Result<bool, String> {
    check_container_path(path)?;
    let mut connection = Connection::open(udid).await?;
    let (afc, _) = connection
        .vend_first(udid, bundle_id, &[Scope::Container])
        .await?;
    let Some(bytes) = read_file(&mut AfcFiles::new(afc, udid), path).await? else {
        return Ok(false);
    };
    write_private_file(output, &bytes)
        .map_err(|error| format!("could not save the file: {error}"))?;
    Ok(true)
}

// --- C API ------------------------------------------------------------------

/// Copies the folder `directory` to `container_path` in the container of the
/// app with `bundle_id`, with this computer's pairing record, and writes
/// `last_file` after all others. Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_phone_push(
    udid: *const c_char,
    bundle_id: *const c_char,
    directory: *const c_char,
    container_path: *const c_char,
    last_file: *const c_char,
) -> *mut c_char {
    let (udid, bundle_id) = (from_c(udid), from_c(bundle_id));
    let directory = PathBuf::from(from_c(directory));
    let (target, last_file) = (from_c(container_path), from_c(last_file));
    ffi_guard(|| {
        note(format!("phone transfer: starting to {}", short(&udid)));
        match block_on(|| push(&udid, &bundle_id, &directory, &target, &last_file)) {
            Ok(()) => {
                note("phone transfer: done");
                "{\"ok\":true}".to_string()
            }
            Err(error) => {
                note(format!("phone transfer: FAILED: {error}"));
                err_json(&error)
            }
        }
    })
}

/// Tells whether this computer has the pairing record that `preen_phone_push`
/// needs. Returns `{"ok":true}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_phone_check_pairing(udid: *const c_char) -> *mut c_char {
    let udid = from_c(udid);
    ffi_guard(|| match block_on(|| pairing_record(&udid)) {
        Ok(_) => "{\"ok\":true}".to_string(),
        Err(error) => err_json(&error),
    })
}

/// Reads the file `container_path` of the app's container into `output_path`.
/// Returns `{"ok":true,"found":true|false}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_phone_pull(
    udid: *const c_char,
    bundle_id: *const c_char,
    container_path: *const c_char,
    output_path: *const c_char,
) -> *mut c_char {
    let (udid, bundle_id) = (from_c(udid), from_c(bundle_id));
    let (path, output) = (from_c(container_path), PathBuf::from(from_c(output_path)));
    ffi_guard(
        || match block_on(|| pull(&udid, &bundle_id, &path, &output)) {
            Ok(found) => json!({ "ok": true, "found": found }).to_string(),
            Err(error) => err_json(&error),
        },
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::appdata::tests::{FakeDevice, Node};

    const TARGET: &str = "Library/Application Support/Preen/Transfer";

    /// A folder to copy, removed again at the end of the test.
    struct Source(PathBuf);

    impl Source {
        fn new(name: &str, files: &[(&str, &[u8])]) -> Self {
            let root =
                std::env::temp_dir().join(format!("preen-phone-{name}-{}", std::process::id()));
            let _ = std::fs::remove_dir_all(&root);
            std::fs::create_dir_all(&root).unwrap();
            for (path, bytes) in files {
                let path = root.join(path);
                std::fs::create_dir_all(path.parent().unwrap()).unwrap();
                std::fs::write(path, bytes).unwrap();
            }
            Self(root)
        }
    }

    impl Drop for Source {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn transfer(device: &mut FakeDevice, source: &Source) -> Result<(), String> {
        let contents = read_contents(&source.0, "transfer.json")?;
        wait(write_transfer(
            device,
            &source.0,
            &contents,
            b"record",
            TARGET,
            "transfer.json",
        ))
    }

    fn wait<F: std::future::Future>(future: F) -> F::Output {
        crate::runtime().block_on(future)
    }

    fn phone() -> FakeDevice {
        let marker = format!("{TARGET}/transfer.json");
        let stale = format!("{TARGET}/AppleID/stale");
        FakeDevice::with(&[
            ("Library", Node::Folder),
            ("Library/Application Support", Node::Folder),
            ("Library/Application Support/Preen", Node::Folder),
            (
                "Library/Application Support/Preen/phone-state.json",
                Node::File(b"state".to_vec()),
            ),
            (TARGET, Node::Folder),
            (&format!("{TARGET}/AppleID"), Node::Folder),
            (&stale, Node::File(b"old".to_vec())),
            (&marker, Node::File(b"old".to_vec())),
        ])
    }

    #[test]
    fn paths_stay_in_the_container() {
        for path in ["a", TARGET, "a/..b/c.", ".hidden"] {
            assert!(check_container_path(path).is_ok(), "{path}");
        }
        for path in [
            "", "/", "/a", "a/", "a//b", "..", "../a", "a/../b", "a/..", "./a",
        ] {
            assert!(check_container_path(path).is_err(), "{path}");
        }
        assert_eq!(
            with_parents("a/b/c").collect::<Vec<_>>(),
            ["a", "a/b", "a/b/c"]
        );
    }

    #[test]
    fn folders_to_copy_are_checked_first() {
        let source = Source::new(
            "list",
            &[("transfer.json", b"{}"), ("b/c/d", b""), ("a", b"")],
        );
        let list = |last: &str| read_contents(&source.0, last);
        assert_eq!(
            list("transfer.json").unwrap(),
            Contents {
                folders: vec!["b".into(), "b/c".into()],
                files: vec!["a".into(), "b/c/d".into()],
            }
        );
        for last in ["", "missing", "b", "b/c/d", "../a", "."] {
            assert!(list(last).is_err(), "{last}");
        }
        std::os::unix::fs::symlink("/etc/hosts", source.0.join("link")).unwrap();
        assert!(list("transfer.json").is_err());

        let own_record = Source::new("own", &[("transfer.json", b""), (PAIRING_NAME, b"")]);
        assert!(read_contents(&own_record.0, "transfer.json").is_err());
        assert!(read_contents(&own_record.0, PAIRING_NAME).is_err());
    }

    #[test]
    fn the_last_file_goes_first_and_comes_last() {
        let big = vec![7; CHUNK + 5];
        let source = Source::new(
            "order",
            &[("transfer.json", b"new"), ("AppleID/session.plist", &big)],
        );
        let mut device = phone();
        transfer(&mut device, &source).unwrap();

        let marker = format!("{TARGET}/transfer.json");
        assert_eq!(
            device.log,
            [
                format!("remove {marker}"),
                format!("remove {TARGET}"),
                format!("write {TARGET}/AppleID/session.plist"),
                format!("write {TARGET}/pairing.plist"),
                format!("write {marker}.partial"),
                format!("rename {marker}.partial {marker}"),
            ]
        );
        let file = |path: &str| device.nodes.get(&format!("{TARGET}/{path}")).cloned();
        assert_eq!(file("transfer.json"), Some(Node::File(b"new".to_vec())));
        assert_eq!(file("pairing.plist"), Some(Node::File(b"record".to_vec())));
        assert_eq!(file("AppleID/session.plist"), Some(Node::File(big)));
        assert_eq!(file("AppleID/stale"), None);
        assert!(device
            .nodes
            .contains_key("Library/Application Support/Preen/phone-state.json"));

        // Into a container that has none of the folders yet.
        let mut empty = FakeDevice::default();
        transfer(&mut empty, &source).unwrap();
        assert!(empty.nodes.contains_key(&marker));
    }

    #[test]
    fn a_failed_copy_has_no_last_file() {
        let source = Source::new("failed", &[("transfer.json", b"new"), ("a", b"a")]);
        for path in ["a", "pairing.plist", "transfer.json.partial"] {
            let mut device = phone();
            device.unwritable = Some(format!("{TARGET}/{path}"));
            assert!(transfer(&mut device, &source).is_err(), "{path}");
            assert!(!device
                .nodes
                .contains_key(&format!("{TARGET}/transfer.json")));
        }
    }

    #[test]
    fn missing_files_are_not_an_error() {
        let mut device = phone();
        let mut read = |path: &str| wait(read_file(&mut device, path));
        assert_eq!(
            read("Library/Application Support/Preen/phone-state.json"),
            Ok(Some(b"state".to_vec()))
        );
        assert_eq!(read("Library/nothing/here"), Ok(None));
        assert!(read(TARGET).is_err());
    }
}
