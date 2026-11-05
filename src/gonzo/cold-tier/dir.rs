// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The directory backend: packs as files, for one machine, and for nodes
//! that reach it through the node that holds it.

use std::collections::HashMap;
use std::ffi::OsStr;
use std::fs::{self, File, OpenOptions};
use std::io::{self, Write as _};
use std::ops::ControlFlow;
use std::os::unix::fs::FileExt as _;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, SystemTime};

use async_trait::async_trait;
use blob_pack::{PackId, crc32c};
use bytes::Bytes;
use faultline::{Injector, Point};

use crate::error::{Error, ErrorKind, Result};
use crate::grant::{Access, Grant, GrantKey, Operation, Proxy, Via, admit, expiry};
use crate::layout::{KeyKind, Layout, PACKS, TEMP_PREFIX, classify_name};
use crate::tier::{
    ByteRange, ColdTier, Listed, Listing, MIN_PART_LEN, PackStat, PartTag, RangeRead, Unlisted,
    Upload, resolve_range, validate_lifetime, validate_part_number, validate_parts,
};

/// The directory, next to `packs/`, where multipart uploads stage parts.
pub const UPLOADS: &str = "uploads";

/// What an injected fault does at one step of a directory operation.
///
/// The library's own build has fault injection compiled out; the
/// `cold-tier-faults` target turns it on for tests and fuzzing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum DirFault {
    /// Fail the step without taking it.
    Fail,
    /// Take the step, then fail as if it had not been taken.
    FailAfter,
    /// Stop here without taking the step, as if the process died: the
    /// operation cleans nothing up and returns an error at once.
    Crash,
    /// Take the step, then stop as [`Crash`](Self::Crash) does.
    CrashAfter,
    /// At a write: write the first half, then crash.
    Torn,
    /// At a read: return at most this many bytes.
    Short(usize),
    /// At a read: return no bytes, as at the end of a file.
    Eof,
}

/// The names of the fault injection points, one per step, in the order the
/// operations visit them.
pub const FAULT_POINTS: &[&str] = &[
    "dir.mkdir",
    "dir.put.create",
    "dir.put.write",
    "dir.put.sync",
    "dir.put.publish",
    "dir.put.unlink_temp",
    "dir.put.sync_dir",
    "dir.read.open",
    "dir.read.pread",
    "dir.stat",
    "dir.list",
    "dir.delete.unlink",
    "dir.delete.sync_dir",
    "dir.upload.create",
    "dir.part.create",
    "dir.part.write",
    "dir.part.sync",
    "dir.part.publish",
    "dir.part.sync_dir",
    "dir.complete.copy",
    "dir.complete.sync",
    "dir.complete.publish",
    "dir.complete.unlink_temp",
    "dir.complete.sync_dir",
    "dir.complete.cleanup",
    "dir.abort",
];

/// How a finished temporary file becomes a pack, without replacing one.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Publish {
    /// `renameat2(RENAME_NOREPLACE)`, falling back to `Link` on a
    /// filesystem or kernel that does not support it.
    #[default]
    Rename,
    /// `link(2)` the temporary file to its name and unlink the temporary
    /// name, which works on every POSIX filesystem.
    Link,
}

/// Settings for a [`DirTier`].
#[derive(Clone, Debug)]
pub struct DirOptions {
    /// What this tier's grants name as the node to go through: an opaque
    /// value for the [`Proxy`] to route by, such as an iroh node ID.
    pub node: Vec<u8>,
    /// The key that signs grants. A random one is chosen if this is
    /// `None`, so grants stop working when the tier is reopened; nodes
    /// then ask for new ones.
    pub grant_key: Option<[u8; 32]>,
    /// The smallest part but the last that a multipart upload completes
    /// from. Defaults to S3's [`MIN_PART_LEN`], so both backends agree.
    pub min_part_len: u64,
    pub publish: Publish,
    /// Fault injection, for tests; inert unless built with faults.
    pub faults: Injector<DirFault>,
}

impl Default for DirOptions {
    fn default() -> Self {
        DirOptions {
            node: Vec::new(),
            grant_key: None,
            min_part_len: MIN_PART_LEN,
            publish: Publish::default(),
            faults: Injector::new(),
        }
    }
}

/// What [`DirTier::clean`] removed.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Cleaned {
    pub temporary_files: usize,
    pub uploads: usize,
}

/// Packs as files under a directory, at the same keys as in a bucket.
///
/// # Atomicity
///
/// A put writes a temporary file (`.tmp.*`) in the pack's shard directory,
/// `fdatasync`s it, and publishes it under the pack's name with
/// `renameat2(RENAME_NOREPLACE)` (or `link`), which fails if the name is
/// taken: so of concurrent puts of one ID exactly one wins, and a pack is
/// never replaced. Then it `fsync`s the directory. The name appears in one
/// step, only after the bytes are on disk, so a pack is visible complete
/// or not at all. A crash at any point leaves at most a temporary file,
/// which listings report as temporary and [`clean`](Self::clean) removes
/// once it is older than writes take. Multipart uploads stage their parts
/// in `<root>/uploads/<upload id>/`, and completing one assembles them into
/// a temporary file that is published the same way.
///
/// Deleting unlinks the file and `fsync`s the directory; a reader that
/// already opened the pack still reads all of it.
///
/// File I/O runs on Tokio's blocking pool, with positioned reads, so it
/// never stalls the async threads. An operation whose future is dropped
/// still runs to the end, so it never leaves anything half done.
#[derive(Clone)]
pub struct DirTier {
    inner: Arc<Inner>,
}

struct Inner {
    layout: Layout,
    packs: PathBuf,
    uploads: PathBuf,
    node: Vec<u8>,
    key: GrantKey,
    min_part_len: u64,
    publish: Publish,
    points: Points,
}

impl std::fmt::Debug for DirTier {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("DirTier")
            .field("packs", &self.inner.packs)
            .field("node", &hex::encode(&self.inner.node))
            .finish_non_exhaustive()
    }
}

/// The fault injection points, bound once.
struct Points {
    mkdir: Point<DirFault>,
    put_create: Point<DirFault>,
    put_write: Point<DirFault>,
    put_sync: Point<DirFault>,
    put_publish: Point<DirFault>,
    put_unlink_temp: Point<DirFault>,
    put_sync_dir: Point<DirFault>,
    read_open: Point<DirFault>,
    read_pread: Point<DirFault>,
    stat: Point<DirFault>,
    list: Point<DirFault>,
    delete_unlink: Point<DirFault>,
    delete_sync_dir: Point<DirFault>,
    upload_create: Point<DirFault>,
    part_create: Point<DirFault>,
    part_write: Point<DirFault>,
    part_sync: Point<DirFault>,
    part_publish: Point<DirFault>,
    part_sync_dir: Point<DirFault>,
    complete_copy: Point<DirFault>,
    complete_sync: Point<DirFault>,
    complete_publish: Point<DirFault>,
    complete_unlink_temp: Point<DirFault>,
    complete_sync_dir: Point<DirFault>,
    complete_cleanup: Point<DirFault>,
    abort: Point<DirFault>,
}

impl Points {
    fn bind(faults: &Injector<DirFault>) -> Self {
        let p = |name: &str| {
            debug_assert!(FAULT_POINTS.contains(&name), "{name} is not listed");
            faults.point(name)
        };
        Points {
            mkdir: p("dir.mkdir"),
            put_create: p("dir.put.create"),
            put_write: p("dir.put.write"),
            put_sync: p("dir.put.sync"),
            put_publish: p("dir.put.publish"),
            put_unlink_temp: p("dir.put.unlink_temp"),
            put_sync_dir: p("dir.put.sync_dir"),
            read_open: p("dir.read.open"),
            read_pread: p("dir.read.pread"),
            stat: p("dir.stat"),
            list: p("dir.list"),
            delete_unlink: p("dir.delete.unlink"),
            delete_sync_dir: p("dir.delete.sync_dir"),
            upload_create: p("dir.upload.create"),
            part_create: p("dir.part.create"),
            part_write: p("dir.part.write"),
            part_sync: p("dir.part.sync"),
            part_publish: p("dir.part.publish"),
            part_sync_dir: p("dir.part.sync_dir"),
            complete_copy: p("dir.complete.copy"),
            complete_sync: p("dir.complete.sync"),
            complete_publish: p("dir.complete.publish"),
            complete_unlink_temp: p("dir.complete.unlink_temp"),
            complete_sync_dir: p("dir.complete.sync_dir"),
            complete_cleanup: p("dir.complete.cleanup"),
            abort: p("dir.abort"),
        }
    }
}

/// How a step of an operation failed.
enum Fail {
    /// The step's I/O failed, or a fault failed it. `applied` says the
    /// step took effect anyway.
    Io { error: io::Error, applied: bool },
    /// An injected crash: the operation stops and cleans nothing up.
    Crash,
}

type Step<T> = std::result::Result<T, Fail>;

impl From<io::Error> for Fail {
    fn from(error: io::Error) -> Self {
        Fail::Io {
            error,
            applied: false,
        }
    }
}

fn injected() -> io::Error {
    io::Error::other("injected fault")
}

/// Run `op` as a step at `point`, as its fault (if any) says.
fn step<T>(point: &Point<DirFault>, op: impl FnOnce() -> io::Result<T>) -> Step<T> {
    apply(point.hit(), op)
}

/// Run `op` as a step whose fault `flow` has chosen.
fn apply<T>(flow: ControlFlow<DirFault>, op: impl FnOnce() -> io::Result<T>) -> Step<T> {
    match flow {
        ControlFlow::Break(DirFault::Fail) => Err(injected().into()),
        ControlFlow::Break(DirFault::FailAfter) => {
            op()?;
            Err(Fail::Io {
                error: injected(),
                applied: true,
            })
        }
        ControlFlow::Break(DirFault::Crash) => Err(Fail::Crash),
        ControlFlow::Break(DirFault::CrashAfter) => {
            op()?;
            Err(Fail::Crash)
        }
        _ => Ok(op()?),
    }
}

/// Write all of `bytes` to `file` as a step at `point`, which may also
/// tear the write.
fn write_step(point: &Point<DirFault>, mut file: &File, bytes: &[u8]) -> Step<()> {
    match point.hit() {
        ControlFlow::Break(DirFault::Torn) => {
            file.write_all(&bytes[..bytes.len() / 2])?;
            Err(Fail::Crash)
        }
        flow => apply(flow, || file.write_all(bytes)),
    }
}

/// A positioned read into `buf` at `offset` as a step at `point`, which
/// may shorten the read, end it, or fail it.
fn pread_step(point: &Point<DirFault>, file: &File, buf: &mut [u8], offset: u64) -> Step<usize> {
    let read = |buf: &mut [u8]| loop {
        match file.read_at(buf, offset) {
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            other => return other,
        }
    };
    match point.hit() {
        ControlFlow::Break(DirFault::Short(n)) => {
            let n = n.clamp(1, buf.len().max(1)).min(buf.len());
            Ok(read(&mut buf[..n])?)
        }
        ControlFlow::Break(DirFault::Eof) => Ok(0),
        ControlFlow::Break(DirFault::Fail | DirFault::Crash) => Err(injected().into()),
        ControlFlow::Break(DirFault::FailAfter | DirFault::CrashAfter) => {
            read(buf)?;
            Err(injected().into())
        }
        _ => Ok(read(buf)?),
    }
}

/// `fsync` a directory, making the names in it durable.
fn sync_dir(path: &Path) -> io::Result<()> {
    File::open(path)?.sync_all()
}

/// A new temporary name for `what` in `dir`.
fn temp_path(dir: &Path, what: &str) -> PathBuf {
    dir.join(format!(
        "{TEMP_PREFIX}{what}.{:016x}",
        rand::random::<u64>()
    ))
}

/// Give `temp` the name `dest`, failing with `AlreadyExists` if `dest`
/// exists. Returns whether `temp` is gone (a rename) or still to unlink.
fn publish_noreplace(temp: &Path, dest: &Path, publish: Publish) -> io::Result<bool> {
    if publish == Publish::Rename {
        match rename_noreplace(temp, dest) {
            Ok(()) => return Ok(true),
            // The filesystem or kernel does not support it: link instead.
            Err(e) if matches!(e.raw_os_error(), Some(libc::EINVAL | libc::ENOSYS)) => {}
            Err(e) => return Err(e),
        }
    }
    fs::hard_link(temp, dest)?;
    Ok(false)
}

#[cfg(target_os = "linux")]
fn rename_noreplace(from: &Path, to: &Path) -> io::Result<()> {
    use std::ffi::CString;
    use std::os::unix::ffi::OsStrExt as _;
    let from = CString::new(from.as_os_str().as_bytes())?;
    let to = CString::new(to.as_os_str().as_bytes())?;
    // SAFETY: both paths are NUL-terminated strings that outlive the call,
    // and renameat2 reads nothing else of ours.
    let rc = unsafe {
        libc::renameat2(
            libc::AT_FDCWD,
            from.as_ptr(),
            libc::AT_FDCWD,
            to.as_ptr(),
            libc::RENAME_NOREPLACE,
        )
    };
    if rc == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(not(target_os = "linux"))]
fn rename_noreplace(_: &Path, _: &Path) -> io::Result<()> {
    Err(io::Error::from_raw_os_error(libc::ENOSYS))
}

/// Whether `upload_id` is one this backend made for `pack`:
/// `<pack id>.<16 hex digits>`. Anything else names no upload, and never
/// reaches a path.
fn upload_id_is_for(upload_id: &str, pack: PackId) -> bool {
    let Some((id, nonce)) = upload_id.split_once('.') else {
        return false;
    };
    id == pack.to_string()
        && nonce.len() == 16
        && nonce
            .bytes()
            .all(|c| c.is_ascii_digit() || (b'a'..=b'f').contains(&c))
}

fn part_name(number: u32) -> String {
    format!("{number:05}")
}

impl DirTier {
    /// Open, or create, the tier under `base` at `layout`'s root:
    /// `<base>/<root>/packs/` and `<base>/<root>/uploads/`.
    ///
    /// This does blocking I/O.
    pub fn open(base: impl AsRef<Path>, layout: Layout, options: DirOptions) -> Result<DirTier> {
        let root = base.as_ref().join(layout.root());
        let packs = root.join(PACKS);
        let uploads = root.join(UPLOADS);
        let create = || -> io::Result<()> {
            fs::create_dir_all(&packs)?;
            fs::create_dir_all(&uploads)?;
            sync_dir(&root)
        };
        create().map_err(|e| {
            Error::new(
                ErrorKind::Other,
                format!("opening a directory tier at {}", root.display()),
            )
            .with_source(e)
        })?;
        Ok(DirTier {
            inner: Arc::new(Inner {
                layout,
                packs,
                uploads,
                node: options.node,
                key: GrantKey(options.grant_key.unwrap_or_else(rand::random)),
                min_part_len: options.min_part_len,
                publish: options.publish,
                points: Points::bind(&options.faults),
            }),
        })
    }

    /// The node this tier's grants go through.
    pub fn node(&self) -> &[u8] {
        &self.inner.node
    }

    /// Remove temporary files, and multipart uploads with no activity,
    /// older than `older_than`, which must outlast any write in progress.
    /// Crashed puts leave temporary files; abandoned uploads leave parts.
    pub async fn clean(&self, older_than: Duration) -> Result<Cleaned> {
        let this = self.clone();
        blocking(move || this.clean_blocking(older_than)).await
    }

    /// Check that `grant` is one this tier issued, unaltered and unexpired,
    /// for `operation`. The `serve_*` methods do this first; a proxy can
    /// call it before taking a request's body.
    pub fn check_grant(&self, grant: &Grant, operation: Operation) -> Result<()> {
        let refuse = |why: &str| {
            Error::new(
                ErrorKind::Refused,
                format!("the grant of pack {} {why}", grant.pack),
            )
        };
        let Via::Node { node, token } = &grant.via else {
            return Err(refuse("is presigned, not one that goes through a node"));
        };
        if *node != self.inner.node {
            return Err(refuse("goes through another node"));
        }
        if !self
            .inner
            .key
            .verify(node, grant.pack, &grant.access, grant.expires_at, token)
        {
            return Err(refuse("was not issued here, or was altered"));
        }
        admit(grant, operation, SystemTime::now())
    }

    /// Carry out a holder's put through `grant`, as
    /// [`ColdTier::put`] would.
    pub async fn serve_put(&self, grant: &Grant, body: Bytes) -> Result<()> {
        self.check_grant(grant, Operation::Put)?;
        self.put(grant.pack, body).await
    }

    /// Carry out a holder's part upload through `grant`, as
    /// [`ColdTier::upload_part`] would.
    pub async fn serve_upload_part(&self, grant: &Grant, body: Bytes) -> Result<PartTag> {
        self.check_grant(grant, Operation::UploadPart)?;
        let Access::UploadPart { upload_id, part } = &grant.access else {
            unreachable!("check_grant checked the access");
        };
        let upload = Upload {
            pack: grant.pack,
            upload_id: upload_id.clone(),
            token: String::new(),
        };
        self.upload_part(&upload, *part, body).await
    }

    /// Carry out a holder's read through `grant`, as [`ColdTier::read`]
    /// would.
    pub async fn serve_read(&self, grant: &Grant, range: ByteRange) -> Result<RangeRead> {
        self.check_grant(grant, Operation::Read)?;
        self.read(grant.pack, range).await
    }

    fn shard_dir(&self, shard: u8) -> PathBuf {
        self.inner.packs.join(format!("{shard:02x}"))
    }

    fn pack_path(&self, id: PackId) -> PathBuf {
        self.shard_dir(id.shard()).join(id.to_string())
    }

    fn points(&self) -> &Points {
        &self.inner.points
    }

    /// Make sure the shard directory exists, durably.
    fn ensure_shard(&self, dir: &Path) -> Step<()> {
        if dir.is_dir() {
            return Ok(());
        }
        step(&self.points().mkdir, || {
            match fs::create_dir(dir) {
                Err(e) if e.kind() != io::ErrorKind::AlreadyExists => return Err(e),
                _ => {}
            }
            sync_dir(&self.inner.packs)
        })
    }

    /// Write `bytes` to a new file at `temp` and sync it.
    fn write_new(&self, temp: &Path, bytes: &[u8], points: [&Point<DirFault>; 3]) -> Step<()> {
        let [create, write, sync] = points;
        let file = step(create, || {
            OpenOptions::new().write(true).create_new(true).open(temp)
        })?;
        write_step(write, &file, bytes)?;
        step(sync, || file.sync_data())
    }

    /// Publish the finished temporary file `temp` as `dest` in `dir`,
    /// without replacing anything, and sync `dir`. The error says what
    /// happened in the terms callers use, and whether to clean up `temp`.
    fn publish(
        &self,
        what: &str,
        temp: &Path,
        dest: &Path,
        dir: &Path,
        points: [&Point<DirFault>; 3],
    ) -> Result<()> {
        let [publish, unlink_temp, sync] = points;
        let consumed = match step(publish, || {
            publish_noreplace(temp, dest, self.inner.publish)
        }) {
            Ok(consumed) => consumed,
            Err(Fail::Crash) => return Err(crash(what)),
            Err(Fail::Io { error, applied }) => {
                let _ = fs::remove_file(temp);
                return Err(if applied {
                    io_error(ErrorKind::OutcomeUnknown, what, error)
                } else if error.kind() == io::ErrorKind::AlreadyExists {
                    Error::new(ErrorKind::AlreadyExists, format!("{what}: the pack exists"))
                } else {
                    io_error(ErrorKind::Unavailable, what, error)
                });
            }
        };
        if !consumed {
            // A temporary name left behind is harmless: clean removes it.
            match step(unlink_temp, || fs::remove_file(temp)) {
                Err(Fail::Crash) => return Err(crash(what)),
                Ok(()) | Err(Fail::Io { .. }) => {}
            }
        }
        match step(sync, || sync_dir(dir)) {
            Ok(()) => Ok(()),
            Err(Fail::Crash) => Err(crash(what)),
            Err(Fail::Io { error, .. }) => Err(io_error(ErrorKind::OutcomeUnknown, what, error)),
        }
    }

    fn put_blocking(&self, id: PackId, bytes: &[u8]) -> Result<()> {
        let what = format!("put of pack {id}");
        let p = self.points();
        let dir = self.shard_dir(id.shard());
        self.ensure_shard(&dir).map_err(|f| before(&what, f))?;
        let temp = temp_path(&dir, &id.to_string());
        if let Err(fail) = self.write_new(&temp, bytes, [&p.put_create, &p.put_write, &p.put_sync])
        {
            if let Fail::Io { .. } = fail {
                let _ = fs::remove_file(&temp);
            }
            return Err(before(&what, fail));
        }
        self.publish(
            &what,
            &temp,
            &self.pack_path(id),
            &dir,
            [&p.put_publish, &p.put_unlink_temp, &p.put_sync_dir],
        )
    }

    fn read_blocking(&self, id: PackId, range: ByteRange) -> Result<RangeRead> {
        let what = format!("read of pack {id}");
        let p = self.points();
        let file = match step(&p.read_open, || File::open(self.pack_path(id))) {
            Ok(file) => file,
            Err(Fail::Io { error, .. }) if error.kind() == io::ErrorKind::NotFound => {
                return Err(Error::new(
                    ErrorKind::NotFound,
                    format!("{what}: no such pack"),
                ));
            }
            Err(fail) => return Err(before(&what, fail)),
        };
        let len = file
            .metadata()
            .map_err(|e| io_error(ErrorKind::Unavailable, &what, e))?
            .len();
        let range = resolve_range(&range, len)?;
        let mut buf = vec![0; (range.end - range.start) as usize];
        let mut done = 0;
        while done < buf.len() {
            let n = pread_step(
                &p.read_pread,
                &file,
                &mut buf[done..],
                range.start + done as u64,
            )
            .map_err(|f| before(&what, f))?;
            if n == 0 {
                // Packs never change, so the file is damaged.
                return Err(Error::new(
                    ErrorKind::Other,
                    format!(
                        "{what}: the file ended at {} though it is {len} bytes long",
                        range.start + done as u64
                    ),
                ));
            }
            done += n;
        }
        Ok(RangeRead {
            bytes: buf.into(),
            range,
            pack_len: len,
        })
    }

    fn stat_blocking(&self, id: PackId) -> Result<Option<PackStat>> {
        match step(&self.points().stat, || fs::metadata(self.pack_path(id))) {
            Ok(meta) => Ok(Some(PackStat {
                len: meta.len(),
                modified: meta.modified().ok(),
            })),
            Err(Fail::Io { error, .. }) if error.kind() == io::ErrorKind::NotFound => Ok(None),
            Err(fail) => Err(before(&format!("stat of pack {id}"), fail)),
        }
    }

    fn list_blocking(&self, shard: u8) -> Result<Listing> {
        let what = format!("listing of shard {shard:02x}");
        let entries = match step(&self.points().list, || fs::read_dir(self.shard_dir(shard))) {
            Ok(entries) => entries,
            Err(Fail::Io { error, .. }) if error.kind() == io::ErrorKind::NotFound => {
                return Ok(Listing::default());
            }
            Err(fail) => return Err(before(&what, fail)),
        };
        let prefix = self.inner.layout.shard_prefix(shard);
        let mut listing = Listing::default();
        for entry in entries {
            let entry = entry.map_err(|e| io_error(ErrorKind::Unavailable, &what, e))?;
            let name = entry.file_name();
            let name = name.to_string_lossy();
            let meta = match entry.metadata() {
                Ok(meta) => Some(meta),
                // Deleted since the directory was read.
                Err(e) if e.kind() == io::ErrorKind::NotFound => continue,
                Err(_) => None,
            };
            let is_file = meta.as_ref().is_some_and(|m| m.is_file());
            let len = meta.as_ref().map_or(0, |m| m.len());
            let modified = meta.as_ref().and_then(|m| m.modified().ok());
            match classify_name(shard, &name) {
                KeyKind::Pack(id) if is_file => listing.packs.push(Listed { id, len, modified }),
                kind => listing.other.push(Unlisted {
                    key: format!("{prefix}{name}"),
                    len,
                    modified,
                    temporary: kind == KeyKind::Temporary && is_file,
                }),
            }
        }
        listing.packs.sort_by_key(|listed| listed.id);
        listing.other.sort_by(|a, b| a.key.cmp(&b.key));
        Ok(listing)
    }

    fn delete_blocking(&self, id: PackId) -> Result<()> {
        let what = format!("delete of pack {id}");
        let p = self.points();
        match step(&p.delete_unlink, || fs::remove_file(self.pack_path(id))) {
            Ok(()) => {}
            Err(Fail::Io { error, .. }) if error.kind() == io::ErrorKind::NotFound => return Ok(()),
            Err(Fail::Io {
                error,
                applied: true,
            }) => return Err(io_error(ErrorKind::OutcomeUnknown, &what, error)),
            Err(fail) => return Err(before(&what, fail)),
        }
        match step(&p.delete_sync_dir, || sync_dir(&self.shard_dir(id.shard()))) {
            Ok(()) => Ok(()),
            Err(Fail::Crash) => Err(crash(&what)),
            Err(Fail::Io { error, .. }) => Err(io_error(ErrorKind::OutcomeUnknown, &what, error)),
        }
    }

    fn create_upload_blocking(&self, id: PackId) -> Result<Upload> {
        let what = format!("creating an upload of pack {id}");
        let upload_id = format!("{id}.{:016x}", rand::random::<u64>());
        let dir = self.inner.uploads.join(&upload_id);
        match step(&self.points().upload_create, || {
            fs::create_dir(&dir)?;
            sync_dir(&self.inner.uploads)
        }) {
            Ok(()) => Ok(Upload {
                pack: id,
                upload_id,
                token: hex::encode(rand::random::<[u8; 16]>()),
            }),
            // An upload made but not reported is cleaned up later.
            Err(Fail::Io {
                error,
                applied: true,
            }) => Err(io_error(ErrorKind::OutcomeUnknown, &what, error)),
            Err(fail) => Err(before(&what, fail)),
        }
    }

    /// The staging directory of `upload`, if it is one this backend made
    /// and it is still open.
    fn upload_dir(&self, upload: &Upload, what: &str) -> Result<PathBuf> {
        let gone = || Error::new(ErrorKind::NotFound, format!("{what}: no such upload"));
        if !upload_id_is_for(&upload.upload_id, upload.pack) {
            return Err(gone());
        }
        let dir = self.inner.uploads.join(&upload.upload_id);
        if !dir.is_dir() {
            return Err(gone());
        }
        Ok(dir)
    }

    fn upload_part_blocking(&self, upload: &Upload, number: u32, body: &[u8]) -> Result<PartTag> {
        validate_part_number(number)?;
        let what = format!("upload of part {number} of pack {}", upload.pack);
        let p = self.points();
        let dir = self.upload_dir(upload, &what)?;
        let temp = temp_path(&dir, &number.to_string());
        let gone = || Error::new(ErrorKind::NotFound, format!("{what}: no such upload"));
        if let Err(fail) =
            self.write_new(&temp, body, [&p.part_create, &p.part_write, &p.part_sync])
        {
            if let Fail::Io { error, .. } = &fail {
                let _ = fs::remove_file(&temp);
                // Aborted while the part was being written.
                if error.kind() == io::ErrorKind::NotFound {
                    return Err(gone());
                }
            }
            return Err(before(&what, fail));
        }
        // Uploading a part again replaces it, as in S3.
        match step(&p.part_publish, || {
            fs::rename(&temp, dir.join(part_name(number)))
        }) {
            Ok(()) => {}
            Err(Fail::Crash) => return Err(crash(&what)),
            Err(Fail::Io { error, applied }) => {
                let _ = fs::remove_file(&temp);
                return Err(if applied {
                    io_error(ErrorKind::OutcomeUnknown, &what, error)
                } else if error.kind() == io::ErrorKind::NotFound {
                    gone()
                } else {
                    io_error(ErrorKind::Unavailable, &what, error)
                });
            }
        }
        match step(&p.part_sync_dir, || sync_dir(&dir)) {
            Ok(()) => {}
            Err(Fail::Crash) => return Err(crash(&what)),
            Err(Fail::Io { error, .. }) => {
                return Err(io_error(ErrorKind::OutcomeUnknown, &what, error));
            }
        }
        Ok(PartTag {
            number,
            e_tag: part_tag(body),
        })
    }

    fn complete_blocking(&self, upload: &Upload, parts: &[PartTag], len: u64) -> Result<()> {
        validate_parts(parts)?;
        let what = format!("completing the upload of pack {}", upload.pack);
        let p = self.points();
        let dir = self.upload_dir(upload, &what)?;
        let invalid = |why: String| Error::invalid(format!("{what}: {why}"));

        // Check every part before writing anything, as S3 does.
        let mut lens = Vec::with_capacity(parts.len());
        for (i, part) in parts.iter().enumerate() {
            let meta = match fs::metadata(dir.join(part_name(part.number))) {
                Ok(meta) => meta,
                Err(e) if e.kind() == io::ErrorKind::NotFound => {
                    return Err(invalid(format!("part {} was never uploaded", part.number)));
                }
                Err(e) => return Err(io_error(ErrorKind::Unavailable, &what, e)),
            };
            if i + 1 < parts.len() && meta.len() < self.inner.min_part_len {
                return Err(invalid(format!(
                    "part {} is {} bytes, under the smallest part of {}",
                    part.number,
                    meta.len(),
                    self.inner.min_part_len
                )));
            }
            lens.push(meta.len());
        }
        let total: u64 = lens.iter().sum();
        if total != len {
            return Err(invalid(format!("the parts are {total} bytes, not {len}")));
        }

        let shard = self.shard_dir(upload.pack.shard());
        self.ensure_shard(&shard).map_err(|f| before(&what, f))?;
        let temp = temp_path(&shard, &upload.pack.to_string());
        let assembled =
            step(&p.complete_copy, || assemble(&temp, &dir, parts)).and_then(|checked| {
                if checked.is_ok() {
                    step(&p.complete_sync, || File::open(&temp)?.sync_data())?;
                }
                Ok(checked)
            });
        match assembled {
            Ok(Ok(())) => {}
            Ok(Err(number)) => {
                let _ = fs::remove_file(&temp);
                return Err(invalid(format!(
                    "part {number} does not hold what its tag says"
                )));
            }
            Err(fail) => {
                if let Fail::Io { .. } = fail {
                    let _ = fs::remove_file(&temp);
                }
                return Err(before(&what, fail));
            }
        }
        self.publish(
            &what,
            &temp,
            &self.pack_path(upload.pack),
            &shard,
            [
                &p.complete_publish,
                &p.complete_unlink_temp,
                &p.complete_sync_dir,
            ],
        )?;
        // The pack is durable; the staged parts are now garbage, and clean
        // removes them if this fails.
        match step(&p.complete_cleanup, || self.remove_upload(&dir)) {
            Err(Fail::Crash) => Err(crash(&what)),
            Ok(()) | Err(Fail::Io { .. }) => Ok(()),
        }
    }

    /// Remove an upload's directory: rename it out of the way in one step,
    /// so the upload is gone at once, then delete what it held.
    fn remove_upload(&self, dir: &Path) -> io::Result<()> {
        let name = dir.file_name().unwrap_or(OsStr::new("upload"));
        let trash = temp_path(&self.inner.uploads, &name.to_string_lossy());
        fs::rename(dir, &trash)?;
        sync_dir(&self.inner.uploads)?;
        fs::remove_dir_all(&trash)
    }

    fn abort_blocking(&self, upload: &Upload) -> Result<()> {
        let what = format!("aborting the upload of pack {}", upload.pack);
        if !upload_id_is_for(&upload.upload_id, upload.pack) {
            return Ok(());
        }
        let dir = self.inner.uploads.join(&upload.upload_id);
        match step(&self.points().abort, || self.remove_upload(&dir)) {
            Ok(()) => Ok(()),
            Err(Fail::Io { error, .. }) if error.kind() == io::ErrorKind::NotFound => Ok(()),
            Err(Fail::Io {
                error,
                applied: true,
            }) => Err(io_error(ErrorKind::OutcomeUnknown, &what, error)),
            Err(fail) => Err(before(&what, fail)),
        }
    }

    fn clean_blocking(&self, older_than: Duration) -> Result<Cleaned> {
        let what = "cleaning the directory tier";
        let cutoff = SystemTime::now()
            .checked_sub(older_than)
            .unwrap_or(SystemTime::UNIX_EPOCH);
        let stale = |meta: &fs::Metadata| meta.modified().is_ok_and(|m| m <= cutoff);
        let mut cleaned = Cleaned::default();
        let shards = fs::read_dir(&self.inner.packs)
            .map_err(|e| io_error(ErrorKind::Unavailable, what, e))?;
        for shard in shards.flatten() {
            let Some(name) = shard.file_name().to_str().map(str::to_string) else {
                continue;
            };
            if crate::layout::parse_shard(&name).is_none() || !shard.path().is_dir() {
                continue;
            }
            let mut removed = false;
            for entry in fs::read_dir(shard.path()).into_iter().flatten().flatten() {
                let temporary = entry.file_name().to_string_lossy().starts_with(TEMP_PREFIX);
                let meta = entry.metadata();
                if temporary
                    && meta.as_ref().is_ok_and(|m| m.is_file() && stale(m))
                    && fs::remove_file(entry.path()).is_ok()
                {
                    cleaned.temporary_files += 1;
                    removed = true;
                }
            }
            if removed {
                let _ = sync_dir(&shard.path());
            }
        }
        let uploads = fs::read_dir(&self.inner.uploads)
            .map_err(|e| io_error(ErrorKind::Unavailable, what, e))?;
        let mut removed = false;
        for entry in uploads.flatten() {
            let Ok(meta) = entry.metadata() else {
                continue;
            };
            if !stale(&meta) {
                continue;
            }
            let gone = if meta.is_dir() {
                fs::remove_dir_all(entry.path())
            } else {
                fs::remove_file(entry.path())
            };
            if gone.is_ok() {
                cleaned.uploads += 1;
                removed = true;
            }
        }
        if removed {
            let _ = sync_dir(&self.inner.uploads);
        }
        Ok(cleaned)
    }
}

/// Concatenate the staged `parts` in `dir` into a new file at `temp`,
/// checking each against its tag. `Err(number)` names a part whose
/// contents are not what its tag says.
fn assemble(
    temp: &Path,
    dir: &Path,
    parts: &[PartTag],
) -> io::Result<std::result::Result<(), u32>> {
    let mut out = OpenOptions::new().write(true).create_new(true).open(temp)?;
    for part in parts {
        let bytes = fs::read(dir.join(part_name(part.number)))?;
        if part_tag(&bytes) != part.e_tag {
            return Ok(Err(part.number));
        }
        out.write_all(&bytes)?;
    }
    Ok(Ok(()))
}

/// The tag of a staged part: its CRC-32C and length.
fn part_tag(bytes: &[u8]) -> String {
    format!("{:08x}-{:x}", crc32c(bytes), bytes.len())
}

fn io_error(kind: ErrorKind, what: &str, error: io::Error) -> Error {
    Error::new(kind, what.to_string()).with_source(error)
}

fn crash(what: &str) -> Error {
    Error::new(ErrorKind::Other, format!("{what}: injected crash"))
}

/// A failure before anything became visible: nothing changed.
fn before(what: &str, fail: Fail) -> Error {
    match fail {
        Fail::Crash => crash(what),
        Fail::Io { error, .. } => io_error(ErrorKind::Unavailable, what, error),
    }
}

/// Run blocking file I/O on Tokio's blocking pool.
async fn blocking<T: Send + 'static>(op: impl FnOnce() -> Result<T> + Send + 'static) -> Result<T> {
    tokio::task::spawn_blocking(op).await.unwrap_or_else(|e| {
        Err(Error::new(
            ErrorKind::Other,
            format!("a directory tier operation panicked: {e}"),
        ))
    })
}

#[async_trait]
impl ColdTier for DirTier {
    fn layout(&self) -> &Layout {
        &self.inner.layout
    }

    async fn put(&self, id: PackId, bytes: Bytes) -> Result<()> {
        if bytes.is_empty() {
            return Err(Error::invalid("a pack is never empty"));
        }
        let this = self.clone();
        blocking(move || this.put_blocking(id, &bytes)).await
    }

    async fn read(&self, id: PackId, range: ByteRange) -> Result<RangeRead> {
        crate::tier::validate_range(&range)?;
        let this = self.clone();
        blocking(move || this.read_blocking(id, range)).await
    }

    async fn stat(&self, id: PackId) -> Result<Option<PackStat>> {
        let this = self.clone();
        blocking(move || this.stat_blocking(id)).await
    }

    async fn list_shard(&self, shard: u8) -> Result<Listing> {
        let this = self.clone();
        blocking(move || this.list_blocking(shard)).await
    }

    async fn delete(&self, id: PackId) -> Result<()> {
        let this = self.clone();
        blocking(move || this.delete_blocking(id)).await
    }

    async fn create_upload(&self, id: PackId) -> Result<Upload> {
        let this = self.clone();
        blocking(move || this.create_upload_blocking(id)).await
    }

    async fn upload_part(&self, upload: &Upload, number: u32, body: Bytes) -> Result<PartTag> {
        let (this, upload) = (self.clone(), upload.clone());
        blocking(move || this.upload_part_blocking(&upload, number, &body)).await
    }

    async fn complete_upload(&self, upload: &Upload, parts: &[PartTag], len: u64) -> Result<()> {
        let (this, upload, parts) = (self.clone(), upload.clone(), parts.to_vec());
        blocking(move || this.complete_blocking(&upload, &parts, len)).await
    }

    async fn abort_upload(&self, upload: &Upload) -> Result<()> {
        let (this, upload) = (self.clone(), upload.clone());
        blocking(move || this.abort_blocking(&upload)).await
    }

    fn grant(&self, id: PackId, access: Access, lifetime: Duration) -> Result<Grant> {
        validate_lifetime(lifetime)?;
        if let Access::UploadPart { part, .. } = &access {
            validate_part_number(*part)?;
        }
        let expires_at = expiry(SystemTime::now(), lifetime);
        let token = self
            .inner
            .key
            .sign(&self.inner.node, id, &access, expires_at);
        Ok(Grant {
            pack: id,
            access,
            expires_at,
            via: Via::Node {
                node: self.inner.node.clone(),
                token,
            },
        })
    }
}

/// A [`Proxy`] that carries node grants to directory tiers in this
/// process: what one machine uses, and what tests use to exercise the
/// grant path end to end.
#[derive(Clone, Default)]
pub struct Loopback {
    nodes: Arc<HashMap<Vec<u8>, DirTier>>,
}

impl std::fmt::Debug for Loopback {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Loopback")
            .field("nodes", &self.nodes.len())
            .finish()
    }
}

impl Loopback {
    /// Route each tier's grants to it, by its node.
    pub fn new(tiers: impl IntoIterator<Item = DirTier>) -> Self {
        Loopback {
            nodes: Arc::new(
                tiers
                    .into_iter()
                    .map(|tier| (tier.inner.node.clone(), tier))
                    .collect(),
            ),
        }
    }

    fn route(&self, grant: &Grant) -> Result<&DirTier> {
        let Via::Node { node, .. } = &grant.via else {
            return Err(Error::new(
                ErrorKind::Refused,
                format!(
                    "the grant of pack {} does not go through a node",
                    grant.pack
                ),
            ));
        };
        self.nodes.get(node).ok_or_else(|| {
            Error::new(
                ErrorKind::Unavailable,
                format!("no route to the node of the grant of pack {}", grant.pack),
            )
        })
    }
}

#[async_trait]
impl Proxy for Loopback {
    async fn put(&self, grant: &Grant, body: Bytes) -> Result<()> {
        self.route(grant)?.serve_put(grant, body).await
    }

    async fn upload_part(&self, grant: &Grant, body: Bytes) -> Result<PartTag> {
        self.route(grant)?.serve_upload_part(grant, body).await
    }

    async fn read(&self, grant: &Grant, range: ByteRange) -> Result<RangeRead> {
        self.route(grant)?.serve_read(grant, range).await
    }
}
