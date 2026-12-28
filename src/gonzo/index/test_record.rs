// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The on-disk format.

use blob_pack::{Codec, Digest, DigestFunction, Location, PackId};
use bytes::Bytes;
use hegel::TestCase;
use hegel::generators as gs;

use crate::record::*;

fn draw_bytes(tc: &TestCase, max: usize) -> Bytes {
    let bytes: Vec<u8> = tc.draw(gs::vecs(gs::integers::<u8>()).max_size(max));
    Bytes::from(bytes)
}

fn draw_node(tc: &TestCase) -> NodeId {
    NodeId([tc.draw(gs::integers::<u8>()); 32])
}

fn draw_digest(tc: &TestCase) -> Digest {
    Digest::new(
        DigestFunction::from_code(tc.draw(gs::integers::<u8>().min_value(1))).unwrap(),
        [tc.draw(gs::integers::<u8>()); 32],
        tc.draw(gs::integers::<u64>()),
    )
}

/// `decode` takes back what was encoded, and no proper prefix of it.
fn check<T: PartialEq + std::fmt::Debug>(
    value: &T,
    encoded: &Bytes,
    decode: impl Fn(&Bytes) -> Option<T>,
) {
    assert_eq!(decode(encoded).as_ref(), Some(value));
    for cut in 0..encoded.len() {
        assert_ne!(decode(&encoded.slice(..cut)).as_ref(), Some(value));
    }
}

#[hegel::test(test_cases = 200, database = None)]
fn blob_records_round_trip(tc: TestCase) {
    let blob = match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => Blob::Inline(draw_bytes(&tc, 200)),
        1 => Blob::Pending(draw_node(&tc)),
        _ => Blob::Cold {
            pack: PackId::from_bytes([tc.draw(gs::integers::<u8>()); 16]),
            location: Location {
                offset: u64::from(tc.draw(gs::integers::<u32>())),
                stored_len: u64::from(tc.draw(gs::integers::<u32>())),
                codec: if tc.draw(gs::booleans()) {
                    Codec::Raw
                } else {
                    Codec::Zstd
                },
                crc32c: tc.draw(gs::integers::<u32>()),
            },
        },
    };
    let size = match &blob {
        Blob::Inline(data) => data.len() as u64,
        _ => tc.draw(gs::integers::<u64>()),
    };
    let record = BlobRecord { size, blob };
    check(&record, &record.encode(), BlobRecord::decode);
}

#[hegel::test(test_cases = 200, database = None)]
fn action_records_round_trip(tc: TestCase) {
    let count = tc.draw(gs::integers::<usize>().max_value(5));
    let record = ActionRecord {
        node: draw_node(&tc),
        at: tc.draw(gs::integers::<i64>()),
        needs: (0..count).map(|_| draw_digest(&tc)).collect(),
        result: draw_bytes(&tc, 100),
    };
    check(&record, &record.encode(), ActionRecord::decode);
}

#[hegel::test(test_cases = 200, database = None)]
fn pack_states_round_trip(tc: TestCase) {
    let at = tc.draw(gs::integers::<i64>());
    let state = match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => PackState::Allocated {
            node: draw_node(&tc),
            at,
        },
        1 => PackState::Committed {
            bytes: tc.draw(gs::integers::<u64>()),
            entries: tc.draw(gs::integers::<u32>()),
        },
        _ => PackState::Retired { at },
    };
    check(&state, &state.encode(), PackState::decode);
}

#[hegel::test(test_cases = 100, database = None)]
fn pending_keys_name_their_blob(tc: TestCase) {
    let (node, digest) = (draw_node(&tc), draw_digest(&tc));
    let key = pending_key(&node, &digest);
    assert!(key.starts_with(&pending_prefix(&node)));
    assert_eq!(parse_pending(&key, &encode_pending(&digest)), Some(digest));
}

#[hegel::test(test_cases = 500, database = None)]
fn damaged_records_do_not_panic(tc: TestCase) {
    let bytes = draw_bytes(&tc, 120);
    let _ = BlobRecord::decode(&bytes);
    let _ = ActionRecord::decode(&bytes);
    let _ = PackState::decode(&bytes);
    let _ = decode_node(&bytes);
    let _ = decode_format(&bytes);
    let _ = parse_pending(&bytes, &bytes);
}

/// Stores outlive the code: these may only ever change with [`LAYOUT`].
#[test]
fn the_format_is_pinned() {
    let hash = [7; 32];
    let digest = Digest::new(DigestFunction::BLAKE3, hash, 0x0102);
    assert_eq!(blob_key(&digest)[..], [&b"b\x09"[..], &hash].concat());
    assert_eq!(action_key(&digest)[..], [&b"a\x09"[..], &hash].concat());

    let cold = BlobRecord {
        size: 0x0102,
        blob: Blob::Cold {
            pack: PackId::from_bytes([9; 16]),
            location: Location {
                offset: 36,
                stored_len: 5,
                codec: Codec::Zstd,
                crc32c: 0x0a0b_0c0d,
            },
        },
    };
    let expected = [
        &[3, 2, 1, 0, 0, 0, 0, 0, 0][..],
        &[9; 16],
        &[36, 0, 0, 0, 0, 0, 0, 0],
        &[5, 0, 0, 0, 0, 0, 0, 0],
        &[1, 0x0d, 0x0c, 0x0b, 0x0a],
    ]
    .concat();
    assert_eq!(cold.encode()[..], expected);

    assert_eq!(
        decode_format(&Bytes::from_static(&[2, 0, 0, 0])),
        Err("layout 2, not 1".to_string())
    );
}
