// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Readers and the streamed writer against faulty sources and sinks: short
//! reads, reads that fail midway, torn tails, lying sources, multipart
//! parts reassembled wrongly, and sinks that fail mid-upload. Errors must
//! surface as errors; nothing may panic, and nothing may be accepted that
//! was not written.

use std::cell::Cell;
use std::collections::BTreeMap;

use bytes::Bytes;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_gen::*;
use super::test_helpers::*;
use crate::*;

/// What a [`Faulty`] source does wrong.
#[derive(Clone, Copy, Debug)]
struct Faults {
    /// Return at most this many bytes per read.
    short: Option<usize>,
    /// Fail every read once this many bytes have been served in total.
    fail_after: Option<u64>,
    /// The source ends here, whatever length the reader was told.
    torn_at: Option<u64>,
    /// Report `Interrupted` on every `n`th read.
    interrupt_every: Option<u32>,
    /// Claim a read filled more than the buffer.
    lie_at: Option<u32>,
}

struct Faulty {
    bytes: Bytes,
    faults: Faults,
    served: Cell<u64>,
    reads: Cell<u32>,
}

impl Faulty {
    fn new(bytes: Bytes, faults: Faults) -> Self {
        Faulty {
            bytes,
            faults,
            served: Cell::new(0),
            reads: Cell::new(0),
        }
    }

    /// Whether every fault is one a correct reader rides out.
    fn benign(&self) -> bool {
        self.faults.fail_after.is_none()
            && self.faults.torn_at.is_none()
            && self.faults.lie_at.is_none()
    }
}

impl ReadAt for Faulty {
    fn read_at(&self, offset: u64, buf: &mut [u8]) -> std::io::Result<usize> {
        let n = self.reads.get() + 1;
        self.reads.set(n);
        if let Some(every) = self.faults.interrupt_every
            && n.is_multiple_of(every)
        {
            return Err(std::io::ErrorKind::Interrupted.into());
        }
        if let Some(limit) = self.faults.fail_after
            && self.served.get() >= limit
        {
            return Err(std::io::Error::other("injected failure"));
        }
        if self.faults.lie_at == Some(n) {
            return Ok(buf.len() + 1);
        }
        let end = self
            .faults
            .torn_at
            .unwrap_or(u64::MAX)
            .min(self.bytes.len() as u64);
        let mut want = buf.len();
        if let Some(short) = self.faults.short {
            want = want.min(short);
        }
        let available = end.saturating_sub(offset) as usize;
        let n = want.min(available);
        if n == 0 {
            return Ok(0);
        }
        buf[..n].copy_from_slice(&self.bytes[offset as usize..offset as usize + n]);
        self.served.set(self.served.get() + n as u64);
        Ok(n)
    }
}

fn draw_faults(tc: &TestCase, len: u64) -> Faults {
    let maybe = |tc: &TestCase| tc.draw(gs::integers::<u8>().max_value(3)) == 0;
    Faults {
        short: maybe(tc).then(|| tc.draw(gs::integers::<usize>().min_value(1).max_value(5000))),
        fail_after: maybe(tc).then(|| tc.draw(gs::integers::<u64>().max_value(len))),
        torn_at: maybe(tc).then(|| tc.draw(gs::integers::<u64>().max_value(len.saturating_sub(1)))),
        interrupt_every: maybe(tc)
            .then(|| tc.draw(gs::integers::<u32>().min_value(2).max_value(7))),
        lie_at: maybe(tc).then(|| tc.draw(gs::integers::<u32>().min_value(1).max_value(20))),
    }
}

/// Open, verify and read a pack through a faulty source: with benign
/// faults everything succeeds, otherwise each step either succeeds with
/// exactly the right bytes or fails.
#[hegel::test(test_cases = 500, database = None)]
fn readers_survive_faulty_sources(tc: TestCase) {
    let config = draw_config(&tc);
    let blobs = draw_blobs(&tc, &config, 12, 40_000, 150_000);
    let pack = build(draw_meta(&tc), &config, &blobs);
    let len = pack.bytes.len() as u64;
    let source = Faulty::new(pack.bytes.clone(), draw_faults(&tc, len));
    let benign = source.benign();
    let plan_config = draw_plan_config(&tc);

    let reader = match PackReader::open(&source, len) {
        Ok(reader) => reader,
        Err(error) => {
            assert!(!benign, "{error}");
            return;
        }
    };
    assert_eq!(reader.entries(), &pack.entries[..]);
    match reader.verify(&plan_config) {
        Ok(()) => {}
        Err(error) => assert!(!benign, "{error}"),
    }
    match reader.read_all(&plan_config, tc.draw(gs::booleans())) {
        Ok(all) => {
            for (got, want) in all.iter().zip(&blobs) {
                assert_eq!(&got[..], &want[..]);
            }
        }
        Err(error) => assert!(!benign, "{error}"),
    }
    for (entry, blob) in pack.entries.iter().zip(&blobs) {
        let stored = read_exact_at(&source, entry.location.offset, entry.location.stored_len);
        match stored.and_then(|s| read_entry_verified(s, &entry.location, &entry.digest)) {
            Ok(got) => assert_eq!(&got[..], &blob[..]),
            Err(error) => assert!(!benign, "{error}"),
        }
    }
}

/// How a caller might put a multipart pack back together wrongly.
#[derive(Clone, Copy, Debug)]
enum Assembly {
    Correct,
    Duplicate(usize),
    Missing(usize),
    Swap(usize, usize),
    /// A part torn short.
    Torn(usize, usize),
    /// A part from another pack streamed with the same settings.
    Foreign(usize),
}

fn assemble(parts: &[Part], foreign: &[Part], how: Assembly) -> Bytes {
    let mut chosen: Vec<Bytes> = parts.iter().map(|p| p.bytes.clone()).collect();
    match how {
        Assembly::Correct => {}
        Assembly::Duplicate(i) => {
            let part = chosen[i].clone();
            chosen.insert(i, part);
        }
        Assembly::Missing(i) => {
            chosen.remove(i);
        }
        Assembly::Swap(i, j) => chosen.swap(i, j),
        Assembly::Torn(i, keep) => chosen[i] = chosen[i].slice(..keep.min(chosen[i].len())),
        Assembly::Foreign(i) => {
            if let Some(other) = foreign.get(i) {
                chosen[i] = other.bytes.clone();
            }
        }
    }
    let mut out = Vec::new();
    for part in chosen {
        out.extend_from_slice(&part);
    }
    out.into()
}

/// Parts duplicated, dropped, reordered, torn or taken from another pack
/// make an object no reader accepts, unless they happen to make exactly
/// the right bytes.
#[hegel::test(test_cases = 500, database = None)]
fn wrongly_assembled_parts_are_refused(tc: TestCase) {
    let mut config = draw_config(&tc);
    config.part_len = tc.draw(gs::integers::<u64>().min_value(64).max_value(40_000));
    let data = draw_blob(&tc, &config, 300_000);
    let other = draw_blob(&tc, &config, 300_000);
    let meta = draw_meta(&tc);
    let (parts, _) = stream(meta, &config, sha256(&data), &data, &draw_splits(&tc));
    let mut other_meta = draw_meta(&tc);
    if other_meta.id == meta.id {
        other_meta.id = PackId::from_bytes([0xee; 16]);
    }
    let (foreign, _) = stream(other_meta, &config, sha256(&other), &other, &[4096]);
    let n = parts.len();
    let index = |tc: &TestCase| tc.draw(gs::integers::<usize>().max_value(n - 1));
    let how = match tc.draw(gs::integers::<u8>().max_value(5)) {
        0 => Assembly::Correct,
        1 => Assembly::Duplicate(index(&tc)),
        2 => Assembly::Missing(index(&tc)),
        3 => Assembly::Swap(index(&tc), index(&tc)),
        4 => Assembly::Torn(
            index(&tc),
            tc.draw(gs::integers::<usize>().max_value(40_000)),
        ),
        _ => Assembly::Foreign(index(&tc)),
    };
    let original = join(&parts);
    let object = assemble(&parts, &foreign, how);
    // Accepting means a whole verify passes for the pack ID asked for; a
    // part from another pack can make a valid pack, but not that one.
    let verified = Pack::verify(object.clone()).and_then(|pack| {
        if pack.meta().id == meta.id {
            Ok(pack)
        } else {
            Err(Error::Invalid("another pack".into()))
        }
    });
    let opened = PackReader::open_expecting(object.clone(), object.len() as u64, meta.id)
        .and_then(|r| r.read_all(&PlanConfig::default(), false));
    if object == original {
        let pack = verified.unwrap();
        assert_eq!(&pack.read_verified(0).unwrap()[..], &data[..]);
        assert_eq!(&opened.unwrap()[0][..], &data[..]);
    } else {
        assert!(verified.is_err(), "{how:?} was accepted");
        if let Ok(all) = opened {
            // Only the footer's check and the entry's CRC stood between
            // these bytes and acceptance; the entry must still be right.
            assert_eq!(&all[0][..], &data[..], "{how:?}");
        }
    }
}

/// An uploader that fails some `UploadPart` attempts, as a network or the
/// service would. `fail` lists, per part number, how many attempts fail
/// before one succeeds.
struct FlakySink {
    fail: BTreeMap<u32, u32>,
    attempts: BTreeMap<u32, u32>,
    stored: BTreeMap<u32, Bytes>,
}

impl FlakySink {
    fn upload(&mut self, part: &Part) -> Result<(), String> {
        let tries = self.attempts.entry(part.number).or_default();
        *tries += 1;
        if *tries <= self.fail.get(&part.number).copied().unwrap_or(0) {
            // A failure mid-part may still have stored a prefix, which a
            // retry replaces.
            let torn = part.bytes.slice(..part.bytes.len() / 2);
            self.stored.insert(part.number, torn);
            return Err(format!("part {} failed", part.number));
        }
        self.stored.insert(part.number, part.bytes.clone());
        Ok(())
    }

    /// What `CompleteMultipartUpload` would produce from the parts stored.
    fn complete(&self) -> Bytes {
        let mut out = Vec::new();
        for bytes in self.stored.values() {
            out.extend_from_slice(bytes);
        }
        out.into()
    }
}

/// Stream a blob, uploading parts as they fill with up to `retries`
/// retries each. Returns the completed object, or `None` if the upload
/// was abandoned (and so would be aborted).
fn upload(
    meta: PackMeta,
    config: &PackConfig,
    data: &[u8],
    splits: &[usize],
    sink: &mut FlakySink,
    retries: u32,
) -> Option<Bytes> {
    let mut writer = StreamWriter::new(meta, sha256(data), config).unwrap();
    let send = |sink: &mut FlakySink, part: &Part| (0..=retries).any(|_| sink.upload(part).is_ok());
    let mut at = 0;
    for &n in splits.iter().cycle() {
        if at == data.len() {
            break;
        }
        let end = (at + n).min(data.len());
        writer.write(&data[at..end]).unwrap();
        at = end;
        while let Some(part) = writer.next_part() {
            if !send(sink, &part) {
                return None;
            }
        }
    }
    let finished = writer.finish().unwrap();
    for part in &finished.parts {
        if !send(sink, part) {
            return None;
        }
    }
    Some(sink.complete())
}

/// A sink that fails mid-part: retrying the same part (parts are immutable
/// and identical on every attempt) completes the right pack, and giving up
/// leaves nothing that is completed.
#[hegel::test(test_cases = 300, database = None)]
fn failing_sinks_either_complete_the_pack_or_abandon_it(tc: TestCase) {
    let mut config = draw_config(&tc);
    config.part_len = tc.draw(gs::integers::<u64>().min_value(64).max_value(40_000));
    let data = draw_blob(&tc, &config, 300_000);
    let meta = draw_meta(&tc);
    let fail: BTreeMap<u32, u32> = tc.draw(gs::btree_maps(
        gs::integers::<u32>().min_value(1).max_value(20),
        gs::integers::<u32>().max_value(3),
    ));
    let retries = tc.draw(gs::integers::<u32>().max_value(3));
    let mut sink = FlakySink {
        fail,
        attempts: BTreeMap::new(),
        stored: BTreeMap::new(),
    };
    let splits = draw_splits(&tc);
    let reference = build(meta, &config, std::slice::from_ref(&data)).bytes;
    match upload(meta, &config, &data, &splits, &mut sink, retries) {
        Some(object) => {
            assert_eq!(object, reference);
            assert_holds(&object, &[data], &PlanConfig::default());
        }
        None => {
            // Some part ran out of retries; whatever the sink holds is not
            // a pack anyone would accept.
            let partial = sink.complete();
            if partial != reference {
                assert!(Pack::verify(partial).is_err());
            }
        }
    }
}

/// A source of the blob that fails midway leaves a writer that cannot
/// finish: the blob is short of its digest's size.
#[hegel::test(test_cases = 300, database = None)]
fn writers_fed_short_refuse_to_finish(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 300_000);
    tc.assume(!data.is_empty());
    let cut = tc.draw(gs::integers::<usize>().max_value(data.len() - 1));
    let mut writer = StreamWriter::new(draw_meta(&tc), sha256(&data), &config).unwrap();
    writer.write(&data[..cut]).unwrap();
    while writer.next_part().is_some() {}
    assert!(matches!(writer.finish(), Err(Error::SizeMismatch { .. })));

    let mut builder = PackBuilder::new(draw_meta(&tc), config).unwrap();
    assert!(builder.add(sha256(&data), &data[..cut]).is_err());
    assert!(builder.is_empty());
}

/// Feeding a different blob than the digest names is caught when digests
/// are verified, whichever byte differs.
#[hegel::test(test_cases = 300, database = None)]
fn writers_fed_other_bytes_refuse_to_finish(tc: TestCase) {
    let mut config = draw_config(&tc);
    config.verify_digests = true;
    let data = draw_blob(&tc, &config, 300_000);
    tc.assume(!data.is_empty());
    let pos = tc.draw(gs::integers::<usize>().max_value(data.len() - 1));
    let mut fed = data.clone();
    fed[pos] ^= tc.draw(gs::integers::<u8>().min_value(1));
    let digest = draw_digest(&tc, &data);
    let mut writer = StreamWriter::new(draw_meta(&tc), digest, &config).unwrap();
    writer.write(&fed).unwrap();
    assert!(matches!(writer.finish(), Err(Error::Digest(_))));
    let mut builder = PackBuilder::new(draw_meta(&tc), config).unwrap();
    assert!(matches!(builder.add(digest, &fed), Err(Error::Digest(_))));
}
