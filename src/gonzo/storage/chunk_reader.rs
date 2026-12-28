// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

//! Reading a blob's chunks ahead of whoever is being sent them.

use std::sync::Arc;

use futures::StreamExt as _;

use crate::{BlobChunks, CacheStore, ChunkInfo, Result};

/// Chunks a Read keeps in flight ahead of its client, at most.
const READ_AHEAD_CHUNKS: usize = 8;

/// Chunk data all Reads together may hold ahead of their clients (KiB).
pub(crate) const READ_AHEAD_BUDGET_KIB: usize = 1 << 20;

/// A chunk read, its size, and the share of the budget it holds until
/// dropped.
type ChunkRead = (
    Result<bytes::Bytes>,
    u64,
    Option<tokio::sync::OwnedSemaphorePermit>,
);

/// The chunks of one Read, in order, read ahead of the client.
///
/// Each Read always has its next chunk in flight; it reads further ahead
/// (up to [`READ_AHEAD_CHUNKS`]) only with room in a budget all Reads
/// share, returned once a chunk is handed on. Clients that stop reading
/// cannot pin more than the budget between them (256 stalled readers of
/// 64 MiB blobs held 10 GiB without it), and cannot hold up anyone else's
/// Read either: at worst it reads one chunk at a time.
pub(crate) struct ChunkReader {
    store: Arc<CacheStore>,
    blob: Arc<BlobChunks>,
    chunks: std::iter::Peekable<std::vec::IntoIter<ChunkInfo>>,
    in_flight: futures::stream::FuturesOrdered<futures::future::BoxFuture<'static, ChunkRead>>,
    budget: Arc<tokio::sync::Semaphore>,
}

impl ChunkReader {
    /// A reader of `chunks`, some of `blob`'s.
    pub(crate) fn new(
        store: Arc<CacheStore>,
        blob: Arc<BlobChunks>,
        chunks: Vec<ChunkInfo>,
        budget: Arc<tokio::sync::Semaphore>,
    ) -> Self {
        Self {
            store,
            blob,
            chunks: chunks.into_iter().peekable(),
            in_flight: futures::stream::FuturesOrdered::new(),
            budget,
        }
    }

    pub(crate) async fn next(&mut self) -> Option<ChunkRead> {
        while self.in_flight.len() < READ_AHEAD_CHUNKS {
            let Some(&chunk) = self.chunks.peek() else {
                break;
            };
            let size = chunk.size;
            let share = if self.in_flight.is_empty() {
                None
            } else {
                let kib = u32::try_from(size.div_ceil(1024)).unwrap_or(u32::MAX);
                match self.budget.clone().try_acquire_many_owned(kib) {
                    Ok(share) => Some(share),
                    Err(_) => break,
                }
            };
            self.chunks.next();
            let (store, blob) = (self.store.clone(), self.blob.clone());
            self.in_flight.push_back(Box::pin(async move {
                (store.cas_read_chunk(&blob, chunk).await, size, share)
            }));
        }
        self.in_flight.next().await
    }
}
