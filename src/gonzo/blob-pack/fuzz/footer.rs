// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The trailer and footer parsers on arbitrary bytes. Whatever they
//! accept must describe a pack: entries tiling the space between header
//! and footer, a footer ending where the trailer starts.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

use blob_pack::*;
use bytes::Bytes;

fn check(footer: &Footer, pack_len: u64) {
    let mut next = HEADER_LEN;
    for entry in &footer.entries {
        assert_eq!(entry.location.offset, next);
        next += entry.location.stored_len;
        if entry.location.codec == Codec::Raw {
            assert_eq!(entry.location.stored_len, entry.digest.size);
        }
        assert_ne!(entry.digest.function.code(), 0);
    }
    assert_eq!(next, footer.footer_offset);
    let footer_len = FOOTER_FIXED_LEN + FOOTER_ENTRY_LEN * footer.entries.len() as u64;
    assert_eq!(footer.footer_offset + footer_len + TRAILER_LEN, pack_len);
}

fn run(data: &[u8]) {
    // The input as a whole pack.
    let len = data.len() as u64;
    if let Ok(footer) = Footer::parse_tail(data, len) {
        check(&footer, len);
        let pack = Pack::parse(Bytes::copy_from_slice(data)).expect("same parse");
        assert_eq!(pack.footer(), &footer);
    }
    if data.len() >= TRAILER_LEN as usize
        && let Ok(trailer) = Trailer::parse(&data[data.len() - TRAILER_LEN as usize..], len)
    {
        assert_eq!(trailer.footer_offset + trailer.tail_len(), len);
    }
    // The input as the tail of a longer pack, whose length leads it.
    if let Some((head, tail)) = data.split_first_chunk::<8>() {
        let pack_len = u64::from_le_bytes(*head).max(tail.len() as u64);
        match Footer::parse_tail(tail, pack_len) {
            Ok(footer) => check(&footer, pack_len),
            Err(Error::TailTooShort { needed, got }) => {
                assert!(needed > got && got == tail.len() as u64 && needed <= pack_len);
            }
            Err(_) => {}
        }
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
