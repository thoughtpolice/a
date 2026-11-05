// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Roots and keys from anywhere: a root is accepted only if it is a safe
//! prefix, every pack's key parses back to it, and any key classifies
//! without failing, as a pack only if it is exactly that pack's key.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use arbitrary::Unstructured;
use cold_tier::{ErrorKind, KeyKind, Layout, TEMP_PREFIX};

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let root: String = u.arbitrary().unwrap_or_default();
    let layout = match Layout::new(&root) {
        Ok(layout) => layout,
        Err(e) => {
            assert_eq!(e.kind(), ErrorKind::Invalid);
            return;
        }
    };
    let normal = layout.root();
    assert!(
        !normal.starts_with('/') && !normal.ends_with('/'),
        "{normal:?}"
    );
    if !normal.is_empty() {
        for segment in normal.split('/') {
            assert!(!segment.is_empty() && segment != "." && segment != "..");
            assert!(!segment.chars().any(|c| c.is_control() || c == '\\'));
        }
    }
    assert_eq!(Layout::new(normal).expect("a normal root is valid"), layout);

    let id = common::any_id(&mut u);
    let key = layout.key(id);
    assert_eq!(layout.classify(&key), KeyKind::Pack(id));

    // A key near the interesting prefixes, then anything after it.
    let prefix = match u.int_in_range(0..=3u8).unwrap_or(0) {
        0 => String::new(),
        1 => layout.packs_prefix(),
        2 => layout.shard_prefix(u.arbitrary().unwrap_or(0)),
        _ => layout.shard_prefix(id.shard()),
    };
    let tail: String = u.arbitrary().unwrap_or_default();
    for candidate in [format!("{prefix}{tail}"), tail.clone()] {
        let packs = layout.packs_prefix();
        match layout.classify(&candidate) {
            KeyKind::Pack(found) => {
                assert_eq!(layout.key(found), candidate);
                assert_eq!(layout.pack_id(&candidate), Some(found));
            }
            KeyKind::Temporary => {
                assert!(candidate.starts_with(&packs));
                let name = candidate.rsplit('/').next().expect("a name");
                assert!(name.starts_with(TEMP_PREFIX));
                assert_eq!(layout.pack_id(&candidate), None);
            }
            KeyKind::Foreign => {
                assert!(candidate.starts_with(&packs));
                assert_eq!(layout.pack_id(&candidate), None);
            }
            KeyKind::Outside => assert!(!candidate.starts_with(&packs)),
        }
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
