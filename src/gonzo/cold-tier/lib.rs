// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The cold tier: immutable packs (see `blob_pack`) in an S3 bucket, or in a
//! local directory standing in for one, behind one interface.
//!
//! This crate knows packs only as objects with IDs. What is in them, which
//! blobs point where, and who may ask for a grant are for its callers.
//!
//! # Keys
//!
//! A pack lives at `<root>/packs/<hh>/<pack id>`, where `<root>` is a
//! configurable prefix (possibly empty), `hh` is the pack ID's
//! [`shard`](blob_pack::PackId::shard) as two hex digits, and the ID is its
//! 32 hex digits. [`Layout`] maps IDs to keys and back. Listings go shard by
//! shard and report anything else they find under a shard (temporary
//! files, foreign keys) in [`Listing::other`] instead of failing on it.
//!
//! # Two sides
//!
//! The **credentialed side**, the leader, implements [`ColdTier`]: it puts
//! whole packs, create-only, so a pack ID is written at most once and a
//! pack is never replaced; it runs multipart uploads for large single-blob
//! packs ([`PART_LEN`] parts), whose completion is create-only too; it reads
//! any byte range, including a suffix range that fetches the trailer and
//! footer and learns the pack's length without a HEAD; it stats, lists all
//! 256 shards with sizes and modification times ([`list_all`], for the
//! orphan sweep), and deletes idempotently. [`S3Tier`] is the S3 backend
//! and [`DirTier`] the directory one.
//!
//! The leader also issues [`Grant`]s: access to one pack ([`Access`]: read
//! any range, create it, or upload one part) for a lifetime it chooses, by
//! default an hour in gonzo's design. An S3 grant is a presigned request;
//! a directory grant says "go through node X", where X is an opaque value
//! the directory's owner configured, and carries the node's MAC so it cannot
//! be forged or altered. Grants are plain data, so any protocol can carry
//! them.
//!
//! The **holder side**, a node with no credentials, carries out grants with
//! a [`Holder`]: presigned ones straight to S3 through
//! `s3_client::PresignedClient`, node ones through a [`Proxy`] the caller
//! supplies, which delivers them to the node, where
//! [`DirTier::serve_put`] and its siblings run them. [`Loopback`] is the
//! in-process proxy. The holder refuses expired grants and grants used for
//! another operation before sending anything, and the issuer refuses them
//! again on its side.
//!
//! # Committing a holder's upload
//!
//! A presigned create-only PUT whose first attempt took effect but whose
//! response was lost is retried, and the retry fails its own precondition:
//! the holder sees [`ErrorKind::AlreadyExists`] for its own pack. The holder
//! cannot tell, so the leader decides at CommitPack with [`check_pack`]: it
//! never records a location in a pack that is not there. The node claims
//! the pack's length and its trailer's footer length and CRC
//! ([`PackClaim`]). One suffix read returns the footer, the trailer and the
//! stored length; the length, the trailer and the footer CRC (which covers
//! the pack ID and every entry record) must match the claim and the footer's
//! pack ID the key's. The check returns the footer as stored, so the
//! records the leader writes describe what the bucket holds.
//!
//! # Directory atomicity
//!
//! A put writes a temporary file in the shard's directory, `fdatasync`s
//! it, publishes it with `renameat2(RENAME_NOREPLACE)` (or `link`, which
//! also fails on an existing name), and `fsync`s the directory. The pack
//! appears in one step, after its bytes are durable, so it is visible
//! complete or not at all, and exactly one of several concurrent puts of
//! one ID wins. A crash leaves at most a temporary file, which listings
//! report as temporary and [`DirTier::clean`] removes once it is older
//! than any write in progress. Multipart uploads stage their parts and
//! publish the assembled pack the same way. Reads are positioned reads on
//! the blocking pool. Deletes unlink and `fsync` the directory.
//!
//! # Errors
//!
//! Every backend and every grant path reports the same [`ErrorKind`] for
//! the same situation: [`NotFound`](ErrorKind::NotFound) (a reader drops a
//! cached location), [`AlreadyExists`](ErrorKind::AlreadyExists),
//! [`InvalidRange`](ErrorKind::InvalidRange),
//! [`Expired`](ErrorKind::Expired) and [`Refused`](ErrorKind::Refused)
//! grants, [`Unavailable`](ErrorKind::Unavailable) (transient, nothing
//! changed), [`OutcomeUnknown`](ErrorKind::OutcomeUnknown) (a write that
//! may have taken effect), [`Mismatch`](ErrorKind::Mismatch) (from the
//! commit check), [`Invalid`](ErrorKind::Invalid) arguments and
//! [`Other`](ErrorKind::Other). Presigned URLs and grant tokens are bearer
//! credentials and never appear in errors or `Debug` output.

mod dir;
mod error;
mod grant;
mod layout;
mod s3;
mod tier;

pub use dir::{Cleaned, DirFault, DirOptions, DirTier, FAULT_POINTS, Loopback, Publish, UPLOADS};
pub use error::{Error, ErrorKind, Result};
pub use grant::{Access, Grant, Holder, Operation, Proxy, Via};
pub use layout::{KeyKind, Layout, PACKS, TEMP_PREFIX};
pub use s3::{CONTENT_TYPE, S3Tier};
pub use tier::{
    ByteRange, ColdTier, Listed, Listing, MAX_GRANT_LIFETIME, MAX_PARTS, MIN_PART_LEN, PART_LEN,
    PackClaim, PackStat, PartTag, RangeRead, Unlisted, Upload, check_pack, check_tail, list_all,
};

#[cfg(test)]
mod test_support;

#[cfg(test)]
mod test_suite;

#[cfg(test)]
mod test_model_core;

#[cfg(test)]
mod test_model;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_props;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_dir;

#[cfg(test_module_chaos3)]
mod test_chaos3;
