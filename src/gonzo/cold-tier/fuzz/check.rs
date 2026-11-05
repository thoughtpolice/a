// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The commit check on whatever the bucket returns: on arbitrary tails
//! and claims it never panics, and what it accepts describes a pack of
//! the claimed length and ID; on real packs it accepts the true claim and
//! refuses any damaged byte burst or altered claim, which CRC-32C always
//! catches.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use arbitrary::Unstructured;
use blob_pack::{FOOTER_ENTRY_LEN, FOOTER_FIXED_LEN, HEADER_LEN, TRAILER_LEN};
use cold_tier::{ErrorKind, PackClaim, check_tail};

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    if u.arbitrary().unwrap_or(false) {
        arbitrary_tail(&mut u);
    } else {
        real_pack(&mut u);
    }
}

fn arbitrary_tail(u: &mut Unstructured) {
    let id = common::any_id(u);
    let claim = PackClaim {
        len: u.arbitrary().unwrap_or(0),
        footer_len: u.arbitrary().unwrap_or(0),
        footer_crc32c: u.arbitrary().unwrap_or(0),
    };
    let pack_len = if u.arbitrary().unwrap_or(true) {
        claim.len
    } else {
        u.arbitrary().unwrap_or(0)
    };
    let tail = u.bytes(u.len()).unwrap_or_default();
    if let Ok(footer) = check_tail(id, &claim, tail, pack_len) {
        assert_eq!(footer.meta.id, id);
        assert_eq!(pack_len, claim.len);
        let entries = footer.entries.len() as u64;
        assert_eq!(
            claim.footer_len,
            FOOTER_FIXED_LEN + FOOTER_ENTRY_LEN * entries
        );
        assert_eq!(
            footer.footer_offset + claim.footer_len + TRAILER_LEN,
            pack_len
        );
        let mut next = HEADER_LEN;
        for entry in &footer.entries {
            assert_eq!(entry.location.offset, next);
            next += entry.location.stored_len;
        }
        assert_eq!(next, footer.footer_offset);
    }
}

fn real_pack(u: &mut Unstructured) {
    let id = common::any_id(u);
    let pack = common::pack(u, id);
    let len = pack.len() as u64;
    let claim = PackClaim::of_pack(&pack).expect("a pack's own claim");
    let footer = check_tail(id, &claim, &pack, len).expect("the true claim passes");
    assert_eq!(footer.meta.id, id);

    // One burst of up to four damaged bytes in the claimed tail.
    let tail_start = (len - claim.tail_len()) as usize;
    let mut damaged = pack.to_vec();
    let at = tail_start
        + u.int_in_range(0..=claim.tail_len() as usize - 1)
            .unwrap_or(0);
    let width = u
        .int_in_range(1..=4usize)
        .unwrap_or(1)
        .min(damaged.len() - at);
    let mut changed = false;
    for byte in &mut damaged[at..at + width] {
        let flip: u8 = u.arbitrary().unwrap_or(1);
        changed |= flip != 0;
        *byte ^= flip;
    }
    if changed {
        let error = check_tail(id, &claim, &damaged, len).expect_err("damage is caught");
        assert_eq!(error.kind(), ErrorKind::Mismatch);
    }

    // An altered claim.
    let mut wrong = claim;
    match u.int_in_range(0..=2u8).unwrap_or(0) {
        0 => wrong.len ^= u.arbitrary::<u64>().unwrap_or(1),
        1 => wrong.footer_len ^= u.arbitrary::<u64>().unwrap_or(1),
        _ => wrong.footer_crc32c ^= u.arbitrary::<u32>().unwrap_or(1),
    }
    if wrong != claim {
        let error = check_tail(id, &wrong, &pack, len).expect_err("a wrong claim fails");
        assert!(matches!(
            error.kind(),
            ErrorKind::Mismatch | ErrorKind::Invalid
        ));
    }

    // Under another ID.
    let other = common::any_id(u);
    if other != id {
        let error = check_tail(other, &claim, &pack, len).expect_err("another ID fails");
        assert_eq!(error.kind(), ErrorKind::Mismatch);
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
