// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Shared pieces of the tests: blob contents, digests and packs.

#![allow(dead_code)]

use bytes::Bytes;

use crate::*;

/// `len` bytes from the stream `seed`: incompressible, cheap in any size.
pub fn noise(seed: u64, len: usize) -> Vec<u8> {
    let mut state = seed | 1;
    let mut out = Vec::with_capacity(len + 8);
    while out.len() < len {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out.extend_from_slice(&state.to_le_bytes());
    }
    out.truncate(len);
    out
}

/// `len` bytes that zstd shrinks a lot: words from a small vocabulary,
/// chosen by `seed`.
pub fn text(seed: u64, len: usize) -> Vec<u8> {
    const WORDS: [&[u8]; 8] = [
        b"pack ", b"entry ", b"footer ", b"zstd ", b"range ", b"blob ", b"crc ", b"\n",
    ];
    let mut state = seed | 1;
    let mut out = Vec::with_capacity(len + 8);
    while out.len() < len {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out.extend_from_slice(WORDS[(state % 8) as usize]);
    }
    out.truncate(len);
    out
}

/// The kinds of contents tests mix.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Noise,
    Text,
    /// Compressible head, incompressible tail: the sample says compress.
    TextThenNoise,
    /// Incompressible head, compressible tail: the sample says raw.
    NoiseThenText,
    Zeros,
}

pub const KINDS: [Kind; 5] = [
    Kind::Noise,
    Kind::Text,
    Kind::TextThenNoise,
    Kind::NoiseThenText,
    Kind::Zeros,
];

pub fn blob(kind: Kind, seed: u64, len: usize) -> Vec<u8> {
    match kind {
        Kind::Noise => noise(seed, len),
        Kind::Text => text(seed, len),
        Kind::Zeros => vec![0; len],
        Kind::TextThenNoise => {
            let mut v = text(seed, len / 2);
            v.extend(noise(seed, len - len / 2));
            v
        }
        Kind::NoiseThenText => {
            let mut v = noise(seed, len / 2);
            v.extend(text(seed, len - len / 2));
            v
        }
    }
}

pub fn sha256(data: &[u8]) -> Digest {
    Digest::of(DigestFunction::SHA256, data).unwrap()
}

pub fn blake3(data: &[u8]) -> Digest {
    Digest::of(DigestFunction::BLAKE3, data).unwrap()
}

/// A digest under the function chosen by `seed`.
pub fn digest_by(seed: u64, data: &[u8]) -> Digest {
    if seed.is_multiple_of(2) {
        sha256(data)
    } else {
        blake3(data)
    }
}

pub fn meta(n: u64) -> PackMeta {
    let id = PackId::new(
        1_700_000_000_000 + n,
        (n as u128).to_le_bytes()[..10].try_into().unwrap(),
    )
    .unwrap();
    PackMeta::new(id, 1_700_000_000_000 + n)
}

/// A small configuration whose thresholds tests can cross cheaply.
pub fn small_config() -> PackConfig {
    PackConfig {
        target_len: 64 * 1024,
        own_pack_min: 32 * 1024,
        part_len: 8 * 1024,
        compression: Some(CompressionPolicy {
            sample_len: 4096,
            ..Default::default()
        }),
        verify_digests: true,
    }
}

/// A pack of `blobs` built in memory.
pub fn build(meta: PackMeta, config: &PackConfig, blobs: &[Vec<u8>]) -> FinishedPack {
    let mut builder = PackBuilder::new(meta, config.clone()).unwrap();
    for (i, data) in blobs.iter().enumerate() {
        builder.add(digest_by(i as u64, data), data).unwrap();
    }
    builder.finish()
}

/// `blob` streamed into a pack of its own, written in pieces of the sizes
/// in `splits` (cycled), returning the parts and the result.
pub fn stream(
    meta: PackMeta,
    config: &PackConfig,
    digest: Digest,
    blob: &[u8],
    splits: &[usize],
) -> (Vec<Part>, StreamFinished) {
    let mut writer = StreamWriter::new(meta, digest, config).unwrap();
    let mut parts = Vec::new();
    let mut at = 0;
    let mut sizes = splits.iter().copied().filter(|&s| s > 0).cycle();
    while at < blob.len() {
        let n = sizes.next().unwrap_or(blob.len()).min(blob.len() - at);
        writer.write(&blob[at..at + n]).unwrap();
        at += n;
        while let Some(part) = writer.next_part() {
            parts.push(part);
        }
    }
    let finished = writer.finish().unwrap();
    parts.extend(finished.parts.iter().cloned());
    (parts, finished)
}

/// The parts of a streamed pack joined back into the pack.
pub fn join(parts: &[Part]) -> Bytes {
    let mut out = Vec::new();
    for part in parts {
        out.extend_from_slice(&part.bytes);
    }
    out.into()
}

/// Check that `pack` holds exactly `blobs`, in order, through every read
/// path: whole-pack verify, footer listing, entry by entry, stored bytes,
/// planned ranges through a reader, and location-only reads.
pub fn assert_holds(pack: &Bytes, blobs: &[Vec<u8>], plan_config: &PlanConfig) {
    let parsed = Pack::verify(pack.clone()).unwrap();
    parsed.verify_contents().unwrap();
    assert_eq!(parsed.entries().len(), blobs.len());
    for (i, (entry, data)) in parsed.entries().iter().zip(blobs).enumerate() {
        assert_eq!(entry.digest.size, data.len() as u64);
        assert_eq!(&parsed.read(i).unwrap()[..], &data[..]);
        assert_eq!(&parsed.read_verified(i).unwrap()[..], &data[..]);
        let stored = parsed.stored(i).unwrap();
        let range = entry.location.range();
        assert_eq!(&stored[..], &pack[range.start as usize..range.end as usize]);
        let by_location = read_entry(stored.clone(), &entry.location, entry.digest.size).unwrap();
        assert_eq!(&by_location[..], &data[..]);
        let location = Location::from_bytes(&entry.location.to_bytes()).unwrap();
        assert_eq!(location, entry.location);
        let mut decoder = EntryDecoder::new(entry.location, entry.digest.size).unwrap();
        let mut out = Vec::new();
        for piece in stored.chunks(7919) {
            decoder.feed(piece, &mut out).unwrap();
        }
        decoder.finish().unwrap();
        assert_eq!(&out[..], &data[..]);
    }
    let footer = Footer::parse_tail(pack, pack.len() as u64).unwrap();
    assert_eq!(&footer, parsed.footer());

    let reader = PackReader::open(pack.clone(), pack.len() as u64).unwrap();
    assert_eq!(reader.footer(), parsed.footer());
    reader.read_header().unwrap();
    reader.verify(plan_config).unwrap();
    let all = reader.read_all(plan_config, true).unwrap();
    assert_eq!(all.len(), blobs.len());
    for (got, want) in all.iter().zip(blobs) {
        assert_eq!(&got[..], &want[..]);
    }
}
