// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Decoding one entry from a fetched range and a location record, with
//! hostile zstd: the one-shot and streaming decoders must agree, never
//! produce more than the blob's size, and only succeed with exactly it.
//!
//! Input: a 21-byte location, an 8-byte size, a flag byte, a split byte,
//! then the stored bytes. With the flag's low bit set the location's
//! CRC-32C is replaced by the stored bytes' own, so decoding is reached.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

use blob_pack::*;
use bytes::Bytes;

/// Keeps a claimed size from asking for more memory than a fuzz run has.
const MAX_SIZE: u64 = 8 << 20;

fn run(data: &[u8]) {
    let Some((head, stored)) = data.split_at_checked(LOCATION_LEN + 10) else {
        return;
    };
    let Ok(mut location) = Location::from_bytes(head[..LOCATION_LEN].try_into().unwrap()) else {
        return;
    };
    let size = u64::from_le_bytes(head[LOCATION_LEN..LOCATION_LEN + 8].try_into().unwrap())
        % (MAX_SIZE + 1);
    let flags = head[LOCATION_LEN + 8];
    let split = head[LOCATION_LEN + 9] as usize * 97 + 1;
    if flags & 1 == 1 {
        location.crc32c = crc32c(stored);
        location.stored_len = stored.len() as u64;
    }
    let stored = Bytes::copy_from_slice(stored);

    let one_shot = read_entry(stored.clone(), &location, size);
    let streamed = EntryDecoder::new(location, size).and_then(|mut decoder| {
        let mut out = Vec::new();
        for piece in stored.chunks(split) {
            decoder.feed(piece, &mut out)?;
            assert!(out.len() as u64 <= size, "decoded past the size");
        }
        decoder.finish().map(|()| out)
    });
    match (&one_shot, &streamed) {
        (Ok(a), Ok(b)) => {
            assert_eq!(a.len() as u64, size);
            assert_eq!(&a[..], &b[..]);
            if location.codec == Codec::Raw {
                assert_eq!(a, &stored);
            }
            // A successful decode is the frame's whole content.
            if location.codec == Codec::Zstd {
                assert_eq!(
                    &zstd::decode_all(&stored[..]).expect("valid frame")[..],
                    &a[..]
                );
            }
        }
        (Err(_), Err(_)) => {}
        _ => panic!("decoders disagree: {one_shot:?} vs {streamed:?}"),
    }
    if let Ok(data) = &one_shot {
        let digest = Digest::of(DigestFunction::BLAKE3, data).unwrap();
        assert_eq!(
            read_entry_verified(stored, &location, &digest).unwrap(),
            *data
        );
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
