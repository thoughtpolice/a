// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Structure-aware: generated blobs and parameters through the in-memory
//! writer, read back by every path, and each blob also streamed into a
//! pack of its own.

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
    let blobs = common::blobs(&mut u, 12, 100_000);
    let plan_config = common::plan_config(&mut u);
    let pack = common::build(meta, &config, &blobs);
    common::assert_holds(&pack.bytes, &blobs, &plan_config);
    if let Some(first) = blobs.first() {
        let splits = common::splits(&mut u);
        let parts = common::stream(meta, &config, first, &splits);
        common::assert_holds(
            &common::join(&parts),
            std::slice::from_ref(first),
            &plan_config,
        );
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
