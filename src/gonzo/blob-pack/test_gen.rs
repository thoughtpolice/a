// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Hegel generators shared by the property tests. Contents are drawn as a
//! kind, a seed and a length and then expanded, rather than byte by byte,
//! so that large blobs cost nothing to draw. Lengths cluster around the
//! thresholds that change behaviour: the sample length, zstd's feed chunk,
//! the part length and the pack target.

#![allow(dead_code)]

use hegel::Generator as _;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_helpers::*;
use crate::codec::FEED_CHUNK;
use crate::*;

/// A length up to `max`: uniform, or within 2 of one of `points`.
pub fn size_near(tc: &TestCase, points: &[u64], max: u64) -> u64 {
    if points.is_empty() || tc.draw(gs::booleans()) {
        tc.draw(gs::integers::<u64>().max_value(max))
    } else {
        let point = tc.draw(gs::sampled_from(points));
        let delta = tc.draw(gs::integers::<i64>().min_value(-2).max_value(2));
        point.saturating_add_signed(delta).min(max)
    }
}

pub fn draw_kind(tc: &TestCase) -> Kind {
    tc.draw(gs::sampled_from(&KINDS[..]))
}

pub fn draw_policy(tc: &TestCase) -> Option<CompressionPolicy> {
    if tc.draw(gs::integers::<u8>().max_value(4)) == 0 {
        return None;
    }
    Some(CompressionPolicy {
        level: tc.draw(gs::sampled_from(&[-5, 1, 3, 3, 3, 6, 19][..])),
        min_saving_percent: tc.draw(gs::sampled_from(&[0, 10, 10, 50, 100][..])),
        sample_len: tc.draw(gs::sampled_from(
            &[
                1,
                64,
                4096,
                FEED_CHUNK as u64,
                FEED_CHUNK as u64 + 1,
                200_000,
            ][..],
        )),
        min_size: tc.draw(gs::sampled_from(&[0, 1, 64, 1000][..])),
    })
}

/// A configuration with thresholds small enough to cross in a test.
pub fn draw_config(tc: &TestCase) -> PackConfig {
    PackConfig {
        target_len: tc.draw(gs::integers::<u64>().min_value(96).max_value(1 << 20)),
        own_pack_min: tc.draw(gs::integers::<u64>().max_value(1 << 20)),
        part_len: size_near(tc, &[1, 97, 4096, FEED_CHUNK as u64, 1 << 18], 1 << 18).max(1),
        compression: draw_policy(tc),
        verify_digests: tc.draw(gs::booleans()),
    }
}

pub fn draw_plan_config(tc: &TestCase) -> PlanConfig {
    PlanConfig {
        max_gap: size_near(tc, &[0, 1, 62, 4096], 1 << 20),
        max_range: size_near(tc, &[1, 100, 4096, 1 << 16], 1 << 22).max(1),
    }
}

/// One blob, its length near the configuration's thresholds.
pub fn draw_blob(tc: &TestCase, config: &PackConfig, max: u64) -> Vec<u8> {
    let mut points = vec![0, 1, FEED_CHUNK as u64, 2 * FEED_CHUNK as u64];
    points.extend([config.part_len, config.own_pack_min, config.target_len]);
    if let Some(policy) = &config.compression {
        points.extend([policy.sample_len, policy.min_size]);
    }
    let len = size_near(tc, &points, max);
    let kind = draw_kind(tc);
    let seed = tc.draw(gs::integers::<u64>());
    blob(kind, seed, len as usize)
}

/// Up to `max_count` blobs whose lengths add up to at most `budget`.
pub fn draw_blobs(
    tc: &TestCase,
    config: &PackConfig,
    max_count: usize,
    max: u64,
    budget: u64,
) -> Vec<Vec<u8>> {
    let count = tc.draw(gs::integers::<usize>().max_value(max_count));
    let mut left = budget;
    let mut blobs = Vec::with_capacity(count);
    for _ in 0..count {
        let blob = draw_blob(tc, config, max.min(left));
        left -= blob.len() as u64;
        blobs.push(blob);
    }
    blobs
}

/// Sizes to split a stream of writes into.
pub fn draw_splits(tc: &TestCase) -> Vec<usize> {
    tc.draw(
        gs::vecs(gs::one_of(vec![
            gs::integers::<usize>().min_value(1).max_value(16).boxed(),
            gs::integers::<usize>()
                .min_value(1)
                .max_value(3 * FEED_CHUNK)
                .boxed(),
            gs::sampled_from(vec![FEED_CHUNK - 1, FEED_CHUNK, FEED_CHUNK + 1]).boxed(),
        ]))
        .min_size(1)
        .max_size(12),
    )
}

pub fn draw_meta(tc: &TestCase) -> PackMeta {
    let id = PackId::new(
        tc.draw(gs::integers::<u64>().max_value(MAX_PACK_ID_TIMESTAMP_MS)),
        tc.draw(gs::arrays::<_, u8, 10>(gs::integers::<u8>())),
    )
    .unwrap();
    PackMeta::new(id, tc.draw(gs::integers::<u64>()))
}

/// A digest of `data` under a drawn supported function.
pub fn draw_digest(tc: &TestCase, data: &[u8]) -> Digest {
    if tc.draw(gs::booleans()) {
        sha256(data)
    } else {
        blake3(data)
    }
}
