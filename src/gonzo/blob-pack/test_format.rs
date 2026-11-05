// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The byte layout, checked against an encoder written from the crate
//! documentation alone, and the small types around it.

use bytes::Bytes;

use super::test_helpers::*;
use crate::*;

#[test]
fn crc32c_is_castagnoli() {
    // The standard check value of CRC-32C.
    assert_eq!(crc32c(b"123456789"), 0xe306_9283);
    assert_eq!(crc32c(b""), 0);
}

/// The layout as the documentation tables give it, written independently
/// of the crate's encoder.
fn spec_pack(meta: &PackMeta, blobs: &[(Digest, Vec<u8>)]) -> Vec<u8> {
    let mut pack = Vec::new();
    pack.extend_from_slice(b"GZPACK01");
    pack.extend_from_slice(meta.id.as_bytes());
    pack.extend_from_slice(&meta.created_ms.to_le_bytes());
    let crc = crc32c(&pack);
    pack.extend_from_slice(&crc.to_le_bytes());
    assert_eq!(pack.len(), 36);

    let mut records = Vec::new();
    for (digest, data) in blobs {
        let offset = pack.len() as u64;
        pack.extend_from_slice(data);
        records.push(digest.function.code());
        records.extend_from_slice(&digest.hash);
        records.extend_from_slice(&digest.size.to_le_bytes());
        records.extend_from_slice(&offset.to_le_bytes());
        records.extend_from_slice(&(data.len() as u64).to_le_bytes());
        records.push(0);
        records.extend_from_slice(&crc32c(data).to_le_bytes());
    }
    let footer_offset = pack.len() as u64;
    let mut footer = Vec::new();
    footer.extend_from_slice(meta.id.as_bytes());
    footer.extend_from_slice(&meta.created_ms.to_le_bytes());
    footer.extend_from_slice(&(blobs.len() as u32).to_le_bytes());
    footer.extend_from_slice(&records);
    assert_eq!(footer.len(), 28 + 62 * blobs.len());
    pack.extend_from_slice(&footer);

    let mut trailer = Vec::new();
    trailer.extend_from_slice(&footer_offset.to_le_bytes());
    trailer.extend_from_slice(&(footer.len() as u64).to_le_bytes());
    trailer.extend_from_slice(&crc32c(&footer).to_le_bytes());
    let crc = crc32c(&trailer);
    trailer.extend_from_slice(&crc.to_le_bytes());
    trailer.extend_from_slice(b"GZPACK01");
    assert_eq!(trailer.len(), 32);
    pack.extend_from_slice(&trailer);
    pack
}

#[test]
fn raw_packs_match_the_documented_layout() {
    let raw = PackConfig {
        compression: None,
        ..small_config()
    };
    for count in [0, 1, 2, 5] {
        let blobs: Vec<Vec<u8>> = (0..count).map(|i| noise(i, i as usize * 37)).collect();
        let pack = build(meta(count), &raw, &blobs);
        let with_digests: Vec<_> = blobs
            .iter()
            .enumerate()
            .map(|(i, b)| (digest_by(i as u64, b), b.clone()))
            .collect();
        assert_eq!(&pack.bytes[..], &spec_pack(&meta(count), &with_digests)[..]);
    }
}

#[test]
fn the_empty_pack_is_the_minimum() {
    let pack = build(meta(0), &small_config(), &[]);
    assert_eq!(pack.bytes.len() as u64, MIN_PACK_LEN);
    assert_eq!(MIN_PACK_LEN, 96);
    let parsed = Pack::verify(pack.bytes).unwrap();
    assert!(parsed.entries().is_empty());
    assert_eq!(parsed.meta(), &meta(0));
}

#[test]
fn zstd_entries_are_single_frames_recording_their_size() {
    let data = text(1, 100_000);
    let pack = build(meta(1), &small_config(), std::slice::from_ref(&data));
    let parsed = Pack::verify(pack.bytes).unwrap();
    let entry = parsed.entries()[0];
    assert_eq!(entry.location.codec, Codec::Zstd);
    assert!(entry.location.stored_len < 20_000);
    let frame = parsed.stored(0).unwrap();
    // What a compressed-blobs/zstd client does with the frame.
    assert_eq!(
        zstd::zstd_safe::get_frame_content_size(&frame).unwrap(),
        Some(100_000)
    );
    assert_eq!(zstd::decode_all(&frame[..]).unwrap(), data);
}

#[test]
fn compression_follows_the_sample() {
    let config = small_config();
    let policy = config.compression.clone().unwrap();
    let cases = [
        (Kind::Text, 10_000, Codec::Zstd),
        (Kind::Noise, 10_000, Codec::Raw),
        (Kind::Zeros, 63, Codec::Raw), // below min_size
        (Kind::Zeros, 64, Codec::Zstd),
        (Kind::TextThenNoise, 100_000, Codec::Zstd), // the head decides
        (Kind::NoiseThenText, 100_000, Codec::Raw),
    ];
    for (kind, len, codec) in cases {
        assert!(len as u64 > policy.sample_len || len < 5000);
        let pack = build(meta(2), &config, &[blob(kind, 3, len)]);
        assert_eq!(pack.entries[0].location.codec, codec, "{kind:?} {len}");
    }
    let never = PackConfig {
        compression: None,
        ..config
    };
    let pack = build(meta(2), &never, &[text(1, 10_000)]);
    assert_eq!(pack.entries[0].location.codec, Codec::Raw);
}

#[test]
fn pack_ids_order_by_time_and_print_as_fixed_hex() {
    let a = PackId::new(1, [0xff; 10]).unwrap();
    let b = PackId::new(2, [0; 10]).unwrap();
    assert!(a < b);
    assert!(a.to_string() < b.to_string());
    assert_eq!(a.timestamp_ms(), 1);
    assert_eq!(a.random(), [0xff; 10]);
    assert_eq!(a.to_string(), "000000000001ffffffffffffffffffff");
    assert_eq!(a.to_string().parse::<PackId>().unwrap(), a);
    assert_eq!(PackId::min_at(2).unwrap(), b);
    let max = PackId::new(MAX_PACK_ID_TIMESTAMP_MS, [7; 10]).unwrap();
    assert_eq!(max.timestamp_ms(), MAX_PACK_ID_TIMESTAMP_MS);
    assert!(PackId::new(MAX_PACK_ID_TIMESTAMP_MS + 1, [0; 10]).is_err());
    for bad in [
        "",
        "000000000001FFFFFFFFFFFFFFFFFFFF",
        "000000000001ffffffffffffffffffff0",
        "000000000001fffffffffffffffffffg",
        "00000000000\u{e9}fffffffffffffffffff",
    ] {
        assert!(bad.parse::<PackId>().is_err(), "{bad:?}");
    }
}

#[test]
fn digest_functions_use_reapi_numbers() {
    assert_eq!(DigestFunction::SHA256.code(), 1);
    assert_eq!(DigestFunction::SHA256TREE.code(), 8);
    assert_eq!(DigestFunction::BLAKE3.code(), 9);
    assert_eq!(DigestFunction::from_reapi(9), Some(DigestFunction::BLAKE3));
    assert_eq!(DigestFunction::from_reapi(0), None);
    assert_eq!(DigestFunction::from_reapi(256), None);
    assert!(DigestFunction::from_code(0).is_err());
    // The empty blob's well-known digests.
    assert_eq!(
        sha256(b"").to_string(),
        "SHA256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855/0"
    );
    assert_eq!(
        blake3(b"").to_string(),
        "BLAKE3:af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262/0"
    );
}

#[test]
fn unsupported_functions_are_carried_but_not_verified() {
    let data = noise(1, 100);
    let digest = Digest::new(DigestFunction::SHA256TREE, [7; 32], 100);
    let verifying = small_config();
    let mut builder = PackBuilder::new(meta(3), verifying.clone()).unwrap();
    assert!(matches!(
        builder.add(digest, &data),
        Err(Error::UnsupportedDigestFunction(8))
    ));
    let trusting = PackConfig {
        verify_digests: false,
        ..verifying
    };
    let mut builder = PackBuilder::new(meta(3), trusting).unwrap();
    builder.add(digest, &data).unwrap();
    let pack = Pack::verify(builder.finish().bytes).unwrap();
    assert_eq!(pack.entries()[0].digest, digest);
    assert_eq!(&pack.read(0).unwrap()[..], &data[..]);
    assert!(matches!(
        pack.read_verified(0),
        Err(Error::UnsupportedDigestFunction(8))
    ));
}

#[test]
fn writers_refuse_blobs_that_do_not_match_their_digests() {
    let data = noise(1, 1000);
    let mut wrong = sha256(&data);
    wrong.hash[0] ^= 1;
    let mut builder = PackBuilder::new(meta(4), small_config()).unwrap();
    assert!(matches!(builder.add(wrong, &data), Err(Error::Digest(_))));
    let short = Digest {
        size: 999,
        ..sha256(&data)
    };
    assert!(matches!(
        builder.add(short, &data),
        Err(Error::SizeMismatch { .. })
    ));
    assert!(builder.is_empty());

    let mut writer = StreamWriter::new(meta(4), wrong, &small_config()).unwrap();
    writer.write(&data).unwrap();
    assert!(matches!(writer.finish(), Err(Error::Digest(_))));

    let mut writer = StreamWriter::new(meta(4), sha256(&data), &small_config()).unwrap();
    writer.write(&data[..500]).unwrap();
    assert!(matches!(writer.finish(), Err(Error::SizeMismatch { .. })));

    let mut writer = StreamWriter::new(meta(4), sha256(&data), &small_config()).unwrap();
    writer.write(&data).unwrap();
    assert!(matches!(
        writer.write(b"x"),
        Err(Error::SizeMismatch { .. })
    ));
    assert!(matches!(writer.write(b""), Err(Error::Poisoned)));
}

#[test]
fn add_all_is_all_or_nothing() {
    let mut builder = PackBuilder::new(meta(5), small_config()).unwrap();
    let a = text(1, 3000);
    builder.add(sha256(&a), &a).unwrap();
    let before = builder.len();
    let b = noise(2, 500);
    let c = noise(3, 500);
    let mut bad = sha256(&c);
    bad.hash[31] ^= 0x80;
    assert!(
        builder
            .add_all([(sha256(&b), &b[..]), (bad, &c[..])])
            .is_err()
    );
    assert_eq!(builder.len(), before);
    assert_eq!(builder.entries().len(), 1);
    let added = builder
        .add_all([(sha256(&b), &b[..]), (sha256(&c), &c[..])])
        .unwrap();
    assert_eq!(added.len(), 2);
    assert_eq!(
        added[1].location.offset,
        added[0].location.offset + added[0].location.stored_len
    );
    assert_holds(&builder.finish().bytes, &[a, b, c], &PlanConfig::default());
}

#[test]
fn fullness_tracks_the_finished_length() {
    let config = small_config();
    let mut builder = PackBuilder::new(meta(6), config.clone()).unwrap();
    assert_eq!(builder.len(), MIN_PACK_LEN);
    assert!(builder.has_room_for(10 * config.target_len));
    let mut i = 0;
    while !builder.is_full() {
        let data = noise(i, 1000);
        assert!(builder.has_room_for(1000) || builder.len() + 1062 > config.target_len);
        builder.add(sha256(&data), &data).unwrap();
        i += 1;
    }
    let len = builder.len();
    assert!(len >= config.target_len);
    assert!(!builder.has_room_for(0) || len + 62 <= config.target_len);
    assert_eq!(builder.finish().bytes.len() as u64, len);
    assert!(config.wants_own_pack(config.own_pack_min));
    assert!(!config.wants_own_pack(config.own_pack_min - 1));
}

#[test]
fn locations_round_trip_their_index_form() {
    let location = Location {
        offset: 0x0102_0304_0506_0708,
        stored_len: 9,
        codec: Codec::Zstd,
        crc32c: 0xdead_beef,
    };
    let bytes = location.to_bytes();
    assert_eq!(bytes.len(), LOCATION_LEN);
    assert_eq!(bytes[16], 1);
    assert_eq!(Location::from_bytes(&bytes).unwrap(), location);
    let mut bad = bytes;
    bad[16] = 2;
    assert!(Location::from_bytes(&bad).is_err());
    let mut overflow = bytes;
    overflow[8..16].copy_from_slice(&u64::MAX.to_le_bytes());
    assert!(Location::from_bytes(&overflow).is_err());
}

#[test]
fn configurations_are_validated() {
    let bad = [
        PackConfig {
            part_len: 0,
            ..Default::default()
        },
        PackConfig {
            compression: Some(CompressionPolicy {
                level: 99,
                ..Default::default()
            }),
            ..Default::default()
        },
        PackConfig {
            compression: Some(CompressionPolicy {
                min_saving_percent: 101,
                ..Default::default()
            }),
            ..Default::default()
        },
        PackConfig {
            compression: Some(CompressionPolicy {
                sample_len: 0,
                ..Default::default()
            }),
            ..Default::default()
        },
    ];
    for config in bad {
        assert!(PackBuilder::new(meta(7), config.clone()).is_err());
        assert!(StreamWriter::new(meta(7), sha256(b""), &config).is_err());
    }
}

#[test]
fn an_empty_blob_streams_into_a_pack_of_its_own() {
    let (parts, finished) = stream(meta(8), &small_config(), sha256(b""), b"", &[1]);
    assert_eq!(parts.len(), 1);
    assert_eq!(finished.entry.location.stored_len, 0);
    let pack = join(&parts);
    assert_eq!(pack, build(meta(8), &small_config(), &[vec![]]).bytes);
    assert_holds(&pack, &[vec![]], &PlanConfig::default());
}

#[test]
fn readers_find_footers_longer_than_their_first_guess() {
    // About 2,000 entries make a footer of about 124 KiB, past TAIL_GUESS.
    let config = PackConfig {
        target_len: 1 << 20,
        ..small_config()
    };
    let blobs: Vec<Vec<u8>> = (0..2000).map(|i| noise(i, (i % 7) as usize)).collect();
    let pack = build(meta(9), &config, &blobs);
    assert!(pack.bytes.len() as u64 > TAIL_GUESS);
    let reader = PackReader::open(pack.bytes.clone(), pack.bytes.len() as u64).unwrap();
    assert_eq!(reader.entries().len(), 2000);
    let tail = pack.bytes.slice(pack.bytes.len() - 1000..);
    match Footer::parse_tail(&tail, pack.bytes.len() as u64) {
        Err(Error::TailTooShort { needed, got: 1000 }) => {
            assert_eq!(needed, 28 + 62 * 2000 + 32);
            let tail = pack.bytes.slice(pack.bytes.len() - needed as usize..);
            assert_eq!(
                Footer::parse_tail(&tail, pack.bytes.len() as u64).unwrap(),
                *reader.footer()
            );
        }
        other => panic!("{other:?}"),
    }
    let expecting =
        PackReader::open_expecting(pack.bytes.clone(), pack.bytes.len() as u64, meta(10).id);
    assert!(matches!(expecting, Err(Error::Malformed(_))));
    let _: Bytes = pack.bytes;
}
