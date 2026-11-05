// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The in-memory writer, for packs of many small and medium blobs.

use bytes::Bytes;

use crate::codec::Encoder;
use crate::config::PackConfig;
use crate::digest::{Digest, Hasher};
use crate::error::{Error, Result};
use crate::format::{
    Codec, Entry, FOOTER_ENTRY_LEN, Footer, HEADER_LEN, Location, PackMeta, TRAILER_LEN, crc32c,
};

/// A finished pack: its bytes, ready for one PUT, and its entries.
#[derive(Clone, Debug)]
pub struct FinishedPack {
    pub meta: PackMeta,
    pub bytes: Bytes,
    pub entries: Vec<Entry>,
}

/// Builds a pack in one contiguous buffer.
///
/// Blobs are appended in the order they are added, so blobs added together
/// (one action's outputs) sit next to each other and a reader fetches them
/// with one ranged GET. Each blob costs one copy into the buffer, or one
/// compression pass writing straight into it, plus a 62-byte record; the
/// buffer is reserved at the target size up front, so the pack does not
/// move while it fills.
///
/// Compression is CPU-bound; callers on an async runtime should add blobs
/// on a blocking thread.
pub struct PackBuilder {
    meta: PackMeta,
    config: PackConfig,
    buf: Vec<u8>,
    entries: Vec<Entry>,
    encoder: Option<Encoder>,
    scratch: Vec<u8>,
}

impl PackBuilder {
    /// An empty pack with this identity.
    pub fn new(meta: PackMeta, config: PackConfig) -> Result<Self> {
        config.validate()?;
        let encoder = match &config.compression {
            Some(policy) => Some(Encoder::new(policy)?),
            None => None,
        };
        let reserve = config.target_len.min(isize::MAX as u64 / 2) as usize;
        let mut buf = Vec::with_capacity(reserve.max(HEADER_LEN as usize));
        buf.extend_from_slice(&meta.encode_header());
        Ok(PackBuilder {
            meta,
            config,
            buf,
            entries: Vec::new(),
            encoder,
            scratch: Vec::new(),
        })
    }

    pub fn meta(&self) -> &PackMeta {
        &self.meta
    }

    /// The entries added so far, in pack order.
    pub fn entries(&self) -> &[Entry] {
        &self.entries
    }

    /// Whether no blob has been added.
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// The length the pack would have if finished now.
    pub fn len(&self) -> u64 {
        self.buf.len() as u64 + Footer::encoded_len(self.entries.len()) + TRAILER_LEN
    }

    /// Whether the pack has reached its target size.
    pub fn is_full(&self) -> bool {
        self.len() >= self.config.target_len
    }

    /// Whether a blob of `size` bytes, stored raw, would keep the pack
    /// within its target. An empty pack always has room, so that a blob
    /// larger than the target still gets a pack.
    pub fn has_room_for(&self, size: u64) -> bool {
        self.is_empty()
            || self
                .len()
                .checked_add(size)
                .and_then(|len| len.checked_add(FOOTER_ENTRY_LEN))
                .is_some_and(|len| len <= self.config.target_len)
    }

    /// Append one blob with digest `digest`.
    ///
    /// Fails, adding nothing, if `data` is not `digest.size` bytes, or if
    /// digests are verified and it does not hash to `digest`.
    pub fn add(&mut self, digest: Digest, data: &[u8]) -> Result<Entry> {
        if data.len() as u64 != digest.size {
            return Err(Error::SizeMismatch {
                expected: digest.size,
                got: data.len() as u64,
            });
        }
        if self.config.verify_digests {
            let mut hasher = Hasher::new(digest.function)?;
            hasher.update(data);
            if hasher.finish() != digest.hash {
                return Err(Error::Digest(digest.to_string()));
            }
        }
        if u32::try_from(self.entries.len() + 1).is_err() {
            return Err(Error::invalid("a pack holds fewer than 2^32 entries"));
        }
        let offset = self.buf.len();
        let codec = match self.store(data) {
            Ok(codec) => codec,
            Err(error) => {
                self.buf.truncate(offset);
                return Err(error);
            }
        };
        let entry = Entry {
            digest,
            location: Location {
                offset: offset as u64,
                stored_len: (self.buf.len() - offset) as u64,
                codec,
                crc32c: crc32c(&self.buf[offset..]),
            },
        };
        self.entries.push(entry);
        Ok(entry)
    }

    /// Append several blobs, next to each other in this order, or none of
    /// them if any fails.
    pub fn add_all<'a>(
        &mut self,
        blobs: impl IntoIterator<Item = (Digest, &'a [u8])>,
    ) -> Result<Vec<Entry>> {
        let (len, count) = (self.buf.len(), self.entries.len());
        let mut added = Vec::new();
        for (digest, data) in blobs {
            match self.add(digest, data) {
                Ok(entry) => added.push(entry),
                Err(error) => {
                    self.buf.truncate(len);
                    self.entries.truncate(count);
                    return Err(error);
                }
            }
        }
        Ok(added)
    }

    /// Append `data`'s stored form to the buffer, returning its codec.
    fn store(&mut self, data: &[u8]) -> Result<Codec> {
        let (Some(policy), Some(encoder)) = (&self.config.compression, &mut self.encoder) else {
            self.buf.extend_from_slice(data);
            return Ok(Codec::Raw);
        };
        let size = data.len() as u64;
        if size < policy.min_size {
            self.buf.extend_from_slice(data);
            return Ok(Codec::Raw);
        }
        let offset = self.buf.len();
        if size <= policy.sample_len {
            // The sample is the whole blob, so its compressed form is the
            // entry, if it saves enough.
            encoder.compress(data, &mut self.buf)?;
            if policy.worth_it((self.buf.len() - offset) as u64, size) {
                return Ok(Codec::Zstd);
            }
            self.buf.truncate(offset);
            self.buf.extend_from_slice(data);
            return Ok(Codec::Raw);
        }
        self.scratch.clear();
        let sample = &data[..policy.sample_len as usize];
        encoder.compress(sample, &mut self.scratch)?;
        if policy.worth_it(self.scratch.len() as u64, policy.sample_len) {
            encoder.compress(data, &mut self.buf)?;
            Ok(Codec::Zstd)
        } else {
            self.buf.extend_from_slice(data);
            Ok(Codec::Raw)
        }
    }

    /// Write the footer and trailer, returning the whole pack.
    pub fn finish(self) -> FinishedPack {
        let PackBuilder {
            meta,
            mut buf,
            entries,
            ..
        } = self;
        let footer_offset = buf.len() as u64;
        buf.reserve_exact((Footer::encoded_len(entries.len()) + TRAILER_LEN) as usize);
        Footer::encode_tail(&meta, &entries, footer_offset, &mut buf);
        FinishedPack {
            meta,
            bytes: buf.into(),
            entries,
        }
    }
}
