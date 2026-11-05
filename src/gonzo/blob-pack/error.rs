// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The one error type of the crate.

use std::fmt;

/// Which checksummed region of a pack failed its check.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Region {
    /// The fixed-size header at the start of the pack.
    Header,
    /// The entry records, pack ID and creation time near the end.
    Footer,
    /// The fixed-size trailer that locates the footer.
    Trailer,
    /// One entry's stored bytes.
    Entry,
}

impl fmt::Display for Region {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Region::Header => "header",
            Region::Footer => "footer",
            Region::Trailer => "trailer",
            Region::Entry => "entry",
        })
    }
}

/// Everything that can go wrong building or reading a pack.
///
/// Errors about the bytes of a pack (`BadMagic`, `Checksum`, `Malformed`,
/// `Truncated`, `SizeMismatch`, `Zstd`, `Digest`) mean the bytes are not a
/// pack this crate wrote, or were damaged after it wrote them. Readers
/// never return bytes alongside them.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    /// The magic number at the start or end of a region is wrong, so the
    /// bytes are not a pack, or not the end of one.
    #[error("bad magic number in the pack {0}")]
    BadMagic(Region),

    /// A region's CRC-32C does not match its bytes.
    #[error("{region} checksum mismatch: stored {stored:#010x}, computed {computed:#010x}")]
    Checksum {
        region: Region,
        stored: u32,
        computed: u32,
    },

    /// A checksummed region decoded to values that cannot describe a pack,
    /// such as entries that overlap or a footer that does not end where the
    /// trailer begins.
    #[error("malformed pack: {0}")]
    Malformed(String),

    /// Fewer bytes than the format needs: a short pack, a short range, or a
    /// source that ended early.
    #[error("truncated: needed {needed} bytes, got {got}")]
    Truncated { needed: u64, got: u64 },

    /// The tail handed to a footer parse does not reach back to the start
    /// of the footer. Fetch at least `needed` bytes from the end and parse
    /// again.
    #[error("the tail holds {got} bytes but the trailer and footer take {needed}")]
    TailTooShort { needed: u64, got: u64 },

    /// An entry decoded to a different number of bytes than its size, or a
    /// writer was fed a different number of bytes than it was promised.
    #[error("size mismatch: expected {expected} bytes, got {got}")]
    SizeMismatch { expected: u64, got: u64 },

    /// A zstd entry is not exactly one complete frame recording its content
    /// size, or zstd rejected it.
    #[error("bad zstd entry: {0}")]
    Zstd(String),

    /// Bytes do not hash to the digest they were stored or offered under.
    #[error("digest mismatch for {0}")]
    Digest(String),

    /// The digest function code is one this crate cannot hash with. Packs
    /// may carry such entries; only verifying their contents needs a hash.
    #[error("cannot verify digest function {0}")]
    UnsupportedDigestFunction(u8),

    /// An argument the caller passed is unusable, such as a zero part size.
    #[error("invalid argument: {0}")]
    Invalid(String),

    /// A byte source failed.
    #[error("source: {0}")]
    Source(#[from] std::io::Error),

    /// The writer already failed or finished, so it can take no more.
    #[error("the writer can take no more input after an error")]
    Poisoned,
}

impl Error {
    pub(crate) fn malformed(message: impl Into<String>) -> Self {
        Error::Malformed(message.into())
    }

    pub(crate) fn invalid(message: impl Into<String>) -> Self {
        Error::Invalid(message.into())
    }

    /// Whether the error says the bytes are damaged or not a pack, as
    /// opposed to a caller mistake or a failing source.
    pub fn is_corruption(&self) -> bool {
        matches!(
            self,
            Error::BadMagic(_)
                | Error::Checksum { .. }
                | Error::Malformed(_)
                | Error::Truncated { .. }
                | Error::SizeMismatch { .. }
                | Error::Zstd(_)
                | Error::Digest(_)
        )
    }
}

/// The crate's result type.
pub type Result<T, E = Error> = std::result::Result<T, E>;
