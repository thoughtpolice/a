// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: MIT OR Apache-2.0

//! Typed error types for storage operations.

use slatedb::ErrorKind;

/// Typed error enum for storage operations.
#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    /// Wraps SlateDB database errors.
    #[error("database error: {0}")]
    Database(slatedb::Error),

    /// Malformed manifest data (bad version, truncated, invalid compression byte).
    #[error("corrupted manifest: {0}")]
    ManifestCorrupted(String),

    /// Manifest references a chunk that does not exist in the store.
    #[error("chunk missing: hash {hash}")]
    ChunkMissing { hash: String },

    /// Decompressed chunk size does not match the size recorded in the manifest.
    #[error("chunk size mismatch: expected {expected} bytes, got {actual}")]
    ChunkSizeMismatch { expected: u64, actual: usize },

    /// Compression or decompression failure.
    #[error("compression error: {0}")]
    CompressionFailed(String),

    /// Hash verification failure (content does not match its claimed digest).
    #[error("digest mismatch: expected {expected}, actual {actual}")]
    DigestMismatch { expected: String, actual: String },

    /// Blob exceeds the maximum allowed reassembly size.
    #[error("blob too large: {size} bytes exceeds limit of {limit} bytes")]
    BlobTooLarge { size: usize, limit: usize },

    /// The disk under a local store has less free space than its reserve,
    /// so writes are refused until it recovers.
    #[error(
        "the cache's disk is nearly full ({free} bytes free, {reserve} reserved); not storing more until it drains"
    )]
    DiskFull { free: u64, reserve: u64 },

    /// The oldest write under way has waited past the limit, so new ones are
    /// refused until the store catches up.
    #[error(
        "the cache is {} ms behind on storing writes; not taking more until it catches up",
        waited.as_millis()
    )]
    Behind { waited: std::time::Duration },

    /// Something went wrong that may not the next time, or on another
    /// store.
    #[error("{0}")]
    Unavailable(String),

    /// Something went wrong that will again.
    #[error("{0}")]
    Internal(String),
}

impl StoreError {
    /// Whether this error is transient and the operation may succeed if retried.
    ///
    /// Uses SlateDB's `ErrorKind` for the `Database` variant:
    /// - `Unavailable` and `Transaction` are retryable (storage hiccup or txn conflict).
    /// - `Closed`, `Invalid`, `Data`, and `Internal` are permanent.
    /// - All other `StoreError` variants are permanent.
    pub fn is_retryable(&self) -> bool {
        match self {
            StoreError::Database(e) => {
                matches!(e.kind(), ErrorKind::Unavailable | ErrorKind::Transaction,)
            }
            StoreError::Unavailable(_) => true,
            _ => false,
        }
    }

    /// Whether the database has stopped (see `CacheStore::failed`), so no
    /// operation on it will succeed again.
    pub fn is_closed(&self) -> bool {
        matches!(self, StoreError::Database(e) if matches!(e.kind(), ErrorKind::Closed(_)))
    }
}

impl From<slatedb_utils::Error> for StoreError {
    fn from(e: slatedb_utils::Error) -> Self {
        match e {
            slatedb_utils::Error::Refused(refused) => refused.into(),
            slatedb_utils::Error::Db(e) => e.into(),
        }
    }
}

impl From<write_admission::Refused> for StoreError {
    fn from(refused: write_admission::Refused) -> Self {
        match refused {
            write_admission::Refused::DiskFull { free, reserve } => {
                StoreError::DiskFull { free, reserve }
            }
            write_admission::Refused::Behind { waited } => StoreError::Behind { waited },
        }
    }
}

impl From<reapi_cas::CompressionError> for StoreError {
    fn from(e: reapi_cas::CompressionError) -> Self {
        StoreError::CompressionFailed(e.0)
    }
}

impl From<slatedb::Error> for StoreError {
    fn from(e: slatedb::Error) -> Self {
        StoreError::Database(e)
    }
}

/// Result type alias for storage operations.
pub type Result<T> = std::result::Result<T, StoreError>;
