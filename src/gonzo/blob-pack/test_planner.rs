// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The range planner's invariants, over generated entry layouts, and its
//! edge cases.

use hegel::TestCase;
use hegel::generators as gs;

use super::test_gen::*;
use crate::*;

/// Check every promise [`plan`] makes about its result for `spans`.
pub fn check_plan(spans: &[Span], config: &PlanConfig, planned: &Plan) {
    let mut seen = vec![0usize; spans.len()];
    for &i in &planned.empty {
        assert_eq!(spans[i].len, 0);
        seen[i] += 1;
    }
    for (r, range) in planned.ranges.iter().enumerate() {
        assert!(!range.entries.is_empty());
        assert!(range.start < range.end, "{range:?}");
        let first = spans[range.entries[0]];
        assert_eq!(range.start, first.offset, "tight start");
        let last_end = range.entries.iter().map(|&i| spans[i].end()).max().unwrap();
        assert_eq!(range.end, last_end, "tight end");
        for pair in range.entries.windows(2) {
            let (a, b) = (spans[pair[0]], spans[pair[1]]);
            assert!(a <= b, "entries in offset order");
            if a != b {
                assert!(b.offset >= a.end());
                assert!(b.offset - a.end() <= config.max_gap, "gap cap");
            }
        }
        let distinct = range.entries.iter().any(|&i| spans[i] != first);
        if distinct {
            assert!(range.len() <= config.max_range, "range cap: {range:?}");
        }
        for &i in &range.entries {
            assert!(spans[i].len > 0);
            assert!(spans[i].offset >= range.start && spans[i].end() <= range.end);
            seen[i] += 1;
        }
        if let Some(next) = planned.ranges.get(r + 1) {
            assert!(range.end <= next.start, "disjoint and ordered");
            // Greedy: the next range's first entry could not have joined.
            let joining = spans[next.entries[0]];
            assert!(
                joining.offset - range.end > config.max_gap
                    || joining.end() - range.start > config.max_range,
                "{range:?} could have taken {joining:?}"
            );
        }
    }
    assert!(
        seen.iter().all(|&n| n == 1),
        "each span exactly once: {seen:?}"
    );
}

/// Spans laid out like the entries of a pack: back to back from an
/// offset, with drawn lengths (some empty, some huge).
fn draw_layout(tc: &TestCase) -> Vec<Span> {
    let count = tc.draw(gs::integers::<usize>().max_value(60));
    let mut offset = tc.draw(gs::integers::<u64>().max_value(1 << 40));
    let mut spans = Vec::with_capacity(count);
    for _ in 0..count {
        let len = size_near(tc, &[0, 1, 4096, 1 << 18, 1 << 25, 40 << 20], 1 << 26);
        spans.push(Span { offset, len });
        offset += len;
    }
    spans
}

/// Wanted entries from a layout: a subset, possibly repeated, in any order.
fn draw_wanted(tc: &TestCase, layout: &[Span]) -> Vec<Span> {
    if layout.is_empty() {
        return Vec::new();
    }
    let picks: Vec<usize> = tc.draw(
        gs::vecs(gs::integers::<usize>().max_value(layout.len() - 1)).max_size(2 * layout.len()),
    );
    picks.into_iter().map(|i| layout[i]).collect()
}

fn draw_config_wide(tc: &TestCase) -> PlanConfig {
    if tc.draw(gs::booleans()) {
        PlanConfig::default()
    } else {
        PlanConfig {
            max_gap: size_near(tc, &[0, 1, 256 * 1024], 1 << 30),
            max_range: size_near(tc, &[1, 4096, 32 << 20], 1 << 30).max(1),
        }
    }
}

#[hegel::test(test_cases = 1000, database = None)]
fn plans_keep_every_promise(tc: TestCase) {
    let layout = draw_layout(&tc);
    let wanted = draw_wanted(&tc, &layout);
    let config = draw_config_wide(&tc);
    let planned = plan(&wanted, &config).unwrap();
    check_plan(&wanted, &config, &planned);
}

/// The plan depends on what is wanted, not on the order it is asked in.
#[hegel::test(test_cases = 500, database = None)]
fn plans_ignore_the_order_of_requests(tc: TestCase) {
    let layout = draw_layout(&tc);
    let wanted = draw_wanted(&tc, &layout);
    let shuffled: Vec<usize> = tc.draw(gs::permutations((0..wanted.len()).collect::<Vec<_>>()));
    let config = draw_config_wide(&tc);
    let a = plan(&wanted, &config).unwrap();
    let other: Vec<Span> = shuffled.iter().map(|&i| wanted[i]).collect();
    let b = plan(&other, &config).unwrap();
    let bounds = |p: &Plan| {
        p.ranges
            .iter()
            .map(|r| (r.start, r.end))
            .collect::<Vec<_>>()
    };
    assert_eq!(bounds(&a), bounds(&b));
}

/// An entry longer than the cap gets a range of its own (shared only with
/// requests for the same entry).
#[hegel::test(test_cases = 500, database = None)]
fn oversized_entries_stand_alone(tc: TestCase) {
    let layout = draw_layout(&tc);
    let wanted = draw_wanted(&tc, &layout);
    let config = draw_config_wide(&tc);
    let planned = plan(&wanted, &config).unwrap();
    for range in &planned.ranges {
        for &i in &range.entries {
            if wanted[i].len > config.max_range {
                assert!(range.entries.iter().all(|&j| wanted[j] == wanted[i]));
                assert_eq!(
                    (range.start, range.end),
                    (wanted[i].offset, wanted[i].end())
                );
            }
        }
    }
}

/// Spans that overlap without being equal cannot come from one pack.
#[hegel::test(test_cases = 300, database = None)]
fn overlapping_spans_are_refused(tc: TestCase) {
    let offset = tc.draw(gs::integers::<u64>().max_value(1 << 30));
    let len = tc.draw(gs::integers::<u64>().min_value(2).max_value(1 << 20));
    let shift = tc.draw(gs::integers::<u64>().max_value(len - 1));
    let other_len = tc.draw(gs::integers::<u64>().min_value(1).max_value(1 << 20));
    let a = Span { offset, len };
    let b = Span {
        offset: offset + shift,
        len: other_len,
    };
    tc.assume(a != b);
    assert!(plan(&[a, b], &PlanConfig::default()).is_err());
    assert!(plan(&[b, a], &PlanConfig::default()).is_err());
}

#[test]
fn edge_cases() {
    let config = PlanConfig::default();
    let s = |offset, len| Span { offset, len };

    assert_eq!(plan(&[], &config).unwrap(), Plan::default());

    let planned = plan(&[s(36, 0), s(100, 0)], &config).unwrap();
    assert!(planned.ranges.is_empty());
    assert_eq!(planned.empty, vec![0, 1]);

    // Duplicates share one fetch.
    let planned = plan(&[s(36, 10), s(36, 10), s(36, 10)], &config).unwrap();
    assert_eq!(planned.ranges.len(), 1);
    assert_eq!(planned.ranges[0].entries, vec![0, 1, 2]);

    // Unsorted input; a gap of exactly max_gap merges, one more does not.
    let gap = config.max_gap;
    let planned = plan(&[s(200 + gap, 5), s(100, 100)], &config).unwrap();
    assert_eq!(planned.ranges.len(), 1);
    assert_eq!(planned.ranges[0].entries, vec![1, 0]);
    let planned = plan(&[s(201 + gap, 5), s(100, 100)], &config).unwrap();
    assert_eq!(planned.ranges.len(), 2);

    // Adjacent entries merge even with no gap allowed.
    let tight = PlanConfig {
        max_gap: 0,
        max_range: 100,
    };
    let planned = plan(&[s(0, 50), s(50, 50), s(100, 1)], &tight).unwrap();
    assert_eq!(planned.ranges.len(), 2);
    assert_eq!((planned.ranges[0].start, planned.ranges[0].end), (0, 100));

    // An oversized entry stands alone, with its duplicate.
    let big = config.max_range + 1;
    let planned = plan(
        &[s(0, 10), s(10, big), s(10 + big, 10), s(10, big)],
        &config,
    )
    .unwrap();
    assert_eq!(planned.ranges.len(), 3);
    assert_eq!(planned.ranges[1].entries, vec![1, 3]);
    check_plan(
        &[s(0, 10), s(10, big), s(10 + big, 10), s(10, big)],
        &config,
        &planned,
    );

    // The cap splits a run of small entries.
    let run: Vec<Span> = (0..10).map(|i| s(i * 10, 10)).collect();
    let capped = PlanConfig {
        max_gap: 0,
        max_range: 35,
    };
    let planned = plan(&run, &capped).unwrap();
    let bounds: Vec<_> = planned.ranges.iter().map(|r| (r.start, r.end)).collect();
    assert_eq!(bounds, vec![(0, 30), (30, 60), (60, 90), (90, 100)]);

    assert!(plan(&[s(u64::MAX, 1)], &config).is_err());
    // Found by fuzz-plan: an overflowing span next to others, which
    // `Span::end` once overflowed on instead of saturating.
    let overflowing = [s(u64::MAX - 3, 10), s(5, 5), s(u64::MAX - 3, 10)];
    assert_eq!(overflowing[0].end(), u64::MAX);
    assert!(plan(&overflowing, &config).is_err());
    assert!(
        plan(
            &[s(0, 1)],
            &PlanConfig {
                max_gap: 0,
                max_range: 0
            }
        )
        .is_err()
    );

    // Slicing checks the fetched length and the span.
    let range = &plan(&[s(10, 5), s(20, 5)], &config).unwrap().ranges[0];
    let fetched = bytes::Bytes::from(vec![0u8; 15]);
    assert_eq!(range.slice(&fetched, s(20, 5)).unwrap().len(), 5);
    assert!(range.slice(&fetched.slice(..14), s(20, 5)).is_err());
    assert!(range.slice(&fetched, s(21, 5)).is_err());
}
