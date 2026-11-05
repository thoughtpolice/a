// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A whole-pack verify, and every read, on arbitrary bytes: no panics,
//! and the in-memory and ranged readers agree.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

use blob_pack::*;
use bytes::Bytes;

fn run(data: &[u8]) {
    let bytes = Bytes::copy_from_slice(data);
    let len = bytes.len() as u64;
    let verified = Pack::verify(bytes.clone());
    let parsed = Pack::parse(bytes.clone());
    let reader = PackReader::open(bytes.clone(), len);
    assert_eq!(parsed.is_ok(), reader.is_ok());
    if verified.is_ok() {
        assert!(parsed.is_ok());
    }
    let (Ok(parsed), Ok(reader)) = (parsed, reader) else {
        return;
    };
    assert_eq!(parsed.footer(), reader.footer());
    let config = PlanConfig {
        max_gap: data.len() as u64 % 512,
        max_range: 1 + data.len() as u64 % 4096,
    };
    assert_eq!(verified.is_ok(), reader.verify(&config).is_ok());
    let by_reader = reader.read_all(&config, false);
    let by_pack: Result<Vec<Bytes>> = (0..parsed.entries().len())
        .map(|i| parsed.read(i))
        .collect();
    match (&by_reader, &by_pack) {
        (Ok(a), Ok(b)) => assert_eq!(a, b),
        (Err(_), Err(_)) => {}
        _ => panic!("readers disagree"),
    }
    for i in 0..parsed.entries().len() {
        if let Ok(data) = parsed.read_verified(i) {
            parsed.entries()[i].digest.verify(&data).unwrap();
        }
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
