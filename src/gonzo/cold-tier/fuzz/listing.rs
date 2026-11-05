// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Directory listings over whatever a shard directory holds: files and
//! directories under any names, packs among them. A listing never fails,
//! accounts for every entry exactly once, and calls an entry a pack only
//! if it is a file named for a pack of that shard; cleaning removes the
//! temporary files and nothing else.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use std::collections::BTreeMap;
use std::time::Duration;

use arbitrary::Unstructured;
use cold_tier::{ColdTier, DirOptions, DirTier, Layout, TEMP_PREFIX};

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let temp = tempfile::tempdir().expect("a temporary directory");
    let layout = Layout::new("r").expect("valid");
    let tier = DirTier::open(temp.path(), layout.clone(), DirOptions::default()).expect("opens");
    let shard: u8 = u.arbitrary().unwrap_or(0);
    let dir = temp.path().join("r/packs").join(format!("{shard:02x}"));
    std::fs::create_dir_all(&dir).expect("a shard directory");

    // name -> (is a file, length)
    let mut planted = BTreeMap::new();
    for _ in 0..u.int_in_range(0..=12).unwrap_or(0) {
        let name = match u.int_in_range(0..=3u8).unwrap_or(0) {
            0 => {
                let mut random = [0u8; 10];
                random[9] = if u.arbitrary().unwrap_or(true) {
                    shard
                } else {
                    shard.wrapping_add(1)
                };
                let id = blob_pack::PackId::new(u.int_in_range(0..=1 << 40).unwrap_or(0), random)
                    .expect("in range");
                id.to_string()
            }
            1 => format!(
                "{TEMP_PREFIX}{}",
                u.arbitrary::<String>().unwrap_or_default()
            ),
            _ => u.arbitrary::<String>().unwrap_or_default(),
        };
        let usable = !name.is_empty()
            && name.len() < 200
            && name != "."
            && name != ".."
            && !name.contains(['/', '\0']);
        if !usable || planted.contains_key(&name) {
            continue;
        }
        let path = dir.join(&name);
        let file = u.arbitrary().unwrap_or(true);
        let len = u.int_in_range(0..=64usize).unwrap_or(0);
        if file {
            std::fs::write(&path, vec![b'x'; len]).expect("a file");
        } else {
            std::fs::create_dir(&path).expect("a directory");
        }
        planted.insert(name, (file, if file { len as u64 } else { 0 }));
    }

    let rt = common::runtime();
    let listing = rt
        .block_on(tier.list_shard(shard))
        .expect("listings never fail");
    let prefix = layout.shard_prefix(shard);
    let mut seen = BTreeMap::new();
    for pack in &listing.packs {
        let name = pack.id.to_string();
        assert_eq!(pack.id.shard(), shard);
        let (file, len) = planted.get(&name).expect("a planted pack");
        assert!(*file, "a directory listed as a pack");
        assert_eq!(pack.len, *len);
        assert!(seen.insert(name, true).is_none());
    }
    for other in &listing.other {
        let name = other.key.strip_prefix(&prefix).expect("a key in the shard");
        let (file, len) = planted.get(name).expect("a planted entry");
        assert_eq!(
            other.temporary,
            *file && name.starts_with(TEMP_PREFIX),
            "{name:?}"
        );
        if *file {
            assert_eq!(other.len, *len);
        }
        assert!(seen.insert(name.to_string(), false).is_none());
    }
    assert_eq!(seen.len(), planted.len());

    let cleaned = rt.block_on(tier.clean(Duration::ZERO)).expect("cleans");
    let temporary = listing.other.iter().filter(|o| o.temporary).count();
    assert_eq!(cleaned.temporary_files, temporary);
    let after = rt
        .block_on(tier.list_shard(shard))
        .expect("listings never fail");
    assert_eq!(after.packs, listing.packs);
    assert!(after.other.iter().all(|o| !o.temporary));
    assert_eq!(after.other.len(), listing.other.len() - temporary);
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
