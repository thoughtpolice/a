// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

use std::sync::Arc;

use bytes::Bytes;
use dial9::Dial9TokioHandle;
use futures::StreamExt as _;
use prost::Message;
use tokio_stream::wrappers::ReceiverStream;
use tonic::codegen::http;

use protos::build::bazel::remote::execution::v2::{
    BatchReadBlobsRequest, BatchReadBlobsResponse, BatchUpdateBlobsRequest,
    BatchUpdateBlobsResponse, Digest, Directory, FindMissingBlobsRequest, FindMissingBlobsResponse,
    GetTreeRequest, GetTreeResponse, SpliceBlobRequest, SpliceBlobResponse, SplitBlobRequest,
    SplitBlobResponse, batch_read_blobs_response, batch_update_blobs_request,
    batch_update_blobs_response, content_addressable_storage_server,
};

use storage::{
    CPU_INLINE_BYTES, Compression, ContentDigest, DigestFn, MAX_BLOB_REASSEMBLE_SIZE,
    MAX_MANIFEST_CHUNK_COUNT, Store,
};

use super::helpers::{
    MAX_BATCH_TOTAL_SIZE, get_blob, instrumented_rpc, parse_and_validate_digest,
    parse_and_validate_digest_ref, resolve_digest_function, rpc_status, rpc_status_ok,
    store_error_to_status, validate_blob_data,
};

const MAX_BATCH_DIGESTS: usize = 10_000;

/// Most bytes the compressed blobs of one BatchUpdateBlobs may expand to.
const MAX_BATCH_DECOMPRESSED_SIZE: i64 = 64 * 1024 * 1024;

/// More than a digest takes in a request, with the fields around it: 64 hex
/// digits, a size, and their tags and lengths.
const MAX_DIGEST_MESSAGE_SIZE: usize = 128;

/// The largest request the service reads: the larger of a full batch and the
/// longest splice. [`MAX_BATCH_TOTAL_SIZE`], which clients are told, counts
/// only the blobs' contents, so a batch of many small blobs is a larger
/// message than that; tonic's default limit of 4 MiB would refuse it.
const MAX_REQUEST_SIZE: usize = {
    let batch = MAX_BATCH_TOTAL_SIZE as usize + MAX_BATCH_DIGESTS * MAX_DIGEST_MESSAGE_SIZE;
    let splice = MAX_MANIFEST_CHUNK_COUNT * MAX_DIGEST_MESSAGE_SIZE;
    if batch > splice { batch } else { splice }
};

// ---------------------------------------------------------------------------------------------------------------------

#[derive(Clone)]
pub struct ContentAddressableStorageService {
    store: Arc<dyn Store>,
    handle: Dial9TokioHandle,
}

impl std::fmt::Debug for ContentAddressableStorageService {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ContentAddressableStorageService")
            .field("store", &self.store)
            .finish_non_exhaustive()
    }
}

impl ContentAddressableStorageService {
    pub fn new(store: Arc<dyn Store>, handle: Dial9TokioHandle) -> Self {
        Self { store, handle }
    }

    /// GetTree, its Directories in each page sent as they are stored.
    pub(super) async fn get_tree_raw(
        &self,
        req: tonic::Request<GetTreeRequest>,
    ) -> Result<tonic::Response<RawTreePages>, tonic::Status> {
        let store = self.store.clone();
        let handle = self.handle.clone();
        instrumented_rpc("cas.get_tree", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;
            let root_cd = parse_and_validate_digest(&inner.root_digest, digest_fn)?;

            telemetry::wide!("tree.root_digest", hex::encode(root_cd.hash));

            // Pre-check root exists so missing root returns a proper RPC error
            if !store
                .cas_blob_exists(&root_cd)
                .await
                .map_err(store_error_to_status)?
            {
                return Err(tonic::Status::not_found(format!(
                    "directory blob not found: {root_cd}"
                )));
            }

            // Stream directories as they are read instead of accumulating
            // them all in memory first.
            let (tx, rx) = tokio::sync::mpsc::channel(8);
            handle.spawn(async move {
                let result = stream_tree(&*store, root_cd, digest_fn, &tx).await;
                if let Err(status) = result {
                    let _ = tx.send(Err(status)).await;
                }
            });

            Ok(tonic::Response::new(ReceiverStream::new(rx)))
        })
        .await
    }
}

#[tonic::async_trait]
impl content_addressable_storage_server::ContentAddressableStorage
    for ContentAddressableStorageService
{
    #[tracing::instrument(skip(self, req))]
    async fn find_missing_blobs(
        &self,
        req: tonic::Request<FindMissingBlobsRequest>,
    ) -> Result<tonic::Response<FindMissingBlobsResponse>, tonic::Status> {
        let store = self.store.clone();
        instrumented_rpc("cas.find_missing_blobs", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;

            if inner.blob_digests.len() > MAX_BATCH_DIGESTS {
                return Err(tonic::Status::invalid_argument(format!(
                    "too many digests: {} exceeds limit {MAX_BATCH_DIGESTS}",
                    inner.blob_digests.len(),
                )));
            }

            let blob_count = inner.blob_digests.len() as i64;
            telemetry::wide!("batch.blob_count", blob_count);

            // Parse all digests upfront so a malformed digest fails the
            // entire request before any I/O.
            let parsed: Vec<_> = inner
                .blob_digests
                .into_iter()
                .map(|pd| {
                    let cd = parse_and_validate_digest_ref(&pd, digest_fn)?;
                    Ok((cd, pd))
                })
                .collect::<Result<Vec<_>, tonic::Status>>()?;

            let digests: Vec<_> = parsed.iter().map(|(cd, _)| *cd).collect();
            let fresh = store
                .cas_blobs_fresh(&digests)
                .await
                .map_err(store_error_to_status)?;
            let missing: Vec<_> = parsed
                .into_iter()
                .zip(fresh)
                .filter(|(_, fresh)| !fresh)
                .map(|((_, proto_digest), _)| proto_digest)
                .collect();

            let missing_count = missing.len() as i64;
            let hit_count = blob_count - missing_count;
            telemetry::wide!("batch.missing_count", missing_count);

            let m = telemetry::metrics();
            let svc_attr = telemetry::KeyValue::new("service", "cas");
            if hit_count > 0 {
                m.cache_hits.add(hit_count as u64, &[svc_attr.clone()]);
            }
            if missing_count > 0 {
                m.cache_misses.add(missing_count as u64, &[svc_attr]);
            }

            Ok(tonic::Response::new(FindMissingBlobsResponse {
                missing_blob_digests: missing,
            }))
        })
        .await
    }

    #[tracing::instrument(skip(self, req))]
    async fn batch_update_blobs(
        &self,
        req: tonic::Request<BatchUpdateBlobsRequest>,
    ) -> Result<tonic::Response<BatchUpdateBlobsResponse>, tonic::Status> {
        let store = self.store.clone();
        instrumented_rpc("cas.batch_update_blobs", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;

            if inner.requests.len() > MAX_BATCH_DIGESTS {
                return Err(tonic::Status::invalid_argument(format!(
                    "too many requests: {} exceeds limit {MAX_BATCH_DIGESTS}",
                    inner.requests.len(),
                )));
            }

            let blob_count = inner.requests.len() as i64;
            let total_size: i64 = inner
                .requests
                .iter()
                .try_fold(0i64, |acc, r| acc.checked_add(r.data.len() as i64))
                .ok_or_else(|| tonic::Status::invalid_argument("total batch size overflowed"))?;
            telemetry::wide!("batch.blob_count", blob_count);
            telemetry::wide!("batch.total_bytes", total_size);

            if total_size > MAX_BATCH_TOTAL_SIZE {
                return Err(tonic::Status::invalid_argument(format!(
                    "total batch size {total_size} exceeds limit {MAX_BATCH_TOTAL_SIZE}"
                )));
            }
            // Compressed uploads are held decompressed until stored, so what
            // they expand to is bounded too.
            let declared_size = inner
                .requests
                .iter()
                .filter(|r| r.compressor != Compression::Identity as i32)
                .filter_map(|r| r.digest.as_ref())
                .try_fold(0i64, |acc, d| acc.checked_add(d.size_bytes.max(0)))
                .ok_or_else(|| tonic::Status::invalid_argument("declared batch size overflowed"))?;
            if declared_size > MAX_BATCH_DECOMPRESSED_SIZE {
                return Err(tonic::Status::invalid_argument(format!(
                    "compressed blobs in the batch declare {declared_size} bytes, over the \
                     {MAX_BATCH_DECOMPRESSED_SIZE} limit; upload large blobs with ByteStream"
                )));
            }

            // Decompressing and hashing are CPU work: off the async workers
            // unless there is little of it.
            let requests = inner.requests;
            let compressed = requests
                .iter()
                .any(|r| r.compressor != Compression::Identity as i32);
            let check_all = move || {
                requests
                    .into_iter()
                    .map(|r| check_upload(r, digest_fn))
                    .collect::<Vec<_>>()
            };
            let checked = if compressed || total_size as usize >= CPU_INLINE_BYTES {
                tokio::task::spawn_blocking(check_all)
                    .await
                    .map_err(|e| tonic::Status::internal(format!("blob check failed: {e}")))?
            } else {
                check_all()
            };

            // Every valid blob in one write, so the batch waits for one
            // flush rather than one per blob.
            let valid: Vec<(ContentDigest, Bytes)> = checked
                .iter()
                .filter_map(|(_, result)| result.as_ref().ok().cloned())
                .collect();
            let stored = if valid.is_empty() {
                Ok(())
            } else {
                store
                    .cas_put_verified_blobs(valid)
                    .await
                    .map(|_| ())
                    .map_err(store_error_to_status)
            };

            let m = telemetry::metrics();
            let svc_attr = [telemetry::KeyValue::new("service", "cas")];
            let responses = checked
                .into_iter()
                .map(|(digest, result)| {
                    let status = match (result, &stored) {
                        (Err(status), _) => {
                            rpc_status(tonic::Code::InvalidArgument as i32, status.message())
                        }
                        (Ok((_, data)), Ok(())) => {
                            m.blob_size.record(data.len() as u64, &svc_attr);
                            m.bytes_written.add(data.len() as u64, &svc_attr);
                            rpc_status_ok()
                        }
                        (Ok(_), Err(status)) => rpc_status(status.code() as i32, status.message()),
                    };
                    batch_update_blobs_response::Response {
                        digest,
                        status: Some(status),
                    }
                })
                .collect();

            Ok(tonic::Response::new(BatchUpdateBlobsResponse { responses }))
        })
        .await
    }

    async fn batch_read_blobs(
        &self,
        req: tonic::Request<BatchReadBlobsRequest>,
    ) -> Result<tonic::Response<BatchReadBlobsResponse>, tonic::Status> {
        let store = self.store.clone();
        instrumented_rpc("cas.batch_read_blobs", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;

            if inner.digests.len() > MAX_BATCH_DIGESTS {
                return Err(tonic::Status::invalid_argument(format!(
                    "too many digests: {} exceeds limit {MAX_BATCH_DIGESTS}",
                    inner.digests.len(),
                )));
            }

            let blob_count = inner.digests.len() as i64;
            telemetry::wide!("batch.blob_count", blob_count);

            let total_size: i64 = inner
                .digests
                .iter()
                .try_fold(0i64, |acc, d| acc.checked_add(d.size_bytes))
                .ok_or_else(|| tonic::Status::invalid_argument("total batch size overflowed"))?;
            if total_size > MAX_BATCH_TOTAL_SIZE {
                return Err(tonic::Status::invalid_argument(format!(
                    "total batch size {total_size} exceeds limit {MAX_BATCH_TOTAL_SIZE}"
                )));
            }

            let response_compressor = inner
                .acceptable_compressors
                .iter()
                .find_map(|&v| {
                    let c = Compression::from_proto_i32(v)?;
                    if c == Compression::Zstd {
                        Some(c)
                    } else {
                        None
                    }
                })
                .unwrap_or(Compression::Identity);

            telemetry::wide!(
                "response.compressor",
                if response_compressor != Compression::Identity {
                    "zstd"
                } else {
                    "identity"
                }
            );

            let m = telemetry::metrics();
            let svc_attr = telemetry::KeyValue::new("service", "cas");

            let responses: Vec<_> = futures::stream::iter(inner.digests.into_iter())
                .map(|proto_digest| {
                    let store = store.clone();
                    let m = m.clone();
                    let svc_attr = svc_attr.clone();
                    async move {
                        let cd =
                            match parse_and_validate_digest_ref(&proto_digest, digest_fn) {
                                Ok(cd) => cd,
                                Err(status) => {
                                    return batch_read_blobs_response::Response {
                                        digest: Some(proto_digest),
                                        data: Bytes::new(),
                                        compressor: 0,
                                        status: Some(rpc_status(
                                            tonic::Code::InvalidArgument as i32,
                                            status.message(),
                                        )),
                                    };
                                }
                            };

                        match get_blob(&*store, &cd).await {
                            Ok(Some(data)) => {
                                let data_len = data.len() as u64;
                                m.cache_hits.add(1, &[svc_attr.clone()]);
                                m.bytes_read.add(data_len, &[svc_attr.clone()]);
                                m.blob_size.record(data_len, &[svc_attr.clone()]);
                                telemetry::wide_inc!("batch.hit_count");

                                let (resp_data, comp_val) = if response_compressor
                                    != Compression::Identity
                                {
                                    let digest_str = &proto_digest.hash;
                                    match response_compressor.compress_async(data.clone()).await {
                                        Ok(compressed) => {
                                            (compressed, response_compressor.to_proto_i32())
                                        }
                                        Err(e) => {
                                            tracing::warn!(method = "batch_read_blobs", %digest_str, "compression failed: {e}");
                                            return batch_read_blobs_response::Response {
                                                digest: Some(proto_digest.clone()),
                                                data: Bytes::new(),
                                                compressor: 0,
                                                status: Some(rpc_status(
                                                    tonic::Code::Internal as i32,
                                                    format!("response compression failed: {e}"),
                                                )),
                                            };
                                        }
                                    }
                                } else {
                                    (data, 0)
                                };
                                batch_read_blobs_response::Response {
                                    digest: Some(proto_digest),
                                    data: resp_data,
                                    compressor: comp_val,
                                    status: Some(rpc_status_ok()),
                                }
                            }
                            Ok(None) => {
                                m.cache_misses.add(1, &[svc_attr.clone()]);
                                telemetry::wide_inc!("batch.miss_count");
                                batch_read_blobs_response::Response {
                                    digest: Some(proto_digest),
                                    data: Bytes::new(),
                                    compressor: 0,
                                    status: Some(rpc_status(
                                        tonic::Code::NotFound as i32,
                                        "blob not found",
                                    )),
                                }
                            }
                            Err(e) => batch_read_blobs_response::Response {
                                digest: Some(proto_digest),
                                data: Bytes::new(),
                                compressor: 0,
                                status: Some(rpc_status(e.code() as i32, e.message())),
                            },
                        }
                    }
                })
                .buffered(32)
                .collect()
                .await;

            Ok(tonic::Response::new(BatchReadBlobsResponse { responses }))
        })
        .await
    }

    type GetTreeStream =
        futures::stream::BoxStream<'static, Result<GetTreeResponse, tonic::Status>>;

    /// GetTree as the generated service declares it. The server answers
    /// GetTree with [`CasServer`], which sends the pages of
    /// [`get_tree_raw`](Self::get_tree_raw) as they are; this decodes them,
    /// for callers of the generated trait.
    async fn get_tree(
        &self,
        req: tonic::Request<GetTreeRequest>,
    ) -> Result<tonic::Response<Self::GetTreeStream>, tonic::Status> {
        let pages = self.get_tree_raw(req).await?.into_inner();
        let pages = pages.map(|page| {
            let page = page?;
            GetTreeResponse::decode(page.encode_to_vec().as_slice())
                .map_err(|e| tonic::Status::internal(format!("failed to decode directory: {e}")))
        });
        Ok(tonic::Response::new(pages.boxed()))
    }

    #[tracing::instrument(skip(self, req))]
    async fn split_blob(
        &self,
        req: tonic::Request<SplitBlobRequest>,
    ) -> Result<tonic::Response<SplitBlobResponse>, tonic::Status> {
        let store = self.store.clone();
        instrumented_rpc("cas.split_blob", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;
            let blob_cd = parse_and_validate_digest(&inner.blob_digest, digest_fn)?;

            telemetry::wide!("blob.digest", hex::encode(blob_cd.hash));

            // Each chunk is stored as a blob before it is named, so the
            // client can fetch the ones it lacks.
            let manifest = store
                .chunked()
                .ok_or_else(no_chunks)?
                .cas_split_blob(&blob_cd)
                .await
                .map_err(store_error_to_status)?
                .ok_or_else(|| tonic::Status::not_found("blob not found"))?;

            let chunk_digests: Vec<Digest> = manifest
                .chunks
                .iter()
                .map(|ci| Digest {
                    hash: hex::encode(ci.hash),
                    size_bytes: ci.size as i64,
                })
                .collect();

            telemetry::wide!("chunk.count", chunk_digests.len() as i64);

            Ok(tonic::Response::new(SplitBlobResponse {
                chunk_digests,
                chunking_function: 0, // CHUNK_FUNCTION_UNSPECIFIED
            }))
        })
        .await
    }

    #[tracing::instrument(skip(self, req))]
    async fn splice_blob(
        &self,
        req: tonic::Request<SpliceBlobRequest>,
    ) -> Result<tonic::Response<SpliceBlobResponse>, tonic::Status> {
        let store = self.store.clone();
        instrumented_rpc("cas.splice_blob", async move {
            let inner = req.into_inner();
            let digest_fn = resolve_digest_function(inner.digest_function)?;
            let blob_cd = parse_and_validate_digest(&inner.blob_digest, digest_fn)?;
            let chunked = store.chunked().ok_or_else(no_chunks)?;
            let chunk_digests = inner.chunk_digests;
            let blob_digest_proto = inner.blob_digest;

            telemetry::wide!("blob.digest", hex::encode(blob_cd.hash));
            telemetry::wide!("chunk.count", chunk_digests.len() as i64);

            if chunk_digests.len() > MAX_MANIFEST_CHUNK_COUNT {
                return Err(tonic::Status::invalid_argument(format!(
                    "too many chunk digests: {} exceeds limit {MAX_MANIFEST_CHUNK_COUNT}",
                    chunk_digests.len(),
                )));
            }

            // If the blob already exists (with enough TTL left), short-circuit
            if store
                .cas_blob_fresh(&blob_cd)
                .await
                .map_err(store_error_to_status)?
            {
                telemetry::wide!("splice.already_existed", true);
                return Ok(tonic::Response::new(SpliceBlobResponse {
                    blob_digest: blob_digest_proto,
                }));
            }
            telemetry::wide!("splice.already_existed", false);

            // Pre-flight size check using claimed sizes to reject obviously
            // oversized requests before fetching any chunks.
            // Reject zero/negative size chunks — they are nonsensical and
            // would create meaningless manifest entries.
            if let Some(bad) = chunk_digests.iter().find(|d| d.size_bytes <= 0) {
                return Err(tonic::Status::invalid_argument(format!(
                    "splice_blob: chunk size_bytes must be positive, got {}",
                    bad.size_bytes
                )));
            }
            let claimed_total: u64 = chunk_digests
                .iter()
                .try_fold(0u64, |acc, d| acc.checked_add(d.size_bytes as u64))
                .ok_or_else(|| {
                    tonic::Status::invalid_argument("splice_blob total size overflowed u64")
                })?;
            if claimed_total > MAX_BLOB_REASSEMBLE_SIZE as u64 {
                return Err(tonic::Status::invalid_argument(format!(
                    "splice total claimed size {} exceeds limit {}",
                    claimed_total, MAX_BLOB_REASSEMBLE_SIZE
                )));
            }

            // Parse all digests upfront (CPU-only, no I/O)
            let parsed: Vec<_> = chunk_digests
                .iter()
                .map(|pd| {
                    let cd = parse_and_validate_digest_ref(pd, digest_fn)?;
                    Ok::<_, tonic::Status>((cd, pd.hash.clone()))
                })
                .collect::<Result<Vec<_>, _>>()?;

            // Fetch all chunks concurrently (up to 32 in-flight)
            let chunk_pairs: Vec<(ContentDigest, Bytes)> = futures::stream::iter(parsed)
                .map(|(chunk_cd, hash_str)| async move {
                    let chunk_data = chunked
                        .cas_get_chunk(&chunk_cd)
                        .await
                        .map_err(store_error_to_status)?
                        .ok_or_else(|| {
                            tonic::Status::not_found(format!("chunk not found: {}", hash_str))
                        })?;
                    Ok::<_, tonic::Status>((chunk_cd, chunk_data))
                })
                .buffered(32)
                .collect::<Vec<_>>()
                .await
                .into_iter()
                .collect::<Result<Vec<_>, _>>()?;

            // Verify actual total size after fetching
            let total_bytes: u64 = chunk_pairs
                .iter()
                .try_fold(0u64, |acc, (_, data)| acc.checked_add(data.len() as u64))
                .ok_or_else(|| {
                    tonic::Status::invalid_argument("splice_blob total size overflowed u64")
                })?;
            if total_bytes > MAX_BLOB_REASSEMBLE_SIZE as u64 {
                return Err(tonic::Status::invalid_argument(format!(
                    "splice total size {} exceeds limit {}",
                    total_bytes, MAX_BLOB_REASSEMBLE_SIZE
                )));
            }

            // Splice via the storage layer (atomic verification + write)
            chunked
                .cas_splice_blob(&blob_cd, chunk_pairs, Compression::Identity)
                .await
                .map_err(store_error_to_status)?;

            telemetry::metrics()
                .bytes_written
                .add(total_bytes, &[telemetry::KeyValue::new("service", "cas")]);

            Ok(tonic::Response::new(SpliceBlobResponse {
                blob_digest: blob_digest_proto,
            }))
        })
        .await
    }
}

// ---------------------------------------------------------------------------------------------------------------------

/// What a store that does not keep blobs in chunks answers SplitBlob and
/// SpliceBlob, which its capabilities do not offer.
fn no_chunks() -> tonic::Status {
    tonic::Status::unimplemented("this store does not keep blobs in chunks")
}

/// Decompress one BatchUpdateBlobs upload and check it against its digest.
/// Returns the digest as sent, for the response, and the blob or why it was
/// refused.
fn check_upload(
    upload: batch_update_blobs_request::Request,
    digest_fn: DigestFn,
) -> (
    Option<Digest>,
    Result<(ContentDigest, Bytes), tonic::Status>,
) {
    let Some(compressor) = Compression::from_proto_i32(upload.compressor) else {
        let status = tonic::Status::invalid_argument(format!(
            "unsupported compressor: {}",
            upload.compressor
        ));
        return (upload.digest, Err(status));
    };
    let data = if compressor == Compression::Identity {
        upload.data
    } else {
        // No more than the blob is said to be: anything past that fails
        // verification anyway, and a payload of a few KiB must not get to
        // expand to megabytes first.
        let declared = upload
            .digest
            .as_ref()
            .map_or(0, |d| usize::try_from(d.size_bytes).unwrap_or(0))
            .min(MAX_BLOB_REASSEMBLE_SIZE);
        match compressor.decompress_at_most(&upload.data, declared) {
            Ok(d) => Bytes::from(d.into_owned()),
            Err(e) => {
                let status = tonic::Status::invalid_argument(format!("decompression error: {e}"));
                return (upload.digest, Err(status));
            }
        }
    };
    let result = validate_blob_data(&upload.digest, &data, digest_fn).map(|cd| (cd, data));
    (upload.digest, result)
}

// ---------------------------------------------------------------------------------------------------------------------

/// Most directories one GetTree walks.
const MAX_TREE_DIRECTORIES: usize = 100_000;
/// Most Directory bytes one GetTree returns.
const MAX_TREE_BYTES: u64 = 256 * 1024 * 1024;
/// Directory reads a GetTree keeps in flight.
const TREE_READS_IN_FLIGHT: usize = 64;
/// A GetTree response message is sent once its Directories reach this many
/// bytes (well below gRPC's default 4 MiB message limit).
const TREE_PAGE_BYTES: usize = 1024 * 1024;

/// Walk the tree under `root` breadth first, sending its Directories to
/// `tx` in pages. Reads run ahead of the walk, so a store with high latency
/// (S3) is paid once per window of directories rather than once per
/// directory. Returns early, quietly, if the receiver goes away.
///
/// Each Directory goes out as the bytes it is stored as: the walk reads only
/// its subdirectories' digests ([`DirectoryLinks`]), and neither decodes its
/// files nor encodes it again.
async fn stream_tree(
    store: &dyn Store,
    root: ContentDigest,
    digest_fn: DigestFn,
    tx: &tokio::sync::mpsc::Sender<Result<RawGetTreeResponse, tonic::Status>>,
) -> Result<(), tonic::Status> {
    let read = |digest: ContentDigest| async move { (get_blob(store, &digest).await, digest) };
    let mut queue = std::collections::VecDeque::from([root]);
    let mut visited = std::collections::HashSet::from([root]);
    let mut reads = futures::stream::FuturesOrdered::new();
    let mut dir_count: usize = 0;
    let mut total_bytes_read: u64 = 0;
    let mut page = Vec::new();
    let mut page_bytes = 0;

    loop {
        while reads.len() < TREE_READS_IN_FLIGHT {
            let Some(digest) = queue.pop_front() else {
                break;
            };
            if dir_count + reads.len() >= MAX_TREE_DIRECTORIES {
                return Err(tonic::Status::resource_exhausted(format!(
                    "get_tree exceeded maximum of {MAX_TREE_DIRECTORIES} directories"
                )));
            }
            reads.push_back(read(digest));
        }
        let Some((data, digest)) = reads.next().await else {
            break;
        };
        let data = data?.ok_or_else(|| {
            tonic::Status::not_found(format!("directory blob not found: {digest}"))
        })?;

        total_bytes_read += data.len() as u64;
        if total_bytes_read > MAX_TREE_BYTES {
            return Err(tonic::Status::resource_exhausted(format!(
                "get_tree response exceeded {MAX_TREE_BYTES} byte limit"
            )));
        }

        let links = DirectoryLinks::decode(data.as_ref())
            .map_err(|e| tonic::Status::internal(format!("failed to decode directory: {e}")))?;
        for link in &links.directories {
            if let Some(ref d) = link.digest {
                if let Ok(d) = storage::Digest::from_proto(d) {
                    let sub_cd = d.content(digest_fn);
                    if visited.insert(sub_cd) {
                        queue.push_back(sub_cd);
                    }
                }
            }
        }

        dir_count += 1;
        page_bytes += data.len();
        page.push(data);
        if page_bytes >= TREE_PAGE_BYTES {
            page_bytes = 0;
            let directories = std::mem::take(&mut page);
            if tx.send(Ok(tree_page(directories))).await.is_err() {
                return Ok(());
            }
        }
    }
    if !page.is_empty() {
        let _ = tx.send(Ok(tree_page(page))).await;
    }

    telemetry::metrics().bytes_read.add(
        total_bytes_read,
        &[telemetry::KeyValue::new("service", "cas")],
    );
    Ok(())
}

fn tree_page(directories: Vec<Bytes>) -> RawGetTreeResponse {
    RawGetTreeResponse {
        directories,
        next_page_token: String::new(),
    }
}

/// The pages of a GetTree, as [`get_tree_raw`](ContentAddressableStorageService::get_tree_raw) streams them.
type RawTreePages = ReceiverStream<Result<RawGetTreeResponse, tonic::Status>>;

/// A [`GetTreeResponse`] as it goes on the wire, each Directory the bytes it
/// is stored as. `repeated bytes` and `repeated Directory` are encoded
/// alike, so clients decode this as a GetTreeResponse.
#[derive(Clone, PartialEq, prost::Message)]
pub(crate) struct RawGetTreeResponse {
    #[prost(bytes = "bytes", repeated, tag = "1")]
    pub directories: Vec<Bytes>,
    #[prost(string, tag = "2")]
    pub next_page_token: String,
}

/// The part of a [`Directory`] a tree walk follows: its subdirectories'
/// digests. Decoding into this skips the files, symlinks, and names a full
/// Directory would allocate, while still checking the whole message is
/// well-formed protobuf.
#[derive(Clone, PartialEq, prost::Message)]
struct DirectoryLinks {
    #[prost(message, repeated, tag = "2")]
    directories: Vec<DirectoryLink>,
}

/// A DirectoryNode, but for its name.
#[derive(Clone, PartialEq, prost::Message)]
struct DirectoryLink {
    #[prost(message, optional, tag = "2")]
    digest: Option<Digest>,
}

// ---------------------------------------------------------------------------------------------------------------------

/// The CAS gRPC service, as the generated server serves it but for GetTree,
/// which this answers itself so that its pages carry stored Directories as
/// they are ([`RawGetTreeResponse`]). Both are configured with tonic's
/// defaults, but that the generated server reads requests of up to
/// [`MAX_REQUEST_SIZE`]; GetTree's are small.
#[derive(Clone)]
pub struct CasServer {
    service: ContentAddressableStorageService,
    generated: content_addressable_storage_server::ContentAddressableStorageServer<
        ContentAddressableStorageService,
    >,
}

impl CasServer {
    pub fn new(service: ContentAddressableStorageService) -> Self {
        Self {
            generated: content_addressable_storage_server::ContentAddressableStorageServer::new(
                service.clone(),
            )
            .max_decoding_message_size(MAX_REQUEST_SIZE),
            service,
        }
    }
}

impl tonic::server::NamedService for CasServer {
    const NAME: &'static str = <content_addressable_storage_server::ContentAddressableStorageServer<
        ContentAddressableStorageService,
    > as tonic::server::NamedService>::NAME;
}

const GET_TREE_PATH: &str = "/build.bazel.remote.execution.v2.ContentAddressableStorage/GetTree";

impl<B> tower::Service<http::Request<B>> for CasServer
where
    B: tonic::codegen::Body + Send + 'static,
    B::Error: Into<tonic::codegen::StdError> + Send + 'static,
{
    type Response = http::Response<tonic::body::Body>;
    type Error = std::convert::Infallible;
    type Future = tonic::codegen::BoxFuture<Self::Response, Self::Error>;

    fn poll_ready(
        &mut self,
        cx: &mut std::task::Context<'_>,
    ) -> std::task::Poll<Result<(), Self::Error>> {
        tower::Service::<http::Request<B>>::poll_ready(&mut self.generated, cx)
    }

    fn call(&mut self, req: http::Request<B>) -> Self::Future {
        if req.uri().path() != GET_TREE_PATH {
            return tower::Service::call(&mut self.generated, req);
        }
        let method = GetTree(self.service.clone());
        Box::pin(async move {
            let codec = tonic_prost::ProstCodec::<RawGetTreeResponse, GetTreeRequest>::default();
            Ok(tonic::server::Grpc::new(codec)
                .server_streaming(method, req)
                .await)
        })
    }
}

/// GetTree, served by [`CasServer`].
struct GetTree(ContentAddressableStorageService);

impl tonic::server::ServerStreamingService<GetTreeRequest> for GetTree {
    type Response = RawGetTreeResponse;
    type ResponseStream = RawTreePages;
    type Future = tonic::codegen::BoxFuture<tonic::Response<RawTreePages>, tonic::Status>;

    fn call(&mut self, request: tonic::Request<GetTreeRequest>) -> Self::Future {
        let service = self.0.clone();
        Box::pin(async move { service.get_tree_raw(request).await })
    }
}
