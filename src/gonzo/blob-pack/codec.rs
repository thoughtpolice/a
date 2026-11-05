// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Encoding and decoding entries: the zstd encoder both writers share, the
//! bounded one-shot decoder, and the streaming [`EntryDecoder`].

use std::cell::RefCell;

use bytes::Bytes;
use zstd::zstd_safe::{
    self, CCtx, CParameter, DCtx, DParameter, InBuffer, OutBuffer, ResetDirective,
};

use crate::config::CompressionPolicy;
use crate::digest::Digest;
use crate::error::{Error, Region, Result};
use crate::format::{Codec, Crc32c, Location, crc32c};

/// The zstd frame magic number, as it appears in the stored bytes.
const ZSTD_MAGIC: [u8; 4] = [0x28, 0xb5, 0x2f, 0xfd];

/// The shortest complete zstd frame: magic, frame header and one block
/// header.
pub(crate) const MIN_FRAME_LEN: u64 = 9;

/// The most bytes one stored byte of a zstd frame can decode to. A block
/// decodes to at most 128 KiB and takes at least 4 bytes (an RLE block's
/// header and byte), so no valid frame expands by more than this. Checking
/// a size against it before allocating keeps a damaged size from asking for
/// more memory than the stored bytes could ever fill.
const MAX_EXPANSION: u64 = 32 * 1024;

/// The longest zstd frame header, magic included. A prefix this long is
/// enough to read a frame's content size.
const MAX_FRAME_HEADER_LEN: usize = 18;

/// Both writers hand the encoder input in pieces of exactly this size (and
/// a final short piece), however their callers split it. zstd buffers its
/// input and its output does not depend on how the input is split in
/// practice (the tests check it), but zstd does not promise that; a fixed
/// sequence of calls makes a pack's bytes a function of its contents by
/// construction.
pub(crate) const FEED_CHUNK: usize = 128 * 1024;

fn zstd_error(context: &str, code: usize) -> Error {
    Error::Zstd(format!("{context}: {}", zstd_safe::get_error_name(code)))
}

/// A reusable zstd compression context.
pub(crate) struct Encoder {
    cctx: CCtx<'static>,
    level: i32,
}

impl Encoder {
    pub(crate) fn new(policy: &CompressionPolicy) -> Result<Self> {
        let cctx = CCtx::try_create()
            .ok_or_else(|| Error::Zstd("could not allocate a compression context".into()))?;
        Ok(Encoder {
            cctx,
            level: policy.level,
        })
    }

    /// Start a frame of exactly `size` bytes. Pledging the size is what
    /// writes it into the frame header.
    pub(crate) fn begin(&mut self, size: u64) -> Result<()> {
        let cctx = &mut self.cctx;
        cctx.reset(ResetDirective::SessionAndParameters)
            .map_err(|c| zstd_error("reset", c))?;
        cctx.set_parameter(CParameter::CompressionLevel(self.level))
            .map_err(|c| zstd_error("level", c))?;
        cctx.set_parameter(CParameter::ContentSizeFlag(true))
            .map_err(|c| zstd_error("content size flag", c))?;
        // The pack's CRC-32C already covers the stored bytes.
        cctx.set_parameter(CParameter::ChecksumFlag(false))
            .map_err(|c| zstd_error("checksum flag", c))?;
        cctx.set_pledged_src_size(Some(size))
            .map_err(|c| zstd_error("pledged size", c))?;
        Ok(())
    }

    /// Compress `input`, a [`FEED_CHUNK`] or, with `end`, the last piece
    /// of the frame, appending to `out`.
    pub(crate) fn feed(&mut self, input: &[u8], end: bool, out: &mut Vec<u8>) -> Result<()> {
        let directive = if end {
            zstd_safe::zstd_sys::ZSTD_EndDirective::ZSTD_e_end
        } else {
            zstd_safe::zstd_sys::ZSTD_EndDirective::ZSTD_e_continue
        };
        let mut input = InBuffer::around(input);
        loop {
            out.reserve(zstd_safe::compress_bound(input.src.len() - input.pos()) + 64);
            let pos = out.len();
            let mut output = OutBuffer::around_pos(out, pos);
            let remaining = self
                .cctx
                .compress_stream2(&mut output, &mut input, directive)
                .map_err(|c| zstd_error("compress", c))?;
            let consumed = input.pos() == input.src.len();
            if consumed && (!end || remaining == 0) {
                return Ok(());
            }
        }
    }

    /// Compress all of `data` as one frame, appending to `out`.
    pub(crate) fn compress(&mut self, data: &[u8], out: &mut Vec<u8>) -> Result<()> {
        self.begin(data.len() as u64)?;
        let (chunks, rest) = data.as_chunks::<FEED_CHUNK>();
        for chunk in chunks {
            self.feed(chunk, false, out)?;
        }
        self.feed(rest, true, out)
    }
}

thread_local! {
    /// One decompression context per thread, reused across entries: a
    /// context costs an allocation of about 100 KiB, which would dominate
    /// reading small entries.
    static DCTX: RefCell<Option<DCtx<'static>>> = const { RefCell::new(None) };
}

fn with_dctx<T>(f: impl FnOnce(&mut DCtx<'static>) -> Result<T>) -> Result<T> {
    DCTX.with(|cell| {
        let mut slot = cell.borrow_mut();
        if slot.is_none() {
            *slot =
                Some(DCtx::try_create().ok_or_else(|| {
                    Error::Zstd("could not allocate a decompression context".into())
                })?);
        }
        let dctx = slot.as_mut().expect("just created");
        let result = f(dctx);
        // A failed frame leaves the context mid-stream; start clean next time.
        let _ = dctx.reset(ResetDirective::SessionOnly);
        result
    })
}

/// Check a frame header: a regular (not skippable) frame that records its
/// content size, and that size is `size`.
fn check_frame_header(head: &[u8], size: u64) -> Result<()> {
    if head.len() < 4 || head[..4] != ZSTD_MAGIC {
        return Err(Error::Zstd("not a zstd frame".into()));
    }
    match zstd_safe::get_frame_content_size(head) {
        Ok(Some(content)) if content == size => Ok(()),
        Ok(Some(content)) => Err(Error::SizeMismatch {
            expected: size,
            got: content,
        }),
        Ok(None) => Err(Error::Zstd("the frame does not record its size".into())),
        Err(_) => Err(Error::Zstd("unreadable frame header".into())),
    }
}

/// Decompress `src`, which must be exactly one frame of `size` bytes.
///
/// The output is allocated at `size` bytes from the start and never grows:
/// zstd decodes into that buffer and fails rather than write past it, so a
/// hostile frame cannot make this allocate more than the caller's `size`.
pub(crate) fn decompress_frame(src: &[u8], size: u64) -> Result<Vec<u8>> {
    check_frame_header(src, size)?;
    match zstd_safe::find_frame_compressed_size(src) {
        Ok(n) if n == src.len() => {}
        Ok(_) => return Err(Error::Zstd("bytes after the frame".into())),
        Err(c) => return Err(zstd_error("frame", c)),
    }
    if size > (src.len() as u64).saturating_mul(MAX_EXPANSION) {
        return Err(Error::Zstd(format!(
            "{} bytes cannot decode to {size}",
            src.len()
        )));
    }
    let size = usize::try_from(size).map_err(|_| Error::Zstd("entry too large".into()))?;
    let mut out = Vec::with_capacity(size);
    let written = with_dctx(|dctx| {
        dctx.decompress(&mut out, src)
            .map_err(|c| zstd_error("decompress", c))
    })?;
    if written != size || out.len() != size {
        return Err(Error::SizeMismatch {
            expected: size as u64,
            got: written as u64,
        });
    }
    Ok(out)
}

/// Check stored bytes against their location: the length, then the
/// CRC-32C. This is all that serving a zstd entry unchanged needs.
pub fn check_stored(stored: &[u8], location: &Location) -> Result<()> {
    if stored.len() as u64 != location.stored_len {
        return Err(Error::Truncated {
            needed: location.stored_len,
            got: stored.len() as u64,
        });
    }
    let computed = crc32c(stored);
    if computed != location.crc32c {
        return Err(Error::Checksum {
            region: Region::Entry,
            stored: location.crc32c,
            computed,
        });
    }
    Ok(())
}

/// Decode an entry from its stored bytes, as fetched by a ranged read,
/// given only its location and the blob's size (from its digest).
///
/// Checks the length and CRC-32C before decoding, then that the entry
/// decodes to exactly `size` bytes. A raw entry comes back as `stored`
/// itself, without a copy. This does not hash the result; see
/// [`read_entry_verified`] for that.
pub fn read_entry(stored: Bytes, location: &Location, size: u64) -> Result<Bytes> {
    check_stored(&stored, location)?;
    match location.codec {
        Codec::Raw if location.stored_len == size => Ok(stored),
        Codec::Raw => Err(Error::SizeMismatch {
            expected: size,
            got: location.stored_len,
        }),
        Codec::Zstd => Ok(decompress_frame(&stored, size)?.into()),
    }
}

/// [`read_entry`], then check the result against `digest`: the end-to-end
/// check that no corruption, mix-up of packs or stale location got past
/// the CRC.
pub fn read_entry_verified(stored: Bytes, location: &Location, digest: &Digest) -> Result<Bytes> {
    let data = read_entry(stored, location, digest.size)?;
    digest.verify(&data)?;
    Ok(data)
}

/// Decodes one entry from its stored bytes as they arrive, for entries too
/// large to hold twice in memory.
///
/// Decoded bytes are appended to the caller's buffer as they come, before
/// the CRC-32C can be checked, so they must not be trusted (renamed into
/// place, served, recorded) until [`finish`](Self::finish) succeeds. Output
/// is bounded by the blob's size: a frame that would produce more fails.
pub struct EntryDecoder {
    location: Location,
    size: u64,
    crc: Crc32c,
    consumed: u64,
    produced: u64,
    zstd: Option<ZstdStream>,
    failed: bool,
}

struct ZstdStream {
    dctx: DCtx<'static>,
    /// The first bytes, held until the frame header can be checked.
    head: Vec<u8>,
    started: bool,
    done: bool,
}

impl EntryDecoder {
    /// A decoder for the entry at `location` of a blob of `size` bytes.
    pub fn new(location: Location, size: u64) -> Result<Self> {
        let zstd = match location.codec {
            Codec::Raw => {
                if location.stored_len != size {
                    return Err(Error::SizeMismatch {
                        expected: size,
                        got: location.stored_len,
                    });
                }
                None
            }
            Codec::Zstd => Some(ZstdStream {
                dctx: Self::dctx()?,
                head: Vec::new(),
                started: false,
                done: false,
            }),
        };
        Ok(EntryDecoder {
            location,
            size,
            crc: Crc32c::new(),
            consumed: 0,
            produced: 0,
            zstd,
            failed: false,
        })
    }

    /// A streaming context that accepts any window size, as the one-shot
    /// decoder does. That costs nothing in memory: zstd sizes its buffer
    /// by the smaller of the window and the frame's content size, which
    /// must equal the blob's size.
    fn dctx() -> Result<DCtx<'static>> {
        let mut dctx = DCtx::try_create()
            .ok_or_else(|| Error::Zstd("could not allocate a decompression context".into()))?;
        dctx.set_parameter(DParameter::WindowLogMax(31))
            .map_err(|c| zstd_error("window", c))?;
        Ok(dctx)
    }

    /// Decode the next stored bytes, appending what they decode to to `out`.
    pub fn feed(&mut self, stored: &[u8], out: &mut Vec<u8>) -> Result<()> {
        if self.failed {
            return Err(Error::Poisoned);
        }
        let result = self.feed_inner(stored, out);
        self.failed = result.is_err();
        result
    }

    fn feed_inner(&mut self, stored: &[u8], out: &mut Vec<u8>) -> Result<()> {
        let consumed = self.consumed + stored.len() as u64;
        if consumed > self.location.stored_len {
            return Err(Error::SizeMismatch {
                expected: self.location.stored_len,
                got: consumed,
            });
        }
        self.consumed = consumed;
        self.crc.update(stored);
        let Some(z) = &mut self.zstd else {
            out.extend_from_slice(stored);
            self.produced += stored.len() as u64;
            return Ok(());
        };
        if !z.started {
            let want = MAX_FRAME_HEADER_LEN.min(self.location.stored_len as usize);
            let take = (want - z.head.len()).min(stored.len());
            z.head.extend_from_slice(&stored[..take]);
            if z.head.len() < want {
                return Ok(());
            }
            check_frame_header(&z.head, self.size)?;
            z.started = true;
            let head = std::mem::take(&mut z.head);
            Self::decompress(z, &head, self.size, &mut self.produced, out)?;
            Self::decompress(z, &stored[take..], self.size, &mut self.produced, out)
        } else {
            Self::decompress(z, stored, self.size, &mut self.produced, out)
        }
    }

    fn decompress(
        z: &mut ZstdStream,
        input: &[u8],
        size: u64,
        produced: &mut u64,
        out: &mut Vec<u8>,
    ) -> Result<()> {
        let mut input = InBuffer::around(input);
        while input.pos() < input.src.len() || !z.done {
            if z.done {
                return Err(Error::Zstd("bytes after the frame".into()));
            }
            // Room for one byte past the size, so that a frame which would
            // overrun shows itself instead of stalling.
            let room = (size - *produced + 1).min(FEED_CHUNK as u64) as usize;
            out.reserve(room);
            let pos = out.len();
            let before = input.pos();
            let mut window = Bounded {
                vec: out,
                limit: pos + room,
            };
            let mut output = OutBuffer::around_pos(&mut window, pos);
            let hint = z
                .dctx
                .decompress_stream(&mut output, &mut input)
                .map_err(|c| zstd_error("decompress", c))?;
            let wrote = output.pos() - pos;
            if *produced + wrote as u64 > size {
                // Hand back no more than the size, even on the way out.
                out.truncate(pos + (size - *produced) as usize);
                return Err(Error::SizeMismatch {
                    expected: size,
                    got: *produced + wrote as u64,
                });
            }
            *produced += wrote as u64;
            z.done = hint == 0;
            if wrote == 0 && input.pos() == before && !z.done {
                // zstd needs more input than this call has.
                return Ok(());
            }
        }
        Ok(())
    }

    /// Check the entry: all its stored bytes arrived, their CRC-32C
    /// matches, the frame ended, and it decoded to exactly the blob's size.
    pub fn finish(self) -> Result<()> {
        if self.failed {
            return Err(Error::Poisoned);
        }
        if self.consumed != self.location.stored_len {
            return Err(Error::Truncated {
                needed: self.location.stored_len,
                got: self.consumed,
            });
        }
        let computed = self.crc.finish();
        if computed != self.location.crc32c {
            return Err(Error::Checksum {
                region: Region::Entry,
                stored: self.location.crc32c,
                computed,
            });
        }
        if let Some(z) = &self.zstd
            && !(z.started && z.done)
        {
            return Err(Error::Zstd("the frame is incomplete".into()));
        }
        if self.produced != self.size {
            return Err(Error::SizeMismatch {
                expected: self.size,
                got: self.produced,
            });
        }
        Ok(())
    }
}

/// A `Vec` whose capacity, as zstd sees it, stops at `limit`.
struct Bounded<'a> {
    vec: &'a mut Vec<u8>,
    limit: usize,
}

// SAFETY: every method forwards to the `Vec`, and `capacity` reports no
// more than the `Vec` really has, so zstd writes only into memory the
// `Vec` owns.
unsafe impl zstd_safe::WriteBuf for Bounded<'_> {
    fn as_slice(&self) -> &[u8] {
        self.vec.as_slice()
    }

    fn capacity(&self) -> usize {
        self.limit.min(self.vec.capacity())
    }

    fn as_mut_ptr(&mut self) -> *mut u8 {
        self.vec.as_mut_ptr()
    }

    unsafe fn filled_until(&mut self, n: usize) {
        // SAFETY: zstd initialized the first `n` bytes, within capacity.
        unsafe { self.vec.set_len(n) }
    }
}
