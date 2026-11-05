// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Random sequences of operations on a real tier, checked against the
//! model in `test_model_core`: puts and duplicate puts, stats, reads of
//! any range, listings, deletes, multipart uploads that complete or
//! abort, commit checks, and grants used and misused.
//!
//! Each operation runs once. Under faults it may fail retryably, which
//! the model tolerates; a failure of unknown outcome leaves the pack
//! maybe present (or maybe deleted), and later observations, and a final
//! audit of every pack, must agree with one of the possibilities.

#![allow(dead_code)]

use std::cell::RefCell;
use std::rc::Rc;
use std::sync::LazyLock;
use std::time::{Duration, UNIX_EPOCH};

use blob_pack::PackId;
use bytes::Bytes;
use hegel::Generator as _;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_model_core::{Model, Slot};
use super::test_support::*;
use crate::*;

/// The runtime the synchronous Hegel tests run the tier on.
pub static RT: LazyLock<tokio::runtime::Runtime> = LazyLock::new(|| {
    tokio::runtime::Builder::new_multi_thread()
        .worker_threads(4)
        .enable_all()
        .build()
        .unwrap()
});

pub fn block_on<F: std::future::Future>(future: F) -> F::Output {
    RT.block_on(future)
}

/// The shards a machine's packs go in: few, so listings are worth
/// checking.
const SHARDS: [u8; 4] = [0x00, 0x3c, 0x3d, 0xff];

struct State {
    env: Env,
    model: Model,
    /// The next fresh pack number.
    next: u64,
    /// Every ID handed out, written or not.
    ids: Vec<PackId>,
    /// Whether multipart uploads may use three parts: false where parts
    /// are S3's 5 MiB.
    large_uploads: bool,
}

struct Machine(Rc<RefCell<State>>);

impl State {
    fn fresh(&mut self, tc: &TestCase) -> PackId {
        let shard = tc.draw(gs::sampled_from(&SHARDS[..]));
        self.next += 1;
        let id = id_in(self.next, shard);
        self.ids.push(id);
        id
    }

    /// Any ID this machine knows, or a fresh one.
    fn any(&mut self, tc: &TestCase) -> PackId {
        if self.ids.is_empty() || tc.draw(gs::integers::<u8>().max_value(5)) == 0 {
            return self.fresh(tc);
        }
        self.ids[tc.draw(gs::integers::<usize>().max_value(self.ids.len() - 1))]
    }

    /// Settle a `Maybe` slot by looking, until the look succeeds.
    fn resolve(&mut self, id: PackId) {
        if let Slot::Maybe(_) = self.model.slot(id) {
            let (stat, _) = block_on(self.env.definite("stat", || self.env.tier.stat(id)));
            self.model.stat(id, &stat);
        }
    }

    fn draw_pack(&self, tc: &TestCase, id: PackId) -> Bytes {
        let blobs = tc.draw(gs::integers::<usize>().max_value(6));
        let max_len = tc.draw(gs::sampled_from(&[0usize, 10, 300, 5000, 40_000][..]));
        pack(id, tc.draw(gs::integers::<u64>()), blobs, max_len)
    }

    fn draw_range(&self, tc: &TestCase, len: u64) -> ByteRange {
        let len = len.max(1);
        let at = |tc: &TestCase| {
            tc.draw(gs::one_of(vec![
                gs::integers::<u64>().max_value(len + 10).boxed(),
                gs::sampled_from(vec![0, 1, len - 1, len, len + 1]).boxed(),
            ]))
        };
        match tc.draw(gs::integers::<u8>().max_value(5)) {
            0 => {
                let start = at(tc);
                let n = tc.draw(gs::integers::<u64>().max_value(len + 10));
                ByteRange::Bounded(start..start + n)
            }
            1 => ByteRange::Offset(at(tc)),
            2 => ByteRange::Suffix(at(tc)),
            3 => ByteRange::Suffix(blob_pack::TRAILER_LEN),
            4 => ByteRange::Offset(0),
            _ => {
                let start = at(tc);
                ByteRange::Bounded(start..start.saturating_add(1))
            }
        }
    }
}

#[hegel::state_machine]
impl Machine {
    #[rule(weight = 3.0)]
    fn put_new(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.fresh(&tc);
        let bytes = s.draw_pack(&tc, id);
        let result = block_on(s.env.put_once(id, bytes.clone()));
        s.model.create(id, &bytes, &result);
    }

    #[rule]
    fn put_again(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        s.resolve(id);
        let bytes = s.draw_pack(&tc, id);
        let result = block_on(s.env.put_once(id, bytes.clone()));
        s.model.create(id, &bytes, &result);
    }

    #[rule(weight = 2.0)]
    fn stat(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        let result = block_on(s.env.tier.stat(id));
        s.model.stat(id, &result);
    }

    #[rule(weight = 3.0)]
    fn read(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        let len = match s.model.slot(id) {
            Slot::Present(b) | Slot::Maybe(b) => b.len() as u64,
            Slot::Absent => 200,
        };
        let range = s.draw_range(&tc, len);
        let result = block_on(s.env.read_once(id, range.clone()));
        s.model.read(id, &range, &result);
    }

    #[rule]
    fn list_shard(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let shard = tc.draw(gs::sampled_from(&SHARDS[..]));
        let result = block_on(s.env.tier.list_shard(shard));
        s.model.list(&[shard], &result);
    }

    #[rule(weight = 0.2)]
    fn list_all(&mut self, _: TestCase) {
        let mut s = self.0.borrow_mut();
        if !s.model.faulty {
            let result = block_on(crate::list_all(s.env.tier.as_ref(), 32));
            let all: Vec<u8> = (0..=255).collect();
            s.model.list(&all, &result);
            return;
        }
        // Under faults one of 256 listings almost always fails, so each
        // shard is observed on its own.
        for shard in 0..=255u8 {
            let result = block_on(s.env.tier.list_shard(shard));
            s.model.list(&[shard], &result);
        }
    }

    #[rule]
    fn delete(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        let result = block_on(s.env.tier.delete(id));
        s.model.delete(id, &result);
    }

    #[rule]
    fn commit_check(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        s.resolve(id);
        let bytes = match s.model.slot(id) {
            Slot::Present(b) => b,
            _ => pack(id, 1, 1, 10),
        };
        let mut claim = claim(&bytes);
        let matching = tc.draw(gs::booleans());
        if !matching {
            match tc.draw(gs::integers::<u8>().max_value(2)) {
                0 => claim.footer_crc32c ^= 1 << tc.draw(gs::integers::<u32>().max_value(31)),
                1 => claim.len += 1,
                _ => claim.footer_len += blob_pack::FOOTER_ENTRY_LEN,
            }
            if claim.tail_len() > claim.len - blob_pack::HEADER_LEN {
                return;
            }
        }
        // The claim's pack is the model's only if the model knows it.
        let matching = matching && matches!(s.model.slot(id), Slot::Present(_));
        let result = block_on(check_pack(s.env.tier.as_ref(), id, &claim));
        s.model.check(id, matching, &result);
    }

    /// A multipart upload from start to an end the test draws: complete,
    /// abort, complete after a refused attempt, or abort then complete.
    #[rule]
    fn multipart(&mut self, tc: TestCase) {
        let mut guard = self.0.borrow_mut();
        let s = &mut *guard;
        let id = s.fresh(&tc);
        let part_len = s.env.part_len;
        let max_parts = if s.large_uploads { 2 } else { 1 };
        let full = tc.draw(gs::integers::<u64>().max_value(max_parts));
        let extra = tc.draw(gs::integers::<u64>().min_value(1).max_value(3000));
        let (bytes, parts) = streamed_pack(
            id,
            tc.draw(gs::integers::<u64>()),
            (full * part_len + extra) as usize,
            part_len,
        );
        let env = &s.env;
        // Creating and uploading parts are retried until definite; only
        // the completion's outcome is the model's business.
        let upload = block_on(env.create_upload(id)).unwrap();
        let order = tc.draw(gs::permutations((0..parts.len()).collect::<Vec<_>>()));
        let mut tags = vec![None; parts.len()];
        for i in order {
            let number = i as u32 + 1;
            if tc.draw(gs::weighted_booleans(0.2)) {
                let junk = Bytes::from(noise(i as u64, parts[i].len()));
                block_on(env.upload_part(&upload, number, junk)).unwrap();
            }
            tags[i] = Some(block_on(env.upload_part(&upload, number, parts[i].clone())).unwrap());
        }
        let tags: Vec<PartTag> = tags.into_iter().map(Option::unwrap).collect();
        let len = bytes.len() as u64;
        match tc.draw(gs::integers::<u8>().max_value(3)) {
            0 | 1 => {}
            2 => {
                // A refused completion leaves the upload to complete.
                let mut wrong = tags.clone();
                wrong[0].e_tag = format!("{}x", wrong[0].e_tag);
                let (result, _) = block_on(env.definite("complete", || {
                    env.tier.complete_upload(&upload, &wrong, len)
                }));
                assert_kind(result, ErrorKind::Invalid);
            }
            _ => {
                block_on(env.abort(&upload)).unwrap();
                let result = block_on(env.tier.complete_upload(&upload, &tags, len));
                match result {
                    Err(e) if e.kind() == ErrorKind::NotFound => {}
                    Err(e) if s.model.tolerated(&e) => {}
                    other => panic!("completing an aborted upload: {other:?}"),
                }
                return;
            }
        }
        let result = block_on(env.tier.complete_upload(&upload, &tags, len));
        s.model.create(id, &bytes, &result);
        block_on(env.abort(&upload)).unwrap();
        if tc.draw(gs::booleans()) {
            // A consumed upload completes no more.
            let again = block_on(env.tier.complete_upload(&upload, &tags, len));
            match again {
                Err(e) if matches!(e.kind(), ErrorKind::NotFound) => {}
                Err(e) if s.model.tolerated(&e) => {}
                // A request whose answer was lost is sent again, finds the
                // upload consumed, and succeeds if its pack is in place.
                Ok(()) if s.model.faulty && !matches!(s.model.slot(id), Slot::Absent) => {}
                other => panic!("completing a consumed upload: {other:?}"),
            }
        }
    }

    /// Completing an upload over a pack that is there.
    #[rule(weight = 0.5)]
    fn multipart_over_a_pack(&mut self, tc: TestCase) {
        let mut guard = self.0.borrow_mut();
        let s = &mut *guard;
        let id = s.any(&tc);
        s.resolve(id);
        if !matches!(s.model.slot(id), Slot::Present(_)) {
            return;
        }
        let (bytes, parts) = streamed_pack(id, 7, 1000, s.env.part_len);
        let env = &s.env;
        let upload = block_on(env.create_upload(id)).unwrap();
        let tag = block_on(env.upload_part(&upload, 1, parts[0].clone())).unwrap();
        let result = block_on(
            env.tier
                .complete_upload(&upload, &[tag], bytes.len() as u64),
        );
        s.model.create(id, &bytes, &result);
        block_on(env.abort(&upload)).unwrap();
    }

    /// Grants used for what they grant, and for what they do not.
    #[rule]
    fn misuse_a_grant(&mut self, tc: TestCase) {
        let mut s = self.0.borrow_mut();
        let id = s.any(&tc);
        s.resolve(id);
        let holder = super::test_suite::grant_holder(&s.env);
        let tier = s.env.tier.clone();
        let bytes = s.draw_pack(&tc, id);
        match tc.draw(gs::integers::<u8>().max_value(4)) {
            0 => {
                // A read grant used to put.
                let grant = tier.grant(id, Access::Read, HOUR).unwrap();
                assert_kind(block_on(holder.put(&grant, bytes)), ErrorKind::Refused);
            }
            1 => {
                // A create grant used to read.
                let grant = tier.grant(id, Access::Create, HOUR).unwrap();
                let result = block_on(holder.read(&grant, ByteRange::Offset(0)));
                assert_kind(result, ErrorKind::Refused);
            }
            2 => {
                // An expired grant, of either kind.
                let access = if tc.draw(gs::booleans()) {
                    Access::Read
                } else {
                    Access::Create
                };
                let mut grant = tier.grant(id, access.clone(), HOUR).unwrap();
                grant.expires_at = UNIX_EPOCH
                    + Duration::from_millis(tc.draw(gs::integers::<u64>().max_value(1 << 40)));
                let result = match access {
                    Access::Read => block_on(holder.read(&grant, ByteRange::Offset(0))).map(|_| ()),
                    _ => block_on(holder.put(&grant, bytes)),
                };
                assert_kind(result, ErrorKind::Expired);
            }
            3 => {
                // A grant relabeled to allow more.
                let grant = Grant {
                    access: Access::Create,
                    ..tier.grant(id, Access::Read, HOUR).unwrap()
                };
                assert_kind(block_on(holder.put(&grant, bytes)), ErrorKind::Refused);
            }
            _ => {
                // A create grant used as it should be, over whatever is
                // there: the model says how it must go.
                let grant = tier.grant(id, Access::Create, HOUR).unwrap();
                let result = block_on(holder.put(&grant, bytes.clone()));
                let model = &mut s.model;
                let was_holder = model.holder;
                model.holder = true;
                model.create(id, &bytes, &result);
                model.holder = was_holder;
            }
        }
    }
}

/// Look at every pack the machine knows, and list every shard, settling
/// the model and checking it against what is there.
fn audit(s: &mut State) {
    let env = &s.env;
    let listing = block_on(env.list_all());
    let all: Vec<u8> = (0..=255).collect();
    s.model.list(&all, &listing);
    let ids: Vec<PackId> = s.model.packs.keys().copied().collect();
    for id in ids {
        let (read, _) = block_on(env.definite("read", || env.tier.read(id, ByteRange::Offset(0))));
        s.model.read(id, &ByteRange::Offset(0), &read);
        assert!(!matches!(s.model.slot(id), Slot::Maybe(_)));
    }
}

/// Run the machine for one test case on a configuration from `make`.
pub fn run_machine(tc: TestCase, steps: i64, make: impl FnOnce() -> Env) {
    let env = block_on(async { make() });
    let model = Model::new(env.faulty, env.holder.is_some());
    let large_uploads = env.part_len <= 1 << 20;
    let state = Rc::new(RefCell::new(State {
        env,
        model,
        next: 0,
        ids: Vec::new(),
        large_uploads,
    }));
    hegel::stateful::machine(Machine(Rc::clone(&state)))
        .steps(steps)
        .run(tc);
    let mut state = Rc::try_unwrap(state).ok().unwrap().into_inner();
    audit(&mut state);
}

/// Run `cases` cases of the machine, for the fault scenarios that call it
/// from inside one test.
pub fn run_cases(cases: u64, steps: i64, make: impl Fn(u64) -> Env) {
    let counter = std::sync::atomic::AtomicU64::new(0);
    hegel::Hegel::new(|tc| {
        let n = counter.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        run_machine(tc, steps, || make(n));
    })
    .settings(
        hegel::Settings::new()
            .test_cases(cases)
            .database(hegel::Database::Disabled)
            .suppress_health_check(hegel::HealthCheck::all()),
    )
    .run();
}
