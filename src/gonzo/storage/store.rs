// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What the API services and the scheduler ask of a store, whichever it is.

use std::collections::HashSet;
use std::sync::Arc;

use async_trait::async_trait;
use bytes::Bytes;
use futures::StreamExt as _;
use futures::stream::BoxStream;
use prost::Message as _;
use slatedb::CloseReason;

use protos::build::bazel::remote::execution::v2::{ActionResult, Tree};
use reapi_cas::{Compression, ContentDigest, Digest, DigestFn};

use crate::chunk_reader::ChunkReader;
use crate::{AssetEntry, CacheStore, CasBlobWriter, GitBlobRecord, Result};

/// A blob's bytes, in order, in pieces of any size.
pub type BlobStream = BoxStream<'static, Result<Bytes>>;

/// Blobs, action results and assets.
///
/// Whatever a store says it has, it keeps long enough for whoever asked to
/// rely on it: asking about a blob, or finding an action's result, extends
/// the lives of what is found, or reports it missing if it is close to
/// expiring.
#[async_trait]
pub trait Store: std::fmt::Debug + Send + Sync + 'static {
    /// Whether the blob can be read now, however long it has left.
    async fn cas_blob_exists(&self, digest: &ContentDigest) -> Result<bool>;

    /// Whether each blob is stored, and will be for a good while.
    async fn cas_blobs_fresh(&self, digests: &[ContentDigest]) -> Result<Vec<bool>>;

    /// The whole blob, for blobs known to be small.
    async fn cas_get_blob(&self, digest: &ContentDigest) -> Result<Option<Bytes>>;

    /// The blob's size, and its bytes from `offset` on, which are empty if
    /// that is past its end.
    async fn cas_read_blob(
        self: Arc<Self>,
        digest: &ContentDigest,
        offset: u64,
    ) -> Result<Option<(u64, BlobStream)>>;

    /// Store blobs already checked against their digests, returning how
    /// many were not stored yet.
    async fn cas_put_verified_blobs(&self, blobs: Vec<(ContentDigest, Bytes)>) -> Result<usize>;

    /// Store a blob as it arrives.
    fn cas_writer(&self, digest_fn: DigestFn) -> Box<dyn BlobWriter + '_>;

    /// Like [`cas_put_verified_blobs`](Self::cas_put_verified_blobs), but
    /// remembering which git blob each came from, for
    /// [`git_blob`](Self::git_blob), and returning how many were stored
    /// already.
    async fn cas_put_git_blobs(
        &self,
        blobs: Vec<(ContentDigest, Bytes, Option<[u8; 20]>)>,
    ) -> Result<usize>;

    /// What a git blob was stored as, if it still is.
    async fn git_blob(
        &self,
        digest_fn: DigestFn,
        git_id: &[u8; 20],
    ) -> Result<Option<GitBlobRecord>>;

    /// The encoded result of an action, if every blob it names is stored.
    ///
    /// A client told an action ran need not download its outputs (Bazel's
    /// "build without the bytes"); it later names them as inputs, or
    /// fetches them at the end. A hit whose outputs are gone would fail it
    /// then, so it is a miss instead: the client runs the action again.
    async fn action_result(&self, action: &ContentDigest) -> Result<Option<Bytes>>;

    /// Record an action's result. A store may return false, recording
    /// nothing, if a blob it names is not stored; one that records it all
    /// the same does not find it until they are.
    async fn put_action_result(
        &self,
        action: &ContentDigest,
        result: &ActionResult,
    ) -> Result<bool>;

    async fn asset_get(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
    ) -> Result<Option<AssetEntry>>;

    async fn asset_put(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
        entry: &AssetEntry,
    ) -> Result<()>;

    /// The store as one that keeps blobs in chunks, which SplitBlob and
    /// SpliceBlob need, if it is one.
    fn chunked(&self) -> Option<&CacheStore> {
        None
    }

    /// Resolves once the store has stopped by itself, with the reason.
    /// Every operation fails from then on.
    async fn failed(&self) -> CloseReason;

    /// Finish what is under way, and make everything durable.
    async fn close(&self) -> Result<()>;
}

impl dyn Store {
    /// [`cas_blobs_fresh`](Store::cas_blobs_fresh), for one blob.
    pub async fn cas_blob_fresh(&self, digest: &ContentDigest) -> Result<bool> {
        Ok(self.cas_blobs_fresh(&[*digest]).await? == [true])
    }
}

/// A blob being stored as it arrives. It is there for readers only once
/// [`finish`](Self::finish) returns; dropped before, it never is.
#[async_trait]
pub trait BlobWriter: Send {
    async fn write(&mut self, data: &[u8]) -> Result<()>;

    fn bytes_written(&self) -> usize;

    /// Store what was written, unless it is not `expected`. Returns its
    /// digest and size.
    async fn finish(
        self: Box<Self>,
        expected: Option<&ContentDigest>,
    ) -> Result<(ContentDigest, usize)>;
}

/// Every blob `result` names: output files, output directories' trees and
/// the files in them, stdout and stderr. `None` if a tree is not stored, or
/// a digest or a tree is malformed.
pub async fn named_blobs(
    store: &dyn Store,
    digest_fn: DigestFn,
    result: &ActionResult,
) -> Result<Option<Vec<Digest>>> {
    let trees: Vec<_> = result
        .output_directories
        .iter()
        .filter_map(|dir| dir.tree_digest.as_ref())
        .collect();
    let mut named: Vec<_> = result
        .output_files
        .iter()
        .filter_map(|file| file.digest.clone())
        .collect();
    named.extend(
        result
            .output_directories
            .iter()
            .filter_map(|dir| dir.root_directory_digest.clone()),
    );
    named.extend(trees.iter().map(|&tree| tree.clone()));
    named.extend(result.stdout_digest.clone());
    named.extend(result.stderr_digest.clone());

    for tree in trees {
        let Ok(digest) = Digest::from_proto(tree) else {
            return Ok(None);
        };
        let Some(data) = store.cas_get_blob(&digest.content(digest_fn)).await? else {
            return Ok(None);
        };
        let Ok(tree) = Tree::decode(data) else {
            return Ok(None);
        };
        named.extend(
            tree.root
                .into_iter()
                .chain(tree.children)
                .flat_map(|dir| dir.files)
                .filter_map(|file| file.digest),
        );
    }

    let mut seen = HashSet::new();
    let mut digests = Vec::with_capacity(named.len());
    for digest in &named {
        match Digest::from_proto(digest) {
            Ok(digest) if seen.insert(digest) => digests.push(digest),
            Ok(_) => {}
            Err(_) => return Ok(None),
        }
    }
    Ok(Some(digests))
}

/// Existence checks one request keeps in flight.
const CHECKS_IN_FLIGHT: usize = 64;

impl CacheStore {
    async fn names_only_stored(&self, digest_fn: DigestFn, result: &ActionResult) -> Result<bool> {
        let Some(named) = named_blobs(self, digest_fn, result).await? else {
            return Ok(false);
        };
        let named: Vec<_> = named.iter().map(|d| d.content(digest_fn)).collect();
        Ok(self.cas_blobs_fresh(&named).await?.into_iter().all(|f| f))
    }
}

#[async_trait]
impl Store for CacheStore {
    async fn cas_blob_exists(&self, digest: &ContentDigest) -> Result<bool> {
        CacheStore::cas_blob_exists(self, digest).await
    }

    async fn cas_blobs_fresh(&self, digests: &[ContentDigest]) -> Result<Vec<bool>> {
        let checks: Vec<_> = digests
            .iter()
            .map(|digest| CacheStore::cas_blob_fresh(self, digest))
            .collect();
        futures::stream::iter(checks)
            .buffered(CHECKS_IN_FLIGHT)
            .collect::<Vec<_>>()
            .await
            .into_iter()
            .collect()
    }

    async fn cas_get_blob(&self, digest: &ContentDigest) -> Result<Option<Bytes>> {
        CacheStore::cas_get_blob(self, digest).await
    }

    async fn cas_read_blob(
        self: Arc<Self>,
        digest: &ContentDigest,
        offset: u64,
    ) -> Result<Option<(u64, BlobStream)>> {
        let Some(blob) = self.cas_blob_chunks(digest).await? else {
            return Ok(None);
        };
        let size = blob.chunks().iter().map(|chunk| chunk.size).sum();
        // Chunks wholly before the offset are not read.
        let mut skip = offset;
        let mut chunks = blob.chunks().to_vec();
        let before = chunks
            .iter()
            .take_while(|chunk| {
                let whole = chunk.size <= skip;
                if whole {
                    skip -= chunk.size;
                }
                whole
            })
            .count();
        chunks.drain(..before);

        let budget = self.read_ahead.clone();
        let reader = ChunkReader::new(self, Arc::new(blob), chunks, budget);
        // A chunk's share of the read-ahead budget is given back once the
        // next one is asked for.
        let pieces = futures::stream::unfold((reader, None), |(mut reader, _share)| async {
            let (piece, _, share) = reader.next().await?;
            Some((piece, (reader, share)))
        });
        let pieces = pieces.map(move |piece| {
            let mut piece = piece?;
            let cut = skip.min(piece.len() as u64);
            skip -= cut;
            Ok(piece.split_off(cut as usize))
        });
        Ok(Some((size, pieces.boxed())))
    }

    async fn cas_put_verified_blobs(&self, blobs: Vec<(ContentDigest, Bytes)>) -> Result<usize> {
        CacheStore::cas_put_verified_blobs(self, blobs).await
    }

    fn cas_writer(&self, digest_fn: DigestFn) -> Box<dyn BlobWriter + '_> {
        Box::new(self.cas_blob_writer(digest_fn, Compression::Identity))
    }

    async fn cas_put_git_blobs(
        &self,
        blobs: Vec<(ContentDigest, Bytes, Option<[u8; 20]>)>,
    ) -> Result<usize> {
        CacheStore::cas_put_git_blobs(self, blobs).await
    }

    async fn git_blob(
        &self,
        digest_fn: DigestFn,
        git_id: &[u8; 20],
    ) -> Result<Option<GitBlobRecord>> {
        CacheStore::git_blob(self, digest_fn, git_id).await
    }

    async fn action_result(&self, action: &ContentDigest) -> Result<Option<Bytes>> {
        let Some(data) = self.ac_get(action).await? else {
            return Ok(None);
        };
        let Ok(result) = ActionResult::decode(data.clone()) else {
            return Ok(None);
        };
        let stored = self.names_only_stored(action.function, &result).await?;
        Ok(stored.then_some(data))
    }

    async fn put_action_result(
        &self,
        action: &ContentDigest,
        result: &ActionResult,
    ) -> Result<bool> {
        self.ac_put(action, result.encode_to_vec().into()).await?;
        Ok(true)
    }

    async fn asset_get(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
    ) -> Result<Option<AssetEntry>> {
        CacheStore::asset_get(self, digest_fn, uri, qualifiers).await
    }

    async fn asset_put(
        &self,
        digest_fn: DigestFn,
        uri: &str,
        qualifiers: &[(String, String)],
        entry: &AssetEntry,
    ) -> Result<()> {
        CacheStore::asset_put(self, digest_fn, uri, qualifiers, entry).await
    }

    fn chunked(&self) -> Option<&CacheStore> {
        Some(self)
    }

    async fn failed(&self) -> CloseReason {
        CacheStore::failed(self).await
    }

    async fn close(&self) -> Result<()> {
        CacheStore::close(self).await
    }
}

#[async_trait]
impl BlobWriter for CasBlobWriter<'_> {
    async fn write(&mut self, data: &[u8]) -> Result<()> {
        CasBlobWriter::write(self, data).await
    }

    fn bytes_written(&self) -> usize {
        CasBlobWriter::bytes_written(self)
    }

    async fn finish(
        self: Box<Self>,
        expected: Option<&ContentDigest>,
    ) -> Result<(ContentDigest, usize)> {
        match expected {
            Some(expected) => self.finalize_verified(expected).await,
            None => self.finalize().await,
        }
    }
}
