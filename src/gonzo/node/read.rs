// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Reading blobs, wherever they are.

use std::collections::HashMap;
use std::io::Write as _;
use std::os::unix::fs::FileExt as _;
use std::path::{Path, PathBuf};
use std::sync::Arc;

use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};

use blob_pack::{EntryDecoder, Location, PackId, read_entry};
use cold_tier::{ByteRange, ColdTier as _, ErrorKind};
use index::{Blob, NodeId};
use reapi_cas::{Digest, DigestFn};
use storage::{BlobStream, StoreError};

use crate::store::{cold_error, index_error, io_error};
use crate::{Node, blocking, key};

/// Reads one request has under way.
const READS: usize = 32;

/// The largest blob read from a pack into memory; a larger one goes to the
/// hot store first, since what is read once tends to be read again.
const IN_MEMORY_MAX: u64 = 1 << 20;

/// How much of a pack is read at once, for blobs larger than this.
const COLD_READ: u64 = 16 << 20;

/// How much of a file is read at once.
const FILE_READ: usize = 1 << 20;

/// A blob found.
pub(crate) enum Found {
    Memory(Bytes),
    File(std::fs::File),
}

/// Where a blob is to be read from.
enum Place {
    Memory(Bytes),
    File(std::fs::File),
    Cold {
        pack: PackId,
        location: Location,
    },
    /// In the hot store of another node that is there.
    Peer(NodeId),
}

impl Node {
    async fn look(&self, function: DigestFn, digest: &Digest) -> storage::Result<Option<Place>> {
        if digest.size == 0 {
            return Ok(Some(Place::Memory(Bytes::new())));
        }
        let name = key(function, digest);
        // Twice, since a file may be packed and evicted between looking in
        // the index and opening it.
        for _ in 0..2 {
            let blob = self
                .local
                .index
                .locate(&[name])
                .await
                .map_err(index_error)?;
            let blob = match blob.into_iter().next().flatten() {
                None => return Ok(None),
                Some(Blob::Inline(data)) => return Ok(Some(Place::Memory(data))),
                Some(blob) => blob,
            };
            if let Some(file) = self.open_hot(function, digest)? {
                return Ok(Some(Place::File(file)));
            }
            match blob {
                Blob::Cold { pack, location } => {
                    return Ok(Some(Place::Cold { pack, location }));
                }
                Blob::Pending(node) if node != self.hot.id => {
                    let live = self.hot.catalog.is_live(&node);
                    return Ok(live.then_some(Place::Peer(node)));
                }
                _ => {}
            }
        }
        // The index says the file is here, and it is not.
        tracing::error!(%digest, "a blob's only copy is gone");
        self.local
            .index
            .disown(self.hot.id, vec![name])
            .await
            .map_err(index_error)?;
        Ok(None)
    }

    /// The blob, wherever it is.
    pub(crate) async fn find(
        &self,
        function: DigestFn,
        digest: &Digest,
    ) -> storage::Result<Option<Found>> {
        match self.look(function, digest).await? {
            None => return Ok(None),
            Some(Place::Memory(data)) => return Ok(Some(Found::Memory(data))),
            Some(Place::File(file)) => return Ok(Some(Found::File(file))),
            Some(Place::Cold { pack, location }) if digest.size <= IN_MEMORY_MAX => {
                let data = self.read_cold(function, digest, pack, &location).await?;
                return Ok(data.map(Found::Memory));
            }
            Some(Place::Cold { .. } | Place::Peer(_)) => {}
        }
        match self.hot.files.fetch(self, function, &[*digest]).await {
            // Kept from eviction until it is open.
            Ok(_pinned) => Ok(self.open_hot(function, digest)?.map(Found::File)),
            Err(e) if reapi_exec::missing(&e).is_some() => Ok(None),
            Err(e) => Err(StoreError::Unavailable(format!("{e:#}"))),
        }
    }

    fn open_hot(
        &self,
        function: DigestFn,
        digest: &Digest,
    ) -> storage::Result<Option<std::fs::File>> {
        self.hot.open(function, digest).map_err(io_error)
    }

    /// The whole blob.
    pub(crate) async fn read(
        &self,
        function: DigestFn,
        digest: &Digest,
    ) -> storage::Result<Option<Bytes>> {
        match self.find(function, digest).await? {
            None => Ok(None),
            Some(Found::Memory(data)) => Ok(Some(data)),
            Some(Found::File(file)) => {
                let len = usize::try_from(digest.size)
                    .map_err(|_| StoreError::Internal(format!("{digest} is too large")))?;
                read_at(Arc::new(file), 0, len).await.map(Some)
            }
        }
    }

    /// The blobs that are there, and the digests of those that are not.
    pub(crate) async fn read_all(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> storage::Result<(HashMap<Digest, Bytes>, Vec<Digest>)> {
        let read: Vec<_> = futures::stream::iter(digests.to_vec())
            .map(|digest| async move {
                let data = self.read(function, &digest).await?;
                Ok::<_, StoreError>((digest, data))
            })
            .buffer_unordered(READS)
            .try_collect()
            .await?;
        let (mut blobs, mut missing) = (HashMap::with_capacity(read.len()), Vec::new());
        for (digest, data) in read {
            match data {
                Some(data) => drop(blobs.insert(digest, data)),
                None => missing.push(digest),
            }
        }
        Ok((blobs, missing))
    }

    /// A blob in a pack, small enough for memory; `None` if the pack's
    /// copy is gone or damaged, which the index then forgets.
    async fn read_cold(
        &self,
        function: DigestFn,
        digest: &Digest,
        pack: PackId,
        location: &Location,
    ) -> storage::Result<Option<Bytes>> {
        let range = location.range();
        let stored = match self
            .local
            .cold
            .read(pack, bounded(range.start, range.end))
            .await
        {
            Ok(read) => read.bytes,
            Err(e) if is_gone(e.kind()) => {
                self.forget_cold(function, digest, pack, &e).await?;
                return Ok(None);
            }
            Err(e) => return Err(cold_error(e)),
        };
        let data = match read_entry(stored, location, digest.size) {
            Ok(data) if function.digest(&data) == *digest => data,
            read => {
                let why = read
                    .err()
                    .map_or("wrong contents".into(), |e| e.to_string());
                self.forget_cold(function, digest, pack, &why).await?;
                return Ok(None);
            }
        };
        Ok(Some(data))
    }

    async fn forget_cold(
        &self,
        function: DigestFn,
        digest: &Digest,
        pack: PackId,
        why: &(dyn std::fmt::Display + Sync),
    ) -> storage::Result<()> {
        tracing::error!(%digest, %pack, "a blob's copy in a pack is lost: {why}");
        self.local
            .index
            .drop_cold(pack, vec![key(function, digest)])
            .await
            .map_err(index_error)?;
        Ok(())
    }

    /// Write one blob to a new file at `path`. Returns whether it was
    /// there to write.
    async fn read_to(
        &self,
        function: DigestFn,
        digest: Digest,
        path: PathBuf,
    ) -> anyhow::Result<bool> {
        let found = match self.look(function, &digest).await? {
            None => return Ok(false),
            Some(Place::Memory(data)) => Found::Memory(data),
            Some(Place::File(file)) => Found::File(file),
            Some(Place::Peer(node)) => {
                if self.read_peer(function, &digest, &node, &path).await? {
                    return Ok(true);
                }
                // It may have packed and evicted it meanwhile.
                match self.look(function, &digest).await? {
                    Some(Place::Peer(again)) if again == node => {
                        tracing::error!(%digest, %node, "a node lost a blob only it had");
                        let name = key(function, &digest);
                        self.local.index.disown(node, vec![name]).await?;
                        return Ok(false);
                    }
                    None => return Ok(false),
                    Some(_) => {}
                }
                return Box::pin(self.read_to(function, digest, path)).await;
            }
            Some(Place::Cold { pack, location }) if digest.size > IN_MEMORY_MAX => {
                return self.unpack(function, digest, pack, location, path).await;
            }
            Some(Place::Cold { pack, location }) => {
                match self.read_cold(function, &digest, pack, &location).await? {
                    None => return Ok(false),
                    Some(data) => Found::Memory(data),
                }
            }
        };
        blocking(move || {
            let mut to = std::fs::File::create_new(&path)?;
            match found {
                Found::Memory(data) => to.write_all(&data)?,
                Found::File(mut from) => drop(std::io::copy(&mut from, &mut to)?),
            }
            Ok(true)
        })
        .await
    }

    /// Write a blob in another node's hot store to a new file at `path`,
    /// checked. Returns whether the node had it.
    async fn read_peer(
        &self,
        function: DigestFn,
        digest: &Digest,
        node: &NodeId,
        path: &Path,
    ) -> anyhow::Result<bool> {
        let Some(peers) = self.local.peers.get() else {
            return Ok(false);
        };
        match peers.read(node, function, digest, path).await {
            Err(e) if !peers.is_live(node) => {
                tracing::warn!(%digest, "a node left while a blob was read from it: {e:#}");
                let _ = tokio::fs::remove_file(path).await;
                Ok(false)
            }
            read => read,
        }
    }

    /// Write a large blob in a pack to a new file at `path`, checked, a
    /// range at a time.
    async fn unpack(
        &self,
        function: DigestFn,
        digest: Digest,
        pack: PackId,
        location: Location,
        path: PathBuf,
    ) -> anyhow::Result<bool> {
        let mut decoder = EntryDecoder::new(location, digest.size)?;
        let mut hasher = function.hasher();
        let mut file = blocking(move || Ok(std::fs::File::create_new(&path)?)).await?;
        let range = location.range();
        let mut at = range.start;
        while at < range.end {
            let end = range.end.min(at + COLD_READ);
            let stored = match self.local.cold.read(pack, bounded(at, end)).await {
                Ok(read) => read.bytes,
                Err(e) if is_gone(e.kind()) => {
                    self.forget_cold(function, &digest, pack, &e).await?;
                    return Ok(false);
                }
                Err(e) => return Err(e.into()),
            };
            if stored.is_empty() {
                break;
            }
            at += stored.len() as u64;
            let fed = tokio::task::spawn_blocking(move || {
                let mut out = Vec::new();
                let fed = decoder.feed(&stored, &mut out);
                hasher.update(&out);
                let written = file.write_all(&out);
                (decoder, hasher, file, fed, written)
            })
            .await?;
            (decoder, hasher, file) = (fed.0, fed.1, fed.2);
            fed.4?;
            if let Err(e) = fed.3 {
                self.forget_cold(function, &digest, pack, &e).await?;
                return Ok(false);
            }
        }
        let found = hasher.finish();
        let why = match decoder.finish() {
            Err(e) => e.to_string(),
            Ok(()) if found != digest => format!("it is {found}"),
            Ok(()) => return Ok(true),
        };
        self.forget_cold(function, &digest, pack, &why).await?;
        Ok(false)
    }

    /// Write each blob to a new file at its path, or fail with
    /// [`reapi_client::Error::Missing`].
    pub(crate) async fn read_files(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, PathBuf)>,
    ) -> anyhow::Result<()> {
        let missing: Vec<Digest> = futures::stream::iter(blobs)
            .map(|(digest, path)| async move {
                let there = self.read_to(function, digest, path).await?;
                anyhow::Ok((!there).then_some(digest))
            })
            .buffer_unordered(READS)
            .try_filter_map(|missing| async move { Ok(missing) })
            .try_collect()
            .await?;
        if missing.is_empty() {
            Ok(())
        } else {
            Err(reapi_client::Error::Missing(missing).into())
        }
    }
}

impl reflink_cache::Fetch for Node {
    async fn fetch_to_files(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, PathBuf)>,
    ) -> anyhow::Result<()> {
        // Which never asks the hot store for them, as [`Node::find`] does.
        self.read_files(function, blobs).await
    }
}

/// Whether a read failed because the pack will never have the blob.
fn is_gone(kind: ErrorKind) -> bool {
    matches!(kind, ErrorKind::NotFound | ErrorKind::InvalidRange)
}

fn bounded(start: u64, end: u64) -> ByteRange {
    ByteRange::Bounded(start..end)
}

/// Read exactly `len` bytes of `file` at `offset`.
async fn read_at(file: Arc<std::fs::File>, offset: u64, len: usize) -> storage::Result<Bytes> {
    tokio::task::spawn_blocking(move || {
        let mut data = vec![0; len];
        file.read_exact_at(&mut data, offset)?;
        Ok(Bytes::from(data))
    })
    .await
    .map_err(|e| StoreError::Internal(e.to_string()))?
    .map_err(io_error)
}

/// The bytes of a blob of `size` bytes from `offset` on.
pub(crate) fn stream(found: Found, size: u64, offset: u64) -> BlobStream {
    match found {
        Found::Memory(data) => {
            let rest =
                data.slice(usize::try_from(offset).map_or(data.len(), |o| o.min(data.len()))..);
            futures::stream::iter((!rest.is_empty()).then_some(Ok(rest))).boxed()
        }
        Found::File(file) => {
            let file = Arc::new(file);
            futures::stream::try_unfold(offset, move |at| {
                let file = file.clone();
                async move {
                    if at >= size {
                        return Ok(None);
                    }
                    let len = (size - at).min(FILE_READ as u64);
                    let data = read_at(file, at, len as usize).await?;
                    Ok(Some((data, at + len)))
                }
            })
            .boxed()
        }
    }
}
