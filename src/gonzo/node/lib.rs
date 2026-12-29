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
mod catalog;
mod hot;
mod leader;
mod member;
mod pack;
mod read;
mod remote;
mod store;
mod take;
mod wire;

pub use leader::LeaderService;
pub use member::{Attending, Member, MemberOptions};

use std::path::Path;
use std::sync::{Arc, OnceLock};
use std::time::Duration;

use anyhow::{Context as _, Result};
use async_trait::async_trait;

use cold_tier::{DirOptions, DirTier, Layout};
use index::{Index, NodeId};
use reapi_cas::{Digest, DigestFn};
use reflink_cache::FileCache;
use slatedb_utils::Backend;

use catalog::Local;
use hot::{Hot, Opened, Policy};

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

/// The other machines a node can read blobs from.
#[async_trait]
pub trait Peers: Send + Sync {
    /// Whether the node is there now.
    fn is_live(&self, node: &NodeId) -> bool;

    /// Write a blob that `node` has to a new file at `path`, checked.
    /// Returns whether it had it; if not, there is no file.
    async fn read(
        &self,
        node: &NodeId,
        function: DigestFn,
        digest: &Digest,
        path: &Path,
    ) -> Result<bool>;
}

/// See the crate documentation.
pub struct Node {
    hot: Arc<Hot>,
    local: Arc<Local>,
}

impl std::fmt::Debug for Node {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Node")
            .field("id", &self.hot.id)
            .finish_non_exhaustive()
    }
}

impl Node {
    /// Open the node in `dir`, making a new, empty one if there is none.
    /// Nothing else may have it open.
    pub async fn open(dir: &Path, options: Options) -> Result<Arc<Self>> {
        let policy = Policy {
            hot_bytes: options.hot_bytes,
            cool: options.cool,
            packs: options.packs,
            packs_at_once: 4,
        };
        let (id, opened, cold) = {
            let dir = dir.to_path_buf();
            let hot_bytes = policy.hot_bytes;
            blocking(move || {
                let opened = Opened::new(&dir, hot_bytes)?;
                let id = node_id(&dir.join("node-id"))?;
                let cold = DirTier::open(dir.join("cold"), Layout::new("")?, DirOptions::default())
                    .context("opening the packs")?;
                Ok((id, opened, cold))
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

        index.see_node(id, options.name).await?;
        let store = index.store_id().to_string();
        let local = Arc::new(Local {
            id,
            index,
            cold: Arc::new(cold),
            peers: OnceLock::new(),
        });
        let hot = Hot::new(id, opened, policy, Box::new(local.clone()));
        hot.reconcile(&store)
            .await
            .context("checking the hot store")?;
        hot.start_packing().await;
        Ok(Arc::new(Node { hot, local }))
    }

    pub fn id(&self) -> NodeId {
        self.hot.id
    }

    /// Read from `peers` what only they have, from now on. Set once.
    pub fn set_peers(&self, peers: Arc<dyn Peers>) {
        if self.local.peers.set(peers).is_err() {
            tracing::error!("a node's peers were set twice");
        }
    }

    /// The hot store, for a worker on this machine to share.
    pub fn files(&self) -> &Arc<FileCache> {
        &self.hot.files
    }

    /// Finish what is under way, and make everything durable. Files not
    /// packed yet stay dirty until the node is opened again.
    pub async fn close(&self) -> storage::Result<()> {
        self.hot.close().await?;
        self.local.index.close().await.map_err(store::index_error)
    }

    /// Whether `node`'s files can be read from here.
    fn is_live(&self) -> impl Fn(&NodeId) -> bool {
        |node| *node == self.hot.id || self.hot.catalog.is_live(node)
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
mod test_member;
#[cfg(test)]
mod test_node;
