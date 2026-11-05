// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Pack IDs: 16 bytes ordered by creation time.

use std::fmt;
use std::str::FromStr;

use crate::error::Error;

/// The identifier of a pack, laid out like a ULID: a 48-bit big-endian
/// Unix timestamp in milliseconds, then 80 random bits.
///
/// Byte order, numeric order and the order of the [`Display`] strings all
/// agree, and all sort by creation time first, so GC finds the oldest packs
/// as a prefix of a listing. The crate never chooses an ID: the leader
/// allocates them, which keeps randomness and clocks out of this crate and
/// makes packs reproducible from their inputs.
///
/// The string form is 32 lowercase hex digits, fixed width, safe in any S3
/// key and sorted like the bytes. [`PackId::shard`] picks a key prefix from
/// the random bits, so packs made in the same millisecond spread out.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Default)]
pub struct PackId([u8; 16]);

/// The largest timestamp a pack ID holds, in milliseconds: 48 bits, which
/// lasts until the year 10889.
pub const MAX_PACK_ID_TIMESTAMP_MS: u64 = (1 << 48) - 1;

impl PackId {
    /// The ID with this timestamp and these random bits.
    ///
    /// Fails if `timestamp_ms` exceeds [`MAX_PACK_ID_TIMESTAMP_MS`].
    pub fn new(timestamp_ms: u64, random: [u8; 10]) -> Result<Self, Error> {
        if timestamp_ms > MAX_PACK_ID_TIMESTAMP_MS {
            return Err(Error::invalid(format!(
                "pack ID timestamp {timestamp_ms} does not fit in 48 bits"
            )));
        }
        let mut bytes = [0; 16];
        bytes[..6].copy_from_slice(&timestamp_ms.to_be_bytes()[2..]);
        bytes[6..].copy_from_slice(&random);
        Ok(PackId(bytes))
    }

    /// The ID with these raw bytes, as read from a pack.
    pub const fn from_bytes(bytes: [u8; 16]) -> Self {
        PackId(bytes)
    }

    /// The raw bytes, as stored in a pack.
    pub const fn as_bytes(&self) -> &[u8; 16] {
        &self.0
    }

    /// The creation time, in milliseconds since the Unix epoch.
    pub fn timestamp_ms(&self) -> u64 {
        let mut be = [0; 8];
        be[2..].copy_from_slice(&self.0[..6]);
        u64::from_be_bytes(be)
    }

    /// The 80 random bits.
    pub fn random(&self) -> [u8; 10] {
        let mut random = [0; 10];
        random.copy_from_slice(&self.0[6..]);
        random
    }

    /// A byte taken from the random bits, for spreading keys over 256
    /// prefixes (`packs/<hh>/<id>`).
    pub fn shard(&self) -> u8 {
        self.0[15]
    }

    /// The smallest ID with this timestamp, for range scans by time.
    pub fn min_at(timestamp_ms: u64) -> Result<Self, Error> {
        PackId::new(timestamp_ms, [0; 10])
    }
}

impl fmt::Display for PackId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        for byte in self.0 {
            write!(f, "{byte:02x}")?;
        }
        Ok(())
    }
}

impl fmt::Debug for PackId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PackId({self})")
    }
}

impl FromStr for PackId {
    type Err = Error;

    /// Parse the 32 lowercase hex digits [`Display`] writes. Uppercase is
    /// refused, so each ID has exactly one spelling and one S3 key.
    fn from_str(s: &str) -> Result<Self, Error> {
        let digits = s.as_bytes();
        if digits.len() != 32 {
            return Err(Error::invalid(format!(
                "a pack ID is 32 hex digits, not {:?}",
                s
            )));
        }
        let nibble = |c: u8| match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            _ => None,
        };
        let mut bytes = [0; 16];
        for (i, byte) in bytes.iter_mut().enumerate() {
            match (nibble(digits[2 * i]), nibble(digits[2 * i + 1])) {
                (Some(hi), Some(lo)) => *byte = hi << 4 | lo,
                _ => {
                    return Err(Error::invalid(format!(
                        "a pack ID is lowercase hex, not {s:?}"
                    )));
                }
            }
        }
        Ok(PackId(bytes))
    }
}
