// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The streamed writer, for one large blob in a pack of its own.

use std::collections::VecDeque;

use bytes::{Bytes, BytesMut};

use crate::codec::{Encoder, FEED_CHUNK};
use crate::config::{CompressionPolicy, PackConfig};
use crate::digest::{Digest, Hasher};
use crate::error::{Error, Result};
use crate::format::{Codec, Crc32c, Entry, Footer, HEADER_LEN, Location, PackMeta};

/// One part of a streamed pack, for one `UploadPart`.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Part {
    /// The part number, from 1, as multipart uploads count them.
    pub number: u32,
    /// Where the part starts in the pack.
    pub offset: u64,
    pub bytes: Bytes,
}

/// What [`StreamWriter::finish`] returns.
#[derive(Clone, Debug)]
pub struct StreamFinished {
    /// The parts not yet taken with [`StreamWriter::next_part`], the last
    /// of them possibly short.
    pub parts: Vec<Part>,
    pub entry: Entry,
    pub pack_len: u64,
    pub part_count: u32,
}

enum State {
    /// Holding the first bytes until the sample decides the codec.
    Sampling,
    Raw,
    Zstd,
}

/// Writes a pack holding one blob, taking the blob's bytes in pieces and
/// cutting the pack into parts of [`PackConfig::part_len`] bytes as they
/// fill.
///
/// The blob's digest, and so its size, must be known up front: the size is
/// pledged to zstd, which records it in the frame, and the footer needs the
/// digest. Memory use is bounded by the sample, a part, and the parts the
/// caller has not taken yet.
///
/// The output is a function of the blob, the digest, the pack's identity
/// and the configuration: how the bytes are split across
/// [`write`](Self::write) calls changes nothing, so neither do part
/// boundaries, and a pack streamed here is byte for byte the pack
/// [`PackBuilder`](crate::PackBuilder) makes from the same blob alone.
///
/// If any call fails the writer refuses further input, and the caller must
/// abort the multipart upload: parts already handed out belong to a pack
/// that will never be finished.
pub struct StreamWriter {
    meta: PackMeta,
    digest: Digest,
    policy: Option<CompressionPolicy>,
    part_len: u64,
    state: State,
    encoder: Option<Encoder>,
    /// Input not yet stored: the sample while sampling, then less than one
    /// `FEED_CHUNK` waiting for the encoder.
    stage: Vec<u8>,
    /// Compressed output on its way to `out`.
    scratch: Vec<u8>,
    /// Pack bytes not yet cut into a part.
    out: BytesMut,
    parts: VecDeque<Part>,
    next_number: u32,
    emitted: u64,
    crc: Crc32c,
    stored: u64,
    fed: u64,
    hasher: Option<Hasher>,
    failed: bool,
}

impl StreamWriter {
    /// Start a pack with this identity for the blob with this digest.
    pub fn new(meta: PackMeta, digest: Digest, config: &PackConfig) -> Result<Self> {
        config.validate()?;
        let hasher = if config.verify_digests {
            Some(Hasher::new(digest.function)?)
        } else {
            None
        };
        let policy = config
            .compression
            .clone()
            .filter(|policy| digest.size >= policy.min_size);
        let (state, encoder) = match &policy {
            Some(policy) => (State::Sampling, Some(Encoder::new(policy)?)),
            None => (State::Raw, None),
        };
        let part_len = config.part_len;
        let mut writer = StreamWriter {
            meta,
            digest,
            policy,
            part_len,
            state,
            encoder,
            stage: Vec::new(),
            scratch: Vec::new(),
            out: BytesMut::with_capacity(part_len.min(64 << 20) as usize),
            parts: VecDeque::new(),
            next_number: 1,
            emitted: 0,
            crc: Crc32c::new(),
            stored: 0,
            fed: 0,
            hasher,
            failed: false,
        };
        writer.push(&meta.encode_header(), false);
        Ok(writer)
    }

    /// Take the next full part, if one is ready. Parts come in order, and
    /// every part but the last is exactly `part_len` bytes.
    pub fn next_part(&mut self) -> Option<Part> {
        self.parts.pop_front()
    }

    /// How many bytes of the blob have been written.
    pub fn written(&self) -> u64 {
        self.fed
    }

    /// Write the next bytes of the blob.
    pub fn write(&mut self, data: &[u8]) -> Result<()> {
        if self.failed {
            return Err(Error::Poisoned);
        }
        let result = self.write_inner(data);
        self.failed = result.is_err();
        result
    }

    fn write_inner(&mut self, mut data: &[u8]) -> Result<()> {
        let fed = self.fed + data.len() as u64;
        if fed > self.digest.size {
            return Err(Error::SizeMismatch {
                expected: self.digest.size,
                got: fed,
            });
        }
        self.fed = fed;
        if let Some(hasher) = &mut self.hasher {
            hasher.update(data);
        }
        if let State::Sampling = self.state {
            let policy = self.policy.as_ref().expect("sampling has a policy");
            if self.digest.size <= policy.sample_len {
                // The whole blob is the sample; decided in `finish`.
                self.stage.extend_from_slice(data);
                return Ok(());
            }
            let take = (policy.sample_len as usize - self.stage.len()).min(data.len());
            self.stage.extend_from_slice(&data[..take]);
            data = &data[take..];
            if self.stage.len() as u64 == policy.sample_len {
                self.decide()?;
            }
            if let State::Sampling = self.state {
                return Ok(());
            }
        }
        match self.state {
            State::Sampling => unreachable!("decided above"),
            State::Raw => {
                self.push(data, true);
                Ok(())
            }
            State::Zstd => self.compress(data),
        }
    }

    /// Decide the codec from a full sample of a blob longer than the
    /// sample, then store the sample.
    fn decide(&mut self) -> Result<()> {
        let policy = self.policy.as_ref().expect("sampling has a policy");
        let encoder = self.encoder.as_mut().expect("sampling has an encoder");
        self.scratch.clear();
        encoder.compress(&self.stage, &mut self.scratch)?;
        let sample = std::mem::take(&mut self.stage);
        if policy.worth_it(self.scratch.len() as u64, policy.sample_len) {
            self.state = State::Zstd;
            encoder.begin(self.digest.size)?;
            self.compress(&sample)
        } else {
            self.state = State::Raw;
            self.push(&sample, true);
            Ok(())
        }
    }

    /// Feed blob bytes to the encoder in whole `FEED_CHUNK`s, keeping any
    /// remainder in `stage`.
    fn compress(&mut self, mut data: &[u8]) -> Result<()> {
        if !self.stage.is_empty() {
            let take = (FEED_CHUNK - self.stage.len()).min(data.len());
            self.stage.extend_from_slice(&data[..take]);
            data = &data[take..];
            if self.stage.len() < FEED_CHUNK {
                return Ok(());
            }
            let chunk = std::mem::take(&mut self.stage);
            self.feed(&chunk, false)?;
            self.stage = chunk;
            self.stage.clear();
        }
        let (chunks, rest) = data.as_chunks::<FEED_CHUNK>();
        for chunk in chunks {
            self.feed(chunk, false)?;
        }
        self.stage.extend_from_slice(rest);
        Ok(())
    }

    fn feed(&mut self, chunk: &[u8], end: bool) -> Result<()> {
        let mut scratch = std::mem::take(&mut self.scratch);
        scratch.clear();
        let encoder = self.encoder.as_mut().expect("zstd has an encoder");
        let result = encoder.feed(chunk, end, &mut scratch);
        if result.is_ok() {
            self.push(&scratch, true);
        }
        self.scratch = scratch;
        result
    }

    /// Append pack bytes (`stored` when they are the entry's), cutting
    /// full parts off the front.
    fn push(&mut self, bytes: &[u8], stored: bool) {
        if stored {
            self.crc.update(bytes);
            self.stored += bytes.len() as u64;
        }
        self.out.extend_from_slice(bytes);
        while self.out.len() as u64 >= self.part_len {
            let bytes = self.out.split_to(self.part_len as usize).freeze();
            self.cut(bytes);
        }
    }

    fn cut(&mut self, bytes: Bytes) {
        let len = bytes.len() as u64;
        self.parts.push_back(Part {
            number: self.next_number,
            offset: self.emitted,
            bytes,
        });
        self.next_number += 1;
        self.emitted += len;
    }

    /// End the blob, write the footer and trailer, and return the
    /// remaining parts.
    ///
    /// Fails if the blob was shorter than its digest's size, or if digests
    /// are verified and it does not match.
    pub fn finish(mut self) -> Result<StreamFinished> {
        if self.failed {
            return Err(Error::Poisoned);
        }
        if self.fed != self.digest.size {
            return Err(Error::SizeMismatch {
                expected: self.digest.size,
                got: self.fed,
            });
        }
        if let Some(hasher) = self.hasher.take()
            && hasher.finish() != self.digest.hash
        {
            return Err(Error::Digest(self.digest.to_string()));
        }
        let codec = match self.state {
            State::Sampling => {
                // The blob was no longer than the sample: it is the sample,
                // and its compressed form is the entry if it saves enough.
                let policy = self.policy.as_ref().expect("sampling has a policy");
                let encoder = self.encoder.as_mut().expect("sampling has an encoder");
                let mut compressed = std::mem::take(&mut self.scratch);
                compressed.clear();
                encoder.compress(&self.stage, &mut compressed)?;
                let stage = std::mem::take(&mut self.stage);
                if policy.worth_it(compressed.len() as u64, stage.len() as u64) {
                    self.push(&compressed, true);
                    Codec::Zstd
                } else {
                    self.push(&stage, true);
                    Codec::Raw
                }
            }
            State::Raw => Codec::Raw,
            State::Zstd => {
                let last = std::mem::take(&mut self.stage);
                self.feed(&last, true)?;
                Codec::Zstd
            }
        };
        let entry = Entry {
            digest: self.digest,
            location: Location {
                offset: HEADER_LEN,
                stored_len: self.stored,
                codec,
                crc32c: self.crc.finish(),
            },
        };
        let mut tail = Vec::new();
        Footer::encode_tail(&self.meta, &[entry], HEADER_LEN + self.stored, &mut tail);
        self.push(&tail, false);
        if !self.out.is_empty() {
            let rest = self.out.split().freeze();
            self.cut(rest);
        }
        Ok(StreamFinished {
            parts: self.parts.into_iter().collect(),
            entry,
            pack_len: self.emitted,
            part_count: self.next_number - 1,
        })
    }
}
