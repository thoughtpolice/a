// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What a machine's hot store needs of whoever keeps the index: the index
//! and the packs themselves, on the leader's machine ([`Local`]), or the
//! leader, asked over the network.

use std::sync::{Arc, OnceLock};

use anyhow::Result;
use async_trait::async_trait;
use bytes::Bytes;

use blob_pack::{Entry, PackId};
use cold_tier::{ColdTier as _, DirTier, PartTag};
use index::{Blob, Index, NewBlob, NodeId};

use crate::Peers;
use crate::store::{cold_error, index_error};

/// The index, as one node sees it.
#[async_trait]
pub(crate) trait Catalog: Send + Sync {
    /// Fails if a blob registered now would be refused.
    fn ready(&self) -> storage::Result<()>;

    /// Whether the index can be asked at all now.
    fn connected(&self) -> bool {
        true
    }

    /// Whether another node's files can be read now.
    fn is_live(&self, node: &NodeId) -> bool;

    /// Where each blob is. Extends their lives.
    async fn locate(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<Option<Blob>>>;

    /// Record blobs this node has.
    async fn register(&self, blobs: Vec<NewBlob>) -> storage::Result<()>;

    /// Record that this node does not have these blobs after all.
    async fn disown(&self, blobs: Vec<blob_pack::Digest>) -> storage::Result<()>;

    /// Every blob that only this node is thought to have.
    async fn pending(&self) -> storage::Result<Vec<blob_pack::Digest>>;

    /// Whether each blob is durably somewhere besides on nodes.
    async fn settled(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<bool>>;

    /// An ID for a pack this node is about to write.
    async fn allocate_pack(&self) -> storage::Result<PackId>;

    /// Store a whole pack of these entries, and record what is in it.
    /// Durable once this returns.
    async fn store_pack(&self, pack: PackId, bytes: Bytes, entries: Vec<Entry>) -> Result<()>;

    /// Store a pack a part at a time.
    async fn begin_pack(&self, pack: PackId) -> Result<Box<dyn PackUpload>>;
}

/// A pack being stored. It is abandoned by [`abandon`](Self::abandon).
#[async_trait]
pub(crate) trait PackUpload: Send {
    /// The next part, as [`blob_pack::StreamWriter`] cuts them.
    async fn part(&mut self, bytes: Bytes) -> Result<()>;

    /// Finish the pack, `len` bytes long, and record what is in it.
    /// Durable once this returns.
    async fn finish(&mut self, len: u64, entries: Vec<Entry>) -> Result<()>;

    async fn abandon(&mut self);
}

/// The index and the packs, on this machine.
pub(crate) struct Local {
    pub id: NodeId,
    pub index: Index,
    pub cold: Arc<DirTier>,
    /// Set once this node can reach others.
    pub peers: OnceLock<Arc<dyn Peers>>,
}

#[async_trait]
impl Catalog for Arc<Local> {
    fn ready(&self) -> storage::Result<()> {
        self.index.ready().map_err(index_error)
    }

    fn is_live(&self, node: &NodeId) -> bool {
        self.peers.get().is_some_and(|peers| peers.is_live(node))
    }

    async fn locate(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<Option<Blob>>> {
        self.index.locate(blobs).await.map_err(index_error)
    }

    async fn register(&self, blobs: Vec<NewBlob>) -> storage::Result<()> {
        let registered = self.index.register(self.id, blobs, None).await;
        registered.map(drop).map_err(index_error)
    }

    async fn disown(&self, blobs: Vec<blob_pack::Digest>) -> storage::Result<()> {
        let disowned = self.index.disown(self.id, blobs).await;
        disowned.map(drop).map_err(index_error)
    }

    async fn pending(&self) -> storage::Result<Vec<blob_pack::Digest>> {
        self.index.pending_on(&self.id).await.map_err(index_error)
    }

    async fn settled(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<bool>> {
        self.index.settled(blobs).await.map_err(index_error)
    }

    async fn allocate_pack(&self) -> storage::Result<PackId> {
        self.index.allocate_pack(self.id).await.map_err(index_error)
    }

    async fn store_pack(&self, pack: PackId, bytes: Bytes, entries: Vec<Entry>) -> Result<()> {
        let len = bytes.len() as u64;
        self.cold.put(pack, bytes).await?;
        self.index.commit_pack(pack, len, entries).await?;
        Ok(())
    }

    async fn begin_pack(&self, pack: PackId) -> Result<Box<dyn PackUpload>> {
        let upload = self.cold.create_upload(pack).await.map_err(cold_error)?;
        Ok(Box::new(LocalUpload {
            local: self.clone(),
            upload,
            tags: Vec::new(),
        }))
    }
}

struct LocalUpload {
    local: Arc<Local>,
    upload: cold_tier::Upload,
    tags: Vec<PartTag>,
}

#[async_trait]
impl PackUpload for LocalUpload {
    async fn part(&mut self, bytes: Bytes) -> Result<()> {
        let number = self.tags.len() as u32 + 1;
        let cold = &self.local.cold;
        self.tags
            .push(cold.upload_part(&self.upload, number, bytes).await?);
        Ok(())
    }

    async fn finish(&mut self, len: u64, entries: Vec<Entry>) -> Result<()> {
        let cold = &self.local.cold;
        cold.complete_upload(&self.upload, &self.tags, len).await?;
        self.local
            .index
            .commit_pack(self.upload.pack, len, entries)
            .await?;
        Ok(())
    }

    async fn abandon(&mut self) {
        if let Err(e) = self.local.cold.abort_upload(&self.upload).await {
            tracing::warn!(pack = %self.upload.pack, "abandoning a pack failed: {e}");
        }
    }
}
