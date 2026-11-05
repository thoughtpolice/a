// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Structure-aware mutation: a generated pack, damaged by arbitrary
//! mutations. Every read must fail or return exactly an original blob; a
//! pack left unchanged must read in full.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use arbitrary::Unstructured;
use blob_pack::*;
use bytes::Bytes;

fn mutate(u: &mut Unstructured, pack: &mut Vec<u8>) {
    let count = u.int_in_range(1..=8u8).unwrap_or(1);
    for _ in 0..count {
        if pack.is_empty() {
            return;
        }
        let n = pack.len();
        let pos = u.int_in_range(0..=n - 1).unwrap_or(0);
        match u.int_in_range(0..=6u8).unwrap_or(0) {
            0 => pack[pos] ^= 1 << u.int_in_range(0..=7u8).unwrap_or(0),
            1 => pack[pos] ^= u.int_in_range(1..=255u8).unwrap_or(1),
            2 => pack.truncate(pos),
            3 => {
                let extra = u.int_in_range(1..=64usize).unwrap_or(1);
                let bytes = u.bytes(extra.min(u.len())).unwrap_or_default().to_vec();
                pack.extend_from_slice(&bytes);
            }
            4 => {
                let end = u.int_in_range(pos..=n).unwrap_or(pos);
                pack.drain(pos..end);
            }
            5 => {
                let len = u.int_in_range(1..=(n - pos).min(256)).unwrap_or(1);
                let copy = pack[pos..pos + len].to_vec();
                let at = u.int_in_range(0..=pack.len()).unwrap_or(0);
                pack.splice(at..at, copy);
            }
            _ => {
                let other = u.int_in_range(0..=n - 1).unwrap_or(0);
                pack.swap(pos, other);
            }
        }
    }
}

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let config = common::config(&mut u);
    let meta = common::meta(&mut u);
    let blobs = common::blobs(&mut u, 8, 20_000);
    let pack = common::build(meta, &config, &blobs);
    let mut damaged = pack.bytes.to_vec();
    mutate(&mut u, &mut damaged);
    let damaged = Bytes::from(damaged);
    let unchanged = damaged == pack.bytes;
    let original = |digest: &Digest| -> Option<&[u8]> {
        pack.entries
            .iter()
            .position(|e| e.digest == *digest)
            .map(|i| &blobs[i][..])
    };
    let must = |ok: bool, what: &str| assert!(ok || !unchanged, "{what} failed on an intact pack");

    let verified = Pack::verify(damaged.clone());
    must(verified.is_ok(), "verify");
    match Pack::parse(damaged.clone()) {
        Ok(parsed) => {
            for i in 0..parsed.entries().len() {
                let digest = parsed.entries()[i].digest;
                for read in [parsed.read(i), parsed.read_verified(i)] {
                    match read {
                        Ok(got) => assert_eq!(
                            Some(&got[..]),
                            original(&digest),
                            "a read returned bytes never written"
                        ),
                        Err(_) => must(false, "read"),
                    }
                }
            }
        }
        Err(_) => must(false, "parse"),
    }
    let plan_config = common::plan_config(&mut u);
    match PackReader::open(damaged.clone(), damaged.len() as u64) {
        Ok(reader) => {
            must(reader.verify(&plan_config).is_ok(), "reader verify");
            match reader.read_all(&plan_config, false) {
                Ok(all) => {
                    for (got, entry) in all.iter().zip(reader.entries()) {
                        assert_eq!(Some(&got[..]), original(&entry.digest));
                    }
                }
                Err(_) => must(false, "read_all"),
            }
        }
        Err(_) => must(false, "open"),
    }
    // Ranged reads by the index's locations, which the damage did not touch.
    for (entry, blob) in pack.entries.iter().zip(&blobs) {
        let range = entry.location.range();
        if range.end as usize > damaged.len() {
            continue;
        }
        let stored = damaged.slice(range.start as usize..range.end as usize);
        match read_entry_verified(stored, &entry.location, &entry.digest) {
            Ok(got) => assert_eq!(&got[..], &blob[..]),
            Err(_) => must(false, "ranged read"),
        }
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
