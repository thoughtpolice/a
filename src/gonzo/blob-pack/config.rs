// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Writer parameters. None of them is part of the format: a reader needs
//! none of them, and packs written under any settings read the same way.

use crate::error::{Error, Result};

const MIB: u64 = 1024 * 1024;

/// When to store an entry as zstd.
///
/// The rule is deterministic, and both writers apply it identically, so a
/// blob is stored as the same bytes whichever writer takes it:
///
/// - Blobs shorter than `min_size` are stored raw; a frame's own overhead
///   would eat most of any saving.
/// - The *sample* is the first `sample_len` bytes of the blob, or the whole
///   blob if it is no longer. A prefix is the only sample the streamed
///   writer can take without holding the whole blob, and using the same
///   one everywhere is what makes the two writers agree.
/// - The sample is compressed at `level`. If that saves at least
///   `min_saving_percent` of the sample's size, the blob is stored as zstd,
///   otherwise raw. When the sample is the whole blob, the compressed
///   sample is the stored entry, so the saving is exact. When it is not,
///   the sample's verdict stands for the rest, so an occasional large blob
///   whose tail compresses worse than its head saves less than the
///   threshold (zstd bounds the worst case to a few bytes per 128 KiB
///   block beyond raw).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CompressionPolicy {
    /// The zstd level, 1 to 22 (negative levels select zstd's fast modes).
    pub level: i32,
    /// The smallest saving, as a percentage of the sample, that makes a
    /// blob worth compressing.
    pub min_saving_percent: u8,
    /// The length of the prefix that decides. Must be at least 1.
    pub sample_len: u64,
    /// Blobs shorter than this are always raw.
    pub min_size: u64,
}

impl Default for CompressionPolicy {
    fn default() -> Self {
        CompressionPolicy {
            level: 3,
            min_saving_percent: 10,
            sample_len: 128 * 1024,
            min_size: 64,
        }
    }
}

impl CompressionPolicy {
    /// Whether `compressed` bytes are enough of a saving over `raw`.
    pub(crate) fn worth_it(&self, compressed: u64, raw: u64) -> bool {
        // Widened so that no size can overflow.
        (compressed as u128) * 100 <= (raw as u128) * (100 - self.min_saving_percent as u128)
    }

    fn validate(&self) -> Result<()> {
        if self.min_saving_percent > 100 {
            return Err(Error::invalid("min_saving_percent is a percentage"));
        }
        if self.sample_len == 0 {
            return Err(Error::invalid("sample_len must be at least 1"));
        }
        let (min, max) = zstd::compression_level_range().into_inner();
        if !(min..=max).contains(&self.level) {
            return Err(Error::invalid(format!(
                "zstd level {} is outside {min}..={max}",
                self.level
            )));
        }
        Ok(())
    }
}

/// How packs are built.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PackConfig {
    /// The size an in-memory pack aims at: [`PackBuilder::is_full`] says
    /// so once the finished pack would reach it. Default 32 MiB, one
    /// presigned PUT.
    ///
    /// [`PackBuilder::is_full`]: crate::PackBuilder::is_full
    pub target_len: u64,
    /// Blobs at least this large get a pack of their own through the
    /// [`StreamWriter`](crate::StreamWriter). Default 16 MiB.
    pub own_pack_min: u64,
    /// The size of the parts a streamed pack is cut into for a multipart
    /// upload; the last part may be shorter. Default 16 MiB. S3 requires at
    /// least 5 MiB for every part but the last, and at most 10,000 parts.
    pub part_len: u64,
    /// When to compress; `None` stores everything raw.
    pub compression: Option<CompressionPolicy>,
    /// Hash every blob as it is added and refuse it unless it matches its
    /// digest (for SHA-256 and BLAKE3; other functions are refused while
    /// this is on). Offload is when a blob gets its durable copy, so a
    /// local disk error caught here would otherwise be a blob lost later.
    /// Default on.
    pub verify_digests: bool,
}

impl Default for PackConfig {
    fn default() -> Self {
        PackConfig {
            target_len: 32 * MIB,
            own_pack_min: 16 * MIB,
            part_len: 16 * MIB,
            compression: Some(CompressionPolicy::default()),
            verify_digests: true,
        }
    }
}

impl PackConfig {
    /// Whether a blob of `size` bytes should get a pack of its own.
    pub fn wants_own_pack(&self, size: u64) -> bool {
        size >= self.own_pack_min
    }

    pub(crate) fn validate(&self) -> Result<()> {
        if self.part_len == 0 {
            return Err(Error::invalid("part_len must be at least 1"));
        }
        if let Some(policy) = &self.compression {
            policy.validate()?;
        }
        Ok(())
    }
}
