// SPDX-License-Identifier: GPL-3.0-or-later
//! Backs up the data of an installed app to a folder on the Mac and restores
//! it, through the device's house_arrest service. The whole data container is
//! open for apps signed for development; apps with file sharing open only their
//! Documents folder.
//!
//! A backup folder holds `files/<n>` with the file contents and `index.json`
//! with the paths. Names from the device never become names on the Mac: iOS is
//! case-sensitive, and a name must not decide where something is written.
//! `index.json` is written last, so a folder without it is not a backup.

use std::collections::HashSet;
use std::io::{Read, Write};
use std::os::raw::c_char;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use idevice::{
    afc::{
        errors::AfcError,
        opcode::{AfcFopenMode, AfcOpcode},
        packet::AfcPacket,
        AfcClient,
    },
    house_arrest::HouseArrestClient,
    provider::IdeviceProvider,
    IdeviceError, IdeviceService,
};
use serde::{Deserialize, Serialize};
use serde_json::json;
use tokio::sync::watch;

use crate::{
    block_on, err_json, estr, ffi_guard, from_c, lockdown_provider, open_remote_link,
    remote_device, wifi_error, RemoteLink, LINK_TIMEOUT,
};

const FORMAT_VERSION: u32 = 1;
const INDEX_NAME: &str = "index.json";
const BLOB_FOLDER: &str = "files";
/// Largest piece moved in one request; AFC takes no more than this.
pub(crate) const CHUNK: usize = 1024 * 1024;
/// How long one request may go unanswered. There is no limit on the whole
/// copy, which can take as long as the app has data.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(60);
/// How often a file that changes while it is copied is tried.
const COPY_ATTEMPTS: usize = 3;
const CANCELLED: &str = "cancelled";

/// Parts of a container the system rebuilds or keeps to itself.
const EXCLUDED: &[&str] = &[
    "tmp",
    "Library/Caches",
    "SystemData",
    "Library/SplashBoard",
    "Library/Saved Application State",
    ".com.apple.mobile_container_manager.metadata.plist",
    "StoreKit",
];

// --- Backup index -----------------------------------------------------------

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub(crate) enum Scope {
    Container,
    Documents,
}

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
enum EntryKind {
    File,
    Directory,
}

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
struct Entry {
    /// Relative to the container, in both scopes.
    path: String,
    kind: EntryKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    blob: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    size: Option<u64>,
    /// Unix seconds.
    #[serde(default)]
    modified: Option<i64>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Index {
    format_version: u32,
    bundle_identifier: String,
    scope: Scope,
    entries: Vec<Entry>,
}

// --- Running operation ------------------------------------------------------

/// Progress of one backup or restore, and the way to stop it.
struct Operation {
    phase: &'static str,
    files: AtomicU64,
    bytes: AtomicU64,
    total_bytes: AtomicU64,
    cancel: watch::Sender<bool>,
}

impl Operation {
    fn new(phase: &'static str) -> Self {
        Self {
            phase,
            files: AtomicU64::new(0),
            bytes: AtomicU64::new(0),
            total_bytes: AtomicU64::new(0),
            cancel: watch::Sender::new(false),
        }
    }

    fn check(&self) -> Result<(), String> {
        if *self.cancel.borrow() {
            Err(CANCELLED.to_string())
        } else {
            Ok(())
        }
    }

    fn report(&self, files: u64, bytes: u64) {
        self.files.store(files, Ordering::Relaxed);
        self.bytes.store(bytes, Ordering::Relaxed);
    }

    /// Runs `work` until it is done or the operation is cancelled, even while
    /// it waits for a device that does not answer.
    async fn cancellable<T>(
        &self,
        work: impl std::future::Future<Output = Result<T, String>>,
    ) -> Result<T, String> {
        let mut cancel = self.cancel.subscribe();
        tokio::select! {
            biased;
            _ = cancel.wait_for(|cancelled| *cancelled) => Err(CANCELLED.to_string()),
            result = work => result,
        }
    }
}

static CURRENT: Mutex<Option<Arc<Operation>>> = Mutex::new(None);

fn current() -> MutexGuard<'static, Option<Arc<Operation>>> {
    CURRENT
        .lock()
        .unwrap_or_else(|poisoned| poisoned.into_inner())
}

/// Holds the only slot for an operation and frees it when dropped, so a panic
/// cannot block later calls.
struct Running(Arc<Operation>);

impl Running {
    fn begin(phase: &'static str) -> Result<Self, String> {
        let mut slot = current();
        if slot.is_some() {
            return Err("another app data backup or restore is running".to_string());
        }
        let operation = Arc::new(Operation::new(phase));
        *slot = Some(operation.clone());
        Ok(Self(operation))
    }
}

impl Drop for Running {
    fn drop(&mut self) {
        *current() = None;
    }
}

// --- Device files -----------------------------------------------------------

#[derive(Debug)]
pub(crate) enum FileError {
    NotFound,
    /// The device answered this request with an error.
    Refused(String),
    /// The connection is unusable: nothing more can be asked over it.
    Broken(String),
}

impl std::fmt::Display for FileError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            FileError::NotFound => write!(f, "not found"),
            FileError::Refused(message) | FileError::Broken(message) => write!(f, "{message}"),
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) enum FileKind {
    File,
    Directory,
    /// A symbolic link or a special file.
    Other,
}

#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct FileInfo {
    pub(crate) kind: FileKind,
    size: u64,
    /// Nanoseconds since 1970.
    modified: Option<i64>,
}

impl FileInfo {
    fn modified_seconds(&self) -> Option<i64> {
        self.modified.map(|ns| ns.div_euclid(1_000_000_000))
    }
}

/// The file requests a backup and a restore need. Paths are relative to the
/// app's container; the empty path is the container itself.
pub(crate) trait AppFiles {
    async fn list(&mut self, path: &str) -> Result<Vec<String>, FileError>;
    async fn info(&mut self, path: &str) -> Result<FileInfo, FileError>;
    async fn make_dir(&mut self, path: &str) -> Result<(), FileError>;
    async fn open_read(&mut self, path: &str) -> Result<u64, FileError>;
    /// Creates the file or empties the one that is there.
    async fn open_write(&mut self, path: &str) -> Result<u64, FileError>;
    /// Reads up to `CHUNK` bytes; an empty answer is the end of the file.
    async fn read(&mut self, handle: u64) -> Result<Vec<u8>, FileError>;
    /// Writes at most `CHUNK` bytes.
    async fn write(&mut self, handle: u64, bytes: &[u8]) -> Result<(), FileError>;
    async fn close(&mut self, handle: u64) -> Result<(), FileError>;
    async fn set_modified(&mut self, path: &str, seconds: u64) -> Result<(), FileError>;
    /// Removes a file, or a folder with everything in it.
    async fn remove(&mut self, path: &str, kind: FileKind) -> Result<(), FileError>;
    /// Moves a file, replacing one that is at `target`.
    async fn rename(&mut self, path: &str, target: &str) -> Result<(), FileError>;
}

/// `AppFiles` over AFC. It sends plain requests with raw handles instead of
/// using the crate's file descriptor, which complains when it is dropped
/// unclosed; that is what happens when a copy is cancelled.
pub(crate) struct AfcFiles<'a> {
    afc: AfcClient,
    udid: &'a str,
    /// Set once an answer is missing or unreadable. A later answer could then
    /// belong to an earlier request, so nothing more is asked.
    broken: bool,
}

impl<'a> AfcFiles<'a> {
    pub(crate) fn new(afc: AfcClient, udid: &'a str) -> Self {
        Self {
            afc,
            udid,
            broken: false,
        }
    }

    async fn request(
        &mut self,
        opcode: AfcOpcode,
        header: Vec<u8>,
        payload: Vec<u8>,
    ) -> Result<AfcPacket, FileError> {
        if self.broken {
            return Err(FileError::Broken("the connection was lost".into()));
        }
        let request = self.afc.send_op(opcode, header, payload);
        let result = match tokio::time::timeout(REQUEST_TIMEOUT, request).await {
            Ok(Ok(packet)) => Ok(packet),
            Ok(Err(error)) => Err(file_error(self.udid, error)),
            Err(_) => Err(FileError::Broken("the device stopped answering".into())),
        };
        self.broken = matches!(result, Err(FileError::Broken(_)));
        result
    }

    async fn open(&mut self, path: &str, mode: AfcFopenMode) -> Result<u64, FileError> {
        let mut header = (mode as u64).to_le_bytes().to_vec();
        header.extend(device_path(path));
        let packet = self
            .request(AfcOpcode::FileOpen, header, Vec::new())
            .await?;
        packet
            .header_payload
            .first_chunk::<8>()
            .map(|bytes| u64::from_le_bytes(*bytes))
            .ok_or_else(|| FileError::Broken("the device sent no file handle".into()))
    }
}

fn file_error(udid: &str, error: IdeviceError) -> FileError {
    match error {
        IdeviceError::Afc(AfcError::ObjectNotFound) => FileError::NotFound,
        // These two mean the answer itself was unreadable.
        IdeviceError::Afc(error @ (AfcError::InvalidMagic | AfcError::UnknownOpcode)) => {
            FileError::Broken(estr(error))
        }
        IdeviceError::Afc(error) => FileError::Refused(estr(error)),
        error => FileError::Broken(wifi_error(udid, error)),
    }
}

fn device_path(path: &str) -> Vec<u8> {
    format!("/{path}").into_bytes()
}

/// Splits an AFC answer into its NUL-terminated strings. Text that is not
/// UTF-8 is an error: replacing characters would name a different file.
fn afc_strings(payload: &[u8]) -> Result<Vec<String>, FileError> {
    payload
        .split(|byte| *byte == 0)
        .filter(|part| !part.is_empty())
        .map(|part| {
            String::from_utf8(part.to_vec())
                .map_err(|_| FileError::Refused("the device sent a name that is not UTF-8".into()))
        })
        .collect()
}

fn parse_info(strings: &[String]) -> Result<FileInfo, FileError> {
    let value = |key: &str| {
        strings
            .as_chunks::<2>()
            .0
            .iter()
            .find(|[name, _]| name == key)
            .map(|[_, value]| value.as_str())
    };
    let missing = |what: &str| FileError::Refused(format!("the device did not report its {what}"));
    let kind = match value("st_ifmt").ok_or_else(|| missing("type"))? {
        "S_IFREG" => FileKind::File,
        "S_IFDIR" => FileKind::Directory,
        _ => FileKind::Other,
    };
    let size = value("st_size").and_then(|size| size.parse().ok());
    Ok(FileInfo {
        kind,
        size: match kind {
            FileKind::File => size.ok_or_else(|| missing("size"))?,
            _ => 0,
        },
        modified: value("st_mtime").and_then(|time| time.parse().ok()),
    })
}

impl AppFiles for AfcFiles<'_> {
    async fn list(&mut self, path: &str) -> Result<Vec<String>, FileError> {
        let packet = self
            .request(AfcOpcode::ReadDir, device_path(path), Vec::new())
            .await?;
        afc_strings(&packet.payload)
    }

    async fn info(&mut self, path: &str) -> Result<FileInfo, FileError> {
        let packet = self
            .request(AfcOpcode::GetFileInfo, device_path(path), Vec::new())
            .await?;
        // Only the link target can be odd text here, and links are skipped.
        let strings = packet
            .payload
            .split(|byte| *byte == 0)
            .map(|part| String::from_utf8_lossy(part).into_owned())
            .collect::<Vec<_>>();
        parse_info(&strings)
    }

    async fn make_dir(&mut self, path: &str) -> Result<(), FileError> {
        self.request(AfcOpcode::MakeDir, device_path(path), Vec::new())
            .await
            .map(|_| ())
    }

    async fn open_read(&mut self, path: &str) -> Result<u64, FileError> {
        self.open(path, AfcFopenMode::RdOnly).await
    }

    async fn open_write(&mut self, path: &str) -> Result<u64, FileError> {
        self.open(path, AfcFopenMode::WrOnly).await
    }

    async fn read(&mut self, handle: u64) -> Result<Vec<u8>, FileError> {
        let header = [handle.to_le_bytes(), (CHUNK as u64).to_le_bytes()].concat();
        self.request(AfcOpcode::Read, header, Vec::new())
            .await
            .map(|packet| packet.payload)
    }

    async fn write(&mut self, handle: u64, bytes: &[u8]) -> Result<(), FileError> {
        self.request(
            AfcOpcode::Write,
            handle.to_le_bytes().to_vec(),
            bytes.to_vec(),
        )
        .await
        .map(|_| ())
    }

    async fn close(&mut self, handle: u64) -> Result<(), FileError> {
        self.request(
            AfcOpcode::FileClose,
            handle.to_le_bytes().to_vec(),
            Vec::new(),
        )
        .await
        .map(|_| ())
    }

    async fn set_modified(&mut self, path: &str, seconds: u64) -> Result<(), FileError> {
        let mut header = seconds.saturating_mul(1_000_000_000).to_le_bytes().to_vec();
        header.extend(device_path(path));
        self.request(AfcOpcode::SetFileTime, header, Vec::new())
            .await
            .map(|_| ())
    }

    async fn remove(&mut self, path: &str, kind: FileKind) -> Result<(), FileError> {
        let opcode = match kind {
            FileKind::Directory => AfcOpcode::RemovePathAndContents,
            FileKind::File | FileKind::Other => AfcOpcode::RemovePath,
        };
        self.request(opcode, device_path(path), Vec::new())
            .await
            .map(|_| ())
    }

    async fn rename(&mut self, path: &str, target: &str) -> Result<(), FileError> {
        let mut header = device_path(path);
        header.push(0);
        header.extend(device_path(target));
        header.push(0);
        self.request(AfcOpcode::RenamePath, header, Vec::new())
            .await
            .map(|_| ())
    }
}

// --- Connection -------------------------------------------------------------

/// The way to the device. It has to outlive the file service opened over it.
pub(crate) enum Connection {
    Paired(Box<RemoteLink>),
    Lockdown(Box<dyn IdeviceProvider>),
}

enum VendError {
    /// The device does not open this scope for this app.
    Refused(String),
    Failed(String),
}

impl Connection {
    pub(crate) async fn open(udid: &str) -> Result<Self, String> {
        if let Some(mut device) = remote_device(udid)? {
            let link = open_remote_link(&mut device.pairing_file).await?;
            return Ok(Self::Paired(Box::new(link)));
        }
        within_link_timeout(lockdown_provider(udid))
            .await?
            .map(Self::Lockdown)
    }

    /// Opens the app's files. The service takes one request per connection,
    /// so every call starts it anew.
    async fn vend(
        &mut self,
        udid: &str,
        bundle_id: &str,
        scope: Scope,
    ) -> Result<AfcClient, VendError> {
        let request = async {
            let service = match self {
                Self::Paired(link) => link
                    .service::<HouseArrestClient>()
                    .await
                    .map_err(VendError::Failed)?,
                Self::Lockdown(provider) => HouseArrestClient::connect(&**provider)
                    .await
                    .map_err(|error| VendError::Failed(wifi_error(udid, error)))?,
            };
            match scope {
                Scope::Container => service.vend_container(bundle_id).await,
                Scope::Documents => service.vend_documents(bundle_id).await,
            }
            .map_err(|error| {
                if is_refusal(&error) {
                    VendError::Refused(estr(error))
                } else {
                    VendError::Failed(wifi_error(udid, error))
                }
            })
        };
        within_link_timeout(request)
            .await
            .map_err(VendError::Failed)?
    }

    /// Opens the first of `scopes` the device allows.
    pub(crate) async fn vend_first(
        &mut self,
        udid: &str,
        bundle_id: &str,
        scopes: &[Scope],
    ) -> Result<(AfcClient, Scope), String> {
        let mut refusals = Vec::new();
        for scope in scopes {
            match self.vend(udid, bundle_id, *scope).await {
                Ok(afc) => return Ok((afc, *scope)),
                Err(VendError::Refused(message)) => {
                    if !refusals.contains(&message) {
                        refusals.push(message);
                    }
                }
                Err(VendError::Failed(message)) => return Err(message),
            }
        }
        let need = if scopes.contains(&Scope::Documents) {
            "signed for development or shares its files"
        } else {
            "signed for development"
        };
        Err(wifi_error(
            udid,
            format!(
                "the device does not open this app's data, which needs an installed app that is {need}: {}",
                refusals.join("; ")
            ),
        ))
    }
}

/// Whether the device answered and said no. Anything else, such as a locked
/// device or a lost connection, must not fall back to a smaller backup.
fn is_refusal(error: &IdeviceError) -> bool {
    matches!(
        error,
        IdeviceError::UnknownErrorType(_)
            | IdeviceError::InternalError(_)
            | IdeviceError::UnexpectedResponse(_)
            | IdeviceError::GetProhibited
    )
}

async fn within_link_timeout<T>(work: impl std::future::Future<Output = T>) -> Result<T, String> {
    tokio::time::timeout(LINK_TIMEOUT, work)
        .await
        .map_err(|_| "connection to the device timed out".to_string())
}

// --- Export -----------------------------------------------------------------

#[derive(Debug)]
struct Summary {
    scope: Scope,
    files: u64,
    bytes: u64,
    skipped: u64,
}

fn check_output(directory: &Path) -> Result<(), String> {
    let mut content =
        std::fs::read_dir(directory).map_err(|error| format!("the backup folder: {error}"))?;
    if content.next().is_some() {
        return Err("the backup folder is not empty".to_string());
    }
    Ok(())
}

async fn export(
    udid: &str,
    bundle_id: &str,
    output: &Path,
    operation: &Operation,
) -> Result<Summary, String> {
    check_output(output)?;
    let mut connection = Connection::open(udid).await?;
    let (afc, scope) = connection
        .vend_first(udid, bundle_id, &[Scope::Container, Scope::Documents])
        .await?;
    let mut files = AfcFiles::new(afc, udid);
    export_files(&mut files, bundle_id, scope, output, operation).await
}

/// Copies everything or fails: the app may be deleted afterwards, so a backup
/// with something missing must never look complete.
async fn export_files(
    files: &mut impl AppFiles,
    bundle_id: &str,
    scope: Scope,
    output: &Path,
    operation: &Operation,
) -> Result<Summary, String> {
    let (found, skipped) = list_tree(files, scope, operation).await?;
    let total = found.iter().map(|(_, info)| info.size).sum();
    operation.total_bytes.store(total, Ordering::Relaxed);

    let blobs = output.join(BLOB_FOLDER);
    std::fs::DirBuilder::new()
        .mode(0o700)
        .create(&blobs)
        .map_err(|error| format!("the backup folder: {error}"))?;

    let mut entries = Vec::with_capacity(found.len());
    let (mut count, mut bytes) = (0, 0);
    for (path, info) in found {
        operation.check()?;
        if info.kind == FileKind::Directory {
            entries.push(Entry {
                path,
                kind: EntryKind::Directory,
                blob: None,
                size: None,
                modified: info.modified_seconds(),
            });
            continue;
        }
        let blob = count + 1;
        let target = blobs.join(blob.to_string());
        let copied = copy_out(files, &path, info, &target, |copied| {
            operation.report(count, bytes + copied);
            operation.check()
        })
        .await?;
        // A file the app deleted in the meantime is not part of its data.
        if let Some(info) = copied {
            count += 1;
            bytes += info.size;
            entries.push(Entry {
                path,
                kind: EntryKind::File,
                blob: Some(blob),
                size: Some(info.size),
                modified: info.modified_seconds(),
            });
        }
        operation.report(count, bytes);
    }

    operation.check()?;
    let index = Index {
        format_version: FORMAT_VERSION,
        bundle_identifier: bundle_id.to_string(),
        scope,
        entries,
    };
    write_index(output, &index).map_err(|error| format!("the backup index: {error}"))?;
    Ok(Summary {
        scope,
        files: count,
        bytes,
        skipped,
    })
}

/// Lists every file and folder to copy, folders before their content, and
/// counts the links and special files left out.
async fn list_tree(
    files: &mut impl AppFiles,
    scope: Scope,
    operation: &Operation,
) -> Result<(Vec<(String, FileInfo)>, u64), String> {
    let failed = |path: &str, error: FileError| format!("could not read \"/{path}\": {error}");
    let mut found = Vec::new();
    let mut skipped = 0;
    // With only Documents open, the container around it cannot be listed.
    let root = match scope {
        Scope::Container => "",
        Scope::Documents => "Documents",
    };
    let modified = match scope {
        Scope::Container => None,
        Scope::Documents => {
            files
                .info(root)
                .await
                .map_err(|error| failed(root, error))?
                .modified
        }
    };
    let mut folders = vec![(root.to_string(), modified)];

    while let Some((folder, modified)) = folders.pop() {
        operation.check()?;
        let mut names = match files.list(&folder).await {
            Ok(names) => names,
            Err(FileError::NotFound) if folder != root => continue,
            Err(error) => return Err(failed(&folder, error)),
        };
        names.sort();
        if !folder.is_empty() {
            let info = FileInfo {
                kind: FileKind::Directory,
                size: 0,
                modified,
            };
            found.push((folder.clone(), info));
        }
        for name in names {
            if name == "." || name == ".." {
                continue;
            }
            let path = if folder.is_empty() {
                name
            } else {
                format!("{folder}/{name}")
            };
            if scope == Scope::Container && EXCLUDED.contains(&path.as_str()) {
                continue;
            }
            operation.check()?;
            let info = match files.info(&path).await {
                Ok(info) => info,
                Err(FileError::NotFound) => continue,
                Err(error) => return Err(failed(&path, error)),
            };
            match info.kind {
                FileKind::File => found.push((path, info)),
                FileKind::Directory => folders.push((path, info.modified)),
                FileKind::Other => skipped += 1,
            }
        }
    }
    Ok((found, skipped))
}

/// Copies one file to `target` and returns what was copied, or `None` when it
/// no longer exists. The app may be running: a file that changed during the
/// copy could be half old and half new, so it is copied again.
async fn copy_out(
    files: &mut impl AppFiles,
    path: &str,
    listed: FileInfo,
    target: &Path,
    mut progress: impl FnMut(u64) -> Result<(), String>,
) -> Result<Option<FileInfo>, String> {
    let failed = |error: FileError| format!("could not read \"/{path}\": {error}");
    let mut before = listed;
    let mut mismatch = String::new();
    for _ in 0..COPY_ATTEMPTS {
        let handle = match files.open_read(path).await {
            Ok(handle) => handle,
            Err(FileError::NotFound) => return remove_blob(target),
            Err(error) => return Err(failed(error)),
        };
        let copied = read_to(files, handle, path, target, &mut progress).await;
        let closed = files.close(handle).await;
        let count = copied?;
        closed.map_err(failed)?;

        let after = match files.info(path).await {
            Ok(info) => info,
            Err(FileError::NotFound) => return remove_blob(target),
            Err(error) => return Err(failed(error)),
        };
        if after == before && count == after.size {
            return Ok(Some(after));
        }
        mismatch = format!("{count} bytes read, {} reported", after.size);
        before = after;
    }
    Err(format!(
        "could not read \"/{path}\": it kept changing while it was copied ({mismatch})"
    ))
}

async fn read_to(
    files: &mut impl AppFiles,
    handle: u64,
    path: &str,
    target: &Path,
    progress: &mut impl FnMut(u64) -> Result<(), String>,
) -> Result<u64, String> {
    let on_disk = |error: std::io::Error| format!("could not save \"/{path}\": {error}");
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create(true)
        .truncate(true)
        .mode(0o600)
        .open(target)
        .map_err(on_disk)?;
    let mut count = 0;
    loop {
        progress(count)?;
        // A short answer is not the end of the file, only an empty one is.
        let bytes = files
            .read(handle)
            .await
            .map_err(|error| format!("could not read \"/{path}\": {error}"))?;
        if bytes.is_empty() {
            break;
        }
        file.write_all(&bytes).map_err(on_disk)?;
        count += bytes.len() as u64;
    }
    // The app may be deleted right after the backup, so it has to be on the
    // disk and not only in memory.
    file.sync_all().map_err(on_disk)?;
    Ok(count)
}

fn remove_blob(target: &Path) -> Result<Option<FileInfo>, String> {
    match std::fs::remove_file(target) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
            Err(format!("the backup folder: {error}"))
        }
        _ => Ok(None),
    }
}

fn write_index(output: &Path, index: &Index) -> std::io::Result<()> {
    let temp = output.join("index.json.tmp");
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temp)?;
    file.write_all(&serde_json::to_vec(index)?)?;
    file.sync_all()?;
    drop(file);
    std::fs::rename(&temp, output.join(INDEX_NAME))
}

// --- Restore ----------------------------------------------------------------

async fn restore(
    udid: &str,
    bundle_id: &str,
    input: &Path,
    operation: &Operation,
) -> Result<(u64, u64), String> {
    let index = load_backup(input)?;
    let scopes: &[Scope] = match index.scope {
        Scope::Container => &[Scope::Container],
        // The container holds Documents under the same path.
        Scope::Documents => &[Scope::Documents, Scope::Container],
    };
    let mut connection = Connection::open(udid).await?;
    let (afc, _) = connection.vend_first(udid, bundle_id, scopes).await?;
    let mut files = AfcFiles::new(afc, udid);
    restore_files(&mut files, &index, input, operation).await
}

/// Reads the index and checks all of it, so a damaged or tampered backup is
/// turned down before anything on the device changes.
fn load_backup(input: &Path) -> Result<Index, String> {
    #[derive(Deserialize)]
    #[serde(rename_all = "camelCase")]
    struct Version {
        format_version: u32,
    }

    let invalid = |detail: String| format!("this app data backup is not valid: {detail}");
    let data = std::fs::read(input.join(INDEX_NAME)).map_err(|error| invalid(estr(error)))?;
    let version: Version = serde_json::from_slice(&data).map_err(|error| invalid(estr(error)))?;
    if version.format_version != FORMAT_VERSION {
        return Err(format!(
            "this app data backup has format {}, which this version of Preen does not read",
            version.format_version
        ));
    }
    let index: Index = serde_json::from_slice(&data).map_err(|error| invalid(estr(error)))?;

    let blobs = input.join(BLOB_FOLDER);
    let blobs_kind = std::fs::symlink_metadata(&blobs).map_err(|error| invalid(estr(error)))?;
    if !blobs_kind.is_dir() {
        return Err(invalid("its files folder is missing".into()));
    }

    let mut paths = HashSet::new();
    let mut folders = HashSet::new();
    let mut used = HashSet::new();
    for entry in &index.entries {
        let path = entry.path.as_str();
        let wrong = |detail: &str| Err(invalid(format!("{path:?} {detail}")));
        if path.contains('\0')
            || path
                .split('/')
                .any(|part| part.is_empty() || part == "." || part == "..")
        {
            return wrong("is not a safe path");
        }
        if index.scope == Scope::Documents && path.split('/').next() != Some("Documents") {
            return wrong("is outside Documents");
        }
        if !paths.insert(path) {
            return wrong("is listed twice");
        }
        // Folders come before their content, so nothing is written into a
        // folder that does not exist or into a path that is a file.
        if let Some((parent, _)) = path.rsplit_once('/') {
            if !folders.contains(parent) {
                return wrong("is listed without its folder");
            }
        }
        match entry.kind {
            EntryKind::Directory => {
                folders.insert(path);
            }
            EntryKind::File => {
                let (Some(blob), Some(size)) = (entry.blob, entry.size) else {
                    return wrong("has no content");
                };
                if !used.insert(blob) {
                    return wrong("shares its content with another file");
                }
                match std::fs::symlink_metadata(blobs.join(blob.to_string())) {
                    Ok(found) if found.is_file() && found.len() == size => {}
                    Ok(found) if found.is_file() => return wrong("has content of another size"),
                    _ => return wrong("has no content"),
                }
            }
        }
    }
    Ok(index)
}

/// Writes a checked backup to the device. Files that are only on the device
/// stay as they are.
async fn restore_files(
    files: &mut impl AppFiles,
    index: &Index,
    input: &Path,
    operation: &Operation,
) -> Result<(u64, u64), String> {
    let total = index.entries.iter().filter_map(|entry| entry.size).sum();
    operation.total_bytes.store(total, Ordering::Relaxed);
    let blobs = input.join(BLOB_FOLDER);
    let (mut count, mut bytes) = (0, 0);
    for entry in &index.entries {
        operation.check()?;
        let path = entry.path.as_str();
        let failed = |error: FileError| format!("could not write \"/{path}\": {error}");
        let (Some(blob), Some(size)) = (entry.blob, entry.size) else {
            make_folder(files, path).await.map_err(failed)?;
            continue;
        };

        let mut source = std::fs::File::open(blobs.join(blob.to_string()))
            .map_err(|error| format!("could not read the backup of \"/{path}\": {error}"))?;
        let handle = files.open_write(path).await.map_err(failed)?;
        let written = write_from(files, handle, path, &mut source, |written| {
            operation.report(count, bytes + written);
            operation.check()
        })
        .await;
        // As with an install, the device only commits a file that is closed.
        let closed = files.close(handle).await;
        let written = written?;
        closed.map_err(failed)?;
        if written != size {
            return Err(format!(
                "the backup of \"/{path}\" changed while it was restored"
            ));
        }
        if let Some(seconds) = entry.modified.and_then(|time| u64::try_from(time).ok()) {
            // The date is a nicety; only a dead connection matters here.
            if let Err(error @ FileError::Broken(_)) = files.set_modified(path, seconds).await {
                return Err(failed(error));
            }
        }
        count += 1;
        bytes += size;
        operation.report(count, bytes);
    }
    Ok((count, bytes))
}

/// Creates a folder unless it is there. The device may also refuse to create
/// one that exists, such as Documents itself, so look before giving up.
pub(crate) async fn make_folder(files: &mut impl AppFiles, path: &str) -> Result<(), FileError> {
    match files.make_dir(path).await {
        Ok(()) => Ok(()),
        Err(FileError::Broken(message)) => Err(FileError::Broken(message)),
        Err(error) => match files.info(path).await {
            Ok(info) if info.kind == FileKind::Directory => Ok(()),
            _ => Err(error),
        },
    }
}

async fn write_from(
    files: &mut impl AppFiles,
    handle: u64,
    path: &str,
    source: &mut impl Read,
    mut progress: impl FnMut(u64) -> Result<(), String>,
) -> Result<u64, String> {
    let mut buffer = vec![0; CHUNK];
    let mut written = 0;
    loop {
        progress(written)?;
        let count = source
            .read(&mut buffer)
            .map_err(|error| format!("could not read the backup of \"/{path}\": {error}"))?;
        if count == 0 {
            return Ok(written);
        }
        files
            .write(handle, &buffer[..count])
            .await
            .map_err(|error| format!("could not write \"/{path}\": {error}"))?;
        written += count as u64;
    }
}

// --- C API ------------------------------------------------------------------

/// Copies the data of the app with `bundle_id` into the empty folder
/// `output_dir`. Returns `{"ok":true,"scope":"container"|"documents",
/// "files":N,"bytes":N,"skipped":N}` or `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_app_data_export(
    udid: *const c_char,
    bundle_id: *const c_char,
    output_dir: *const c_char,
) -> *mut c_char {
    let (udid, bundle_id, output) = (from_c(udid), from_c(bundle_id), from_c(output_dir));
    ffi_guard(|| {
        let result = Running::begin("exporting").and_then(|running| {
            let operation = &running.0;
            block_on(|| {
                operation.cancellable(export(&udid, &bundle_id, Path::new(&output), operation))
            })
        });
        match result {
            Ok(summary) => json!({
                "ok": true,
                "scope": summary.scope,
                "files": summary.files,
                "bytes": summary.bytes,
                "skipped": summary.skipped,
            })
            .to_string(),
            Err(error) => err_json(&error),
        }
    })
}

/// Writes the backup in `input_dir` into the data of the app with
/// `bundle_id`. Returns `{"ok":true,"files":N,"bytes":N}` or
/// `{"error":"..."}`.
#[no_mangle]
pub extern "C" fn preen_idevice_app_data_restore(
    udid: *const c_char,
    bundle_id: *const c_char,
    input_dir: *const c_char,
) -> *mut c_char {
    let (udid, bundle_id, input) = (from_c(udid), from_c(bundle_id), from_c(input_dir));
    ffi_guard(|| {
        let result = Running::begin("restoring").and_then(|running| {
            let operation = &running.0;
            block_on(|| {
                operation.cancellable(restore(&udid, &bundle_id, Path::new(&input), operation))
            })
        });
        match result {
            Ok((files, bytes)) => json!({ "ok": true, "files": files, "bytes": bytes }).to_string(),
            Err(error) => err_json(&error),
        }
    })
}

/// Reports the running export or restore: `{"phase":"idle"|"exporting"|
/// "restoring","files":N,"bytes":N,"totalBytes":N}`.
#[no_mangle]
pub extern "C" fn preen_idevice_app_data_status_json() -> *mut c_char {
    ffi_guard(|| {
        let operation = current().clone();
        let load = |value: fn(&Operation) -> &AtomicU64| {
            operation
                .as_deref()
                .map_or(0, |operation| value(operation).load(Ordering::Relaxed))
        };
        json!({
            "phase": operation.as_deref().map_or("idle", |operation| operation.phase),
            "files": load(|operation| &operation.files),
            "bytes": load(|operation| &operation.bytes),
            "totalBytes": load(|operation| &operation.total_bytes),
        })
        .to_string()
    })
}

/// Makes the running export or restore end with the error "cancelled". Does
/// nothing when none is running. Returns `{"ok":true}`.
#[no_mangle]
pub extern "C" fn preen_idevice_app_data_cancel() -> *mut c_char {
    ffi_guard(|| {
        if let Some(operation) = current().as_deref() {
            operation.cancel.send_replace(true);
        }
        "{\"ok\":true}".to_string()
    })
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use std::collections::{BTreeMap, HashMap};
    use std::ffi::CString;
    use std::os::unix::fs::PermissionsExt;
    use std::path::PathBuf;

    #[derive(Clone, Debug, PartialEq)]
    pub(crate) enum Node {
        File(Vec<u8>),
        Folder,
        Link,
    }

    /// An app container in memory, with switches for what can go wrong.
    #[derive(Default)]
    pub(crate) struct FakeDevice {
        pub(crate) nodes: BTreeMap<String, Node>,
        times: HashMap<String, i64>,
        handles: HashMap<u64, (String, usize)>,
        next_handle: u64,
        /// Listed, but gone when opened.
        vanishing: HashSet<String>,
        /// Gone once the copy is done.
        vanishing_after_read: HashSet<String>,
        denied: HashSet<String>,
        fails_reading: HashSet<String>,
        reported_sizes: HashMap<String, u64>,
        /// Gets more content after it was first opened.
        growing: HashSet<String>,
        /// Refuses to create folders that exist with another error.
        strict_folders: bool,
        /// Cancels the operation on the first read or write.
        cancels: Option<Arc<Operation>>,
        /// Refuses to write to this path.
        pub(crate) unwritable: Option<String>,
        /// The changes in the order they were made.
        pub(crate) log: Vec<String>,
        requests: usize,
        largest_transfer: usize,
    }

    impl FakeDevice {
        pub(crate) fn with(nodes: &[(&str, Node)]) -> Self {
            let mut device = Self::default();
            for (path, node) in nodes {
                device.nodes.insert(path.to_string(), node.clone());
                device
                    .times
                    .insert(path.to_string(), 1_700_000_000_500_000_000);
            }
            device
        }

        fn moved(&mut self, count: usize) {
            self.largest_transfer = self.largest_transfer.max(count);
            if let Some(operation) = &self.cancels {
                operation.cancel.send_replace(true);
            }
        }

        fn open(&mut self, path: &str) -> u64 {
            self.next_handle += 1;
            self.handles.insert(self.next_handle, (path.to_string(), 0));
            self.next_handle
        }
    }

    impl AppFiles for FakeDevice {
        async fn list(&mut self, path: &str) -> Result<Vec<String>, FileError> {
            self.requests += 1;
            if self.denied.contains(path) {
                return Err(FileError::Refused("Permission denied".into()));
            }
            let prefix = if path.is_empty() {
                String::new()
            } else {
                format!("{path}/")
            };
            let mut names = vec![".".to_string(), "..".to_string()];
            names.extend(
                self.nodes
                    .keys()
                    .filter_map(|key| key.strip_prefix(&prefix))
                    .filter(|rest| !rest.is_empty() && !rest.contains('/'))
                    .map(str::to_owned),
            );
            Ok(names)
        }

        async fn info(&mut self, path: &str) -> Result<FileInfo, FileError> {
            self.requests += 1;
            let node = self.nodes.get(path).ok_or(FileError::NotFound)?;
            let (kind, size) = match node {
                Node::File(bytes) => (FileKind::File, bytes.len() as u64),
                Node::Folder => (FileKind::Directory, 0),
                Node::Link => (FileKind::Other, 0),
            };
            Ok(FileInfo {
                kind,
                size: self.reported_sizes.get(path).copied().unwrap_or(size),
                modified: self.times.get(path).copied(),
            })
        }

        async fn make_dir(&mut self, path: &str) -> Result<(), FileError> {
            self.requests += 1;
            if self.nodes.contains_key(path) {
                let error = if self.strict_folders {
                    "Permission denied"
                } else {
                    "Object already exists"
                };
                return Err(FileError::Refused(error.into()));
            }
            self.nodes.insert(path.into(), Node::Folder);
            Ok(())
        }

        async fn open_read(&mut self, path: &str) -> Result<u64, FileError> {
            self.requests += 1;
            if self.denied.contains(path) {
                return Err(FileError::Refused("Permission denied".into()));
            }
            if self.vanishing.contains(path) {
                self.nodes.remove(path);
            }
            match self.nodes.get_mut(path) {
                Some(Node::File(bytes)) => {
                    if self.growing.remove(path) {
                        bytes.extend(b" and more");
                    }
                }
                Some(_) => return Err(FileError::Refused("Object is a directory".into())),
                None => return Err(FileError::NotFound),
            }
            Ok(self.open(path))
        }

        async fn open_write(&mut self, path: &str) -> Result<u64, FileError> {
            self.requests += 1;
            if let Some((parent, _)) = path.rsplit_once('/') {
                if self.nodes.get(parent) != Some(&Node::Folder) {
                    return Err(FileError::NotFound);
                }
            }
            if self.unwritable.as_deref() == Some(path) {
                return Err(FileError::Refused("No space left".into()));
            }
            self.log.push(format!("write {path}"));
            self.nodes.insert(path.into(), Node::File(Vec::new()));
            Ok(self.open(path))
        }

        async fn read(&mut self, handle: u64) -> Result<Vec<u8>, FileError> {
            self.requests += 1;
            let (path, position) = self.handles[&handle].clone();
            if self.fails_reading.contains(&path) {
                return Err(FileError::Refused("Read error".into()));
            }
            let Some(Node::File(content)) = self.nodes.get(&path) else {
                panic!("reading something that is not a file");
            };
            // Answers less than it could, as a device may.
            let end = content.len().min(position + CHUNK - 7);
            let bytes = content[position..end].to_vec();
            self.handles.insert(handle, (path, end));
            self.moved(bytes.len());
            Ok(bytes)
        }

        async fn write(&mut self, handle: u64, bytes: &[u8]) -> Result<(), FileError> {
            self.requests += 1;
            let path = self.handles[&handle].0.clone();
            let Some(Node::File(content)) = self.nodes.get_mut(&path) else {
                panic!("writing something that is not a file");
            };
            content.extend(bytes);
            self.moved(bytes.len());
            Ok(())
        }

        async fn close(&mut self, handle: u64) -> Result<(), FileError> {
            self.requests += 1;
            let (path, _) = self.handles.remove(&handle).expect("an open handle");
            if self.vanishing_after_read.contains(&path) {
                self.nodes.remove(&path);
            }
            Ok(())
        }

        async fn set_modified(&mut self, path: &str, seconds: u64) -> Result<(), FileError> {
            self.requests += 1;
            self.times
                .insert(path.into(), seconds as i64 * 1_000_000_000);
            Ok(())
        }

        async fn remove(&mut self, path: &str, _: FileKind) -> Result<(), FileError> {
            self.requests += 1;
            let below = format!("{path}/");
            let before = self.nodes.len();
            self.nodes
                .retain(|key, _| key != path && !key.starts_with(&below));
            self.log.push(format!("remove {path}"));
            if self.nodes.len() == before {
                Err(FileError::NotFound)
            } else {
                Ok(())
            }
        }

        async fn rename(&mut self, path: &str, target: &str) -> Result<(), FileError> {
            self.requests += 1;
            let node = self.nodes.remove(path).ok_or(FileError::NotFound)?;
            self.nodes.insert(target.into(), node);
            self.log.push(format!("rename {path} {target}"));
            Ok(())
        }
    }

    /// An empty folder, removed again at the end of the test.
    struct TempDir(PathBuf);

    impl TempDir {
        fn new() -> Self {
            static NEXT: AtomicU64 = AtomicU64::new(0);
            let path = std::env::temp_dir().join(format!(
                "preen-appdata-{}-{}",
                std::process::id(),
                NEXT.fetch_add(1, Ordering::Relaxed)
            ));
            let _ = std::fs::remove_dir_all(&path);
            std::fs::create_dir_all(&path).unwrap();
            Self(path)
        }

        fn has_index(&self) -> bool {
            self.0.join(INDEX_NAME).exists()
        }
    }

    impl Drop for TempDir {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    fn file(content: &str) -> Node {
        Node::File(content.as_bytes().to_vec())
    }

    async fn back_up(
        device: &mut FakeDevice,
        scope: Scope,
        output: &Path,
    ) -> Result<Summary, String> {
        let operation = Operation::new("exporting");
        let result = export_files(device, "com.example.app", scope, output, &operation).await;
        assert!(device.handles.is_empty(), "a file was left open");
        result
    }

    #[tokio::test]
    async fn round_trip_keeps_everything() {
        let big = (0..CHUNK * 2 + 12_345)
            .map(|n| (n % 251) as u8)
            .collect::<Vec<_>>();
        let nodes = [
            ("Documents", Node::Folder),
            ("Documents/Note.txt", file("upper")),
            ("Documents/note.txt", file("lower")),
            ("Documents/empty", Node::Folder),
            ("Documents/empty.dat", file("")),
            ("Documents/big.bin", Node::File(big)),
            ("Documents/a\\b:c\n\"ş\".txt", file("odd name")),
            ("Library", Node::Folder),
            ("Library/Preferences", Node::Folder),
            ("Library/Preferences/com.example.app.plist", file("plist")),
        ];
        let mut source = FakeDevice::with(&nodes);
        let dir = TempDir::new();
        let summary = back_up(&mut source, Scope::Container, &dir.0)
            .await
            .unwrap();
        assert_eq!(summary.files, 6);
        assert_eq!(summary.skipped, 0);
        assert!(source.largest_transfer <= CHUNK);

        let mode = |path: PathBuf| std::fs::metadata(path).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(dir.0.join("files")), 0o700);
        assert_eq!(mode(dir.0.join("files/1")), 0o600);
        assert_eq!(mode(dir.0.join("index.json")), 0o600);
        assert!(!dir.0.join("index.json.tmp").exists());

        // Existing content is replaced, other files stay.
        let mut target = FakeDevice::with(&[
            ("Documents", Node::Folder),
            ("Documents/note.txt", file("a longer text from before")),
            ("Documents/new.txt", file("only here")),
        ]);
        let index = load_backup(&dir.0).unwrap();
        let operation = Operation::new("restoring");
        let (files, bytes) = restore_files(&mut target, &index, &dir.0, &operation)
            .await
            .unwrap();
        assert_eq!((files, bytes), (summary.files, summary.bytes));
        assert_eq!(operation.bytes.load(Ordering::Relaxed), bytes);
        assert_eq!(operation.total_bytes.load(Ordering::Relaxed), bytes);
        assert!(target.handles.is_empty());
        assert!(target.largest_transfer <= CHUNK);
        assert_eq!(
            target.times["Documents/Note.txt"],
            1_700_000_000_000_000_000
        );
        assert_eq!(
            target.nodes.remove("Documents/new.txt"),
            Some(file("only here"))
        );
        assert_eq!(target.nodes, source.nodes);
    }

    #[tokio::test]
    async fn system_folders_and_links_are_left_out() {
        let mut device = FakeDevice::with(&[
            (
                ".com.apple.mobile_container_manager.metadata.plist",
                file("x"),
            ),
            ("Documents", Node::Folder),
            ("Documents/link", Node::Link),
            ("Documents/tmp", file("kept")),
            ("Library", Node::Folder),
            ("Library/Caches", Node::Folder),
            ("Library/Caches/x", file("x")),
            ("Library/Saved Application State", Node::Folder),
            ("Library/SplashBoard", Node::Folder),
            ("Other", file("kept")),
            ("StoreKit", Node::Folder),
            ("SystemData", Node::Folder),
            ("tmp", Node::Folder),
            ("tmp/x", file("x")),
        ]);
        // Nothing that is left out may be asked for: some of it is unreadable.
        for path in EXCLUDED {
            device.denied.insert(path.to_string());
        }
        let dir = TempDir::new();
        let summary = back_up(&mut device, Scope::Container, &dir.0)
            .await
            .unwrap();
        assert_eq!((summary.files, summary.skipped), (2, 1));
        let index = load_backup(&dir.0).unwrap();
        let mut paths = index.entries.iter().map(|e| &*e.path).collect::<Vec<_>>();
        paths.sort();
        assert_eq!(paths, ["Documents", "Documents/tmp", "Library", "Other"]);
    }

    #[tokio::test]
    async fn documents_scope_keeps_paths_relative_to_the_container() {
        let mut device = FakeDevice::with(&[
            ("Documents", Node::Folder),
            ("Documents/a.txt", file("a")),
            ("Library", Node::Folder),
        ]);
        // Only Documents may be touched in this scope.
        device.denied.insert(String::new());
        let dir = TempDir::new();
        back_up(&mut device, Scope::Documents, &dir.0)
            .await
            .unwrap();
        let index: serde_json::Value =
            serde_json::from_slice(&std::fs::read(dir.0.join(INDEX_NAME)).unwrap()).unwrap();
        assert_eq!(
            index,
            json!({
                "formatVersion": 1,
                "bundleIdentifier": "com.example.app",
                "scope": "documents",
                "entries": [
                    {"path": "Documents", "kind": "directory", "modified": 1_700_000_000},
                    {"path": "Documents/a.txt", "kind": "file", "blob": 1, "size": 1,
                     "modified": 1_700_000_000},
                ],
            })
        );

        let mut target = FakeDevice::with(&[("Documents", Node::Folder)]);
        target.strict_folders = true;
        restore_files(
            &mut target,
            &load_backup(&dir.0).unwrap(),
            &dir.0,
            &Operation::new("restoring"),
        )
        .await
        .unwrap();
        assert_eq!(target.nodes["Documents/a.txt"], file("a"));
    }

    #[tokio::test]
    async fn anything_unreadable_fails_the_export() {
        let nodes = [
            ("Documents", Node::Folder),
            ("Documents/a.txt", file("a")),
            ("Documents/locked", file("secret")),
            ("Documents/sub", Node::Folder),
        ];
        type Break = fn(&mut FakeDevice);
        let cases: [(&str, Break); 4] = [
            ("Documents/locked", |device| {
                device.denied.insert("Documents/locked".into());
            }),
            ("Documents/sub", |device| {
                device.denied.insert("Documents/sub".into());
            }),
            ("Documents/locked", |device| {
                device.fails_reading.insert("Documents/locked".into());
            }),
            ("Documents/locked", |device| {
                device.reported_sizes.insert("Documents/locked".into(), 99);
            }),
        ];
        for (path, sabotage) in cases {
            let mut device = FakeDevice::with(&nodes);
            sabotage(&mut device);
            let dir = TempDir::new();
            let error = back_up(&mut device, Scope::Container, &dir.0)
                .await
                .unwrap_err();
            assert!(error.contains(path), "{error}");
            assert!(!dir.has_index());
        }

        // Without its Documents folder there is nothing to call a backup.
        let dir = TempDir::new();
        assert!(
            back_up(&mut FakeDevice::default(), Scope::Documents, &dir.0)
                .await
                .is_err()
        );
        assert!(!dir.has_index());
    }

    #[tokio::test]
    async fn vanished_files_are_dropped_and_changed_ones_copied_again() {
        let mut device = FakeDevice::with(&[
            ("Documents", Node::Folder),
            ("Documents/a-gone", file("x")),
            ("Documents/b-gone-later", file("y")),
            ("Documents/c-log", file("log")),
        ]);
        device.vanishing.insert("Documents/a-gone".into());
        device
            .vanishing_after_read
            .insert("Documents/b-gone-later".into());
        device.growing.insert("Documents/c-log".into());
        let dir = TempDir::new();
        let summary = back_up(&mut device, Scope::Container, &dir.0)
            .await
            .unwrap();
        assert_eq!((summary.files, summary.bytes), (1, 12));
        assert_eq!(load_backup(&dir.0).unwrap().entries.len(), 2);
        assert_eq!(std::fs::read_dir(dir.0.join("files")).unwrap().count(), 1);
        assert_eq!(
            std::fs::read(dir.0.join("files/1")).unwrap(),
            b"log and more"
        );
    }

    #[tokio::test]
    async fn cancelling_stops_the_copy() {
        let nodes = [
            ("Documents", Node::Folder),
            ("Documents/a.txt", file("a")),
            ("Documents/b.txt", file("b")),
        ];
        let dir = TempDir::new();
        let operation = Arc::new(Operation::new("exporting"));
        let mut device = FakeDevice::with(&nodes);
        device.cancels = Some(operation.clone());
        let error = export_files(&mut device, "app", Scope::Container, &dir.0, &operation)
            .await
            .unwrap_err();
        assert_eq!(error, "cancelled");
        assert!(device.handles.is_empty());
        assert!(!dir.has_index());

        let dir = TempDir::new();
        back_up(&mut FakeDevice::with(&nodes), Scope::Container, &dir.0)
            .await
            .unwrap();
        let operation = Arc::new(Operation::new("restoring"));
        let mut device = FakeDevice {
            cancels: Some(operation.clone()),
            ..Default::default()
        };
        let error = restore_files(
            &mut device,
            &load_backup(&dir.0).unwrap(),
            &dir.0,
            &operation,
        )
        .await
        .unwrap_err();
        assert_eq!(error, "cancelled");
        assert!(device.handles.is_empty());
        assert!(!device.nodes.contains_key("Documents/b.txt"));

        // Also while a request is not answered at all.
        let operation = Operation::new("exporting");
        let (result, ()) = tokio::join!(
            operation.cancellable(std::future::pending::<Result<(), String>>()),
            async {
                tokio::task::yield_now().await;
                operation.cancel.send_replace(true);
            }
        );
        assert_eq!(result.unwrap_err(), "cancelled");
    }

    fn write_backup(dir: &Path, scope: &str, entries: serde_json::Value) {
        std::fs::create_dir_all(dir.join("files")).unwrap();
        std::fs::write(dir.join("files/1"), b"hello").unwrap();
        std::fs::write(
            dir.join(INDEX_NAME),
            json!({
                "formatVersion": 1,
                "bundleIdentifier": "com.example.app",
                "scope": scope,
                "entries": entries,
            })
            .to_string(),
        )
        .unwrap();
    }

    fn file_entry(path: &str) -> serde_json::Value {
        json!({"path": path, "kind": "file", "blob": 1, "size": 5, "modified": null})
    }

    #[test]
    fn unsafe_paths_are_rejected() {
        let dir = TempDir::new();
        write_backup(&dir.0, "container", json!([file_entry("a.txt")]));
        assert!(load_backup(&dir.0).is_ok());

        for path in [
            "",
            "/",
            "/etc/x",
            "../x",
            "a/../../x",
            "./x",
            "a//x",
            "a/",
            "a\0b",
            "..",
            ".",
            "missing-folder/x",
        ] {
            let folder = json!({"path": "a", "kind": "directory", "modified": null});
            write_backup(&dir.0, "container", json!([folder, file_entry(path)]));
            assert!(load_backup(&dir.0).is_err(), "{path:?} was accepted");
        }

        write_backup(&dir.0, "documents", json!([file_entry("Library")]));
        assert!(load_backup(&dir.0).unwrap_err().contains("outside"));

        let folder = json!({"path": "a", "kind": "directory", "modified": null});
        write_backup(&dir.0, "container", json!([folder, folder]));
        assert!(load_backup(&dir.0).unwrap_err().contains("twice"));

        write_backup(
            &dir.0,
            "container",
            json!([file_entry("a"), {"path": "a/b", "kind": "directory"}]),
        );
        assert!(load_backup(&dir.0).is_err());
    }

    #[test]
    fn wrong_content_is_rejected() {
        let dir = TempDir::new();
        let entry = |blob, size| json!([{"path": "a", "kind": "file", "blob": blob, "size": size}]);
        write_backup(&dir.0, "container", entry(1, 6));
        assert!(load_backup(&dir.0).unwrap_err().contains("another size"));
        write_backup(&dir.0, "container", entry(2, 5));
        assert!(load_backup(&dir.0).unwrap_err().contains("no content"));
        write_backup(&dir.0, "container", json!([{"path": "a", "kind": "file"}]));
        assert!(load_backup(&dir.0).unwrap_err().contains("no content"));

        // A link could point at any file of the Mac.
        std::fs::write(dir.0.join("outside"), b"hello").unwrap();
        std::os::unix::fs::symlink(dir.0.join("outside"), dir.0.join("files/3")).unwrap();
        write_backup(&dir.0, "container", entry(3, 5));
        assert!(load_backup(&dir.0).unwrap_err().contains("no content"));

        std::fs::write(
            dir.0.join(INDEX_NAME),
            json!({"formatVersion": 2, "new": true}).to_string(),
        )
        .unwrap();
        assert!(load_backup(&dir.0).unwrap_err().contains("format 2"));
        std::fs::remove_file(dir.0.join(INDEX_NAME)).unwrap();
        assert!(load_backup(&dir.0).is_err());
    }

    #[test]
    fn device_answers_are_read_strictly() {
        assert_eq!(afc_strings(b".\0..\0a b\0").unwrap(), [".", "..", "a b"]);
        assert!(afc_strings(b"a\xff\0").is_err());

        let info = |text: &str| parse_info(&text.split(' ').map(str::to_owned).collect::<Vec<_>>());
        let found = info("st_size 5 st_mtime 1500000000 st_ifmt S_IFREG").unwrap();
        assert_eq!((found.kind, found.size), (FileKind::File, 5));
        assert_eq!(found.modified_seconds(), Some(1));
        assert_eq!(info("st_ifmt S_IFLNK").unwrap().kind, FileKind::Other);
        assert!(info("st_ifmt S_IFREG").is_err());
        assert!(info("st_size 5").is_err());

        assert!(is_refusal(&IdeviceError::UnknownErrorType(
            "InstallationLookupFailed".into()
        )));
        assert!(!is_refusal(&IdeviceError::DeviceLocked));
        assert!(!is_refusal(&IdeviceError::NoEstablishedConnection));
    }

    fn call(ptr: *mut c_char) -> serde_json::Value {
        let text = from_c(ptr);
        unsafe { crate::preen_string_free(ptr) };
        serde_json::from_str(&text).expect("valid JSON")
    }

    /// Everything that uses the one global slot is in this test, because tests
    /// run at the same time.
    #[test]
    fn one_operation_runs_at_a_time() {
        let status = || call(preen_idevice_app_data_status_json());
        let cancel = || call(preen_idevice_app_data_cancel());
        assert_eq!(
            status(),
            json!({"phase": "idle", "files": 0, "bytes": 0, "totalBytes": 0})
        );

        // Cancelling nothing leaves the next operation alone.
        assert_eq!(cancel()["ok"], true);
        let running = Running::begin("exporting").unwrap();
        assert!(running.0.check().is_ok());
        running.0.report(2, 30);
        running.0.total_bytes.store(100, Ordering::Relaxed);
        assert_eq!(
            status(),
            json!({"phase": "exporting", "files": 2, "bytes": 30, "totalBytes": 100})
        );

        // Both calls stop before they look for a device.
        let text = |value: &str| CString::new(value).unwrap();
        let dir = TempDir::new();
        write_backup(&dir.0, "container", json!([file_entry("../x")]));
        let (udid, app) = (text("no-such-device"), text("com.example.app"));
        let path = text(dir.0.to_str().unwrap());
        let export = || {
            call(preen_idevice_app_data_export(
                udid.as_ptr(),
                app.as_ptr(),
                path.as_ptr(),
            ))
        };
        let restore = || {
            call(preen_idevice_app_data_restore(
                udid.as_ptr(),
                app.as_ptr(),
                path.as_ptr(),
            ))
        };
        let error = |value: serde_json::Value| value["error"].as_str().unwrap().to_string();
        assert!(error(export()).contains("another"));
        assert!(error(restore()).contains("another"));

        cancel();
        assert_eq!(running.0.check().unwrap_err(), "cancelled");
        drop(running);
        assert_eq!(status()["phase"], "idle");
        assert!(error(export()).contains("not empty"));
        assert!(error(restore()).contains("not a safe path"));
        assert_eq!(status()["phase"], "idle");
    }
}
