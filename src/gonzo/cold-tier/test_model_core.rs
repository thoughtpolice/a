// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A model of the cold tier: which packs exist and what they hold, and
//! what each operation may report given that. The state machine tests and
//! the differential fuzzer drive a real tier and this model side by side;
//! every observation must be one the model allows, and it narrows the
//! model where faults left it unsure.
//!
//! This file is also compiled into the fuzzers, so it uses only the
//! crate's public API and computes what ranges select by itself.

#![allow(dead_code)]

use std::collections::BTreeMap;
use std::ops::Range;

use blob_pack::{Footer, PackId};
use bytes::Bytes;

use crate::{ByteRange, Error, ErrorKind, Listing, PackStat, RangeRead, Result};

/// What the model knows about one pack ID.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Slot {
    Absent,
    Present(Bytes),
    /// Either absent or present with these bytes: a create or a delete
    /// failed without knowing whether it took effect.
    Maybe(Bytes),
}

/// The model, and how lenient to be: in a faulty configuration
/// operations may fail with retryable errors, and a holder's create may
/// find its own replayed write.
#[derive(Clone, Debug, Default)]
pub struct Model {
    pub packs: BTreeMap<PackId, Slot>,
    pub faulty: bool,
    pub holder: bool,
}

/// What `range` selects from `len` bytes, or the kind of error reading
/// it must fail with.
pub fn expected_range(range: &ByteRange, len: u64) -> std::result::Result<Range<u64>, ErrorKind> {
    match *range {
        ByteRange::Bounded(ref r) if r.end <= r.start => Err(ErrorKind::Invalid),
        ByteRange::Suffix(0) => Err(ErrorKind::Invalid),
        ByteRange::Bounded(ref r) if r.start >= len => Err(ErrorKind::InvalidRange),
        ByteRange::Bounded(ref r) => Ok(r.start..r.end.min(len)),
        ByteRange::Offset(start) if start >= len => Err(ErrorKind::InvalidRange),
        ByteRange::Offset(start) => Ok(start..len),
        ByteRange::Suffix(_) if len == 0 => Err(ErrorKind::InvalidRange),
        ByteRange::Suffix(n) => Ok(len.saturating_sub(n)..len),
    }
}

impl Model {
    pub fn new(faulty: bool, holder: bool) -> Self {
        Model {
            packs: BTreeMap::new(),
            faulty,
            holder,
        }
    }

    pub fn slot(&self, id: PackId) -> Slot {
        self.packs.get(&id).cloned().unwrap_or(Slot::Absent)
    }

    fn set(&mut self, id: PackId, slot: Slot) {
        self.packs.insert(id, slot);
    }

    /// Whether `error` is one faults may cause, with nothing learned.
    pub fn tolerated(&self, error: &Error) -> bool {
        self.faulty && error.kind().is_retryable()
    }

    /// The bytes the pack holds if it exists, or `None` if it surely
    /// does not.
    fn possible(&self, id: PackId) -> Option<Bytes> {
        match self.slot(id) {
            Slot::Absent => None,
            Slot::Present(b) | Slot::Maybe(b) => Some(b),
        }
    }

    /// The pack was seen to exist with `len` bytes.
    fn seen_present(&mut self, id: PackId, len: u64, what: &str) {
        match self.slot(id) {
            Slot::Absent => panic!("{what}: pack {id} exists, but the model says absent"),
            Slot::Present(b) | Slot::Maybe(b) => {
                assert_eq!(
                    len,
                    b.len() as u64,
                    "{what}: pack {id} has the wrong length"
                );
                self.set(id, Slot::Present(b));
            }
        }
    }

    /// The pack was seen not to exist.
    fn seen_absent(&mut self, id: PackId, what: &str) {
        match self.slot(id) {
            Slot::Present(_) => panic!("{what}: pack {id} is gone, but the model says present"),
            Slot::Absent | Slot::Maybe(_) => self.set(id, Slot::Absent),
        }
    }

    /// A create of `bytes` as `id`, directly or by multipart upload,
    /// reported `result`. The slot must not be `Maybe`: resolve it first.
    pub fn create(&mut self, id: PackId, bytes: &Bytes, result: &Result<()>) {
        let slot = self.slot(id);
        assert!(
            !matches!(slot, Slot::Maybe(_)),
            "resolve {id} before creating it"
        );
        match (result, slot) {
            (Ok(()), Slot::Absent) => self.set(id, Slot::Present(bytes.clone())),
            // A create over identical bytes may be a reconciled replay.
            (Ok(()), Slot::Present(old)) if self.faulty && old == *bytes => {}
            (Ok(()), Slot::Present(_)) => panic!("a create of {id} replaced a pack"),
            (Err(e), Slot::Present(_)) if e.kind() == ErrorKind::AlreadyExists => {}
            // A holder's replayed create finds the pack it wrote.
            (Err(e), Slot::Absent)
                if e.kind() == ErrorKind::AlreadyExists && self.faulty && self.holder =>
            {
                self.set(id, Slot::Present(bytes.clone()))
            }
            (Err(e), Slot::Absent) if e.kind() == ErrorKind::OutcomeUnknown && self.faulty => {
                self.set(id, Slot::Maybe(bytes.clone()))
            }
            (Err(e), _) if self.tolerated(e) => {}
            (Err(e), slot) => panic!("a create of {id} over {slot:?} failed: {e}"),
            (Ok(()), Slot::Maybe(_)) => unreachable!(),
        }
    }

    pub fn delete(&mut self, id: PackId, result: &Result<()>) {
        match result {
            Ok(()) => self.set(id, Slot::Absent),
            Err(e) if e.kind() == ErrorKind::OutcomeUnknown && self.faulty => {
                if let Slot::Present(b) = self.slot(id) {
                    self.set(id, Slot::Maybe(b));
                }
            }
            Err(e) if self.tolerated(e) => {}
            Err(e) => panic!("a delete of {id} failed: {e}"),
        }
    }

    pub fn stat(&mut self, id: PackId, result: &Result<Option<PackStat>>) {
        match result {
            Ok(Some(stat)) => self.seen_present(id, stat.len, "stat"),
            Ok(None) => self.seen_absent(id, "stat"),
            Err(e) if self.tolerated(e) => {}
            Err(e) => panic!("a stat of {id} failed: {e}"),
        }
    }

    pub fn read(&mut self, id: PackId, range: &ByteRange, result: &Result<RangeRead>) {
        let invalid = expected_range(range, 1) == Err(ErrorKind::Invalid);
        match result {
            Err(e) if invalid => assert_eq!(e.kind(), ErrorKind::Invalid, "{range:?}: {e}"),
            Ok(_) if invalid => panic!("an empty range {range:?} of {id} was read"),
            Ok(read) => {
                let Some(bytes) = self.possible(id) else {
                    panic!("read {range:?} of {id}, which the model says is absent");
                };
                let expected = expected_range(range, bytes.len() as u64)
                    .unwrap_or_else(|kind| panic!("{range:?} of {id} should fail with {kind}"));
                assert_eq!(read.range, expected, "{range:?} of {id}");
                assert_eq!(read.pack_len, bytes.len() as u64);
                let (start, end) = (expected.start as usize, expected.end as usize);
                assert!(
                    read.bytes == bytes.slice(start..end),
                    "{range:?} of {id} read wrong bytes"
                );
                self.seen_present(id, bytes.len() as u64, "read");
            }
            Err(e) if e.kind() == ErrorKind::NotFound => self.seen_absent(id, "read"),
            Err(e) if e.kind() == ErrorKind::InvalidRange => {
                let Some(bytes) = self.possible(id) else {
                    panic!("{range:?} of absent {id} reported an invalid range");
                };
                assert_eq!(
                    expected_range(range, bytes.len() as u64),
                    Err(ErrorKind::InvalidRange),
                    "{range:?} of {id}"
                );
                self.seen_present(id, bytes.len() as u64, "read");
            }
            Err(e) if self.tolerated(e) => {}
            Err(e) => panic!("a read of {range:?} of {id} failed: {e}"),
        }
    }

    /// A listing of `shards`, which must find exactly the packs the model
    /// has there and nothing else.
    pub fn list(&mut self, shards: &[u8], result: &Result<Listing>) {
        let listing = match result {
            Ok(listing) => listing,
            Err(e) if self.tolerated(e) => return,
            Err(e) => panic!("a listing failed: {e}"),
        };
        assert!(
            listing.other.is_empty(),
            "stray objects: {:?}",
            listing.other
        );
        let mut listed = BTreeMap::new();
        for found in &listing.packs {
            assert!(
                shards.contains(&found.id.shard()),
                "{} is in another shard",
                found.id
            );
            assert!(
                listed.insert(found.id, found.len).is_none(),
                "{} is listed twice",
                found.id
            );
        }
        for (&id, &len) in &listed {
            assert!(
                self.packs.contains_key(&id),
                "listed {id}, which was never written"
            );
            self.seen_present(id, len, "list");
        }
        let ids: Vec<PackId> = self.packs.keys().copied().collect();
        for id in ids {
            if shards.contains(&id.shard()) && !listed.contains_key(&id) {
                self.seen_absent(id, "list");
            }
        }
    }

    /// A commit check of `id` against a claim that is right for the
    /// model's bytes if `matching`, and wrong otherwise.
    pub fn check(&mut self, id: PackId, matching: bool, result: &Result<Footer>) {
        match result {
            Ok(footer) => {
                assert!(matching, "a wrong claim for {id} passed the check");
                assert_eq!(footer.meta.id, id);
                let Some(bytes) = self.possible(id) else {
                    panic!("{id} passed the check, but the model says absent");
                };
                self.seen_present(id, bytes.len() as u64, "check");
            }
            Err(e) if e.kind() == ErrorKind::NotFound => self.seen_absent(id, "check"),
            Err(e) if e.kind() == ErrorKind::Mismatch && !matching => {
                let Some(bytes) = self.possible(id) else {
                    panic!("{id} mismatched, but the model says absent");
                };
                self.seen_present(id, bytes.len() as u64, "check");
            }
            Err(e) if self.tolerated(e) => {}
            Err(e) => panic!("a check of {id} (matching: {matching}) failed: {e}"),
        }
    }

    /// The shards the model has packs in.
    pub fn shards(&self) -> Vec<u8> {
        let mut shards: Vec<u8> = self.packs.keys().map(PackId::shard).collect();
        shards.dedup();
        shards.sort_unstable();
        shards.dedup();
        shards
    }
}
