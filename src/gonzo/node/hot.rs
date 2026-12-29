// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The files on one machine's disk, and what is done with them wherever
//! the index is: taking blobs in ([`take`](crate::take)), and packing them
//! once they cool ([`pack`](crate::pack)).

use std::fs::File;
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use anyhow::{Context as _, Result};
use tokio::sync::{Notify, watch};

use index::{Blob, Held as Holding, NewBlob, NodeId};
use reapi_cas::{Digest, DigestFn};
use reflink_cache::{FileCache, Held, RealFs};

use crate::catalog::Catalog;
use crate::{key, keys, pack, store, take, unkey};

/// Blobs looked up at once while opening.
const RECONCILE_BATCH: usize = 1024;

/// How a [`Hot`] store treats its files.
#[derive(Clone)]
pub(crate) struct Policy {
    pub hot_bytes: u64,
    pub cool: Duration,
    pub packs: blob_pack::PackConfig,
    /// Packs being written at once.
    pub packs_at_once: usize,
}

/// See the module documentation.
pub(crate) struct Hot {
    pub id: NodeId,
    pub files: Arc<FileCache>,
    pub catalog: Box<dyn Catalog>,
    pub policy: Policy,
    incoming: PathBuf,
    next_incoming: AtomicU64,
    pub room: take::Waiting,
    pub arriving: take::Arriving,
    /// Wakes the packer before its time.
    pub pressure: Arc<Notify>,
    stopping: watch::Sender<bool>,
    packer: tokio::sync::Mutex<Option<tokio::task::JoinHandle<()>>>,
}

/// The directories of a hot store, before it has a catalog.
pub(crate) struct Opened {
    files: Arc<FileCache>,
    incoming: PathBuf,
}

impl Opened {
    /// Open the hot store in `dir`, which nothing else may have open.
    /// Blocks.
    pub fn new(dir: &Path, hot_bytes: u64) -> Result<Self> {
        std::fs::create_dir_all(dir).with_context(|| format!("creating {}", dir.display()))?;
        let incoming = dir.join("incoming");
        // Whatever was being received is of no use now.
        match std::fs::remove_dir_all(&incoming) {
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
            _ => std::fs::create_dir(&incoming)?,
        }
        let options = reflink_cache::Options::new(hot_bytes);
        let files = FileCache::open_with(RealFs, &dir.join("files"), options)
            .context("opening the hot store")?;
        Ok(Opened {
            files: Arc::new(files),
            incoming,
        })
    }
}

impl Hot {
    pub fn new(id: NodeId, opened: Opened, policy: Policy, catalog: Box<dyn Catalog>) -> Arc<Self> {
        Arc::new(Hot {
            id,
            files: opened.files,
            catalog,
            policy,
            incoming: opened.incoming,
            next_incoming: AtomicU64::new(0),
            room: take::Waiting::default(),
            arriving: Default::default(),
            pressure: Arc::new(Notify::new()),
            stopping: watch::Sender::new(false),
            packer: Default::default(),
        })
    }

    /// Start packing files as they cool.
    pub async fn start_packing(self: &Arc<Self>) {
        let run = pack::run(Arc::downgrade(self), self.stopping.subscribe());
        *self.packer.lock().await = Some(tokio::spawn(run));
    }

    /// Make the index and the hot store agree, after whatever a crash took
    /// from either.
    ///
    /// `store` is which store the catalog is of.
    pub async fn reconcile(&self, store: &str) -> Result<()> {
        let recovery = self.files.recovery();
        // An empty hot store says the same of itself.
        if recovery.rehashed > 0 || !recovery.dropped.is_empty() {
            tracing::warn!(
                rehashed = recovery.rehashed,
                damaged = recovery.dropped.len(),
                "the node was not closed; checked the files it left"
            );
        }

        // Clean files from before the index was made are only a cache.
        let unvouched = self.files.join(store).await?;
        for batch in unvouched.chunks(RECONCILE_BATCH) {
            let known = self.catalog.locate(&keys(batch)).await?;
            for (&(function, digest), blob) in batch.iter().zip(known) {
                if matches!(blob, Some(Blob::Inline(_) | Blob::Cold { .. })) {
                    self.files.vouch(function, &[digest]).await?;
                }
            }
        }

        let (mut registered, mut settled) = (0, 0);
        for batch in self.files.dirty_files().chunks(RECONCILE_BATCH) {
            let known = self.catalog.locate(&keys(batch)).await?;
            let mut register = Vec::new();
            for (&(function, digest), blob) in batch.iter().zip(known) {
                match blob {
                    Some(Blob::Pending(node)) if node == self.id => {}
                    // Somebody made it again while this node was away. To
                    // take it over would lose it when this node next leaves;
                    // the packer deals with the copy here.
                    Some(Blob::Pending(node)) if self.catalog.is_live(&node) => {}
                    // The packer finds those the index has durably.
                    Some(Blob::Inline(_) | Blob::Cold { .. }) => settled += 1,
                    _ => register.push(NewBlob {
                        digest: key(function, &digest),
                        held: Holding::OnNode,
                    }),
                }
            }
            registered += register.len();
            if !register.is_empty() {
                self.catalog.register(register).await?;
            }
        }

        let lost: Vec<_> = self
            .catalog
            .pending()
            .await?
            .into_iter()
            .filter(|digest| {
                let (function, digest) = unkey(digest);
                self.files.has(function, &digest) != Some(Held::Dirty)
            })
            .collect();
        if !lost.is_empty() {
            tracing::warn!(
                blobs = lost.len(),
                "blobs were lost, and have to be made again"
            );
            self.catalog.disown(lost).await?;
        }
        if registered + settled > 0 {
            tracing::info!(registered, settled, "found files the index did not expect");
        }
        Ok(())
    }

    /// The blob's file, if it is here.
    pub fn open(&self, function: DigestFn, digest: &Digest) -> std::io::Result<Option<File>> {
        match self.files.open_file(function, digest) {
            Ok(file) => Ok(Some(file)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
            Err(e) => Err(e),
        }
    }

    /// Those of `digests` that cannot be read now, from here or elsewhere.
    pub async fn find_missing(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> Result<Vec<Digest>> {
        let names: Vec<_> = digests.iter().map(|digest| key(function, digest)).collect();
        let found = self.catalog.locate(&names).await?;
        Ok(digests
            .iter()
            .zip(found)
            .filter(|(digest, blob)| {
                digest.size > 0 && !self.readable(function, digest, blob.as_ref())
            })
            .map(|(digest, _)| *digest)
            .collect())
    }

    /// Finish what is under way, and make everything durable. Files not
    /// packed yet stay dirty until the store is opened again.
    pub async fn close(&self) -> storage::Result<()> {
        self.stopping.send_replace(true);
        if let Some(packer) = self.packer.lock().await.take() {
            let _ = packer.await;
        }
        self.files.close().await.map_err(store::io_error)
    }

    /// A path of its own for a file being received, removed when dropped.
    pub fn incoming(&self) -> Incoming {
        let n = self.next_incoming.fetch_add(1, Ordering::Relaxed);
        Incoming(self.incoming.join(n.to_string()))
    }
}

/// A file that is removed when this is dropped, unless moved by then.
pub(crate) struct Incoming(pub PathBuf);

impl Drop for Incoming {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}
