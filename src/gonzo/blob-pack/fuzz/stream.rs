// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Structure-aware differential: one blob streamed with two arbitrary
//! splittings, with one write, and through the in-memory writer, must give
//! byte-identical packs and identical part boundaries.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use arbitrary::Unstructured;

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let config = common::config(&mut u);
    let meta = common::meta(&mut u);
    let blob = common::blob(&mut u, 600_000);
    let a = common::stream(meta, &config, &blob, &common::splits(&mut u));
    let b = common::stream(meta, &config, &blob, &common::splits(&mut u));
    let whole = common::stream(meta, &config, &blob, &[blob.len().max(1)]);
    assert_eq!(a, b);
    assert_eq!(a, whole);
    for (i, part) in a.iter().enumerate() {
        assert_eq!(part.number as usize, i + 1);
        if i + 1 < a.len() {
            assert_eq!(part.bytes.len() as u64, config.part_len);
        }
    }
    let in_memory = common::build(meta, &config, std::slice::from_ref(&blob));
    assert_eq!(common::join(&a), in_memory.bytes);
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
