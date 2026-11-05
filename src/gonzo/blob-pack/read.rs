// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Readers: a whole pack in memory, and a pack behind a byte source read
//! in planned ranges.

use bytes::Bytes;

use crate::codec::{check_stored, read_entry, read_entry_verified};
use crate::error::{Error, Result};
use crate::format::{Entry, Footer, HEADER_LEN, MIN_PACK_LEN, PackMeta, TRAILER_LEN, Trailer};
use crate::id::PackId;
use crate::plan::{PlanConfig, Span, plan};

/// A pack held whole in memory, with its footer parsed.
#[derive(Clone, Debug)]
pub struct Pack {
    bytes: Bytes,
    footer: Footer,
}

impl Pack {
    /// Parse the trailer and footer, which is enough to list and read
    /// entries; each read checks its own entry. The header is not read.
    pub fn parse(bytes: Bytes) -> Result<Self> {
        let len = bytes.len() as u64;
        if len < MIN_PACK_LEN {
            return Err(Error::Truncated {
                needed: MIN_PACK_LEN,
                got: len,
            });
        }
        let footer = Footer::parse_tail(&bytes, len)?;
        Ok(Pack { bytes, footer })
    }

    /// Parse the pack and check every byte of it: the header, that the
    /// header and footer name the same pack, the footer and trailer, and
    /// every entry's CRC-32C. Entries are not decoded; see
    /// [`verify_contents`](Self::verify_contents).
    pub fn verify(bytes: Bytes) -> Result<Self> {
        let pack = Pack::parse(bytes)?;
        pack.check_header()?;
        for entry in &pack.footer.entries {
            check_stored(pack.slice(entry), &entry.location)?;
        }
        Ok(pack)
    }

    fn check_header(&self) -> Result<()> {
        let header = PackMeta::parse_header(&self.bytes)?;
        if header != self.footer.meta {
            return Err(Error::malformed(format!(
                "the header names pack {} but the footer {}",
                header.id, self.footer.meta.id
            )));
        }
        Ok(())
    }

    /// Decode every entry and check it against its digest. Fails for an
    /// entry whose digest function this crate cannot hash.
    pub fn verify_contents(&self) -> Result<()> {
        for index in 0..self.footer.entries.len() {
            self.read_verified(index)?;
        }
        Ok(())
    }

    pub fn meta(&self) -> &PackMeta {
        &self.footer.meta
    }

    pub fn footer(&self) -> &Footer {
        &self.footer
    }

    pub fn entries(&self) -> &[Entry] {
        &self.footer.entries
    }

    pub fn bytes(&self) -> &Bytes {
        &self.bytes
    }

    fn entry(&self, index: usize) -> Result<&Entry> {
        self.footer
            .entries
            .get(index)
            .ok_or_else(|| Error::invalid(format!("the pack has no entry {index}")))
    }

    fn slice(&self, entry: &Entry) -> &[u8] {
        let range = entry.location.range();
        &self.bytes[range.start as usize..range.end as usize]
    }

    fn stored_bytes(&self, entry: &Entry) -> Bytes {
        let range = entry.location.range();
        self.bytes.slice(range.start as usize..range.end as usize)
    }

    /// Entry `index`'s stored bytes, checked against their CRC-32C: a zstd
    /// entry as the frame a `compressed-blobs/zstd` client takes.
    pub fn stored(&self, index: usize) -> Result<Bytes> {
        let entry = self.entry(index)?;
        let stored = self.stored_bytes(entry);
        check_stored(&stored, &entry.location)?;
        Ok(stored)
    }

    /// Entry `index`, checked and decoded.
    pub fn read(&self, index: usize) -> Result<Bytes> {
        let entry = self.entry(index)?;
        read_entry(self.stored_bytes(entry), &entry.location, entry.digest.size)
    }

    /// Entry `index`, checked, decoded and hashed against its digest.
    pub fn read_verified(&self, index: usize) -> Result<Bytes> {
        let entry = self.entry(index)?;
        read_entry_verified(self.stored_bytes(entry), &entry.location, &entry.digest)
    }
}

/// A byte source a pack is read from, such as a file or, through an
/// adapter that blocks, an object store.
///
/// Like `pread`, a read may return fewer bytes than asked; zero means the
/// source ends there.
pub trait ReadAt {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize>;
}

impl ReadAt for [u8] {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        let start = usize::try_from(offset)
            .unwrap_or(usize::MAX)
            .min(self.len());
        let n = buf.len().min(self.len() - start);
        buf[..n].copy_from_slice(&self[start..start + n]);
        Ok(n)
    }
}

impl ReadAt for Bytes {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        self[..].read_at(offset, buf)
    }
}

impl ReadAt for Vec<u8> {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        self[..].read_at(offset, buf)
    }
}

#[cfg(unix)]
impl ReadAt for std::fs::File {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        std::os::unix::fs::FileExt::read_at(self, buf, offset)
    }
}

impl<T: ReadAt + ?Sized> ReadAt for &T {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        (**self).read_at(offset, buf)
    }
}

/// Read exactly `len` bytes at `offset`, across short reads. A source that
/// ends first gives [`Error::Truncated`].
pub fn read_exact_at<S: ReadAt + ?Sized>(source: &S, offset: u64, len: u64) -> Result<Bytes> {
    let size = usize::try_from(len).map_err(|_| Error::invalid("read too large"))?;
    let mut buf = vec![0; size];
    let mut filled = 0;
    while filled < size {
        let at = offset + filled as u64;
        match source.read_at(at, &mut buf[filled..]) {
            Ok(0) => {
                return Err(Error::Truncated {
                    needed: len,
                    got: filled as u64,
                });
            }
            Ok(n) if n <= size - filled => filled += n,
            Ok(n) => {
                return Err(Error::Source(std::io::Error::other(format!(
                    "the source claimed {n} bytes for a buffer of {}",
                    size - filled
                ))));
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(Error::Source(e)),
        }
    }
    Ok(buf.into())
}

/// How much of the end of a pack [`PackReader::open`] reads first, hoping
/// to get the trailer and the whole footer in one read: enough for about
/// a thousand entries.
pub const TAIL_GUESS: u64 = 64 * 1024;

/// A pack read through a [`ReadAt`] source in ranges: the footer once,
/// then entries in merged ranges.
pub struct PackReader<S> {
    source: S,
    pack_len: u64,
    footer: Footer,
}

impl<S: ReadAt> PackReader<S> {
    /// Read the footer of the `pack_len`-byte pack in `source`, with one
    /// read if it fits in [`TAIL_GUESS`] bytes and two otherwise.
    pub fn open(source: S, pack_len: u64) -> Result<Self> {
        if pack_len < MIN_PACK_LEN {
            return Err(Error::Truncated {
                needed: MIN_PACK_LEN,
                got: pack_len,
            });
        }
        let guess = TAIL_GUESS.min(pack_len);
        let tail = read_exact_at(&source, pack_len - guess, guess)?;
        let footer = match Footer::parse_tail(&tail, pack_len) {
            Err(Error::TailTooShort { needed, .. }) => {
                let trailer = Trailer::parse(&tail[tail.len() - TRAILER_LEN as usize..], pack_len)?;
                let start = pack_len - needed;
                let footer_bytes = read_exact_at(&source, start, trailer.footer_len)?;
                Footer::parse(&footer_bytes, &trailer)?
            }
            result => result?,
        };
        Ok(PackReader {
            source,
            pack_len,
            footer,
        })
    }

    /// [`open`](Self::open), failing unless the footer names pack `id`:
    /// the check that the object read is the pack asked for.
    pub fn open_expecting(source: S, pack_len: u64, id: PackId) -> Result<Self> {
        let reader = Self::open(source, pack_len)?;
        if reader.footer.meta.id != id {
            return Err(Error::malformed(format!(
                "expected pack {id} but found {}",
                reader.footer.meta.id
            )));
        }
        Ok(reader)
    }

    pub fn footer(&self) -> &Footer {
        &self.footer
    }

    pub fn entries(&self) -> &[Entry] {
        &self.footer.entries
    }

    pub fn pack_len(&self) -> u64 {
        self.pack_len
    }

    pub fn source(&self) -> &S {
        &self.source
    }

    /// Read and check the header against the footer.
    pub fn read_header(&self) -> Result<PackMeta> {
        let header = PackMeta::parse_header(&read_exact_at(&self.source, 0, HEADER_LEN)?)?;
        if header != self.footer.meta {
            return Err(Error::malformed(format!(
                "the header names pack {} but the footer {}",
                header.id, self.footer.meta.id
            )));
        }
        Ok(header)
    }

    /// Read entries `indices`, fetching merged ranges as `config` plans
    /// them, and return them decoded and checked, in the order asked.
    /// With `verify_digests`, each is also hashed against its digest.
    pub fn read_entries(
        &self,
        indices: &[usize],
        config: &PlanConfig,
        verify_digests: bool,
    ) -> Result<Vec<Bytes>> {
        let entries = indices
            .iter()
            .map(|&i| {
                self.footer
                    .entries
                    .get(i)
                    .ok_or_else(|| Error::invalid(format!("the pack has no entry {i}")))
            })
            .collect::<Result<Vec<_>>>()?;
        let spans: Vec<Span> = entries.iter().map(|e| Span::from(&e.location)).collect();
        let planned = plan(&spans, config)?;
        let mut out = vec![Bytes::new(); indices.len()];
        let mut decode = |wanted: usize, stored: Bytes| -> Result<()> {
            let entry = entries[wanted];
            out[wanted] = if verify_digests {
                read_entry_verified(stored, &entry.location, &entry.digest)?
            } else {
                read_entry(stored, &entry.location, entry.digest.size)?
            };
            Ok(())
        };
        for &wanted in &planned.empty {
            decode(wanted, Bytes::new())?;
        }
        for range in &planned.ranges {
            let fetched = read_exact_at(&self.source, range.start, range.len())?;
            for &wanted in &range.entries {
                decode(wanted, range.slice(&fetched, spans[wanted])?)?;
            }
        }
        Ok(out)
    }

    /// Read every entry, in pack order.
    pub fn read_all(&self, config: &PlanConfig, verify_digests: bool) -> Result<Vec<Bytes>> {
        let all: Vec<usize> = (0..self.footer.entries.len()).collect();
        self.read_entries(&all, config, verify_digests)
    }

    /// Check every byte of the pack, reading it in ranges of at most
    /// `config.max_range` bytes: the header, every entry's CRC-32C (the
    /// footer and trailer were checked when opening).
    pub fn verify(&self, config: &PlanConfig) -> Result<()> {
        self.read_header()?;
        let spans: Vec<Span> = self
            .footer
            .entries
            .iter()
            .map(|e| Span::from(&e.location))
            .collect();
        let planned = plan(&spans, config)?;
        for range in &planned.ranges {
            let fetched = read_exact_at(&self.source, range.start, range.len())?;
            for &wanted in &range.entries {
                let stored = range.slice(&fetched, spans[wanted])?;
                check_stored(&stored, &self.footer.entries[wanted].location)?;
            }
        }
        for &wanted in &planned.empty {
            check_stored(&[], &self.footer.entries[wanted].location)?;
        }
        Ok(())
    }
}
