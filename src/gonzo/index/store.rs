// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The index, as the rest of gonzo sees it.

use std::sync::Arc;
use std::time::Duration;

use blob_pack::{Digest, DigestFunction, Entry, PackId};
use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};
use slatedb::CloseReason;
use slatedb::config::ReadOptions;
use slatedb_utils::segments::{FirstByteSegments, flush_cache_policy};
use slatedb_utils::{Backend, DurableDb, OpenOptions, durable_reads, now_millis};

use crate::error::{Error, Result};
use crate::record::{
    ActionRecord, Blob, INLINE_MAX, KINDS, NODE, NodeId, PACK, PackState, StoreId, action_key,
    blob_key, decode_format, decode_node, encode_format, format_key, note_key, pack_key,
    parse_node_key, parse_pack_key, parse_pending, pending_prefix,
};
use crate::view::{Held, NewAction, NewBlob, Op, Row};
use crate::writer::{Applied, READS, Writer, read};

/// Where the database is in its backend.
const PATH: &str = "index";

/// Blobs forgotten at once when a node is given up on.
const FORGET_BATCH: usize = 4096;

/// Tells the time, in ms since the epoch.
pub type Clock = Arc<dyn Fn() -> i64 + Send + Sync>;

/// How to open an [`Index`].
#[derive(Clone)]
pub struct Options {
    /// How long a blob or an action is kept after it was last used.
    pub retention: Duration,
    /// How to open the database. Its segments, its cache policy and its
    /// TTL are the index's own, and what is set here for them is ignored.
    pub database: OpenOptions,
    pub clock: Clock,
}

impl Default for Options {
    fn default() -> Self {
        Options {
            retention: Duration::from_secs(30 * 24 * 60 * 60),
            database: OpenOptions::default(),
            clock: Arc::new(now_millis),
        }
    }
}

/// Which nodes can be reached now, so that what only they have can be read.
pub trait Liveness {
    fn is_live(&self, node: &NodeId) -> bool;
}

impl<F: Fn(&NodeId) -> bool> Liveness for F {
    fn is_live(&self, node: &NodeId) -> bool {
        self(node)
    }
}

/// An action's result, every blob of which can be read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Action {
    /// The encoded `ActionResult`, as it was registered.
    pub result: Bytes,
    /// The node that ran the action, and when, in ms since the epoch.
    pub node: NodeId,
    pub at: i64,
}

/// A node the store has known.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NodeRecord {
    pub id: NodeId,
    pub name: String,
    /// In ms since the epoch.
    pub seen: i64,
}

/// See the crate's documentation.
pub struct Index {
    db: Arc<DurableDb>,
    writer: Writer,
    task: tokio::sync::Mutex<Option<tokio::task::JoinHandle<()>>>,
    clock: Clock,
    retention: i64,
    id: StoreId,
}

impl std::fmt::Debug for Index {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Index")
            .field("id", &self.id)
            .finish_non_exhaustive()
    }
}

/// Whether there is a database in `backend`. Asked first, because SlateDB
/// makes one wherever it is opened, and opening one that a leader has open
/// stops the leader.
async fn exists(backend: &Backend) -> Result<bool> {
    let manifests = slatedb::object_store::path::Path::from(format!("{PATH}/manifest"));
    let found = backend
        .object_store()?
        .list(Some(&manifests))
        .next()
        .await
        .transpose()
        .map_err(|e| slatedb::Error::unavailable(format!("looking for an index: {e}")))?;
    Ok(found.is_some())
}

async fn open_db(backend: &Backend, options: &Options) -> Result<DurableDb> {
    let database = OpenOptions {
        default_ttl: None,
        segment_extractor: Some(Arc::new(FirstByteSegments::new(
            "gonzo-index.record-kind.v1",
        ))),
        block_cache_policy: Some(flush_cache_policy(&KINDS)),
        ..options.database.clone()
    };
    Ok(slatedb_utils::open(PATH, backend, database).await?)
}

impl Index {
    /// Make a new, empty index in `backend`, which must not have one.
    pub async fn create(backend: &Backend, options: Options) -> Result<Self> {
        if exists(backend).await? {
            return Err(Error::Exists(format!("{backend:?}")));
        }
        let db = open_db(backend, &options).await?;
        let id = StoreId(rand::random());
        // Flushed by hand, in case the database does not flush by itself.
        let write = db.db().put(format_key(), encode_format(&id)).await?;
        db.db().flush().await?;
        write.await_durable().await?;
        Ok(Self::start(db, id, options))
    }

    /// Open the index in `backend`, which must have one. Another process
    /// that has it open can write to it no more, and its
    /// [`failed`](Self::failed) resolves.
    pub async fn open(backend: &Backend, options: Options) -> Result<Self> {
        if !exists(backend).await? {
            return Err(Error::Missing(format!("{backend:?}")));
        }
        let db = open_db(backend, &options).await?;
        let id = match db.db().get(format_key()).await? {
            Some(value) => decode_format(&value).map_err(Error::Format),
            None => Err(Error::Format("no format record".into())),
        };
        match id {
            Ok(id) => Ok(Self::start(db, id, options)),
            Err(e) => {
                let _ = db.close().await;
                Err(e)
            }
        }
    }

    fn start(db: DurableDb, id: StoreId, options: Options) -> Self {
        let db = Arc::new(db);
        let retention = i64::try_from(options.retention.as_millis()).unwrap_or(i64::MAX);
        let (writer, task) = Writer::spawn(db.clone(), options.clock.clone(), retention);
        Index {
            db,
            writer,
            task: tokio::sync::Mutex::new(Some(task)),
            clock: options.clock,
            retention,
            id,
        }
    }

    pub fn store_id(&self) -> StoreId {
        self.id
    }

    /// Resolves once the database has stopped by itself, with the reason:
    /// another process opened it, or a background task failed. Every
    /// operation fails from then on.
    pub async fn failed(&self) -> CloseReason {
        self.db.failed().await
    }

    /// Finish the changes under way, refuse any more, and make everything
    /// durable.
    pub async fn close(&self) -> Result<()> {
        self.writer.close();
        if let Some(task) = self.task.lock().await.take() {
            let _ = task.await;
            self.db.close().await?;
        }
        Ok(())
    }

    pub(crate) async fn submit(&self, op: Op) -> Result<Applied> {
        self.writer.submit(op).await
    }

    async fn rows(&self, keys: Vec<Bytes>, options: &ReadOptions) -> Result<Vec<Option<Row>>> {
        let now = (self.clock)();
        futures::stream::iter(keys)
            .map(|key| async move { read(&self.db, &key, options, now).await })
            .buffered(READS)
            .try_collect()
            .await
    }

    /// Where each blob is, and the keys of the records past half-life.
    async fn blobs(&self, digests: &[Digest]) -> Result<(Vec<Option<Blob>>, Vec<Bytes>)> {
        let keys = digests.iter().map(blob_key).collect();
        let rows = self.rows(keys, &ReadOptions::default()).await?;
        let now = (self.clock)();
        let mut aging = Vec::new();
        let blobs = digests
            .iter()
            .zip(rows)
            .map(|(digest, row)| {
                let row = row?;
                let record = row.blob().filter(|record| record.size == digest.size)?;
                if row.past_half_life(now, self.retention) {
                    aging.push(blob_key(digest));
                }
                Some(record.blob)
            })
            .collect();
        Ok((blobs, aging))
    }

    async fn touch(&self, keys: Vec<Bytes>) -> Result<()> {
        if !keys.is_empty() {
            self.submit(Op::Touch { keys }).await?;
        }
        Ok(())
    }

    // Blobs and actions.

    /// Record blobs that `node` has, and an action it ran that needs some
    /// of them, all at once. Returns once applied, and says whether the
    /// action was stored: it is not if a blob it needs is unknown.
    ///
    /// A blob already inline or cold stays so. The node's copy of one that
    /// was not is now the one everybody else reads.
    pub async fn register(
        &self,
        node: NodeId,
        blobs: Vec<NewBlob>,
        action: Option<NewAction>,
    ) -> Result<bool> {
        for blob in &blobs {
            if let Held::Inline(data) = &blob.held
                && (data.len() as u64 != blob.digest.size || data.len() > INLINE_MAX)
            {
                return Err(Error::Invalid(format!(
                    "{} bytes cannot be kept inline as {:?}",
                    data.len(),
                    blob.digest
                )));
            }
        }
        if let Some(action) = &action
            && u32::try_from(action.needs.len()).is_err()
        {
            return Err(Error::Invalid("an action needs too many blobs".into()));
        }
        // The rest of the writes make room, or are too few to matter.
        let _admitted = self.db.admit()?;
        let op = Op::Register {
            node,
            blobs,
            action,
        };
        Ok(self.submit(op).await?.outcome.action_stored)
    }

    /// Where each blob is, in the order asked, or `None` if it is unknown.
    /// Extends their lives. One that is [`Pending`](Blob::Pending) can be
    /// read only while its node is live.
    pub async fn locate(&self, digests: &[Digest]) -> Result<Vec<Option<Blob>>> {
        let (blobs, aging) = self.blobs(digests).await?;
        self.touch(aging).await?;
        Ok(blobs)
    }

    /// Like [`locate`](Self::locate), for callers that know only a blob's
    /// function and hash: its whole digest, and where it is.
    pub async fn find(
        &self,
        names: &[(DigestFunction, [u8; 32])],
    ) -> Result<Vec<Option<(Digest, Blob)>>> {
        // A record's key leaves out the size, which the record has.
        let names: Vec<_> = names
            .iter()
            .map(|&(f, hash)| Digest::new(f, hash, 0))
            .collect();
        let keys = names.iter().map(blob_key).collect();
        let rows = self.rows(keys, &ReadOptions::default()).await?;
        let now = (self.clock)();
        let mut aging = Vec::new();
        let found = names
            .iter()
            .zip(rows)
            .map(|(digest, row): (_, Option<Row>)| {
                let row = row?;
                let record = row.blob()?;
                if row.past_half_life(now, self.retention) {
                    aging.push(blob_key(digest));
                }
                let size = record.size;
                Some((Digest { size, ..*digest }, record.blob))
            })
            .collect();
        self.touch(aging).await?;
        Ok(found)
    }

    /// Whether a change would be taken on now, or refused because the disk
    /// is nearly full or writes are behind: for a caller to ask before it
    /// writes a blob it will then register.
    pub fn ready(&self) -> Result<()> {
        self.db.admit()?;
        Ok(())
    }

    /// Those of `digests` that cannot be read now. Extends the lives of the
    /// rest, since whoever asks is about to rely on them.
    pub async fn find_missing(
        &self,
        digests: &[Digest],
        live: &impl Liveness,
    ) -> Result<Vec<Digest>> {
        let blobs = self.locate(digests).await?;
        Ok(digests
            .iter()
            .zip(blobs)
            .filter(|(_, blob)| !readable(blob.as_ref(), live))
            .map(|(digest, _)| *digest)
            .collect())
    }

    /// The action's result, if every blob it needs can be read now, whose
    /// lives this then extends with its own: a client that is told of a
    /// result may not ask for its outputs until much later.
    pub async fn action(&self, digest: &Digest, live: &impl Liveness) -> Result<Option<Action>> {
        let key = action_key(digest);
        let mut rows = self
            .rows(vec![key.clone()], &ReadOptions::default())
            .await?;
        let Some(row) = rows.pop().flatten() else {
            return Ok(None);
        };
        let Some(record) = ActionRecord::decode(&row.value) else {
            tracing::error!("the record of action {digest:?} does not decode");
            return Ok(None);
        };
        let (blobs, mut aging) = self.blobs(&record.needs).await?;
        if !blobs.iter().all(|blob| readable(blob.as_ref(), live)) {
            return Ok(None);
        }
        if row.past_half_life((self.clock)(), self.retention) {
            aging.push(key);
        }
        self.touch(aging).await?;
        Ok(Some(Action {
            result: record.result,
            node: record.node,
            at: record.at,
        }))
    }

    /// Whether each blob is, durably, inline or cold, so that no node's
    /// copy of it is needed. What a node asks before it packs a dirty file
    /// another node may have packed already.
    pub async fn settled(&self, digests: &[Digest]) -> Result<Vec<bool>> {
        let keys = digests.iter().map(blob_key).collect();
        let rows = self.rows(keys, &durable_reads()).await?;
        Ok(digests
            .iter()
            .zip(rows)
            .map(|(digest, row)| {
                row.and_then(|row| row.blob()).is_some_and(|record| {
                    record.size == digest.size && !matches!(record.blob, Blob::Pending(_))
                })
            })
            .collect())
    }

    // Packs.

    /// Choose an ID for a pack `node` is about to write.
    pub async fn allocate_pack(&self, node: NodeId) -> Result<PackId> {
        let now = u64::try_from((self.clock)()).unwrap_or(0);
        let pack = PackId::new(now, rand::random())
            .map_err(|e| Error::Invalid(format!("the clock is wrong: {e}")))?;
        self.submit(Op::AllocatePack { pack, node }).await?;
        Ok(pack)
    }

    /// Record that `pack`, `bytes` long, is in the cold tier, and that
    /// the blobs in it can be read there. Returns once durable, with how
    /// many now are; those that were cold or inline before stay as they
    /// were. Committing a pack again changes nothing.
    pub async fn commit_pack(
        &self,
        pack: PackId,
        bytes: u64,
        entries: Vec<Entry>,
    ) -> Result<usize> {
        let op = Op::CommitPack {
            pack,
            bytes,
            entries,
        };
        Ok(self.submit(op).await?.durable().await?.moved)
    }

    /// Like [`commit_pack`](Self::commit_pack), for a pack of blobs copied
    /// out of `from`: only records that still point there move, and moving
    /// does not extend their lives.
    pub async fn relocate(
        &self,
        from: PackId,
        to: PackId,
        bytes: u64,
        entries: Vec<Entry>,
    ) -> Result<usize> {
        if from == to {
            return Err(Error::Invalid(format!("pack {to} cannot replace itself")));
        }
        let op = Op::Relocate {
            from,
            to,
            bytes,
            entries,
        };
        Ok(self.submit(op).await?.durable().await?.moved)
    }

    /// Retire a pack nothing is read from any more. `holds` is every blob
    /// in it, by its footer; if a live record points into the pack still,
    /// this fails. Returns once durable.
    pub async fn retire_pack(&self, pack: PackId, holds: Vec<Digest>) -> Result<()> {
        let op = Op::RetirePack { pack, holds };
        self.submit(op).await?.durable().await?;
        Ok(())
    }

    /// Forget a retired pack, once it is gone from the cold tier.
    pub async fn forget_pack(&self, pack: PackId) -> Result<()> {
        self.submit(Op::ForgetPack { pack }).await?;
        Ok(())
    }

    /// Forget blobs whose copies in `pack` turned out to be damaged or
    /// gone, so that they are made again. Returns how many there were.
    pub async fn drop_cold(&self, pack: PackId, digests: Vec<Digest>) -> Result<usize> {
        let op = Op::DropCold { pack, digests };
        Ok(self.submit(op).await?.outcome.moved)
    }

    /// How far `pack` has got, or `None` if it is unknown.
    pub async fn pack(&self, pack: PackId) -> Result<Option<PackState>> {
        let mut rows = self
            .rows(vec![pack_key(pack)], &ReadOptions::default())
            .await?;
        Ok(rows
            .pop()
            .flatten()
            .and_then(|row| PackState::decode(&row.value)))
    }

    /// Every pack allocated before `before`, in ms since the epoch, oldest
    /// first.
    pub async fn packs(&self, before: i64) -> Result<Vec<(PackId, PackState)>> {
        let before = u64::try_from(before).unwrap_or(0);
        let mut packs = Vec::new();
        let mut found = self.db.db().scan_prefix([PACK], ..).await?;
        while let Some(kv) = found.next().await? {
            let Some(pack) = parse_pack_key(&kv.key) else {
                continue;
            };
            if pack.timestamp_ms() >= before {
                break;
            }
            match PackState::decode(&kv.value) {
                Some(state) => packs.push((pack, state)),
                None => tracing::error!(%pack, "a pack's record does not decode"),
            }
        }
        Ok(packs)
    }

    // Nodes.

    /// Note that a node is here now.
    pub async fn see_node(&self, node: NodeId, name: impl Into<String>) -> Result<()> {
        let name = name.into();
        self.submit(Op::SeeNode { node, name }).await?;
        Ok(())
    }

    /// Every node the store has known, and not forgotten.
    pub async fn nodes(&self) -> Result<Vec<NodeRecord>> {
        let mut nodes = Vec::new();
        let mut found = self.db.db().scan_prefix([NODE], ..).await?;
        while let Some(kv) = found.next().await? {
            if let (Some(id), Some((name, seen))) =
                (parse_node_key(&kv.key), decode_node(&kv.value))
            {
                nodes.push(NodeRecord { id, name, seen });
            }
        }
        Ok(nodes)
    }

    /// The blobs that only `node` is known to have.
    pub async fn pending_on(&self, node: &NodeId) -> Result<Vec<Digest>> {
        let mut digests = Vec::new();
        let mut found = self.db.db().scan_prefix(pending_prefix(node), ..).await?;
        while let Some(kv) = found.next().await? {
            digests.extend(parse_pending(&kv.key, &kv.value));
        }
        Ok(digests)
    }

    /// Give up on a node that has been gone too long, and on the blobs only
    /// it had. Returns how many those were. It must not be registering
    /// blobs meanwhile; should it come back later, it registers them again.
    pub async fn forget_node(&self, node: NodeId) -> Result<usize> {
        let mut lost = 0;
        for digests in self.pending_on(&node).await?.chunks(FORGET_BATCH) {
            let digests = digests.to_vec();
            let op = Op::Unpend { node, digests };
            lost += self.submit(op).await?.outcome.moved;
        }
        self.submit(Op::ForgetNode { node }).await?;
        Ok(lost)
    }

    /// Record that `node` does not have these blobs after all. Returns how
    /// many only it was thought to have, which are gone.
    pub async fn disown(&self, node: NodeId, digests: Vec<Digest>) -> Result<usize> {
        let op = Op::Unpend { node, digests };
        Ok(self.submit(op).await?.outcome.moved)
    }

    /// Keep small values of the caller's own under keys of its own, for a
    /// retention period from their last use.
    pub async fn put_notes(&self, notes: Vec<(Bytes, Bytes)>) -> Result<()> {
        let notes = notes
            .into_iter()
            .map(|(key, value)| (note_key(&key), value))
            .collect();
        self.submit(Op::PutNotes { notes }).await?;
        Ok(())
    }

    /// The notes under `keys`, extending their lives.
    pub async fn notes(&self, keys: &[Bytes]) -> Result<Vec<Option<Bytes>>> {
        let keys: Vec<Bytes> = keys.iter().map(|key| note_key(key)).collect();
        let rows = self.rows(keys.clone(), &ReadOptions::default()).await?;
        let now = (self.clock)();
        let aging = keys
            .into_iter()
            .zip(&rows)
            .filter(|(_, row)| {
                row.as_ref()
                    .is_some_and(|row| row.past_half_life(now, self.retention))
            })
            .map(|(key, _)| key)
            .collect();
        self.touch(aging).await?;
        Ok(rows.into_iter().map(|row| Some(row?.value)).collect())
    }

    /// Where a blob is, without extending its life.
    #[cfg(test)]
    pub(crate) async fn peek(&self, digest: &Digest) -> Option<Blob> {
        self.blobs(&[*digest]).await.unwrap().0.pop().unwrap()
    }

    /// Try to make every change applied so far durable.
    #[cfg(test)]
    pub(crate) async fn db_flush(&self) -> Result<()> {
        Ok(self.db.db().flush().await?)
    }

    /// Make every change applied so far durable now.
    #[cfg(test)]
    pub(crate) async fn flush(&self) {
        self.db.db().flush().await.unwrap();
    }
}

/// Whether a blob that is `blob` can be read now.
fn readable(blob: Option<&Blob>, live: &impl Liveness) -> bool {
    match blob {
        Some(Blob::Inline(_) | Blob::Cold { .. }) => true,
        Some(Blob::Pending(node)) => live.is_live(node),
        None => false,
    }
}
