// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Round-trip and determinism properties of both writers and every read
//! path, over generated blobs and configurations. (Buck runs tests in the
//! repository root, so hegel keeps no example database there.)

use bytes::Bytes;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_gen::*;
use super::test_helpers::*;
use crate::codec::FEED_CHUNK;
use crate::*;

/// Any blobs, any order, any configuration: the in-memory writer's pack
/// holds them, readable by every path.
#[hegel::test(test_cases = 300, database = None)]
fn in_memory_packs_round_trip(tc: TestCase) {
    let config = draw_config(&tc);
    let blobs = draw_blobs(&tc, &config, 24, 300_000, 600_000);
    let pack = build(draw_meta(&tc), &config, &blobs);
    assert_eq!(pack.entries.len(), blobs.len());
    assert_holds(&pack.bytes, &blobs, &draw_plan_config(&tc));
}

/// Groups added together sit together, in the order given, whatever was
/// added around them.
#[hegel::test(test_cases = 200, database = None)]
fn groups_are_contiguous_in_append_order(tc: TestCase) {
    let config = draw_config(&tc);
    let mut builder = PackBuilder::new(draw_meta(&tc), config.clone()).unwrap();
    let groups = tc.draw(gs::integers::<usize>().max_value(6));
    let mut all = Vec::new();
    for _ in 0..groups {
        let blobs = draw_blobs(&tc, &config, 5, 20_000, 60_000);
        let digests: Vec<Digest> = blobs.iter().map(|b| draw_digest(&tc, b)).collect();
        let added = builder
            .add_all(digests.iter().copied().zip(blobs.iter().map(|b| &b[..])))
            .unwrap();
        for pair in added.windows(2) {
            assert_eq!(
                pair[1].location.offset,
                pair[0].location.offset + pair[0].location.stored_len
            );
        }
        for (entry, digest) in added.iter().zip(&digests) {
            assert_eq!(entry.digest, *digest);
        }
        all.extend(blobs);
    }
    let len = builder.len();
    let pack = builder.finish();
    assert_eq!(pack.bytes.len() as u64, len);
    assert_holds(&pack.bytes, &all, &PlanConfig::default());
}

/// One blob through the streamed writer, fed in any pieces: parts are
/// numbered and placed in order, all but the last exactly `part_len`, and
/// together they are a pack holding the blob.
#[hegel::test(test_cases = 300, database = None)]
fn streamed_packs_round_trip(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 700_000);
    let digest = draw_digest(&tc, &data);
    let splits = draw_splits(&tc);
    let (parts, finished) = stream(draw_meta(&tc), &config, digest, &data, &splits);
    assert_eq!(finished.part_count as usize, parts.len());
    let mut offset = 0;
    for (i, part) in parts.iter().enumerate() {
        assert_eq!(part.number as usize, i + 1);
        assert_eq!(part.offset, offset);
        assert!(!part.bytes.is_empty());
        if i + 1 < parts.len() {
            assert_eq!(part.bytes.len() as u64, config.part_len);
        } else {
            assert!(part.bytes.len() as u64 <= config.part_len);
        }
        offset += part.bytes.len() as u64;
    }
    assert_eq!(offset, finished.pack_len);
    let pack = join(&parts);
    assert_eq!(
        finished.entry,
        Pack::parse(pack.clone()).unwrap().entries()[0]
    );
    assert_holds(&pack, &[data], &draw_plan_config(&tc));
}

/// How the bytes are fed changes nothing: two different splittings give
/// identical parts.
#[hegel::test(test_cases = 300, database = None)]
fn streamed_output_ignores_how_bytes_are_fed(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 700_000);
    let digest = draw_digest(&tc, &data);
    let meta = draw_meta(&tc);
    let (a, _) = stream(meta, &config, digest, &data, &draw_splits(&tc));
    let (b, _) = stream(meta, &config, digest, &data, &draw_splits(&tc));
    let (c, _) = stream(meta, &config, digest, &data, &[data.len().max(1)]);
    assert_eq!(a, b);
    assert_eq!(a, c);
}

/// The two writers agree: a blob streamed into a pack of its own is byte
/// for byte the in-memory pack of that blob alone.
#[hegel::test(test_cases = 300, database = None)]
fn the_writers_agree(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 700_000);
    let digest = draw_digest(&tc, &data);
    let meta = draw_meta(&tc);
    let (parts, finished) = stream(meta, &config, digest, &data, &draw_splits(&tc));
    let mut builder = PackBuilder::new(meta, config).unwrap();
    let entry = builder.add(digest, &data).unwrap();
    assert_eq!(entry, finished.entry);
    assert_eq!(join(&parts), builder.finish().bytes);
}

/// Packs are a function of their inputs.
#[hegel::test(test_cases = 200, database = None)]
fn packs_are_deterministic(tc: TestCase) {
    let config = draw_config(&tc);
    let blobs = draw_blobs(&tc, &config, 12, 200_000, 400_000);
    let meta = draw_meta(&tc);
    assert_eq!(
        build(meta, &config, &blobs).bytes,
        build(meta, &config, &blobs).bytes
    );
}

/// Entries are stored the same way wherever they land, so reordering the
/// blobs reorders the stored bytes and nothing else.
#[hegel::test(test_cases = 200, database = None)]
fn stored_bytes_do_not_depend_on_neighbours(tc: TestCase) {
    let config = draw_config(&tc);
    let blobs = draw_blobs(&tc, &config, 10, 100_000, 300_000);
    let order: Vec<usize> = tc.draw(gs::permutations((0..blobs.len()).collect::<Vec<_>>()));
    let meta = draw_meta(&tc);
    let forward = build(meta, &config, &blobs);
    let mut builder = PackBuilder::new(meta, config).unwrap();
    for &i in &order {
        builder
            .add(digest_by(i as u64, &blobs[i]), &blobs[i])
            .unwrap();
    }
    let shuffled = builder.finish();
    let stored = |p: &FinishedPack, i: usize| {
        let r = p.entries[i].location.range();
        p.bytes.slice(r.start as usize..r.end as usize)
    };
    for (position, &i) in order.iter().enumerate() {
        assert_eq!(stored(&shuffled, position), stored(&forward, i));
        let (a, b) = (
            shuffled.entries[position].location,
            forward.entries[i].location,
        );
        assert_eq!(
            (a.codec, a.crc32c, a.stored_len),
            (b.codec, b.crc32c, b.stored_len)
        );
    }
}

/// Any subset of entries, asked for in any order and with repeats, comes
/// back exactly through planned ranges: sliced from fetched ranges by
/// location alone, and through a reader.
#[hegel::test(test_cases = 300, database = None)]
fn planned_reads_return_every_wanted_entry(tc: TestCase) {
    let config = draw_config(&tc);
    let blobs = draw_blobs(&tc, &config, 30, 50_000, 400_000);
    let pack = build(draw_meta(&tc), &config, &blobs);
    let wanted: Vec<usize> = if blobs.is_empty() {
        Vec::new()
    } else {
        tc.draw(
            gs::vecs(gs::integers::<usize>().max_value(blobs.len() - 1)).max_size(3 * blobs.len()),
        )
    };
    let plan_config = draw_plan_config(&tc);
    let spans: Vec<Span> = wanted
        .iter()
        .map(|&i| Span::from(&pack.entries[i].location))
        .collect();
    let planned = plan(&spans, &plan_config).unwrap();
    let mut seen = vec![0; wanted.len()];
    for &w in &planned.empty {
        seen[w] += 1;
        let entry = pack.entries[wanted[w]];
        let got = read_entry_verified(Bytes::new(), &entry.location, &entry.digest).unwrap();
        assert!(got.is_empty() && blobs[wanted[w]].is_empty());
    }
    for range in &planned.ranges {
        let fetched = pack.bytes.slice(range.start as usize..range.end as usize);
        for &w in &range.entries {
            seen[w] += 1;
            let entry = pack.entries[wanted[w]];
            let stored = range.slice(&fetched, spans[w]).unwrap();
            let got = read_entry_verified(stored, &entry.location, &entry.digest).unwrap();
            assert_eq!(&got[..], &blobs[wanted[w]][..]);
        }
    }
    assert!(seen.iter().all(|&n| n == 1));

    let reader = PackReader::open(pack.bytes.clone(), pack.bytes.len() as u64).unwrap();
    let verify = tc.draw(gs::booleans());
    let got = reader.read_entries(&wanted, &plan_config, verify).unwrap();
    for (got, &i) in got.iter().zip(&wanted) {
        assert_eq!(&got[..], &blobs[i][..]);
    }
}

/// The streaming entry decoder agrees with the one-shot one, however the
/// stored bytes arrive.
#[hegel::test(test_cases = 300, database = None)]
fn the_entry_decoder_accepts_any_split(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 400_000);
    let pack = build(draw_meta(&tc), &config, std::slice::from_ref(&data));
    let parsed = Pack::parse(pack.bytes).unwrap();
    let entry = parsed.entries()[0];
    let stored = parsed.stored(0).unwrap();
    let splits = draw_splits(&tc);
    let mut decoder = EntryDecoder::new(entry.location, entry.digest.size).unwrap();
    let mut out = Vec::new();
    let mut at = 0;
    for &n in splits.iter().cycle() {
        if at == stored.len() {
            break;
        }
        let end = (at + n).min(stored.len());
        decoder.feed(&stored[at..end], &mut out).unwrap();
        at = end;
    }
    decoder.finish().unwrap();
    assert_eq!(out, data);
}

/// Packs at the default sizes: a 32 MiB in-memory pack, and a blob of 16
/// MiB or more streamed in 16 MiB parts. Few cases, as each is large.
#[hegel::test(
    test_cases = 4,
    database = None,
    suppress_health_check = [hegel::HealthCheck::LargeInitialTestCase, hegel::HealthCheck::TooSlow]
)]
fn default_sized_packs_round_trip(tc: TestCase) {
    let config = PackConfig::default();
    let mut builder = PackBuilder::new(draw_meta(&tc), config.clone()).unwrap();
    let mut blobs = Vec::new();
    let mut seed = tc.draw(gs::integers::<u64>());
    while !builder.is_full() {
        seed = seed.wrapping_add(1);
        let len = size_near(&tc, &[0, 4096, 128 * 1024], 3 << 20) as usize;
        let data = blob(KINDS[(seed % 5) as usize], seed, len);
        if !builder.has_room_for(data.len() as u64) {
            break;
        }
        builder.add(digest_by(seed, &data), &data).unwrap();
        blobs.push(data);
    }
    let pack = builder.finish();
    assert!(pack.bytes.len() as u64 <= config.target_len + (3 << 20));
    assert_holds(&pack.bytes, &blobs, &PlanConfig::default());

    let len = size_near(&tc, &[16 << 20, 32 << 20], 40 << 20).max(16 << 20);
    let data = blob(draw_kind(&tc), seed, len as usize);
    assert!(config.wants_own_pack(data.len() as u64));
    let digest = sha256(&data);
    let splits = [FEED_CHUNK * 3 + 17, 1 << 20, 5];
    let (parts, _) = stream(draw_meta(&tc), &config, digest, &data, &splits);
    for part in &parts[..parts.len() - 1] {
        assert_eq!(part.bytes.len(), 16 << 20);
    }
    assert_holds(&join(&parts), &[data], &PlanConfig::default());
}
