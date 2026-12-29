// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! One machine's share of the store: the files on its disk, the index of
//! where every blob is, and the packs of what has cooled.
//!
//! A [`Node`] keeps, in one directory:
//!
//! - `files/`, the hot store: a [`FileCache`] of whole blobs, each a file
//!   written once. Dirty files are the only copies of their blobs; clean
//!   ones are in a pack too, and may be evicted.
//! - `index/`, an [`Index`]: where each blob is, the results of actions,
//!   and the blobs of at most [`INLINE_MAX`](index::INLINE_MAX) bytes
//!   themselves.
//! - `cold/`, the packs: a [`DirTier`].
//! - `incoming/`, blobs being received, and `node-id`.
//!
//! # A blob's life
//!
//! A blob arrives as a stream, in memory, or as a file a worker made. A
//! small one goes into the index. A larger one becomes a dirty file (by a
//! rename, if it is a file here already), is made durable, and only then
//! registered in the index as being on this node: what the index says is
//! here, is. Once files have been dirty for a while ([`Options::cool`]), or
//! too many are, the [packer](pack) checks them against their digests,
//! writes them to a pack, records in the index that they are there, and
//! only then marks them clean. So at every step there is a durable copy,
//! and the index points at one; a crash between two steps leaves a file
//! that is packed again, or a pack nothing points into.
//!
//! The index is not synced at every change, so a crash can take back the
//! last moments of it. Files it no longer knows are registered again when
//! the node next opens; small blobs and action results are lost, as if
//! never stored, and clients that ask are told so.
//!
//! A worker on the same machine shares the files: it lays out inputs from
//! them by reflink, and its outputs are renamed into them
//! ([`reapi_exec::Blobs`]).

mod blobs;
mod pack;
mod read;
mod store;
mod take;

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use anyhow::{Context as _, Result};
use tokio::sync::{Notify, watch};

use cold_tier::{DirOptions, DirTier, Layout};
use index::{Blob, Held as Holding, Index, NewBlob, NodeId};
use reapi_cas::{Digest, DigestFn};
use reflink_cache::{FileCache, Held, RealFs};
use slatedb_utils::Backend;

/// How to open a [`Node`].
#[derive(Clone)]
pub struct Options {
    /// Most bytes of files to keep: clean ones are evicted to stay under
    /// it. A quarter of it may be dirty before uploads wait for the packer.
    pub hot_bytes: u64,
    /// How long a file stays dirty before it is packed, unless too many
    /// are.
    pub cool: Duration,
    /// How packs are built.
    pub packs: blob_pack::PackConfig,
    pub index: index::Options,
    /// What the store calls this node.
    pub name: String,
}

impl Options {
    pub fn new(hot_bytes: u64) -> Self {
        Options {
            hot_bytes,
            cool: Duration::from_secs(10 * 60),
            packs: blob_pack::PackConfig {
                // The packer hashes blobs itself, with functions blob-pack
                // does not know.
                verify_digests: false,
                ..Default::default()
            },
            index: index::Options::default(),
            name: "local".into(),
        }
    }
}

/// See the crate documentation.
pub struct Node {
    id: NodeId,
    files: Arc<FileCache>,
    index: Index,
    cold: DirTier,
    options: Options,
    incoming: PathBuf,
    next_incoming: AtomicU64,
    room: take::Waiting,
    arriving: take::Arriving,
    /// Wakes the packer before its time.
    pressure: Arc<Notify>,
    stopping: watch::Sender<bool>,
    packer: tokio::sync::Mutex<Option<tokio::task::JoinHandle<()>>>,
}

impl std::fmt::Debug for Node {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Node")
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

/// Blobs looked up at once while opening.
const RECONCILE_BATCH: usize = 1024;

impl Node {
    /// Open the node in `dir`, making a new, empty one if there is none.
    /// Nothing else may have it open.
    pub async fn open(dir: &Path, options: Options) -> Result<Arc<Self>> {
        let incoming = dir.join("incoming");
        let (id, files, cold) = {
            let (dir, incoming) = (dir.to_path_buf(), incoming.clone());
            let hot_bytes = options.hot_bytes;
            blocking(move || {
                std::fs::create_dir_all(&dir)
                    .with_context(|| format!("creating {}", dir.display()))?;
                // Whatever was being received is of no use now.
                match std::fs::remove_dir_all(&incoming) {
                    Err(e) if e.kind() != std::io::ErrorKind::NotFound => return Err(e.into()),
                    _ => std::fs::create_dir(&incoming)?,
                }
                let id = node_id(&dir.join("node-id"))?;
                let files = FileCache::open_with(
                    RealFs,
                    &dir.join("files"),
                    reflink_cache::Options::new(hot_bytes),
                )
                .context("opening the hot store")?;
                let cold = DirTier::open(dir.join("cold"), Layout::new("")?, DirOptions::default())
                    .context("opening the packs")?;
                Ok((id, Arc::new(files), cold))
            })
            .await?
        };
        // Nothing is being written, so what is unfinished never will be.
        cold.clean(Duration::ZERO).await?;

        let backend = Backend::LocalFs(dir.join("index"));
        let index = match Index::open(&backend, options.index.clone()).await {
            Err(index::Error::Missing(_)) => Index::create(&backend, options.index.clone()).await,
            opened => opened,
        }
        .context("opening the index")?;

        let node = Arc::new(Node {
            id,
            files,
            index,
            cold,
            incoming,
            next_incoming: AtomicU64::new(0),
            room: take::Waiting::default(),
            arriving: Default::default(),
            pressure: Arc::new(Notify::new()),
            stopping: watch::Sender::new(false),
            packer: Default::default(),
            options,
        });
        node.reconcile().await.context("checking the hot store")?;
        let packer = tokio::spawn(pack::run(Arc::downgrade(&node), node.stopping.subscribe()));
        *node.packer.lock().await = Some(packer);
        Ok(node)
    }

    /// The hot store, for a worker on this machine to share.
    pub fn files(&self) -> &Arc<FileCache> {
        &self.files
    }

    /// Make the index and the hot store agree, after whatever a crash took
    /// from either.
    async fn reconcile(&self) -> Result<()> {
        self.index
            .see_node(self.id, self.options.name.clone())
            .await?;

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
        let unvouched = self.files.join(&self.index.store_id().to_string()).await?;
        for batch in unvouched.chunks(RECONCILE_BATCH) {
            let known = self.index.locate(&keys(batch)).await?;
            for (&(function, digest), blob) in batch.iter().zip(known) {
                if matches!(blob, Some(Blob::Inline(_) | Blob::Cold { .. })) {
                    self.files.vouch(function, &[digest]).await?;
                }
            }
        }

        let (mut registered, mut settled) = (0, 0);
        for batch in self.files.dirty_files().chunks(RECONCILE_BATCH) {
            let known = self.index.locate(&keys(batch)).await?;
            let mut register = Vec::new();
            for (&(function, digest), blob) in batch.iter().zip(known) {
                match blob {
                    Some(Blob::Pending(node)) if node == self.id => {}
                    // The packer finds those the index has durably.
                    Some(Blob::Inline(_) | Blob::Cold { .. }) => settled += 1,
                    _ => register.push(NewBlob {
                        digest: key(function, &digest),
                        held: Holding::OnNode,
                    }),
                }
            }
            registered += register.len();
            self.index.register(self.id, register, None).await?;
        }

        let lost: Vec<_> = self
            .index
            .pending_on(&self.id)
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
            self.index.disown(self.id, lost).await?;
        }
        if registered + settled > 0 {
            tracing::info!(registered, settled, "found files the index did not expect");
        }
        Ok(())
    }

    /// Finish what is under way, and make everything durable. Files not
    /// packed yet stay dirty until the node is opened again.
    pub async fn close(&self) -> storage::Result<()> {
        self.stopping.send_replace(true);
        if let Some(packer) = self.packer.lock().await.take() {
            let _ = packer.await;
        }
        self.files.close().await.map_err(store::io_error)?;
        self.index.close().await.map_err(store::index_error)
    }

    /// Whether `node`'s files can be read from here.
    fn is_live(&self) -> impl Fn(&NodeId) -> bool {
        let me = self.id;
        move |node| *node == me
    }

    /// A path of its own for a file being received, removed when dropped.
    fn incoming(&self) -> Incoming {
        let n = self.next_incoming.fetch_add(1, Ordering::Relaxed);
        Incoming(self.incoming.join(n.to_string()))
    }
}

/// A file that is removed when this is dropped, unless moved by then.
struct Incoming(PathBuf);

impl Drop for Incoming {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.0);
    }
}

/// The ID in the file at `path`, made up the first time.
fn node_id(path: &Path) -> Result<NodeId> {
    match std::fs::read_to_string(path) {
        Ok(hex) => {
            let mut id = [0; 32];
            hex::decode_to_slice(hex.trim(), &mut id)
                .with_context(|| format!("{} is not a node ID", path.display()))?;
            Ok(NodeId(id))
        }
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            let id = NodeId(rand::random());
            let partial = path.with_extension("partial");
            std::fs::write(&partial, format!("{id}\n"))?;
            std::fs::File::open(&partial)?.sync_all()?;
            std::fs::rename(&partial, path)?;
            Ok(id)
        }
        Err(e) => Err(e).with_context(|| format!("reading {}", path.display())),
    }
}

/// Run blocking `work` off the async threads.
async fn blocking<T: Send + 'static>(
    work: impl FnOnce() -> Result<T> + Send + 'static,
) -> Result<T> {
    tokio::task::spawn_blocking(work).await?
}

/// What the index and packs call a blob.
fn key(function: DigestFn, digest: &Digest) -> blob_pack::Digest {
    blob_pack::Digest::new(code(function), digest.hash, digest.size)
}

fn code(function: DigestFn) -> blob_pack::DigestFunction {
    blob_pack::DigestFunction::from_reapi(function.to_proto_i32())
        .expect("every function has a small code")
}

fn keys(blobs: &[(DigestFn, Digest)]) -> Vec<blob_pack::Digest> {
    blobs.iter().map(|(f, digest)| key(*f, digest)).collect()
}

/// The inverse of [`key`], for keys made by it.
fn unkey(key: &blob_pack::Digest) -> (DigestFn, Digest) {
    let function = DigestFn::from_proto_i32(i32::from(key.function.code()))
        .expect("only functions gonzo knows are stored");
    (function, Digest::new(key.hash, key.size))
}

#[cfg(test)]
mod test_node;
