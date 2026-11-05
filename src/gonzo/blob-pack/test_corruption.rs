// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Damaged packs: flipped bits and bytes, bursts, scattered damage,
//! truncation, appended bytes, spliced footers and hostile zstd frames.
//! Each must be caught by whichever read touches the damage, and no read
//! may ever return bytes other than the blob's.

use bytes::Bytes;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_gen::*;
use super::test_helpers::*;
use crate::*;

/// A pack and what it holds.
struct Sample {
    bytes: Bytes,
    entries: Vec<Entry>,
    blobs: Vec<Vec<u8>>,
}

fn sample(meta: PackMeta, config: &PackConfig, blobs: Vec<Vec<u8>>) -> Sample {
    let pack = build(meta, config, &blobs);
    Sample {
        bytes: pack.bytes,
        entries: pack.entries,
        blobs,
    }
}

/// Small packs covering both codecs, empty entries and an empty pack.
fn small_samples() -> Vec<Sample> {
    let raw = PackConfig {
        compression: None,
        ..small_config()
    };
    vec![
        sample(meta(1), &raw, vec![]),
        sample(
            meta(2),
            &raw,
            vec![vec![], noise(1, 5), vec![], noise(2, 40)],
        ),
        sample(meta(3), &small_config(), vec![text(1, 300)]),
        sample(
            meta(4),
            &small_config(),
            vec![noise(3, 17), text(2, 200), vec![], zeros(100)],
        ),
    ]
}

fn zeros(len: usize) -> Vec<u8> {
    vec![0; len]
}

/// Every read of `damaged`, which is `original` with the bytes in
/// `touched` changed: none may return wrong bytes, and with `must_detect`
/// each read whose region includes a touched byte must fail.
fn check_damage(original: &Sample, damaged: &[u8], touched: &[u64], must_detect: bool) {
    let damaged = Bytes::copy_from_slice(damaged);
    let unchanged = damaged == original.bytes;
    let len = damaged.len() as u64;
    let footer_start = original
        .entries
        .last()
        .map_or(HEADER_LEN, |e| e.location.range().end);
    let in_header = touched.iter().any(|&p| p < HEADER_LEN);
    let in_tail = touched.iter().any(|&p| p >= footer_start);
    let in_entry = |e: &Entry| touched.iter().any(|&p| e.location.range().contains(&p));
    let expect_fail = must_detect && !unchanged;

    // A whole-pack verify touches everything.
    let verified = Pack::verify(damaged.clone());
    if expect_fail {
        assert!(verified.is_err(), "verify missed damage at {touched:?}");
    }
    let reader = PackReader::open(damaged.clone(), len);
    if let Ok(reader) = &reader {
        let checked = reader.verify(&PlanConfig::default());
        if expect_fail {
            assert!(
                checked.is_err(),
                "reader verify missed damage at {touched:?}"
            );
        }
        if must_detect && in_header {
            assert!(reader.read_header().is_err());
        }
    }

    // A footer parse touches the footer and trailer.
    let parsed = Pack::parse(damaged.clone());
    if must_detect && in_tail {
        assert!(parsed.is_err(), "footer parse missed damage at {touched:?}");
        assert!(Footer::parse_tail(&damaged, len).is_err());
        assert!(reader.is_err());
    }
    if let Ok(parsed) = &parsed {
        for (i, entry) in parsed.entries().iter().enumerate() {
            let want = original
                .entries
                .iter()
                .position(|e| e.digest == entry.digest);
            if let Ok(got) = parsed.read_verified(i) {
                let want = want.expect("a verified read of an entry that was never written");
                assert_eq!(&got[..], &original.blobs[want][..]);
            }
            if let Ok(got) = parsed.read(i) {
                assert_eq!(Some(&got[..]), want.map(|w| &original.blobs[w][..]));
            }
        }
    }

    // A ranged read by location touches only its entry.
    for (entry, blob) in original.entries.iter().zip(&original.blobs) {
        let range = entry.location.range();
        if range.end > len {
            continue;
        }
        let stored = damaged.slice(range.start as usize..range.end as usize);
        let read = read_entry(stored.clone(), &entry.location, entry.digest.size);
        match &read {
            Ok(got) => assert_eq!(&got[..], &blob[..], "wrong bytes for damage at {touched:?}"),
            Err(_) => assert!(!unchanged),
        }
        if must_detect && in_entry(entry) {
            assert!(read.is_err(), "entry read missed damage at {touched:?}");
            assert!(check_stored(&stored, &entry.location).is_err());
            let mut decoder = EntryDecoder::new(entry.location, entry.digest.size).unwrap();
            let mut out = Vec::new();
            let fed = decoder.feed(&stored, &mut out);
            assert!(fed.is_err() || decoder.finish().is_err());
        }
    }
}

#[test]
fn every_single_bit_flip_in_small_packs_is_caught() {
    for s in small_samples() {
        for pos in 0..s.bytes.len() {
            for bit in 0..8 {
                let mut damaged = s.bytes.to_vec();
                damaged[pos] ^= 1 << bit;
                check_damage(&s, &damaged, &[pos as u64], true);
            }
        }
    }
}

#[test]
fn every_byte_value_at_every_position_of_a_small_pack_is_caught() {
    let s = &small_samples()[2];
    for pos in 0..s.bytes.len() {
        for value in 0..=255u8 {
            if value == s.bytes[pos] {
                continue;
            }
            let mut damaged = s.bytes.to_vec();
            damaged[pos] = value;
            check_damage(s, &damaged, &[pos as u64], true);
        }
    }
}

#[test]
fn every_truncation_of_small_packs_is_caught() {
    for s in small_samples() {
        for len in 0..s.bytes.len() {
            let cut = s.bytes.slice(..len);
            assert!(Pack::parse(cut.clone()).is_err(), "cut to {len}");
            assert!(Pack::verify(cut.clone()).is_err());
            assert!(PackReader::open(cut.clone(), len as u64).is_err());
            // A torn tail: the source ends before the length it was opened
            // with.
            assert!(PackReader::open(cut.clone(), s.bytes.len() as u64).is_err());
        }
    }
}

#[test]
fn appended_bytes_are_caught() {
    for s in small_samples() {
        let trailer = s.bytes.slice(s.bytes.len() - TRAILER_LEN as usize..);
        for extra in [
            vec![0u8],
            vec![0; 31],
            vec![0; 32],
            noise(1, 7),
            trailer.to_vec(),
            s.bytes.to_vec(),
        ] {
            let mut longer = s.bytes.to_vec();
            longer.extend_from_slice(&extra);
            let longer = Bytes::from(longer);
            assert!(Pack::parse(longer.clone()).is_err());
            assert!(Pack::verify(longer.clone()).is_err());
            assert!(PackReader::open(longer.clone(), longer.len() as u64).is_err());
        }
    }
}

/// A footer and trailer from one pack on the header and entries of
/// another of the same shape.
#[test]
fn spliced_footers_are_caught() {
    let raw = PackConfig {
        compression: None,
        ..small_config()
    };
    let a = sample(meta(10), &raw, vec![noise(1, 50), noise(2, 70)]);
    // Same contents under another ID: only the header and footer differ.
    let same = sample(meta(11), &raw, a.blobs.clone());
    // Same shape, other contents.
    let other = sample(meta(12), &raw, vec![noise(3, 50), noise(4, 70)]);
    let footer_start = HEADER_LEN as usize + 120;
    for b in [&same, &other] {
        let mut spliced = a.bytes[..footer_start].to_vec();
        spliced.extend_from_slice(&b.bytes[footer_start..]);
        let spliced = Bytes::from(spliced);
        assert!(Pack::verify(spliced.clone()).is_err());
        let len = spliced.len() as u64;
        assert!(PackReader::open_expecting(spliced.clone(), len, a.bytes_id()).is_err());
        let reader = PackReader::open(spliced.clone(), len).unwrap();
        assert!(reader.read_header().is_err());
        assert!(reader.verify(&PlanConfig::default()).is_err());

        let mut spliced = b.bytes[..HEADER_LEN as usize].to_vec();
        spliced.extend_from_slice(&a.bytes[HEADER_LEN as usize..]);
        assert!(Pack::verify(spliced.into()).is_err());
    }
}

impl Sample {
    fn bytes_id(&self) -> PackId {
        Pack::parse(self.bytes.clone()).unwrap().meta().id
    }
}

/// A generated pack to damage.
fn draw_sample(tc: &TestCase) -> Sample {
    let config = draw_config(tc);
    let config = PackConfig {
        verify_digests: true,
        ..config
    };
    let blobs = draw_blobs(tc, &config, 8, 30_000, 100_000);
    sample(draw_meta(tc), &config, blobs)
}

#[hegel::test(test_cases = 500, database = None)]
fn any_bit_flip_is_caught_by_the_read_that_touches_it(tc: TestCase) {
    let s = draw_sample(&tc);
    let pos = tc.draw(gs::integers::<usize>().max_value(s.bytes.len() - 1));
    let bit = tc.draw(gs::integers::<u8>().max_value(7));
    let mut damaged = s.bytes.to_vec();
    damaged[pos] ^= 1 << bit;
    check_damage(&s, &damaged, &[pos as u64], true);
}

/// CRC-32C catches every burst of up to 32 bits, so any damage within four
/// adjacent bytes is always caught.
#[hegel::test(test_cases = 500, database = None)]
fn any_burst_of_up_to_four_bytes_is_caught(tc: TestCase) {
    let s = draw_sample(&tc);
    let pos = tc.draw(gs::integers::<usize>().max_value(s.bytes.len() - 1));
    let len = tc.draw(gs::integers::<usize>().min_value(1).max_value(4));
    let len = len.min(s.bytes.len() - pos);
    let xor: Vec<u8> = tc.draw(gs::vecs(gs::integers::<u8>()).min_size(len).max_size(len));
    tc.assume(xor.iter().any(|&x| x != 0));
    let mut damaged = s.bytes.to_vec();
    let mut touched = Vec::new();
    for (i, x) in xor.iter().enumerate() {
        damaged[pos + i] ^= x;
        if *x != 0 {
            touched.push((pos + i) as u64);
        }
    }
    check_damage(&s, &damaged, &touched, true);
}

/// Damage scattered anywhere is caught except with probability 2^-32 per
/// region, so it is required to be caught; and no read returns wrong bytes.
#[hegel::test(test_cases = 500, database = None)]
fn scattered_damage_is_caught(tc: TestCase) {
    let s = draw_sample(&tc);
    let hits = tc.draw(
        gs::vecs(gs::tuples!(
            gs::integers::<usize>().max_value(s.bytes.len() - 1),
            gs::integers::<u8>().min_value(1)
        ))
        .min_size(1)
        .max_size(64),
    );
    let mut damaged = s.bytes.to_vec();
    for &(pos, x) in &hits {
        damaged[pos] ^= x;
    }
    let touched: Vec<u64> = (0..damaged.len())
        .filter(|&i| damaged[i] != s.bytes[i])
        .map(|i| i as u64)
        .collect();
    check_damage(&s, &damaged, &touched, true);
}

/// Overwriting a stretch with other bytes (zeros, copies of elsewhere in
/// the pack, noise) is caught.
#[hegel::test(test_cases = 500, database = None)]
fn overwritten_stretches_are_caught(tc: TestCase) {
    let s = draw_sample(&tc);
    let n = s.bytes.len();
    let start = tc.draw(gs::integers::<usize>().max_value(n - 1));
    let len = tc.draw(gs::integers::<usize>().min_value(1).max_value(n - start));
    let mut damaged = s.bytes.to_vec();
    match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => damaged[start..start + len].fill(0),
        1 => {
            let from = tc.draw(gs::integers::<usize>().max_value(n - len));
            let copy = s.bytes[from..from + len].to_vec();
            damaged[start..start + len].copy_from_slice(&copy);
        }
        _ => {
            let seed = tc.draw(gs::integers::<u64>());
            damaged[start..start + len].copy_from_slice(&noise(seed, len));
        }
    }
    let touched: Vec<u64> = (0..n)
        .filter(|&i| damaged[i] != s.bytes[i])
        .map(|i| i as u64)
        .collect();
    check_damage(&s, &damaged, &touched, true);
}

#[hegel::test(test_cases = 300, database = None)]
fn truncation_at_any_length_is_caught(tc: TestCase) {
    let s = draw_sample(&tc);
    let len = tc.draw(gs::integers::<usize>().max_value(s.bytes.len() - 1));
    let cut = s.bytes.slice(..len);
    assert!(Pack::parse(cut.clone()).is_err());
    assert!(PackReader::open(cut.clone(), len as u64).is_err());
    match PackReader::open(cut.clone(), s.bytes.len() as u64) {
        Err(_) => {}
        Ok(reader) => {
            // Only the footer and trailer were read; any read past the cut
            // fails rather than returning short bytes.
            assert!(reader.verify(&PlanConfig::default()).is_err());
        }
    }
    for (entry, blob) in s.entries.iter().zip(&s.blobs) {
        let range = entry.location.range();
        let stored =
            cut.slice(range.start.min(len as u64) as usize..range.end.min(len as u64) as usize);
        match read_entry(stored, &entry.location, entry.digest.size) {
            // An empty entry needs no bytes, so survives any cut.
            Ok(got) => assert_eq!(&got[..], &blob[..]),
            Err(_) => assert!(range.end > len as u64),
        }
    }
}

#[hegel::test(test_cases = 300, database = None)]
fn appended_garbage_is_caught(tc: TestCase) {
    let s = draw_sample(&tc);
    let extra: Vec<u8> = tc.draw(gs::binary().min_size(1).max_size(200));
    let mut longer = s.bytes.to_vec();
    longer.extend_from_slice(&extra);
    let longer = Bytes::from(longer);
    assert!(Pack::parse(longer.clone()).is_err());
    assert!(PackReader::open(longer.clone(), longer.len() as u64).is_err());
    // A reader told the original length still reads correctly: the extra
    // bytes are outside the pack it was asked for.
    let reader = PackReader::open(longer.clone(), s.bytes.len() as u64).unwrap();
    reader.verify(&PlanConfig::default()).unwrap();
}

#[hegel::test(test_cases = 300, database = None)]
fn spliced_packs_are_caught(tc: TestCase) {
    let a = draw_sample(&tc);
    let b = draw_sample(&tc);
    tc.assume(a.bytes_id() != b.bytes_id());
    let cut_a = tc.draw(gs::integers::<usize>().max_value(a.bytes.len()));
    let cut_b = tc.draw(gs::integers::<usize>().max_value(b.bytes.len()));
    let mut spliced = a.bytes[..cut_a].to_vec();
    spliced.extend_from_slice(&b.bytes[cut_b..]);
    tc.assume(spliced[..] != a.bytes[..] && spliced[..] != b.bytes[..]);
    let spliced = Bytes::from(spliced);
    assert!(Pack::verify(spliced.clone()).is_err());
    let len = spliced.len() as u64;
    if let Ok(reader) = PackReader::open_expecting(spliced.clone(), len, a.bytes_id()) {
        assert!(reader.verify(&PlanConfig::default()).is_err());
    }
}

/// A zstd frame of `data`, with or without its content size.
fn frame(data: &[u8], level: i32, content_size: bool) -> Vec<u8> {
    let mut c = zstd::bulk::Compressor::new(level).unwrap();
    c.set_parameter(zstd::zstd_safe::CParameter::ContentSizeFlag(content_size))
        .unwrap();
    c.compress(data).unwrap()
}

/// Stored bytes that pass the CRC (it is computed over them) but are not a
/// valid entry: decoding must refuse them, or produce exactly the blob,
/// and never more than the size claimed.
#[hegel::test(test_cases = 1000, database = None)]
fn hostile_frames_are_refused_or_decoded_exactly(tc: TestCase) {
    let kind = draw_kind(&tc);
    let len = size_near(&tc, &[0, 1, 128 * 1024], 300_000) as usize;
    let data = blob(kind, tc.draw(gs::integers::<u64>()), len);
    let level = tc.draw(gs::sampled_from(&[1, 3, 19][..]));
    let mut stored = frame(&data, level, true);
    let mut claimed = data.len() as u64;
    let mut valid = true;
    // Whether the frame's structure is intact, so that a decode which
    // succeeds must give the blob. Damage inside a frame can decode to
    // other bytes of the right size: zstd frames here carry no checksum,
    // because the pack's CRC (computed below over the damaged bytes, so it
    // passes) and the digest are what catch that.
    let mut exact = true;
    match tc.draw(gs::integers::<u8>().max_value(9)) {
        0 => {}
        1 => {
            stored = frame(&data, level, false);
            valid = false;
        }
        2 => {
            let second = frame(&data, level, true);
            stored.extend_from_slice(&second);
            valid = false;
        }
        3 => {
            let extra: Vec<u8> = tc.draw(gs::binary().min_size(1).max_size(64));
            stored.extend_from_slice(&extra);
            valid = false;
        }
        4 => {
            // A skippable frame first.
            let mut skippable = vec![0x50, 0x2a, 0x4d, 0x18, 4, 0, 0, 0, 1, 2, 3, 4];
            skippable.extend_from_slice(&stored);
            stored = skippable;
            valid = false;
        }
        5 => {
            let cut = tc.draw(gs::integers::<usize>().max_value(stored.len() - 1));
            stored.truncate(cut);
            valid = false;
        }
        6 => {
            claimed = size_near(
                &tc,
                &[0, len as u64 + 1, (len as u64).saturating_sub(1)],
                1 << 22,
            );
            valid = claimed == data.len() as u64;
        }
        7 => {
            let hits = tc.draw(
                gs::vecs(gs::tuples!(
                    gs::integers::<usize>().max_value(stored.len() - 1),
                    gs::integers::<u8>().min_value(1)
                ))
                .min_size(1)
                .max_size(8),
            );
            for (pos, x) in hits {
                stored[pos] ^= x;
            }
            valid = false;
            exact = false;
        }
        8 => {
            // The frame header's content size field rewritten.
            let original = stored.clone();
            let field: Vec<u8> = tc.draw(gs::binary().min_size(1).max_size(8));
            let at = 5.min(stored.len());
            let end = (at + field.len()).min(stored.len());
            stored[at..end].copy_from_slice(&field[..end - at]);
            valid = stored == original;
            exact = valid;
        }
        _ => {
            // Data that is not zstd at all.
            stored = tc.draw(gs::binary().max_size(256));
            valid = false;
        }
    }
    let location = Location {
        offset: HEADER_LEN,
        stored_len: stored.len() as u64,
        codec: Codec::Zstd,
        crc32c: crc32c(&stored),
    };
    let stored = Bytes::from(stored);
    let one_shot = read_entry(stored.clone(), &location, claimed);
    let mut decoder = EntryDecoder::new(location, claimed).unwrap();
    let mut out = Vec::new();
    let mut streamed = Ok(());
    for piece in stored.chunks(tc.draw(gs::integers::<usize>().min_value(1).max_value(70_000))) {
        streamed = decoder.feed(piece, &mut out);
        assert!(out.len() as u64 <= claimed, "decoded past the claimed size");
        if streamed.is_err() {
            break;
        }
    }
    let streamed = streamed.and_then(|()| decoder.finish());
    match one_shot {
        Ok(got) if exact => {
            assert_eq!(&got[..], &data[..]);
            assert_eq!(claimed, data.len() as u64);
        }
        Ok(got) => assert_eq!(got.len() as u64, claimed),
        Err(_) => assert!(!valid),
    }
    match streamed {
        Ok(()) if exact => {
            assert_eq!(out, data);
            assert_eq!(claimed, data.len() as u64);
        }
        Ok(()) => assert_eq!(out.len() as u64, claimed),
        Err(_) => assert!(!valid),
    }
    // Whatever the damage, a read checked against the digest gives the
    // blob or nothing.
    let digest = sha256(&data);
    if let Ok(got) = read_entry_verified(stored, &location, &digest) {
        assert_eq!(&got[..], &data[..]);
    }
}

/// A frame of all zeros expands about 32,000 times; a size claim beyond
/// what the stored bytes could hold is refused before anything is
/// allocated for it.
#[test]
fn impossible_sizes_are_refused_before_allocating() {
    let data = vec![0u8; 1 << 20];
    let stored = frame(&data, 3, true);
    let location = Location {
        offset: HEADER_LEN,
        stored_len: stored.len() as u64,
        codec: Codec::Zstd,
        crc32c: crc32c(&stored),
    };
    let stored = Bytes::from(stored);
    assert_eq!(
        &read_entry(stored.clone(), &location, 1 << 20).unwrap()[..],
        &data[..]
    );
    for claimed in [u64::MAX, 1 << 50, (stored.len() as u64) * 32 * 1024 + 1] {
        assert!(matches!(
            read_entry(stored.clone(), &location, claimed),
            Err(Error::SizeMismatch { .. }) | Err(Error::Zstd(_))
        ));
    }
}
