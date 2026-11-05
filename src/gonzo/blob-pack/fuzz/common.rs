// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Pieces the fuzz targets share: packs and parameters built from fuzz
//! input with `arbitrary`, and the invariants they check.

#![allow(dead_code)]

use arbitrary::Unstructured;
use blob_pack::*;
use bytes::Bytes;

/// `len` incompressible bytes from `seed`.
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

/// A blob: noise, a repeated pattern, or bytes taken from the input.
pub fn blob(u: &mut Unstructured, max: usize) -> Vec<u8> {
    let len = u.int_in_range(0..=max).unwrap_or(0);
    match u.int_in_range(0..=3u8).unwrap_or(0) {
        0 => noise(u.arbitrary().unwrap_or(1), len),
        1 => {
            let pattern: Vec<u8> = (0..u.int_in_range(1..=16usize).unwrap_or(1))
                .map(|i| u.arbitrary().unwrap_or(i as u8))
                .collect();
            pattern.iter().copied().cycle().take(len).collect()
        }
        2 => vec![u.arbitrary().unwrap_or(0); len],
        _ => {
            let take = len.min(u.len());
            u.bytes(take).map(<[u8]>::to_vec).unwrap_or_default()
        }
    }
}

pub fn digest(index: usize, data: &[u8]) -> Digest {
    let function = if index.is_multiple_of(2) {
        DigestFunction::SHA256
    } else {
        DigestFunction::BLAKE3
    };
    Digest::of(function, data).expect("supported")
}

pub fn meta(u: &mut Unstructured) -> PackMeta {
    let ms = u.int_in_range(0..=MAX_PACK_ID_TIMESTAMP_MS).unwrap_or(0);
    let random: [u8; 10] = u.arbitrary().unwrap_or_default();
    PackMeta::new(
        PackId::new(ms, random).expect("in range"),
        u.arbitrary().unwrap_or(0),
    )
}

/// A configuration with thresholds small enough for fuzz-sized blobs.
pub fn config(u: &mut Unstructured) -> PackConfig {
    let compression = if u.ratio(1, 5).unwrap_or(false) {
        None
    } else {
        Some(CompressionPolicy {
            level: [-3, 1, 3, 3, 9][u.int_in_range(0..=4usize).unwrap_or(2)],
            min_saving_percent: u.int_in_range(0..=100).unwrap_or(10),
            sample_len: u.int_in_range(1..=300_000).unwrap_or(4096),
            min_size: u.int_in_range(0..=200).unwrap_or(64),
        })
    };
    PackConfig {
        target_len: u.int_in_range(96..=1 << 20).unwrap_or(1 << 16),
        own_pack_min: u.int_in_range(0..=1 << 20).unwrap_or(1 << 15),
        part_len: u.int_in_range(1..=1 << 18).unwrap_or(4096),
        compression,
        verify_digests: u.arbitrary().unwrap_or(true),
    }
}

pub fn plan_config(u: &mut Unstructured) -> PlanConfig {
    PlanConfig {
        max_gap: u.int_in_range(0..=1 << 20).unwrap_or(256 * 1024),
        max_range: u.int_in_range(1..=1 << 22).unwrap_or(32 << 20),
    }
}

pub fn blobs(u: &mut Unstructured, max_count: usize, max_len: usize) -> Vec<Vec<u8>> {
    let count = u.int_in_range(0..=max_count).unwrap_or(0);
    (0..count).map(|_| blob(u, max_len)).collect()
}

pub fn build(meta: PackMeta, config: &PackConfig, blobs: &[Vec<u8>]) -> FinishedPack {
    let mut builder = PackBuilder::new(meta, config.clone()).expect("valid configuration");
    for (i, data) in blobs.iter().enumerate() {
        builder.add(digest(i, data), data).expect("matching digest");
    }
    builder.finish()
}

/// Split sizes for feeding a stream.
pub fn splits(u: &mut Unstructured) -> Vec<usize> {
    let count = u.int_in_range(1..=8usize).unwrap_or(1);
    (0..count)
        .map(|_| u.int_in_range(1..=300_000usize).unwrap_or(4096))
        .collect()
}

/// Stream `data` into a pack, written in pieces of `splits` (cycled).
pub fn stream(meta: PackMeta, config: &PackConfig, data: &[u8], splits: &[usize]) -> Vec<Part> {
    let mut writer = StreamWriter::new(meta, digest(0, data), config).expect("valid configuration");
    let mut parts = Vec::new();
    let mut at = 0;
    for &n in splits.iter().cycle() {
        if at == data.len() {
            break;
        }
        let end = (at + n).min(data.len());
        writer.write(&data[at..end]).expect("within the size");
        at = end;
        while let Some(part) = writer.next_part() {
            parts.push(part);
        }
    }
    parts.extend(writer.finish().expect("complete blob").parts);
    parts
}

pub fn join(parts: &[Part]) -> Bytes {
    let mut out = Vec::new();
    for part in parts {
        out.extend_from_slice(&part.bytes);
    }
    out.into()
}

/// The blob in `blobs` with this digest, if any.
pub fn original<'a>(blobs: &'a [Vec<u8>], digest: &Digest) -> Option<&'a [u8]> {
    blobs
        .iter()
        .enumerate()
        .find(|(i, b)| self::digest(*i, b) == *digest)
        .map(|(_, b)| &b[..])
}

/// Check that a correct pack holds exactly `blobs` by every read path.
pub fn assert_holds(pack: &Bytes, blobs: &[Vec<u8>], plan_config: &PlanConfig) {
    let parsed = Pack::verify(pack.clone()).expect("a written pack verifies");
    parsed.verify_contents().expect("and its contents");
    assert_eq!(parsed.entries().len(), blobs.len());
    for (i, data) in blobs.iter().enumerate() {
        assert_eq!(&parsed.read_verified(i).expect("readable")[..], &data[..]);
        let entry = parsed.entries()[i];
        let mut decoder = EntryDecoder::new(entry.location, entry.digest.size).expect("decoder");
        let mut out = Vec::new();
        let stored = parsed.stored(i).expect("stored");
        for piece in stored.chunks(1 + i * 7919) {
            decoder.feed(piece, &mut out).expect("decodes");
        }
        decoder.finish().expect("finishes");
        assert_eq!(&out[..], &data[..]);
    }
    let reader = PackReader::open(pack.clone(), pack.len() as u64).expect("opens");
    reader.verify(plan_config).expect("verifies in ranges");
    let all = reader.read_all(plan_config, true).expect("reads in ranges");
    for (got, want) in all.iter().zip(blobs) {
        assert_eq!(&got[..], &want[..]);
    }
}

/// Check every promise [`plan`] makes about its result.
pub fn check_plan(spans: &[Span], config: &PlanConfig, planned: &Plan) {
    let mut seen = vec![0usize; spans.len()];
    for &i in &planned.empty {
        assert_eq!(spans[i].len, 0);
        seen[i] += 1;
    }
    for (r, range) in planned.ranges.iter().enumerate() {
        assert!(!range.entries.is_empty());
        assert!(range.start < range.end);
        let first = spans[range.entries[0]];
        assert_eq!(range.start, first.offset);
        let end = range.entries.iter().map(|&i| spans[i].end()).max().unwrap();
        assert_eq!(range.end, end);
        for pair in range.entries.windows(2) {
            let (a, b) = (spans[pair[0]], spans[pair[1]]);
            assert!(a <= b);
            if a != b {
                assert!(b.offset >= a.end() && b.offset - a.end() <= config.max_gap);
            }
        }
        if range.entries.iter().any(|&i| spans[i] != first) {
            assert!(range.len() <= config.max_range);
        }
        for &i in &range.entries {
            assert!(spans[i].len > 0);
            seen[i] += 1;
        }
        if let Some(next) = planned.ranges.get(r + 1) {
            assert!(range.end <= next.start);
            let joining = spans[next.entries[0]];
            assert!(
                joining.offset - range.end > config.max_gap
                    || joining.end() - range.start > config.max_range
            );
        }
    }
    assert!(seen.iter().all(|&n| n == 1));
}
