// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Taking blobs in.

use std::collections::hash_map::Entry;
use std::collections::{HashMap, HashSet};
use std::io::Write as _;
use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};
use tokio::sync::watch;

use index::{Blob, Held as Holding, INLINE_MAX, NewBlob};
use reapi_cas::{ContentDigest, Digest, DigestFn, Hasher};
use reflink_cache::Held;
use storage::{BlobWriter, StoreError};

use crate::hot::{Hot, Incoming};
use crate::key;
use crate::store::io_error;

/// Files of one request made durable at once.
const INGESTS: usize = 64;

/// How long an upload waits for the packer to make room.
const ROOM_WAIT: Duration = Duration::from_secs(120);

/// How often whoever is next looks for room.
const ROOM_POLL: Duration = Duration::from_millis(2);

/// How much of a blob being received is kept in memory: a smaller blob is
/// written to a file only if it does not go into the index.
const BUFFER: usize = 1 << 20;

/// Who waits for room, and what is promised to files not dirty yet.
#[derive(Default)]
pub(crate) struct Waiting {
    turn: tokio::sync::Mutex<()>,
    reserved: AtomicU64,
}

/// Room held for a file about to be dirty.
pub(crate) struct Room<'a> {
    hot: &'a Hot,
    size: u64,
}

impl Drop for Room<'_> {
    fn drop(&mut self) {
        self.hot
            .room
            .reserved
            .fetch_sub(self.size, Ordering::AcqRel);
    }
}

/// Blobs being taken in, and what each call that is at it says when done:
/// nothing, but its sender is gone.
pub(crate) type Arriving = Mutex<HashMap<(DigestFn, Digest), watch::Receiver<()>>>;

/// The blobs one call is taking in, until this is dropped.
pub(crate) struct Claim<'a> {
    hot: &'a Hot,
    names: HashSet<(DigestFn, Digest)>,
    /// Dropped after the names are gone, which wakes those who wait.
    _done: watch::Sender<()>,
}

impl Drop for Claim<'_> {
    fn drop(&mut self) {
        let mut arriving = self.hot.arriving.lock().unwrap_or_else(|e| e.into_inner());
        for name in &self.names {
            arriving.remove(name);
        }
    }
}

/// Where a blob to take in is.
pub(crate) enum Source {
    Memory(Bytes),
    /// A file to move away.
    File(PathBuf),
}

impl From<reapi_exec::Blob> for Source {
    fn from(blob: reapi_exec::Blob) -> Self {
        match blob {
            reapi_exec::Blob::File(path) => Source::File(path),
            reapi_exec::Blob::Memory(data) => Source::Memory(data),
        }
    }
}

impl Hot {
    /// Wait until `size` more bytes may be dirty, and hold their place
    /// until the result is dropped, which should be once they are.
    pub(crate) async fn make_room(&self, size: u64) -> storage::Result<Room<'_>> {
        self.catalog.ready()?;
        let room = async {
            // One waits at a time, so that a large blob gets its turn.
            let _turn = self.room.turn.lock().await;
            loop {
                let usage = self.files.usage();
                let reserved = self.room.reserved.load(Ordering::Acquire);
                let used = usage.dirty_bytes + reserved;
                // One too large for the cap has to fit once it is alone.
                if used + size <= usage.dirty_cap || used <= usage.dirty_cap / 2 {
                    self.room.reserved.fetch_add(size, Ordering::AcqRel);
                    return Room { hot: self, size };
                }
                if usage.dirty_bytes > usage.dirty_cap / 2 {
                    self.pressure.notify_one();
                }
                tokio::time::sleep(ROOM_POLL).await;
            }
        };
        tokio::time::timeout(ROOM_WAIT, room).await.map_err(|_| {
            StoreError::Unavailable(
                "too much is waiting to be packed; not storing more until it has been".into(),
            )
        })
    }

    /// Take in blobs already checked against their digests, returning how
    /// many were not stored yet. Those another call is storing meanwhile
    /// are waited for, not stored twice: a client building many actions on
    /// one new toolchain uploads it for each of them at once.
    pub(crate) async fn take(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, Source)>,
    ) -> storage::Result<usize> {
        let mut seen = HashSet::new();
        // The empty blob is always there.
        let mut blobs: Vec<_> = blobs
            .into_iter()
            .filter(|(digest, _)| digest.size > 0 && seen.insert(*digest))
            .collect();
        let mut count = 0;
        while !blobs.is_empty() {
            self.catalog.ready()?;
            let (claim, theirs) = self.claim(function, &blobs);
            let (mine, others): (Vec<_>, Vec<_>) = blobs
                .into_iter()
                .partition(|(digest, _)| claim.names.contains(&(function, *digest)));
            count += self.take_claimed(function, mine).await?;
            // Given up before waiting, so that no two calls wait for each
            // other.
            drop(claim);
            for mut stored in theirs {
                // Fails once the claim is gone, which is what says so.
                let _ = stored.changed().await;
            }
            // Stored now, most likely, and if not then this call's to store.
            blobs = others;
        }
        Ok(count)
    }

    /// Claim those of `blobs` that no other call has, and say when each of
    /// the other calls involved is done.
    pub(crate) fn claim(
        &self,
        function: DigestFn,
        blobs: &[(Digest, Source)],
    ) -> (Claim<'_>, Vec<watch::Receiver<()>>) {
        let done = watch::Sender::new(());
        let mut names = HashSet::new();
        let mut theirs: Vec<watch::Receiver<()>> = Vec::new();
        let mut arriving = self.arriving.lock().unwrap_or_else(|e| e.into_inner());
        for (digest, _) in blobs {
            match arriving.entry((function, *digest)) {
                Entry::Vacant(entry) => {
                    entry.insert(done.subscribe());
                    names.insert((function, *digest));
                }
                Entry::Occupied(entry) => {
                    if !theirs.iter().any(|t| t.same_channel(entry.get())) {
                        theirs.push(entry.get().clone());
                    }
                }
            }
        }
        drop(arriving);
        let claim = Claim {
            hot: self,
            names,
            _done: done,
        };
        (claim, theirs)
    }

    /// Take in blobs this call has claimed, returning how many were not
    /// stored yet.
    async fn take_claimed(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, Source)>,
    ) -> storage::Result<usize> {
        if blobs.is_empty() {
            return Ok(0);
        }
        let names: Vec<_> = blobs
            .iter()
            .map(|(digest, _)| key(function, digest))
            .collect();
        let known = self.catalog.locate(&names).await?;
        let new: Vec<_> = blobs
            .into_iter()
            .zip(known)
            .filter(|((digest, _), blob)| !self.readable(function, digest, blob.as_ref()))
            .map(|(blob, _)| blob)
            .collect();
        if new.is_empty() {
            return Ok(0);
        }

        let taken: Vec<NewBlob> = futures::stream::iter(new)
            .map(|(digest, source)| self.take_one(function, digest, source))
            .buffer_unordered(INGESTS)
            .try_collect()
            .await?;
        let count = taken.len();
        // Only now that the files are durable.
        self.catalog.register(taken).await?;
        Ok(count)
    }

    /// Whether a blob the index says is at `blob` can be read.
    pub(crate) fn readable(
        &self,
        function: DigestFn,
        digest: &Digest,
        blob: Option<&Blob>,
    ) -> bool {
        match blob {
            Some(Blob::Inline(_) | Blob::Cold { .. }) => true,
            Some(Blob::Pending(node)) if *node == self.id => {
                self.files.has(function, digest).is_some()
            }
            Some(Blob::Pending(node)) => self.catalog.is_live(node),
            None => false,
        }
    }

    async fn take_one(
        &self,
        function: DigestFn,
        digest: Digest,
        source: Source,
    ) -> storage::Result<NewBlob> {
        let name = key(function, &digest);
        if digest.size <= INLINE_MAX as u64 {
            let data = match source {
                Source::Memory(data) => data,
                Source::File(path) => tokio::fs::read(&path).await.map_err(io_error)?.into(),
            };
            return Ok(NewBlob {
                digest: name,
                held: Holding::Inline(data),
            });
        }

        let _room = self.make_room(digest.size).await?;
        let mut incoming = None;
        let path = match source {
            Source::File(path) => path,
            Source::Memory(data) => {
                let file = incoming.insert(self.incoming());
                let path = file.0.clone();
                tokio::fs::write(&path, data).await.map_err(io_error)?;
                path
            }
        };
        // The index did not have the blob, so a clean file, which is only
        // kept for as long as there is room, is not enough.
        if self.files.has(function, &digest) == Some(Held::Clean) {
            self.files.unvouch(function, &[digest]);
        }
        self.files
            .ingest(function, &digest, &path)
            .await
            .map_err(io_error)?;
        Ok(NewBlob {
            digest: name,
            held: Holding::OnNode,
        })
    }
}

/// A blob arriving a piece at a time: in memory while it is small, and
/// then in a file, hashed on the way.
pub(crate) struct Writer<'a> {
    hot: &'a Hot,
    function: DigestFn,
    buffer: Vec<u8>,
    spool: Option<Spool>,
    written: usize,
}

struct Spool {
    file: std::fs::File,
    hasher: Hasher,
    path: Incoming,
}

impl<'a> Writer<'a> {
    pub fn new(hot: &'a Hot, function: DigestFn) -> Self {
        Writer {
            hot,
            function,
            buffer: Vec::new(),
            spool: None,
            written: 0,
        }
    }

    /// Move the buffer to the file.
    async fn flush(&mut self) -> storage::Result<()> {
        let spool = match self.spool.take() {
            Some(spool) => Some(spool),
            None => {
                // Its size is not known yet, so its place is held only once
                // it has all arrived; but none starts while there is none.
                drop(self.hot.make_room(0).await?);
                None
            }
        };
        let path = spool.is_none().then(|| self.hot.incoming());
        let function = self.function;
        let mut buffer = std::mem::take(&mut self.buffer);
        let (spool, buffer) = tokio::task::spawn_blocking(move || {
            let mut spool = match (spool, path) {
                (Some(spool), _) => spool,
                (None, path) => {
                    let path = path.expect("made when there is no spool");
                    Spool {
                        file: std::fs::File::create_new(&path.0)?,
                        hasher: function.hasher(),
                        path,
                    }
                }
            };
            spool.hasher.update(&buffer);
            spool.file.write_all(&buffer)?;
            buffer.clear();
            Ok((spool, buffer))
        })
        .await
        .map_err(|e| StoreError::Internal(e.to_string()))?
        .map_err(io_error)?;
        self.spool = Some(spool);
        self.buffer = buffer;
        Ok(())
    }
}

#[async_trait]
impl BlobWriter for Writer<'_> {
    async fn write(&mut self, data: &[u8]) -> storage::Result<()> {
        self.written += data.len();
        self.buffer.extend_from_slice(data);
        if self.buffer.len() >= BUFFER {
            self.flush().await?;
        }
        Ok(())
    }

    fn bytes_written(&self) -> usize {
        self.written
    }

    async fn finish(
        mut self: Box<Self>,
        expected: Option<&ContentDigest>,
    ) -> storage::Result<(ContentDigest, usize)> {
        let function = self.function;
        if self.spool.is_some() && !self.buffer.is_empty() {
            self.flush().await?;
        }
        // The file is removed on the way out unless it was taken in.
        let (digest, source, _path) = match self.spool.take() {
            Some(Spool { file, hasher, path }) => {
                drop(file);
                (hasher.finish(), Source::File(path.0.clone()), Some(path))
            }
            None => {
                let data = Bytes::from(std::mem::take(&mut self.buffer));
                (function.digest(&data), Source::Memory(data), None)
            }
        };
        let content = digest.content(function);
        if let Some(expected) = expected
            && *expected != content
        {
            return Err(StoreError::DigestMismatch {
                expected: expected.to_string(),
                actual: content.to_string(),
            });
        }
        self.hot.take(function, vec![(digest, source)]).await?;
        Ok((content, self.written))
    }
}
