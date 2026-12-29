// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A node as the store behind the API services.

use std::sync::Arc;

use async_trait::async_trait;
use bytes::{BufMut as _, Bytes, BytesMut};
use prost::Message as _;
use slatedb::CloseReason;

use index::NewAction;
use protos::build::bazel::remote::execution::v2::ActionResult;
use reapi_cas::{ContentDigest, Digest, DigestFn};
use storage::{
    AssetEntry, BlobStream, BlobWriter, GitBlobRecord, Store, StoreError, asset_key, named_blobs,
};

use crate::take::{Source, Writer};
use crate::{Node, code, key, unkey};

type Result<T> = storage::Result<T>;

pub(crate) fn index_error(e: index::Error) -> StoreError {
    match e {
        index::Error::Refused(refused) => refused.into(),
        index::Error::Closed => {
            slatedb::Error::closed("the index is closed".to_string(), CloseReason::Clean).into()
        }
        index::Error::Db(e) => match e.kind() {
            slatedb::ErrorKind::Closed(reason) => {
                slatedb::Error::closed(e.to_string(), reason).into()
            }
            slatedb::ErrorKind::Unavailable | slatedb::ErrorKind::Transaction => {
                StoreError::Unavailable(e.to_string())
            }
            _ => StoreError::Internal(e.to_string()),
        },
        e => StoreError::Internal(e.to_string()),
    }
}

pub(crate) fn io_error(e: std::io::Error) -> StoreError {
    StoreError::Unavailable(format!("the hot store: {e}"))
}

pub(crate) fn cold_error(e: cold_tier::Error) -> StoreError {
    if e.kind().is_retryable() {
        StoreError::Unavailable(format!("the cold tier: {e}"))
    } else {
        StoreError::Internal(format!("the cold tier: {e}"))
    }
}

/// What the note of the git blob `id` is kept under.
fn git_key(function: DigestFn, id: &[u8; 20]) -> Bytes {
    let mut key = BytesMut::with_capacity(22);
    key.put_u8(b'g');
    key.put_u8(code(function).code());
    key.put_slice(id);
    key.freeze()
}

/// What an asset's note is kept under.
fn asset_note(function: DigestFn, uri: &str, qualifiers: &[(String, String)]) -> Bytes {
    [b"a", &asset_key(function, uri, qualifiers)[..]]
        .concat()
        .into()
}

/// An action is known by its hash alone.
fn action_key(action: &ContentDigest) -> blob_pack::Digest {
    blob_pack::Digest::new(code(action.function), action.hash, 0)
}

impl Node {
    /// The whole digests of those of `digests` the index has, and whether
    /// each can be read.
    async fn lookup(&self, digests: &[ContentDigest]) -> Result<Vec<Option<Digest>>> {
        let names: Vec<_> = digests.iter().map(|d| (code(d.function), d.hash)).collect();
        let found = self.local.index.find(&names).await.map_err(index_error)?;
        Ok(digests
            .iter()
            .zip(found)
            .map(|(asked, found)| {
                if asked.is_empty_blob() {
                    return Some(Digest::new(asked.hash, 0));
                }
                let (name, blob) = found?;
                let (function, digest) = unkey(&name);
                self.hot
                    .readable(function, &digest, Some(&blob))
                    .then_some(digest)
            })
            .collect())
    }

    async fn lookup_one(&self, digest: &ContentDigest) -> Result<Option<Digest>> {
        Ok(self.lookup(&[*digest]).await?.pop().flatten())
    }
}

#[async_trait]
impl Store for Node {
    async fn cas_blob_exists(&self, digest: &ContentDigest) -> Result<bool> {
        Ok(self.lookup_one(digest).await?.is_some())
    }

    async fn cas_blobs_fresh(&self, digests: &[ContentDigest]) -> Result<Vec<bool>> {
        let found = self.lookup(digests).await?;
        Ok(found.iter().map(Option::is_some).collect())
    }

    async fn cas_get_blob(&self, digest: &ContentDigest) -> Result<Option<Bytes>> {
        match self.lookup_one(digest).await? {
            Some(sized) => self.read(digest.function, &sized).await,
            None => Ok(None),
        }
    }

    async fn cas_read_blob(
        self: Arc<Self>,
        digest: &ContentDigest,
        offset: u64,
    ) -> Result<Option<(u64, BlobStream)>> {
        let Some(sized) = self.lookup_one(digest).await? else {
            return Ok(None);
        };
        let found = self.find(digest.function, &sized).await?;
        Ok(found.map(|found| (sized.size, crate::read::stream(found, sized.size, offset))))
    }

    async fn cas_put_verified_blobs(&self, blobs: Vec<(ContentDigest, Bytes)>) -> Result<usize> {
        let blobs = blobs
            .into_iter()
            .map(|(digest, data)| (digest, data, None))
            .collect();
        self.put(blobs).await
    }

    fn cas_writer(&self, digest_fn: DigestFn) -> Box<dyn BlobWriter + '_> {
        Box::new(Writer::new(&self.hot, digest_fn))
    }

    async fn cas_put_git_blobs(
        &self,
        blobs: Vec<(ContentDigest, Bytes, Option<[u8; 20]>)>,
    ) -> Result<usize> {
        let total = blobs.len();
        Ok(total - self.put(blobs).await?)
    }

    async fn git_blob(
        &self,
        digest_fn: DigestFn,
        git_id: &[u8; 20],
    ) -> Result<Option<GitBlobRecord>> {
        let notes = self.local.index.notes(&[git_key(digest_fn, git_id)]).await;
        let Some(hash) = notes.map_err(index_error)?.pop().flatten() else {
            return Ok(None);
        };
        let Ok(hash) = <[u8; 32]>::try_from(&hash[..]) else {
            return Ok(None);
        };
        let digest = ContentDigest::new(digest_fn, hash);
        // Looking it up has just extended its life.
        Ok(self.lookup_one(&digest).await?.map(|sized| GitBlobRecord {
            git_id: *git_id,
            digest,
            size: sized.size,
            blob_expires_at_ms: None,
        }))
    }

    async fn action_result(&self, action: &ContentDigest) -> Result<Option<Bytes>> {
        let found = self
            .local
            .index
            .action(&action_key(action), &self.is_live())
            .await;
        Ok(found.map_err(index_error)?.map(|action| action.result))
    }

    async fn put_action_result(
        &self,
        action: &ContentDigest,
        result: &ActionResult,
    ) -> Result<bool> {
        let function = action.function;
        let Some(needs) = named_blobs(self, function, result).await? else {
            return Ok(false);
        };
        let action = NewAction {
            digest: action_key(action),
            needs: needs
                .iter()
                .filter(|digest| digest.size > 0)
                .map(|digest| key(function, digest))
                .collect(),
            result: result.encode_to_vec().into(),
        };
        self.local
            .index
            .register(self.hot.id, Vec::new(), Some(action))
            .await
            .map_err(index_error)
    }

    async fn asset_get(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
    ) -> Result<Option<AssetEntry>> {
        let notes = self
            .local
            .index
            .notes(&[asset_note(digest_fn, uri, qualifiers)])
            .await;
        match notes.map_err(index_error)?.pop().flatten() {
            Some(entry) => AssetEntry::from_bytes(entry).map(Some),
            None => Ok(None),
        }
    }

    async fn asset_put(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
        entry: &AssetEntry,
    ) -> Result<()> {
        let note = (asset_note(digest_fn, uri, qualifiers), entry.to_bytes());
        self.local
            .index
            .put_notes(vec![note])
            .await
            .map_err(index_error)
    }

    async fn failed(&self) -> CloseReason {
        self.local.index.failed().await
    }

    async fn close(&self) -> Result<()> {
        Node::close(self).await
    }
}

impl Node {
    /// Store blobs, which share a digest function, and which git blobs
    /// they came from. Returns how many were not stored yet.
    async fn put(&self, blobs: Vec<(ContentDigest, Bytes, Option<[u8; 20]>)>) -> Result<usize> {
        let Some(function) = blobs.first().map(|(digest, ..)| digest.function) else {
            return Ok(0);
        };
        let mut notes = Vec::new();
        let mut take = Vec::with_capacity(blobs.len());
        for (digest, data, git_id) in blobs {
            if digest.function != function {
                return Err(StoreError::Internal(
                    "a batch mixes digest functions".into(),
                ));
            }
            if let Some(id) = git_id {
                let hash = Bytes::copy_from_slice(&digest.hash);
                notes.push((git_key(function, &id), hash));
            }
            let sized = Digest::new(digest.hash, data.len() as u64);
            take.push((sized, Source::Memory(data)));
        }
        let new = self.hot.take(function, take).await?;
        if !notes.is_empty() {
            self.local
                .index
                .put_notes(notes)
                .await
                .map_err(index_error)?;
        }
        Ok(new)
    }
}
