// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Sequences of builder operations, checked against a model: the blobs
//! added so far, which a finished pack must hold exactly.

use std::cell::RefCell;
use std::rc::Rc;

use hegel::TestCase;
use hegel::generators as gs;

use super::test_gen::*;
use super::test_helpers::*;
use crate::*;

struct BuilderMachine {
    config: PackConfig,
    builder: PackBuilder,
    /// The model: what the pack holds, in order.
    blobs: Vec<Vec<u8>>,
    packs: u64,
}

impl BuilderMachine {
    fn new(config: PackConfig) -> Self {
        BuilderMachine {
            builder: PackBuilder::new(meta(0), config.clone()).unwrap(),
            config,
            blobs: Vec::new(),
            packs: 0,
        }
    }
}

#[hegel::state_machine]
impl BuilderMachine {
    #[rule]
    fn add(&mut self, tc: TestCase) {
        let data = draw_blob(&tc, &self.config, 40_000);
        let digest = draw_digest(&tc, &data);
        let before = self.builder.len();
        let entry = self.builder.add(digest, &data).unwrap();
        assert_eq!(entry.digest, digest);
        assert_eq!(
            self.builder.len(),
            before + entry.location.stored_len + FOOTER_ENTRY_LEN
        );
        self.blobs.push(data);
    }

    #[rule]
    fn add_group(&mut self, tc: TestCase) {
        let blobs = draw_blobs(&tc, &self.config, 4, 20_000, 40_000);
        let mut digests: Vec<Digest> = blobs.iter().map(|b| draw_digest(&tc, b)).collect();
        let spoil = !digests.is_empty() && tc.draw(gs::booleans());
        if spoil {
            let i = tc.draw(gs::integers::<usize>().max_value(digests.len() - 1));
            digests[i].hash[0] ^= 1;
        }
        let before = (self.builder.len(), self.builder.entries().len());
        let result = self
            .builder
            .add_all(digests.into_iter().zip(blobs.iter().map(|b| &b[..])));
        // Verification is on, so a spoiled digest refuses the whole group.
        if spoil && self.config.verify_digests {
            assert!(result.is_err());
            assert_eq!(before, (self.builder.len(), self.builder.entries().len()));
        } else if spoil {
            // Without verification the wrong digest is stored as given; a
            // verified read of it must then fail.
            result.unwrap();
            self.finish_and_check(true);
            self.blobs.clear();
        } else {
            result.unwrap();
            self.blobs.extend(blobs);
        }
    }

    #[rule]
    fn add_bad_size(&mut self, tc: TestCase) {
        let data = draw_blob(&tc, &self.config, 1000);
        let mut digest = draw_digest(&tc, &data);
        digest.size += 1;
        let before = self.builder.len();
        assert!(matches!(
            self.builder.add(digest, &data),
            Err(Error::SizeMismatch { .. })
        ));
        assert_eq!(self.builder.len(), before);
    }

    #[rule]
    fn finish(&mut self, _: TestCase) {
        self.finish_and_check(false);
        self.blobs.clear();
    }

    #[invariant]
    fn length_and_layout_agree(&mut self, _: TestCase) {
        let entries = self.builder.entries();
        assert_eq!(entries.len(), self.blobs.len());
        let mut next = HEADER_LEN;
        for entry in entries {
            assert_eq!(entry.location.offset, next);
            next += entry.location.stored_len;
        }
        assert_eq!(
            self.builder.len(),
            next + FOOTER_FIXED_LEN + FOOTER_ENTRY_LEN * entries.len() as u64 + TRAILER_LEN
        );
        assert_eq!(
            self.builder.is_full(),
            self.builder.len() >= self.config.target_len
        );
    }
}

impl BuilderMachine {
    /// Finish the current pack, check it against the model, and start the
    /// next one.
    fn finish_and_check(&mut self, spoiled: bool) {
        self.packs += 1;
        let next = PackBuilder::new(meta(self.packs), self.config.clone()).unwrap();
        let done = std::mem::replace(&mut self.builder, next).finish();
        if spoiled {
            let pack = Pack::verify(done.bytes).unwrap();
            assert!(pack.verify_contents().is_err());
        } else {
            assert_eq!(done.meta, meta(self.packs - 1));
            assert_holds(&done.bytes, &self.blobs, &PlanConfig::default());
        }
    }
}

#[hegel::test(test_cases = 150, database = None)]
fn builder_operation_sequences_match_the_model(tc: TestCase) {
    let config = draw_config(&tc);
    let machine = BuilderMachine::new(config);
    hegel::stateful::machine(machine).steps(30).run(tc);
}

/// The streamed writer under any sequence of writes and part takes: the
/// parts taken plus those `finish` returns are the pack. The machine
/// shares its state so the test can finish the writer after the run.
struct StreamState {
    data: Vec<u8>,
    at: usize,
    writer: StreamWriter,
    parts: Vec<Part>,
    part_len: u64,
}

struct StreamMachine(Rc<RefCell<StreamState>>);

#[hegel::state_machine]
impl StreamMachine {
    #[rule]
    fn write(&mut self, tc: TestCase) {
        let n = tc.draw(gs::integers::<usize>().max_value(200_000));
        let mut s = self.0.borrow_mut();
        let end = (s.at + n).min(s.data.len());
        let piece = s.data[s.at..end].to_vec();
        s.writer.write(&piece).unwrap();
        s.at = end;
        assert_eq!(s.writer.written(), s.at as u64);
    }

    #[rule]
    fn take_parts(&mut self, tc: TestCase) {
        let n = tc.draw(gs::integers::<usize>().max_value(3));
        let mut s = self.0.borrow_mut();
        for _ in 0..n {
            match s.writer.next_part() {
                Some(part) => s.parts.push(part),
                None => break,
            }
        }
    }

    #[invariant]
    fn parts_so_far_are_full_and_in_order(&mut self, _: TestCase) {
        let s = self.0.borrow();
        let mut offset = 0;
        for (i, part) in s.parts.iter().enumerate() {
            assert_eq!(part.number as usize, i + 1);
            assert_eq!(part.offset, offset);
            assert_eq!(part.bytes.len() as u64, s.part_len);
            offset += part.bytes.len() as u64;
        }
    }
}

#[hegel::test(test_cases = 150, database = None)]
fn streamed_write_sequences_make_the_pack(tc: TestCase) {
    let config = draw_config(&tc);
    let data = draw_blob(&tc, &config, 600_000);
    let meta = draw_meta(&tc);
    let state = Rc::new(RefCell::new(StreamState {
        writer: StreamWriter::new(meta, sha256(&data), &config).unwrap(),
        data: data.clone(),
        at: 0,
        parts: Vec::new(),
        part_len: config.part_len,
    }));
    hegel::stateful::machine(StreamMachine(Rc::clone(&state)))
        .steps(25)
        .run(tc);
    let StreamState {
        data: _,
        at,
        mut writer,
        mut parts,
        ..
    } = Rc::try_unwrap(state).ok().unwrap().into_inner();
    writer.write(&data[at..]).unwrap();
    while let Some(part) = writer.next_part() {
        parts.push(part);
    }
    parts.extend(writer.finish().unwrap().parts);
    let reference = build(meta, &config, std::slice::from_ref(&data));
    assert_eq!(join(&parts), reference.bytes);
}
