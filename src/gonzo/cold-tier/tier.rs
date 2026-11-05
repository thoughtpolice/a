// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The interface to the bucket's packs, and what every backend shares.

use std::ops::Range;
use std::time::{Duration, SystemTime};

use async_trait::async_trait;
use blob_pack::{FOOTER_FIXED_LEN, Footer, HEADER_LEN, MIN_PACK_LEN, PackId, TRAILER_LEN, Trailer};
use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};

pub use s3_client::ByteRange;

use crate::error::{Error, ErrorKind, Result};
use crate::grant::{Access, Grant};
use crate::layout::Layout;

/// The part size for packs uploaded in parts: a blob of this size or more
/// gets a pack of its own, sent in parts of this size.
pub const PART_LEN: u64 = 16 << 20;

/// The smallest part S3 accepts, except for the last part of an upload.
/// The directory backend enforces the same limit by default.
pub const MIN_PART_LEN: u64 = 5 << 20;

/// The most parts an upload can have, as in S3.
pub const MAX_PARTS: u32 = 10_000;

/// The longest a grant can last, as for an S3 presigned URL.
pub const MAX_GRANT_LIFETIME: Duration = s3_client::MAX_PRESIGNED_EXPIRY;

/// Bytes read from a pack.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RangeRead {
    pub bytes: Bytes,
    /// Where in the pack `bytes` are.
    pub range: Range<u64>,
    /// The length of the whole pack. A suffix read of the trailer and
    /// footer learns it this way, without a separate stat.
    pub pack_len: u64,
}

/// What a stat reports about a pack.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PackStat {
    pub len: u64,
    /// When it was written, if the backend knows.
    pub modified: Option<SystemTime>,
}

/// A pack found by a listing.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Listed {
    pub id: PackId,
    pub len: u64,
    pub modified: Option<SystemTime>,
}

/// Something in a shard that is not a pack.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Unlisted {
    /// Its key, as [`Layout`] would spell it.
    pub key: String,
    pub len: u64,
    pub modified: Option<SystemTime>,
    /// Whether it is a temporary file of the directory backend's or
    /// anything else.
    pub temporary: bool,
}

/// The contents of one or more shards, in key order.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Listing {
    pub packs: Vec<Listed>,
    /// Whatever else is there, which a listing reports and never fails on.
    pub other: Vec<Unlisted>,
}

/// A multipart upload of one pack, as `create_upload` returns it.
///
/// Plain data, so the leader can hand it to the node uploading the parts.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct Upload {
    pub pack: PackId,
    /// The backend's ID for the upload.
    pub upload_id: String,
    /// A random value stored with the upload, by which a replayed
    /// completion recognizes the pack it made.
    pub token: String,
}

/// An uploaded part, to complete an upload with.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct PartTag {
    /// The part's number, from 1.
    pub number: u32,
    /// The backend's tag for the part's contents.
    pub e_tag: String,
}

/// The bucket's packs, from the side that holds credentials.
///
/// Packs are immutable and written at most once: `put` and
/// `complete_upload` create a pack only where there is none, so no pack is
/// ever replaced. A pack is visible complete or not at all. `delete` and
/// `abort_upload` are idempotent. Errors carry an [`ErrorKind`] that is the
/// same for the same situation in every backend.
#[async_trait]
pub trait ColdTier: Send + Sync {
    /// Where this tier's packs are.
    fn layout(&self) -> &Layout;

    /// Write `bytes` as pack `id`, failing with
    /// [`ErrorKind::AlreadyExists`] if there is a pack under that ID.
    /// Packs are never empty.
    async fn put(&self, id: PackId, bytes: Bytes) -> Result<()>;

    /// Read `range` of pack `id`. A bounded range that runs past the end
    /// stops at the end and a suffix longer than the pack reads all of it;
    /// a range that starts at or past the end fails with
    /// [`ErrorKind::InvalidRange`], and an empty one with
    /// [`ErrorKind::Invalid`].
    async fn read(&self, id: PackId, range: ByteRange) -> Result<RangeRead>;

    /// Whether pack `id` exists, and its length.
    async fn stat(&self, id: PackId) -> Result<Option<PackStat>>;

    /// Every pack in shard `shard`, and whatever else is there.
    async fn list_shard(&self, shard: u8) -> Result<Listing>;

    /// Delete pack `id`. Deleting a pack that is not there succeeds.
    async fn delete(&self, id: PackId) -> Result<()>;

    /// Start a multipart upload of pack `id`. Nothing is visible until it
    /// completes.
    async fn create_upload(&self, id: PackId) -> Result<Upload>;

    /// Upload part `number` (from 1) of `upload`. Uploading a part again
    /// replaces it. Every part but the last must be at least
    /// [`MIN_PART_LEN`] long by the time the upload completes.
    async fn upload_part(&self, upload: &Upload, number: u32, body: Bytes) -> Result<PartTag>;

    /// Complete `upload` from `parts`, numbered 1 to n in order, whose
    /// lengths add up to `len`, as a pack only where there is none. A
    /// pack in the way fails with [`ErrorKind::AlreadyExists`] and leaves
    /// the upload to abort.
    async fn complete_upload(&self, upload: &Upload, parts: &[PartTag], len: u64) -> Result<()>;

    /// Abandon `upload` and its parts. Aborting an upload that is gone
    /// succeeds.
    async fn abort_upload(&self, upload: &Upload) -> Result<()>;

    /// A grant of `access` to pack `id` for `lifetime`, for a node with no
    /// credentials to carry out with a [`Holder`](crate::Holder).
    /// Lifetimes run from 1 second to [`MAX_GRANT_LIFETIME`].
    fn grant(&self, id: PackId, access: Access, lifetime: Duration) -> Result<Grant>;
}

/// What a node claims about a pack it uploaded, for the leader to check
/// with [`check_pack`] before recording anything that points into it.
///
/// These are the trailer's fields and the pack's length, which the node
/// knows once it has built the pack, and which together pin down the
/// footer: its length, its CRC-32C (which covers the pack ID and every
/// entry record) and where it sits.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct PackClaim {
    pub len: u64,
    pub footer_len: u64,
    pub footer_crc32c: u32,
}

impl PackClaim {
    /// The claim for a whole pack.
    pub fn of_pack(pack: &[u8]) -> Result<Self> {
        Self::of_tail(pack, pack.len() as u64)
    }

    /// The claim for a pack of `len` bytes ending in `tail`, which holds
    /// at least the trailer: what a streamed writer's last parts give.
    pub fn of_tail(tail: &[u8], len: u64) -> Result<Self> {
        let at = tail
            .len()
            .checked_sub(TRAILER_LEN as usize)
            .ok_or_else(|| Error::invalid("a pack ends in a 32-byte trailer"))?;
        let trailer = Trailer::parse(&tail[at..], len)
            .map_err(|e| Error::invalid(format!("not the end of a pack: {e}")))?;
        Ok(PackClaim {
            len,
            footer_len: trailer.footer_len,
            footer_crc32c: trailer.footer_crc32c,
        })
    }

    /// How many bytes at the end of the pack the footer and trailer take.
    pub fn tail_len(&self) -> u64 {
        self.footer_len.saturating_add(TRAILER_LEN)
    }
}

/// Check that pack `id` is in place and is the pack `claim` describes,
/// returning its footer.
///
/// This is what the leader runs at CommitPack, before it records any
/// location in the pack (rule I1). One suffix read fetches the footer and
/// trailer, and reports the pack's length on the way; the length, the
/// trailer, the footer's CRC-32C and the pack ID in the footer must all be
/// what the node claimed. A presigned create-only PUT that was replayed
/// reports a failed precondition even when the pack is the node's own; this
/// check is what tells the two apart. The footer comes from the bucket,
/// not the node, so records built from it point at what is really there.
///
/// Fails with [`ErrorKind::NotFound`] if no pack is there and
/// [`ErrorKind::Mismatch`] if another one is.
pub async fn check_pack<T: ColdTier + ?Sized>(
    tier: &T,
    id: PackId,
    claim: &PackClaim,
) -> Result<Footer> {
    validate_claim(claim)?;
    let read = tier.read(id, ByteRange::Suffix(claim.tail_len())).await?;
    check_tail(id, claim, &read.bytes, read.pack_len)
}

/// The checks of [`check_pack`] on `tail`, the last bytes of a pack of
/// `pack_len` bytes stored as `id`, however they were fetched.
pub fn check_tail(id: PackId, claim: &PackClaim, tail: &[u8], pack_len: u64) -> Result<Footer> {
    validate_claim(claim)?;
    let mismatch = |what: String| Error::new(ErrorKind::Mismatch, format!("pack {id}: {what}"));
    if pack_len != claim.len {
        return Err(mismatch(format!(
            "{pack_len} bytes are stored but {} were claimed",
            claim.len
        )));
    }
    let tail_len = claim.tail_len();
    if (tail.len() as u64) < tail_len {
        return Err(mismatch(format!(
            "the stored tail is {} bytes, short of the {tail_len} claimed",
            tail.len()
        )));
    }
    let tail = &tail[tail.len() - tail_len as usize..];
    let (footer_bytes, trailer_bytes) = tail.split_at(claim.footer_len as usize);
    let trailer = Trailer::parse(trailer_bytes, pack_len)
        .map_err(|e| mismatch(format!("the stored trailer is not this pack's: {e}")))?;
    if trailer.footer_len != claim.footer_len || trailer.footer_crc32c != claim.footer_crc32c {
        return Err(mismatch(format!(
            "the stored footer is {} bytes with CRC {:#010x}, not the {} bytes with CRC \
             {:#010x} claimed",
            trailer.footer_len, trailer.footer_crc32c, claim.footer_len, claim.footer_crc32c
        )));
    }
    let footer = Footer::parse(footer_bytes, &trailer)
        .map_err(|e| mismatch(format!("the stored footer does not parse: {e}")))?;
    if footer.meta.id != id {
        return Err(mismatch(format!(
            "the stored footer is pack {}'s",
            footer.meta.id
        )));
    }
    Ok(footer)
}

/// Whether `claim` could describe any pack.
fn validate_claim(claim: &PackClaim) -> Result<()> {
    let fits = claim.len >= MIN_PACK_LEN
        && claim.footer_len >= FOOTER_FIXED_LEN
        && claim.tail_len() <= claim.len - HEADER_LEN;
    if !fits {
        return Err(Error::invalid(format!("{claim:?} describes no pack")));
    }
    Ok(())
}

/// Every pack in all 256 shards, and whatever else is in them, listing
/// up to `concurrency` shards at a time. This is what the orphan sweep
/// reads.
pub async fn list_all<T: ColdTier + ?Sized>(tier: &T, concurrency: usize) -> Result<Listing> {
    let mut shards: Vec<(u8, Listing)> = futures::stream::iter(0..=255u8)
        .map(|shard| async move { tier.list_shard(shard).await.map(|l| (shard, l)) })
        .buffer_unordered(concurrency.max(1))
        .try_collect()
        .await?;
    shards.sort_by_key(|(shard, _)| *shard);
    let mut all = Listing::default();
    for (_, listing) in shards {
        all.packs.extend(listing.packs);
        all.other.extend(listing.other);
    }
    Ok(all)
}

/// Refuse ranges that select nothing from any pack.
pub(crate) fn validate_range(range: &ByteRange) -> Result<()> {
    match range {
        ByteRange::Bounded(r) if r.end <= r.start => {
            Err(Error::invalid(format!("the range {r:?} is empty")))
        }
        ByteRange::Suffix(0) => Err(Error::invalid("a suffix range of 0 bytes is empty")),
        _ => Ok(()),
    }
}

/// The bytes `range` selects from a pack of `len` bytes.
pub(crate) fn resolve_range(range: &ByteRange, len: u64) -> Result<Range<u64>> {
    validate_range(range)?;
    let past = |start: u64| {
        Error::new(
            ErrorKind::InvalidRange,
            format!("the range starts at {start}, but the pack is {len} bytes long"),
        )
    };
    match *range {
        ByteRange::Bounded(ref r) if r.start >= len => Err(past(r.start)),
        ByteRange::Bounded(ref r) => Ok(r.start..r.end.min(len)),
        ByteRange::Offset(start) if start >= len => Err(past(start)),
        ByteRange::Offset(start) => Ok(start..len),
        ByteRange::Suffix(_) if len == 0 => Err(past(0)),
        ByteRange::Suffix(n) => Ok(len.saturating_sub(n)..len),
    }
}

/// Refuse part lists that cannot complete any upload.
pub(crate) fn validate_parts(parts: &[PartTag]) -> Result<()> {
    if parts.is_empty() || parts.len() > MAX_PARTS as usize {
        return Err(Error::invalid(format!(
            "an upload completes from 1 to {MAX_PARTS} parts, not {}",
            parts.len()
        )));
    }
    for (i, part) in parts.iter().enumerate() {
        if part.number as usize != i + 1 {
            return Err(Error::invalid(format!(
                "parts are numbered from 1 in order, but part {} is number {}",
                i + 1,
                part.number
            )));
        }
    }
    Ok(())
}

pub(crate) fn validate_part_number(number: u32) -> Result<()> {
    if number == 0 || number > MAX_PARTS {
        return Err(Error::invalid(format!(
            "part numbers run from 1 to {MAX_PARTS}, not {number}"
        )));
    }
    Ok(())
}

pub(crate) fn validate_lifetime(lifetime: Duration) -> Result<()> {
    if lifetime < Duration::from_secs(1) || lifetime > MAX_GRANT_LIFETIME {
        return Err(Error::invalid(format!(
            "a grant lasts from 1 second to 7 days, not {lifetime:?}"
        )));
    }
    Ok(())
}
