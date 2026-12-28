// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The one error type of the crate.

use std::sync::Arc;

use blob_pack::PackId;

pub type Result<T> = std::result::Result<T, Error>;

/// Why the index did not do as asked.
///
/// Cloneable, because everything that waited on one failed write gets it.
#[derive(Debug, Clone, thiserror::Error)]
pub enum Error {
    /// Refused before it began: the disk is nearly full, or writes are
    /// behind. Worth trying again later.
    #[error(transparent)]
    Refused(#[from] write_admission::Refused),
    #[error("the index's database failed: {0}")]
    Db(Arc<slatedb::Error>),
    /// The index has been closed, or its write loop has stopped.
    #[error("the index is closed")]
    Closed,
    /// The caller asked for something that makes no sense.
    #[error("{0}")]
    Invalid(String),
    /// The pack was never allocated, or its allocation was lost in a crash:
    /// its blobs have to be packed again.
    #[error("pack {0} is not allocated")]
    NotAllocated(PackId),
    /// The pack cannot be retired yet.
    #[error("{blobs} blobs are still read from pack {pack}")]
    StillReferenced { pack: PackId, blobs: usize },
    /// Only a retired pack's record can be forgotten.
    #[error("pack {0} is not retired")]
    NotRetired(PackId),
    /// There is an index here already.
    #[error("there is already an index at {0}")]
    Exists(String),
    /// There is no index here.
    #[error("there is no index at {0}")]
    Missing(String),
    /// The index was made by another version, or not made completely.
    #[error("the index's format is not one this version knows: {0}")]
    Format(String),
}

impl From<slatedb::Error> for Error {
    fn from(e: slatedb::Error) -> Self {
        Error::Db(Arc::new(e))
    }
}
