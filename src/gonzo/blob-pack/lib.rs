// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The cold-tier pack format: immutable objects of many blobs, written to
//! object storage once and read back with ranged GETs.
//!
//! This crate is the format alone, with no I/O of its own: an in-memory
//! writer ([`PackBuilder`]) for packs of many blobs, a streamed writer
//! ([`StreamWriter`]) that cuts one large blob's pack into multipart parts,
//! readers for whole packs ([`Pack`]), for packs behind a byte source
//! ([`PackReader`]) and for single entries fetched by location
//! ([`read_entry`], [`EntryDecoder`]), and the planner that merges nearby
//! entries into few ranges ([`plan`]).
//!
//! # Layout
//!
//! A pack is four regions, back to back. Integers are little-endian unless
//! marked otherwise; offsets are from the start of the pack.
//!
//! ```text
//! header   36 bytes          magic, pack ID, creation time, header CRC
//! entries  variable          each blob's stored bytes, nothing between
//! footer   28 + 62 n bytes   pack ID, creation time, n, n entry records
//! trailer  32 bytes          footer offset and length, footer CRC, trailer CRC, magic
//! ```
//!
//! **Header**, at offset 0:
//!
//! | Offset | Size | Field                                              |
//! | ------ | ---- | -------------------------------------------------- |
//! | 0      | 8    | magic, ASCII `GZPACK01`                            |
//! | 8      | 16   | pack ID ([`PackId`]: 48-bit big-endian ms, random) |
//! | 24     | 8    | creation time, u64, ms since the Unix epoch        |
//! | 32     | 4    | CRC-32C of bytes 0..32, u32                        |
//!
//! **Entries** start at offset 36 and are stored in footer order with no
//! gaps, padding or framing, so the entries end exactly where the footer
//! begins. An entry is either the blob's bytes (codec 0, raw) or exactly
//! one complete zstd frame whose header records the blob's size as its
//! content size, with no zstd checksum and no skippable frames (codec 1).
//! A zstd entry is therefore valid REAPI `compressed-blobs/zstd` content as
//! it stands. A 0-byte blob is a raw entry of no bytes.
//!
//! **Footer**, at the trailer's footer offset:
//!
//! | Offset | Size   | Field                                      |
//! | ------ | ------ | ------------------------------------------ |
//! | 0      | 16     | pack ID, equal to the header's             |
//! | 16     | 8      | creation time, u64, equal to the header's  |
//! | 24     | 4      | entry count n, u32                         |
//! | 28     | 62 × n | entry records, in pack order               |
//!
//! Each entry record:
//!
//! | Offset | Size | Field                                                   |
//! | ------ | ---- | ------------------------------------------------------- |
//! | 0      | 1    | digest function ([`DigestFunction`]: the REAPI number)  |
//! | 1      | 32   | hash                                                    |
//! | 33     | 8    | size, u64: the blob's length                            |
//! | 41     | 8    | offset, u64: where the stored bytes start               |
//! | 49     | 8    | stored length, u64                                      |
//! | 57     | 1    | codec: 0 raw, 1 zstd                                    |
//! | 58     | 4    | CRC-32C of the stored bytes, u32                        |
//!
//! **Trailer**, the last 32 bytes:
//!
//! | Offset | Size | Field                                   |
//! | ------ | ---- | --------------------------------------- |
//! | 0      | 8    | footer offset, u64                      |
//! | 8      | 8    | footer length, u64 (28 + 62 n)          |
//! | 16     | 4    | CRC-32C of the footer, u32              |
//! | 20     | 4    | CRC-32C of trailer bytes 0..20, u32     |
//! | 24     | 8    | magic, ASCII `GZPACK01`                 |
//!
//! The magic's digits are the version; a different layout gets a new
//! magic. Every CRC is CRC-32C (Castagnoli), see [`crc32c`].
//!
//! # Checks
//!
//! Every byte of a pack is in exactly one checked region, and every read
//! checks the regions it touches before returning anything:
//!
//! - The trailer's own CRC covers its fields, its magic is compared, and
//!   its footer must end exactly where the trailer starts in a pack of the
//!   known length, which catches truncation and appended bytes.
//! - The footer's CRC is in the trailer. Parsing it also checks that its
//!   length fits its entry count, that every codec and function code is
//!   known, that raw entries store exactly their size, and that the entries
//!   tile `36..footer offset` exactly, in order. The pack ID in the footer
//!   lets a reader that fetched only the tail check it read the right pack.
//! - The header has its own CRC, and a whole-pack verify requires the
//!   header and footer to agree on ID and creation time, which catches a
//!   footer spliced from another pack.
//! - Each entry's stored bytes have a CRC-32C, which the footer records
//!   and the index copies into the blob's [`Location`]. A reader holding
//!   only a location and the fetched range checks length and CRC before
//!   decoding, then that the entry decodes to exactly the blob's size.
//!   [`read_entry_verified`] also hashes the result against its digest,
//!   which the cold-tier reader should use (or hash as it writes): the CRC
//!   guards against damage cheaply, before any decompression, while only
//!   the digest proves the bytes are the blob.
//!
//! CRC-32C catches every burst of up to 32 damaged bits, so any single
//! damaged byte anywhere is always caught; wider damage escapes a CRC with
//! probability 2^-32, and a digest check, never.
//!
//! zstd decoding is bounded by the blob's size: a frame must declare that
//! size, must be the whole entry, and decodes into a buffer of exactly that
//! size, so damaged input cannot make a reader allocate more.
//!
//! # Writers
//!
//! Both writers produce the same format and, from the same blob, the same
//! bytes: they apply one [`CompressionPolicy`] and feed zstd identical
//! pieces. Packs are reproducible: the bytes depend only on the pack ID,
//! the creation time, the blobs in order and the configuration (and the
//! zstd version). Sizes and thresholds are [`PackConfig`] parameters, not
//! part of the format.

mod builder;
mod codec;
mod config;
mod digest;
mod error;
mod format;
mod id;
mod plan;
mod read;
mod stream;

pub use builder::{FinishedPack, PackBuilder};
pub use codec::{EntryDecoder, check_stored, read_entry, read_entry_verified};
pub use config::{CompressionPolicy, PackConfig};
pub use digest::{Digest, DigestFunction};
pub use error::{Error, Region, Result};
pub use format::{
    Codec, Entry, FOOTER_ENTRY_LEN, FOOTER_FIXED_LEN, Footer, HEADER_LEN, LOCATION_LEN, Location,
    MAGIC, MIN_PACK_LEN, PackMeta, TRAILER_LEN, Trailer, crc32c,
};
pub use id::{MAX_PACK_ID_TIMESTAMP_MS, PackId};
pub use plan::{FetchRange, Plan, PlanConfig, Span, plan};
pub use read::{Pack, PackReader, ReadAt, TAIL_GUESS, read_exact_at};
pub use stream::{Part, StreamFinished, StreamWriter};

#[cfg(test)]
mod test_helpers;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_gen;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_format;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_props;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_corruption;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_planner;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_faults;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_stateful;

#[cfg(all(test, not(test_module_chaos3)))]
mod test_throughput;

#[cfg(test_module_chaos3)]
mod test_chaos3;
