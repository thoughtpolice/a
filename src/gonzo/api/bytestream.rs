// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

use std::sync::Arc;

use dial9::Dial9TokioHandle;
use futures::StreamExt as _;
use tokio_stream::wrappers::ReceiverStream;

use protos::google::bytestream::{
    QueryWriteStatusRequest, QueryWriteStatusResponse, ReadRequest, ReadResponse, WriteRequest,
    WriteResponse, byte_stream_server,
};

use storage::{Compression, MAX_BLOB_REASSEMBLE_SIZE, Store};

use super::helpers::{
    WriteResourceName, instrumented_rpc, parse_read_resource_name, parse_write_resource_name,
    store_error_to_status,
};

const READ_CHUNK_SIZE: usize = 2 * 1024 * 1024; // 2 MiB

/// Response messages a Read queues ahead of the client. Each can hold a
/// different piece in memory, so for a client that stops reading this (plus
/// what the store reads ahead) is what it pins; reading ahead, not this
/// queue, is what hides the store's latency.
const READ_QUEUE_MESSAGES: usize = 4;

// ---------------------------------------------------------------------------------------------------------------------

#[derive(Clone)]
pub struct ByteStreamService {
    store: Arc<dyn Store>,
    handle: Dial9TokioHandle,
}

impl std::fmt::Debug for ByteStreamService {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ByteStreamService")
            .field("store", &self.store)
            .finish_non_exhaustive()
    }
}

impl ByteStreamService {
    pub fn new(store: Arc<dyn Store>, handle: Dial9TokioHandle) -> Self {
        Self { store, handle }
    }

    /// Process a sequence of write messages and store the resulting blob.
    ///
    /// Thin wrapper around [`write_core`] that adapts an in-memory iterator
    /// (used by tests) into the stream interface.
    pub(crate) async fn write_from_messages(
        &self,
        messages: impl IntoIterator<Item = WriteRequest>,
    ) -> Result<WriteResponse, tonic::Status> {
        let mut iter = messages.into_iter();
        let first = iter
            .next()
            .ok_or_else(|| tonic::Status::invalid_argument("empty write stream"))?;
        let mut rest = futures::stream::iter(iter.map(Ok));
        self.write_core(first, &mut rest).await
    }

    /// Core write logic shared by both the gRPC handler (streaming) and
    /// `write_from_messages` (iterator-based, used by tests).
    pub(crate) async fn write_core(
        &self,
        first: WriteRequest,
        rest: &mut (impl futures::Stream<Item = Result<WriteRequest, tonic::Status>> + Unpin),
    ) -> Result<WriteResponse, tonic::Status> {
        let mut wire_bytes: i64 = 0;

        if first.resource_name.is_empty() {
            return Err(tonic::Status::invalid_argument(
                "first WriteRequest must contain resource_name",
            ));
        }
        if first.write_offset != 0 {
            return Err(tonic::Status::invalid_argument(
                "resumable writes are not supported; write_offset must be 0",
            ));
        }
        let parsed = parse_write_resource_name(&first.resource_name)?;

        if parsed.size as u64 > MAX_BLOB_REASSEMBLE_SIZE as u64 {
            return Err(tonic::Status::invalid_argument(format!(
                "declared size {} exceeds limit {}",
                parsed.size, MAX_BLOB_REASSEMBLE_SIZE
            )));
        }

        telemetry::wide!("blob.digest", parsed.hash.clone());
        telemetry::wide!("blob.size_bytes", parsed.size);
        telemetry::wide!(
            "compression.client",
            if parsed.compressor != Compression::Identity {
                "zstd"
            } else {
                "identity"
            }
        );

        let expected_cd = parsed
            .digest()
            .map_err(|e| tonic::Status::invalid_argument(e.to_string()))?
            .content(parsed.digest_fn);

        // Already stored (with enough of its TTL left): say so now rather
        // than take in the rest. REAPI has the server answer at once in that
        // case, with the full size for an uncompressed upload and -1 for a
        // compressed one, and the client stop sending.
        if self
            .store
            .cas_blob_fresh(&expected_cd)
            .await
            .map_err(store_error_to_status)?
        {
            return Ok(already_stored(&parsed));
        }
        let mut next_look = LOOK_AGAIN_BYTES;

        let decompressor_limit = (parsed.size as usize).min(MAX_BLOB_REASSEMBLE_SIZE);
        let mut decompressor = if parsed.compressor != Compression::Identity {
            Some(
                parsed
                    .compressor
                    .streaming_decompressor(decompressor_limit)
                    .map_err(|e| store_error_to_status(e.into()))?,
            )
        } else {
            None
        };

        let mut writer = self.store.cas_writer(parsed.digest_fn);

        wire_bytes = wire_bytes
            .checked_add(first.data.len() as i64)
            .ok_or_else(|| tonic::Status::invalid_argument("write size overflow"))?;
        match decompressor.as_mut() {
            Some(dec) => {
                let decompressed = dec
                    .write(&first.data)
                    .map_err(|e| store_error_to_status(e.into()))?;
                if !decompressed.is_empty() {
                    writer
                        .write(&decompressed)
                        .await
                        .map_err(store_error_to_status)?;
                }
            }
            None => {
                if !first.data.is_empty() {
                    writer
                        .write(&first.data)
                        .await
                        .map_err(store_error_to_status)?;
                }
            }
        }

        while let Some(msg_result) = rest.next().await {
            // Another upload of the blob may have finished meanwhile.
            if wire_bytes >= next_look {
                next_look = wire_bytes + LOOK_AGAIN_BYTES;
                if self
                    .store
                    .cas_blob_fresh(&expected_cd)
                    .await
                    .map_err(store_error_to_status)?
                {
                    return Ok(already_stored(&parsed));
                }
            }
            let msg = msg_result?;
            if msg.write_offset != wire_bytes {
                return Err(tonic::Status::invalid_argument(format!(
                    "write_offset mismatch: expected {wire_bytes}, got {}",
                    msg.write_offset
                )));
            }
            wire_bytes = wire_bytes
                .checked_add(msg.data.len() as i64)
                .ok_or_else(|| tonic::Status::invalid_argument("write size overflow"))?;
            match decompressor.as_mut() {
                Some(dec) => {
                    let decompressed = dec
                        .write(&msg.data)
                        .map_err(|e| store_error_to_status(e.into()))?;
                    if !decompressed.is_empty() {
                        writer
                            .write(&decompressed)
                            .await
                            .map_err(store_error_to_status)?;
                    }
                }
                None => {
                    if !msg.data.is_empty() {
                        writer
                            .write(&msg.data)
                            .await
                            .map_err(store_error_to_status)?;
                    }
                }
            }
        }

        if let Some(dec) = decompressor {
            let remaining = dec.finish().map_err(|e| store_error_to_status(e.into()))?;
            if !remaining.is_empty() {
                writer
                    .write(&remaining)
                    .await
                    .map_err(store_error_to_status)?;
            }
        }

        if writer.bytes_written() as i64 != parsed.size {
            return Err(tonic::Status::invalid_argument(format!(
                "size mismatch: expected {}, got {}",
                parsed.size,
                writer.bytes_written()
            )));
        }

        writer
            .finish(Some(&expected_cd))
            .await
            .map_err(store_error_to_status)?;

        telemetry::wide!("wire.bytes", wire_bytes);
        let m = telemetry::metrics();
        let svc_attr = telemetry::KeyValue::new("service", "bytestream");
        m.bytes_written.add(parsed.size as u64, &[svc_attr.clone()]);
        m.blob_size.record(parsed.size as u64, &[svc_attr]);

        Ok(WriteResponse {
            committed_size: wire_bytes,
        })
    }
}

/// How much of a blob a Write takes in before it looks again whether the
/// blob has been stored by another.
const LOOK_AGAIN_BYTES: i64 = 8 * 1024 * 1024;

/// The answer to a Write of a blob that is stored already.
fn already_stored(parsed: &WriteResourceName) -> WriteResponse {
    telemetry::wide!("blob.already_stored", true);
    WriteResponse {
        committed_size: if parsed.compressor == Compression::Identity {
            parsed.size
        } else {
            -1
        },
    }
}

/// The longest a Write's unread remainder is drained after its answer.
const DRAIN_LIMIT: std::time::Duration = std::time::Duration::from_secs(10);

/// Read and discard what is left of a Write's request stream, for at most
/// [`DRAIN_LIMIT`].
///
/// A Write can be answered before the client has sent everything (the blob
/// was already stored, or the request is bad). Dropping the stream then
/// would make HTTP/2 reset it, and the client's frames already in flight
/// would arrive for a stream the server has forgotten (h2 remembers 50
/// resets, for a second). h2 answers each with a reset of its own and counts
/// those against a per-connection limit (1024, against "MadeYouReset"
/// floods), past which it closes the connection with every other request
/// on it. Reading the stream to its end instead resets nothing. A client that
/// stops sending once it has the answer leaves little to read; one that sends
/// its request to the end regardless, as tonic's does, is read until the
/// limit and reset then.
fn drain_in_background(handle: &Dial9TokioHandle, mut stream: tonic::Streaming<WriteRequest>) {
    handle.spawn(async move {
        let drain = async { while let Ok(Some(_)) = stream.message().await {} };
        let _ = tokio::time::timeout(DRAIN_LIMIT, drain).await;
    });
}

#[tonic::async_trait]
impl byte_stream_server::ByteStream for ByteStreamService {
    type ReadStream = ReceiverStream<Result<ReadResponse, tonic::Status>>;

    async fn read(
        &self,
        req: tonic::Request<ReadRequest>,
    ) -> Result<tonic::Response<Self::ReadStream>, tonic::Status> {
        let store = self.store.clone();
        let handle = self.handle.clone();
        instrumented_rpc("bytestream.read", async move {
            let inner = req.into_inner();
            let parsed = parse_read_resource_name(&inner.resource_name)?;

            telemetry::wide!("blob.digest", parsed.hash.clone());
            telemetry::wide!("blob.size_bytes", parsed.size);
            telemetry::wide!(
                "compression.requested",
                if parsed.compressor != Compression::Identity {
                    "zstd"
                } else {
                    "identity"
                }
            );

            if inner.read_offset < 0 {
                return Err(tonic::Status::invalid_argument(format!(
                    "read_offset must be non-negative, got {}",
                    inner.read_offset
                )));
            }
            if inner.read_limit < 0 {
                return Err(tonic::Status::invalid_argument(format!(
                    "read_limit must be non-negative, got {}",
                    inner.read_limit
                )));
            }

            if parsed.compressor != Compression::Identity && inner.read_limit > 0 {
                return Err(tonic::Status::invalid_argument(
                    "read_limit must be 0 for compressed-blobs reads",
                ));
            }
            if parsed.compressor != Compression::Identity && inner.read_offset > 0 {
                return Err(tonic::Status::invalid_argument(
                    "read_offset must be 0 for compressed-blobs reads",
                ));
            }

            let cd = parsed
                .digest()
                .map_err(|e| tonic::Status::invalid_argument(e.to_string()))?
                .content(parsed.digest_fn);

            let offset = inner.read_offset as u64;
            let (size, mut pieces) = store
                .cas_read_blob(&cd, offset)
                .await
                .map_err(store_error_to_status)?
                .ok_or_else(|| tonic::Status::not_found("blob not found"))?;
            if offset > size {
                return Err(tonic::Status::out_of_range(format!(
                    "read_offset {offset} exceeds blob size {size}",
                )));
            }
            let mut remaining = if inner.read_limit > 0 {
                inner.read_limit as usize
            } else {
                usize::MAX
            };

            let compressor = parsed.compressor;
            let (tx, rx) = tokio::sync::mpsc::channel(READ_QUEUE_MESSAGES);

            handle.spawn(async move {
                let mut total_read: u64 = 0;
                while remaining > 0
                    && let Some(piece) = pieces.next().await
                {
                    let mut piece = match piece {
                        Ok(piece) => piece,
                        Err(e) => {
                            let _ = tx.send(Err(store_error_to_status(e))).await;
                            return;
                        }
                    };
                    piece.truncate(remaining);
                    remaining -= piece.len();
                    total_read += piece.len() as u64;

                    // Each piece is a zstd frame of its own. Frames may be
                    // concatenated, so clients read them as one stream, and
                    // no more than a few pieces are in memory at once.
                    if compressor != Compression::Identity {
                        piece = match compressor.compress_async(piece).await {
                            Ok(compressed) => compressed,
                            Err(e) => {
                                let status =
                                    tonic::Status::internal(format!("compression error: {e}"));
                                let _ = tx.send(Err(status)).await;
                                return;
                            }
                        };
                    }
                    while !piece.is_empty() {
                        let data = piece.split_to(piece.len().min(READ_CHUNK_SIZE));
                        if tx.send(Ok(ReadResponse { data })).await.is_err() {
                            return;
                        }
                    }
                }
                telemetry::metrics().bytes_read.add(
                    total_read,
                    &[telemetry::KeyValue::new("service", "bytestream")],
                );
            });

            Ok(tonic::Response::new(ReceiverStream::new(rx)))
        })
        .await
    }

    #[tracing::instrument(skip(self, req))]
    async fn write(
        &self,
        req: tonic::Request<tonic::Streaming<WriteRequest>>,
    ) -> Result<tonic::Response<WriteResponse>, tonic::Status> {
        let svc = self.clone();
        instrumented_rpc("bytestream.write", async move {
            let mut stream = req.into_inner();
            let first = stream
                .message()
                .await?
                .ok_or_else(|| tonic::Status::invalid_argument("empty write stream"))?;
            let result = svc.write_core(first, &mut stream).await;
            drain_in_background(&svc.handle, stream);
            Ok(tonic::Response::new(result?))
        })
        .await
    }

    #[tracing::instrument(skip(self, _req))]
    async fn query_write_status(
        &self,
        _req: tonic::Request<QueryWriteStatusRequest>,
    ) -> Result<tonic::Response<QueryWriteStatusResponse>, tonic::Status> {
        instrumented_rpc("bytestream.query_write_status", async {
            Err(tonic::Status::unimplemented(
                "resumable writes are not supported",
            ))
        })
        .await
    }
}

// ---------------------------------------------------------------------------------------------------------------------
