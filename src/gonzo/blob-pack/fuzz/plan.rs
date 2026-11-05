// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Structure-aware: the planner on arbitrary wanted spans and parameters.
//! Every plan must keep its promises; a refusal must be for spans that
//! overlap without being equal, or that overflow.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use arbitrary::Unstructured;
use blob_pack::*;

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let config = PlanConfig {
        max_gap: u.arbitrary().unwrap_or(0),
        max_range: u.arbitrary::<u64>().unwrap_or(1).max(1),
    };
    let config = if u.ratio(1, 2).unwrap_or(false) {
        common::plan_config(&mut u)
    } else {
        config
    };
    let count = u.int_in_range(0..=64usize).unwrap_or(0);
    let mut spans = Vec::with_capacity(count);
    if u.arbitrary().unwrap_or(true) {
        // Laid out like a pack's entries, then picked with repeats.
        let mut offset: u64 = u.int_in_range(0..=1 << 40).unwrap_or(36);
        let mut layout = Vec::new();
        for _ in 0..count.max(1) {
            let len = u.int_in_range(0..=64u64 << 20).unwrap_or(0);
            layout.push(Span { offset, len });
            offset += len + u.int_in_range(0..=1u64 << 20).unwrap_or(0);
        }
        for _ in 0..count {
            spans.push(layout[u.choose_index(layout.len()).unwrap_or(0)]);
        }
    } else {
        for _ in 0..count {
            spans.push(Span {
                offset: u.arbitrary().unwrap_or(0),
                len: u.arbitrary().unwrap_or(0),
            });
        }
    }
    match plan(&spans, &config) {
        Ok(planned) => common::check_plan(&spans, &config, &planned),
        Err(_) => {
            let overflow = spans.iter().any(|s| s.offset.checked_add(s.len).is_none());
            let mut sorted: Vec<Span> = spans.iter().copied().filter(|s| s.len > 0).collect();
            sorted.sort();
            sorted.dedup();
            let overlap = sorted.windows(2).any(|w| w[1].offset < w[0].end());
            assert!(overflow || overlap, "refused {spans:?}");
        }
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
