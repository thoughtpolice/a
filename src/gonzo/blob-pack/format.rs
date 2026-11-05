// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The fixed parts of a pack: header, footer records and trailer, and the
//! checks that tie them together. The byte layout is specified in the
//! crate documentation; this module is its single implementation.

use crate::digest::{Digest, DigestFunction};
use crate::error::{Error, Region, Result};
use crate::id::PackId;

/// The magic number that starts and ends every pack. The digits are the
/// format version: a new layout gets a new magic.
pub const MAGIC: [u8; 8] = *b"GZPACK01";

/// The size of the header, which is also the offset of the first entry.
pub const HEADER_LEN: u64 = 36;

/// The size of the trailer, the last bytes of every pack.
pub const TRAILER_LEN: u64 = 32;

/// The size of the footer's fixed part, before the entry records.
pub const FOOTER_FIXED_LEN: u64 = 28;

/// The size of one entry record in the footer.
pub const FOOTER_ENTRY_LEN: u64 = 62;

/// The size of a [`Location`] in its [`Location::to_bytes`] form.
pub const LOCATION_LEN: usize = 21;

/// The smallest possible pack: a header, an empty footer and a trailer.
pub const MIN_PACK_LEN: u64 = HEADER_LEN + FOOTER_FIXED_LEN + TRAILER_LEN;

/// CRC-32C (Castagnoli, the iSCSI polynomial), the checksum of every region.
///
/// CRC-32C detects every error burst of up to 32 bits, so any one damaged
/// byte (or any four adjacent ones) in a checksummed region is always
/// caught, and longer damage escapes with probability 2^-32. `crc-fast`
/// uses the CPU's CRC instructions, which keeps the check well above
/// memory bandwidth.
pub fn crc32c(data: &[u8]) -> u32 {
    crc_fast::checksum(crc_fast::CrcAlgorithm::Crc32Iscsi, data) as u32
}

/// An incremental CRC-32C, equal to [`crc32c`] over everything it was fed.
#[derive(Clone)]
pub(crate) struct Crc32c(crc_fast::Digest);

impl Crc32c {
    pub(crate) fn new() -> Self {
        Crc32c(crc_fast::Digest::new(crc_fast::CrcAlgorithm::Crc32Iscsi))
    }

    pub(crate) fn update(&mut self, data: &[u8]) {
        self.0.update(data);
    }

    pub(crate) fn finish(&self) -> u32 {
        self.0.finalize() as u32
    }
}

fn check(region: Region, stored: u32, data: &[u8]) -> Result<()> {
    let computed = crc32c(data);
    if computed != stored {
        return Err(Error::Checksum {
            region,
            stored,
            computed,
        });
    }
    Ok(())
}

fn u32_at(b: &[u8], at: usize) -> u32 {
    u32::from_le_bytes(b[at..at + 4].try_into().expect("four bytes"))
}

fn u64_at(b: &[u8], at: usize) -> u64 {
    u64::from_le_bytes(b[at..at + 8].try_into().expect("eight bytes"))
}

/// How an entry's bytes are stored.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Codec {
    /// The blob's bytes as they are.
    Raw,
    /// One complete zstd frame that records the blob's size as its content
    /// size, servable unchanged as REAPI `compressed-blobs/zstd`.
    Zstd,
}

impl Codec {
    /// The byte stored in a pack.
    pub const fn code(self) -> u8 {
        match self {
            Codec::Raw => 0,
            Codec::Zstd => 1,
        }
    }

    /// The codec with this byte.
    pub fn from_code(code: u8) -> Result<Self> {
        match code {
            0 => Ok(Codec::Raw),
            1 => Ok(Codec::Zstd),
            _ => Err(Error::malformed(format!("unknown codec {code}"))),
        }
    }
}

/// Where an entry's stored bytes are in a pack, and how to check them.
///
/// This is what an index record for a cold blob holds besides the pack ID
/// and the digest (whose size is the blob's size). The CRC-32C of the
/// stored bytes lets a reader that fetched only `offset..offset +
/// stored_len` check them before decoding, without the footer.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Location {
    /// The offset of the stored bytes from the start of the pack.
    pub offset: u64,
    /// The number of stored bytes.
    pub stored_len: u64,
    pub codec: Codec,
    /// The CRC-32C of the stored bytes.
    pub crc32c: u32,
}

impl Location {
    /// The stored bytes' range in the pack.
    pub fn range(&self) -> std::ops::Range<u64> {
        self.offset..self.offset + self.stored_len
    }

    /// A fixed 21-byte form for index records: offset (u64 LE), stored
    /// length (u64 LE), codec (u8), CRC-32C (u32 LE).
    pub fn to_bytes(&self) -> [u8; LOCATION_LEN] {
        let mut b = [0; LOCATION_LEN];
        b[0..8].copy_from_slice(&self.offset.to_le_bytes());
        b[8..16].copy_from_slice(&self.stored_len.to_le_bytes());
        b[16] = self.codec.code();
        b[17..21].copy_from_slice(&self.crc32c.to_le_bytes());
        b
    }

    /// The inverse of [`to_bytes`](Self::to_bytes).
    pub fn from_bytes(b: &[u8; LOCATION_LEN]) -> Result<Self> {
        let location = Location {
            offset: u64_at(b, 0),
            stored_len: u64_at(b, 8),
            codec: Codec::from_code(b[16])?,
            crc32c: u32_at(b, 17),
        };
        if location.offset.checked_add(location.stored_len).is_none() {
            return Err(Error::malformed("location ends past 2^64"));
        }
        Ok(location)
    }
}

/// One entry as the footer records it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct Entry {
    pub digest: Digest,
    pub location: Location,
}

impl Entry {
    /// Check the codec against the sizes: a raw entry stores exactly its
    /// size, and a zstd entry holds at least a frame header.
    pub(crate) fn validate(&self) -> Result<()> {
        let Location {
            stored_len, codec, ..
        } = self.location;
        match codec {
            Codec::Raw if stored_len != self.digest.size => Err(Error::malformed(format!(
                "a raw entry of {} bytes stores {stored_len}",
                self.digest.size
            ))),
            Codec::Zstd if stored_len < crate::codec::MIN_FRAME_LEN => Err(Error::malformed(
                format!("a zstd entry of {stored_len} bytes is shorter than any frame"),
            )),
            _ => Ok(()),
        }
    }

    pub(crate) fn encode(&self, out: &mut Vec<u8>) {
        out.push(self.digest.function.code());
        out.extend_from_slice(&self.digest.hash);
        out.extend_from_slice(&self.digest.size.to_le_bytes());
        out.extend_from_slice(&self.location.offset.to_le_bytes());
        out.extend_from_slice(&self.location.stored_len.to_le_bytes());
        out.push(self.location.codec.code());
        out.extend_from_slice(&self.location.crc32c.to_le_bytes());
    }

    fn decode(b: &[u8; FOOTER_ENTRY_LEN as usize]) -> Result<Self> {
        let function = DigestFunction::from_code(b[0])
            .map_err(|_| Error::malformed("entry with digest function 0"))?;
        let entry = Entry {
            digest: Digest::new(
                function,
                b[1..33].try_into().expect("32 bytes"),
                u64_at(b, 33),
            ),
            location: Location {
                offset: u64_at(b, 41),
                stored_len: u64_at(b, 49),
                codec: Codec::from_code(b[57])?,
                crc32c: u32_at(b, 58),
            },
        };
        entry.validate()?;
        Ok(entry)
    }
}

/// The pack's identity, recorded in both the header and the footer.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct PackMeta {
    pub id: PackId,
    /// When the pack was made, in milliseconds since the Unix epoch.
    pub created_ms: u64,
}

impl PackMeta {
    pub fn new(id: PackId, created_ms: u64) -> Self {
        PackMeta { id, created_ms }
    }

    pub(crate) fn encode_header(&self) -> [u8; HEADER_LEN as usize] {
        let mut b = [0; HEADER_LEN as usize];
        b[0..8].copy_from_slice(&MAGIC);
        b[8..24].copy_from_slice(self.id.as_bytes());
        b[24..32].copy_from_slice(&self.created_ms.to_le_bytes());
        let crc = crc32c(&b[0..32]);
        b[32..36].copy_from_slice(&crc.to_le_bytes());
        b
    }

    /// Parse and check the header at the start of a pack.
    pub fn parse_header(b: &[u8]) -> Result<Self> {
        if (b.len() as u64) < HEADER_LEN {
            return Err(Error::Truncated {
                needed: HEADER_LEN,
                got: b.len() as u64,
            });
        }
        if b[0..8] != MAGIC {
            return Err(Error::BadMagic(Region::Header));
        }
        check(Region::Header, u32_at(b, 32), &b[0..32])?;
        Ok(PackMeta {
            id: PackId::from_bytes(b[8..24].try_into().expect("16 bytes")),
            created_ms: u64_at(b, 24),
        })
    }
}

/// The trailer: where the footer is and its checksum.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Trailer {
    pub footer_offset: u64,
    pub footer_len: u64,
    pub footer_crc32c: u32,
}

impl Trailer {
    pub(crate) fn encode(&self) -> [u8; TRAILER_LEN as usize] {
        let mut b = [0; TRAILER_LEN as usize];
        b[0..8].copy_from_slice(&self.footer_offset.to_le_bytes());
        b[8..16].copy_from_slice(&self.footer_len.to_le_bytes());
        b[16..20].copy_from_slice(&self.footer_crc32c.to_le_bytes());
        let crc = crc32c(&b[0..20]);
        b[20..24].copy_from_slice(&crc.to_le_bytes());
        b[24..32].copy_from_slice(&MAGIC);
        b
    }

    /// Parse and check the last [`TRAILER_LEN`] bytes of a pack that is
    /// `pack_len` bytes long. The footer must sit between the header and
    /// the trailer and end where the trailer begins, so a pack that was
    /// truncated or extended fails here even if its last bytes look like
    /// a trailer.
    pub fn parse(b: &[u8], pack_len: u64) -> Result<Self> {
        if b.len() as u64 != TRAILER_LEN {
            return Err(Error::Truncated {
                needed: TRAILER_LEN,
                got: b.len() as u64,
            });
        }
        if b[24..32] != MAGIC {
            return Err(Error::BadMagic(Region::Trailer));
        }
        check(Region::Trailer, u32_at(b, 20), &b[0..20])?;
        let trailer = Trailer {
            footer_offset: u64_at(b, 0),
            footer_len: u64_at(b, 8),
            footer_crc32c: u32_at(b, 16),
        };
        let end = trailer
            .footer_offset
            .checked_add(trailer.footer_len)
            .and_then(|end| end.checked_add(TRAILER_LEN));
        if trailer.footer_offset < HEADER_LEN || end != Some(pack_len) {
            return Err(Error::malformed(format!(
                "a footer of {} bytes at {} does not end a pack of {pack_len} bytes",
                trailer.footer_len, trailer.footer_offset
            )));
        }
        if trailer.footer_len < FOOTER_FIXED_LEN
            || !(trailer.footer_len - FOOTER_FIXED_LEN).is_multiple_of(FOOTER_ENTRY_LEN)
        {
            return Err(Error::malformed(format!(
                "a footer cannot be {} bytes long",
                trailer.footer_len
            )));
        }
        Ok(trailer)
    }

    /// How many bytes at the end of the pack hold the footer and trailer.
    pub fn tail_len(&self) -> u64 {
        self.footer_len + TRAILER_LEN
    }
}

/// A parsed footer: the pack's identity and its entries in pack order.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Footer {
    pub meta: PackMeta,
    pub entries: Vec<Entry>,
    /// Where the footer starts, which is where the entries end.
    pub footer_offset: u64,
}

impl Footer {
    pub(crate) fn encoded_len(entries: usize) -> u64 {
        FOOTER_FIXED_LEN + FOOTER_ENTRY_LEN * entries as u64
    }

    /// Encode the footer and trailer for `entries`, whose stored bytes end
    /// at `footer_offset`, onto `out`.
    pub(crate) fn encode_tail(
        meta: &PackMeta,
        entries: &[Entry],
        footer_offset: u64,
        out: &mut Vec<u8>,
    ) {
        let start = out.len();
        out.extend_from_slice(meta.id.as_bytes());
        out.extend_from_slice(&meta.created_ms.to_le_bytes());
        out.extend_from_slice(
            &u32::try_from(entries.len())
                .expect("a pack holds fewer than 2^32 entries")
                .to_le_bytes(),
        );
        for entry in entries {
            entry.encode(out);
        }
        let footer_len = (out.len() - start) as u64;
        debug_assert_eq!(footer_len, Self::encoded_len(entries.len()));
        let trailer = Trailer {
            footer_offset,
            footer_len,
            footer_crc32c: crc32c(&out[start..]),
        };
        out.extend_from_slice(&trailer.encode());
    }

    /// Parse the footer from `tail`, the last `tail.len()` bytes of a pack
    /// of `pack_len` bytes.
    ///
    /// A reader that knows nothing about a pack fetches a suffix of a
    /// guessed length; if that is too short this returns
    /// [`Error::TailTooShort`] with the length to fetch instead.
    pub fn parse_tail(tail: &[u8], pack_len: u64) -> Result<Self> {
        let got = tail.len() as u64;
        if got < TRAILER_LEN || pack_len < got {
            return Err(Error::Truncated {
                needed: TRAILER_LEN,
                got: got.min(pack_len),
            });
        }
        let trailer = Trailer::parse(&tail[tail.len() - TRAILER_LEN as usize..], pack_len)?;
        if got < trailer.tail_len() {
            return Err(Error::TailTooShort {
                needed: trailer.tail_len(),
                got,
            });
        }
        let end = tail.len() - TRAILER_LEN as usize;
        let start = end - trailer.footer_len as usize;
        Footer::parse(&tail[start..end], &trailer)
    }

    /// Parse and check a footer that `trailer` located. Checks that the
    /// entries tile the bytes between the header and the footer exactly,
    /// in order, so every byte of a pack belongs to exactly one checked
    /// region.
    pub fn parse(b: &[u8], trailer: &Trailer) -> Result<Self> {
        if b.len() as u64 != trailer.footer_len {
            return Err(Error::Truncated {
                needed: trailer.footer_len,
                got: b.len() as u64,
            });
        }
        check(Region::Footer, trailer.footer_crc32c, b)?;
        let count = u32_at(b, 24) as u64;
        if Self::encoded_len(count as usize) != trailer.footer_len {
            return Err(Error::malformed(format!(
                "a footer of {} bytes cannot hold {count} entries",
                trailer.footer_len
            )));
        }
        let meta = PackMeta {
            id: PackId::from_bytes(b[0..16].try_into().expect("16 bytes")),
            created_ms: u64_at(b, 16),
        };
        let mut entries = Vec::with_capacity(count as usize);
        let mut next = HEADER_LEN;
        let (records, _) =
            b[FOOTER_FIXED_LEN as usize..].as_chunks::<{ FOOTER_ENTRY_LEN as usize }>();
        for record in records {
            let entry = Entry::decode(record)?;
            if entry.location.offset != next {
                return Err(Error::malformed(format!(
                    "entry {} starts at {} instead of {next}",
                    entries.len(),
                    entry.location.offset
                )));
            }
            next = next
                .checked_add(entry.location.stored_len)
                .filter(|&end| end <= trailer.footer_offset)
                .ok_or_else(|| {
                    Error::malformed(format!("entry {} runs into the footer", entries.len()))
                })?;
            entries.push(entry);
        }
        if next != trailer.footer_offset {
            return Err(Error::malformed(format!(
                "the entries end at {next} but the footer starts at {}",
                trailer.footer_offset
            )));
        }
        Ok(Footer {
            meta,
            entries,
            footer_offset: trailer.footer_offset,
        })
    }
}
