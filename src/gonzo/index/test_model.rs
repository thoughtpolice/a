// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Random histories, crashes included, checked against a model.
//!
//! The model keeps two states: everything applied, and what was last made
//! durable, which a crash goes back to. The cold tier is modelled as the
//! caller must treat it: a pack is there from before its commit until
//! after its retirement is durable. Whatever happens, no record may point
//! into a pack that is not there.

use std::cell::RefCell;
use std::collections::{BTreeMap, BTreeSet};
use std::rc::Rc;

use blob_pack::{Entry, PackId};
use hegel::TestCase;
use hegel::generators as gs;

use crate::test_support::*;
use crate::view::Op;
use crate::*;

const BLOBS: u8 = 10;
const ACTIONS: u8 = 4;
const NODES: u8 = 3;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Place {
    Inline,
    Pending(u8),
    /// By its place in `Machine::packs`.
    Cold(usize),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Stage {
    Allocated,
    Committed,
    Retired,
}

#[derive(Clone, Debug, Default)]
struct Model {
    blobs: BTreeMap<u8, (Place, i64)>,
    actions: BTreeMap<u8, (Vec<u8>, i64)>,
    packs: BTreeMap<usize, Stage>,
}

impl Model {
    fn place(&self, blob: u8, now: i64) -> Option<Place> {
        let (place, expires) = self.blobs.get(&blob)?;
        (*expires > now).then_some(*place)
    }

    fn put(&mut self, blob: u8, place: Place, now: i64) {
        self.blobs.insert(blob, (place, now + RETENTION));
    }

    fn touch(&mut self, blob: u8, now: i64) {
        if self.place(blob, now).is_some() {
            extend(&mut self.blobs.get_mut(&blob).unwrap().1, now);
        }
    }

    fn readable(&self, blob: u8, now: i64, live: &[bool]) -> bool {
        match self.place(blob, now) {
            Some(Place::Pending(node)) => live[usize::from(node)],
            Some(_) => true,
            None => false,
        }
    }
}

fn extend(expires: &mut i64, now: i64) {
    if *expires - now < RETENTION / 2 {
        *expires = now + RETENTION;
    }
}

/// How often each thing worth testing happened, over every history.
type Seen = Rc<RefCell<BTreeMap<&'static str, usize>>>;

struct Machine {
    seen: Seen,
    runtime: tokio::runtime::Runtime,
    env: Env,
    applied: Model,
    durable: Model,
    /// Every pack there has been, and the blobs in it.
    packs: Vec<(PackId, Vec<u8>)>,
    /// Packs deleted from the cold tier. A crash does not bring them back.
    deleted: BTreeSet<usize>,
}

fn subset(tc: &TestCase, of: u8) -> Vec<u8> {
    (0..of).filter(|_| tc.draw(gs::booleans())).collect()
}

fn entries(blobs: &[u8]) -> Vec<Entry> {
    blobs.iter().map(|&n| entry(n)).collect()
}

fn liveness(live: Vec<bool>) -> impl Fn(&NodeId) -> bool {
    move |node: &NodeId| live[usize::from(node.0[0])]
}

impl Machine {
    fn new(seen: Seen) -> Self {
        let runtime = tokio::runtime::Runtime::new().unwrap();
        let env = runtime.block_on(Env::new());
        Machine {
            seen,
            runtime,
            env,
            applied: Model::default(),
            durable: Model::default(),
            packs: Vec::new(),
            deleted: BTreeSet::new(),
        }
    }

    fn saw(&self, what: &'static str) {
        *self.seen.borrow_mut().entry(what).or_default() += 1;
    }

    fn submit(&self, op: Op) -> Result<view::Outcome> {
        self.runtime
            .block_on(self.env.index.submit(op))
            .map(|applied| applied.outcome)
    }

    fn allocate(&mut self, node_: u8, blobs: Vec<u8>) -> usize {
        let pack = self
            .runtime
            .block_on(self.env.index.allocate_pack(node(node_)))
            .unwrap();
        self.packs.push((pack, blobs));
        let n = self.packs.len() - 1;
        self.applied.packs.insert(n, Stage::Allocated);
        n
    }

    fn draw_pack(&self, tc: &TestCase) -> Option<usize> {
        let last = self.packs.len().checked_sub(1)?;
        Some(tc.draw(gs::integers::<usize>().max_value(last)))
    }

    fn draw_live(&self, tc: &TestCase) -> Vec<bool> {
        (0..NODES).map(|_| tc.draw(gs::booleans())).collect()
    }
}

#[hegel::state_machine]
impl Machine {
    #[rule]
    fn register(&mut self, tc: TestCase) {
        let now = self.env.now();
        let by = tc.draw(gs::integers::<u8>().max_value(NODES - 1));
        let mut blobs = Vec::new();
        for n in subset(&tc, BLOBS) {
            let small = tc.draw(gs::booleans());
            blobs.push(if small { inline(n) } else { on_node(n) });
            match self.applied.place(n, now) {
                Some(Place::Inline | Place::Cold(_)) => self.applied.touch(n, now),
                _ if small => self.applied.put(n, Place::Inline, now),
                _ => self.applied.put(n, Place::Pending(by), now),
            }
        }
        let ran = tc.draw(gs::booleans()).then(|| {
            let n = tc.draw(gs::integers::<u8>().max_value(ACTIONS - 1));
            (n, subset(&tc, BLOBS))
        });
        let mut expected = false;
        if let Some((n, needs)) = &ran
            && needs.iter().all(|&b| self.applied.place(b, now).is_some())
        {
            expected = true;
            self.applied
                .actions
                .insert(*n, (needs.clone(), now + RETENTION));
        }
        let new = ran.map(|(n, needs)| action(n, &needs));
        let stored = self
            .runtime
            .block_on(self.env.index.register(node(by), blobs, new));
        assert_eq!(stored.unwrap(), expected);
    }

    #[rule]
    fn find_missing(&mut self, tc: TestCase) {
        let now = self.env.now();
        let (blobs, live) = (subset(&tc, BLOBS), self.draw_live(&tc));
        let expected: Vec<_> = blobs
            .iter()
            .filter(|&&n| !self.applied.readable(n, now, &live))
            .map(|&n| digest(n))
            .collect();
        blobs.iter().for_each(|&n| self.applied.touch(n, now));
        let digests: Vec<_> = blobs.into_iter().map(digest).collect();
        let missing = self
            .runtime
            .block_on(self.env.index.find_missing(&digests, &liveness(live)));
        assert_eq!(missing.unwrap(), expected);
    }

    #[rule]
    fn look_up_an_action(&mut self, tc: TestCase) {
        let now = self.env.now();
        let n = tc.draw(gs::integers::<u8>().max_value(ACTIONS - 1));
        let live = self.draw_live(&tc);
        let needs = self
            .applied
            .actions
            .get(&n)
            .filter(|(_, expires)| *expires > now)
            .map(|(needs, _)| needs.clone())
            .filter(|needs| needs.iter().all(|&b| self.applied.readable(b, now, &live)));
        if let Some(needs) = &needs {
            self.saw("an action served");
            needs.iter().for_each(|&b| self.applied.touch(b, now));
            extend(&mut self.applied.actions.get_mut(&n).unwrap().1, now);
        }
        let found = self
            .runtime
            .block_on(self.env.index.action(&action_digest(n), &liveness(live)));
        assert_eq!(found.unwrap().is_some(), needs.is_some());
    }

    #[rule]
    fn allocate_only(&mut self, tc: TestCase) {
        let blobs = subset(&tc, BLOBS);
        self.allocate(0, blobs);
    }

    /// Commit a pack, new or not: perhaps for the second time, perhaps one
    /// whose allocation a crash took.
    #[rule]
    fn commit(&mut self, tc: TestCase) {
        let n = match self.draw_pack(&tc) {
            Some(n) if tc.draw(gs::booleans()) => n,
            _ => {
                let blobs = subset(&tc, BLOBS);
                self.allocate(1, blobs)
            }
        };
        let now = self.env.now();
        let (pack, blobs) = self.packs[n].clone();
        let mut expected = 0;
        let stage = self.applied.packs.get(&n).copied();
        match stage {
            None => self.saw("a commit of a lost pack"),
            Some(Stage::Allocated) => {}
            Some(_) => self.saw("a commit sent again"),
        }
        if stage == Some(Stage::Allocated) {
            self.applied.packs.insert(n, Stage::Committed);
            for &blob in &blobs {
                if !matches!(
                    self.applied.place(blob, now),
                    Some(Place::Inline | Place::Cold(_))
                ) {
                    self.applied.put(blob, Place::Cold(n), now);
                    expected += 1;
                }
            }
        }
        let result = self.submit(Op::CommitPack {
            pack,
            bytes: 100,
            entries: entries(&blobs),
        });
        match stage {
            None => assert!(matches!(result, Err(Error::NotAllocated(_)))),
            Some(_) => assert_eq!(result.unwrap().moved, expected),
        }
    }

    /// What GC does: copy what is live in a pack to a new one.
    #[rule]
    fn relocate(&mut self, tc: TestCase) {
        let Some(from) = self.draw_pack(&tc) else {
            return;
        };
        let blobs = self.packs[from].1.clone();
        let to = self.allocate(2, blobs.clone());
        let now = self.env.now();
        self.applied.packs.insert(to, Stage::Committed);
        let mut expected = 0;
        for &blob in &blobs {
            if self.applied.place(blob, now) == Some(Place::Cold(from)) {
                self.applied.blobs.get_mut(&blob).unwrap().0 = Place::Cold(to);
                expected += 1;
            }
        }
        let outcome = self.submit(Op::Relocate {
            from: self.packs[from].0,
            to: self.packs[to].0,
            bytes: 100,
            entries: entries(&blobs),
        });
        assert_eq!(outcome.unwrap().moved, expected);
        if expected > 0 {
            self.saw("a blob relocated");
        }
    }

    #[rule]
    fn retire(&mut self, tc: TestCase) {
        let Some(n) = self.draw_pack(&tc) else {
            return;
        };
        let now = self.env.now();
        let (pack, blobs) = self.packs[n].clone();
        let used = blobs
            .iter()
            .filter(|&&b| self.applied.place(b, now) == Some(Place::Cold(n)))
            .count();
        let holds = blobs.iter().map(|&b| digest(b)).collect();
        let result = self.submit(Op::RetirePack { pack, holds });
        match self.applied.packs.get_mut(&n) {
            None => assert!(matches!(result, Err(Error::NotAllocated(_)))),
            Some(_) if used > 0 => {
                assert!(
                    matches!(result, Err(Error::StillReferenced { blobs, .. }) if blobs == used)
                );
                self.saw("a retirement refused");
            }
            Some(stage) => {
                result.unwrap();
                *stage = Stage::Retired;
            }
        }
    }

    /// Delete a pack whose retirement is durable, and perhaps its record.
    #[rule]
    fn delete(&mut self, tc: TestCase) {
        let Some(n) = self.draw_pack(&tc) else {
            return;
        };
        if self.durable.packs.get(&n) != Some(&Stage::Retired) {
            return;
        }
        self.deleted.insert(n);
        self.saw("a pack deleted");
        if tc.draw(gs::booleans()) {
            let pack = self.packs[n].0;
            self.submit(Op::ForgetPack { pack }).unwrap();
            self.applied.packs.remove(&n);
        }
    }

    #[rule]
    fn forget_a_node(&mut self, tc: TestCase) {
        let now = self.env.now();
        let n = tc.draw(gs::integers::<u8>().max_value(NODES - 1));
        let lost: Vec<u8> = (0..BLOBS)
            .filter(|&b| self.applied.place(b, now) == Some(Place::Pending(n)))
            .collect();
        for blob in &lost {
            self.applied.blobs.remove(blob);
        }
        let index = &self.env.index;
        let forgotten = self.runtime.block_on(index.forget_node(node(n)));
        assert_eq!(forgotten.unwrap(), lost.len());
        let left = self.runtime.block_on(index.pending_on(&node(n)));
        assert_eq!(left.unwrap(), []);
    }

    #[rule]
    fn wait(&mut self, tc: TestCase) {
        let was = self.env.now();
        // Tenths of the retention period: past half-life, or all of it.
        let tenths = tc.draw(gs::integers::<i64>().min_value(1).max_value(12));
        self.env.advance(RETENTION / 10 * tenths);
        let now = self.env.now();
        if (0..BLOBS)
            .any(|b| self.applied.place(b, was).is_some() && self.applied.place(b, now).is_none())
        {
            self.saw("a blob expired");
        }
    }

    #[rule]
    fn flush(&mut self, _: TestCase) {
        self.runtime.block_on(self.env.index.flush());
        self.durable = self.applied.clone();
    }

    #[rule]
    fn crash(&mut self, _: TestCase) {
        self.runtime.block_on(self.env.crash());
        if !self.applied.blobs.is_empty() {
            self.saw("a crash with blobs");
        }
        self.applied = self.durable.clone();
    }

    #[invariant]
    fn the_index_is_as_modelled(&mut self, _: TestCase) {
        let now = self.env.now();
        let index = &self.env.index;
        for n in 0..BLOBS {
            let place = self.applied.place(n, now);
            let expected = place.map(|place| match place {
                Place::Inline => Blob::Inline(data(n)),
                Place::Pending(by) => Blob::Pending(node(by)),
                Place::Cold(pack) => Blob::Cold {
                    pack: self.packs[pack].0,
                    location: entry(n).location,
                },
            });
            assert_eq!(self.runtime.block_on(index.peek(&digest(n))), expected);

            if let Some(Place::Cold(pack)) = place {
                assert_eq!(self.applied.packs.get(&pack), Some(&Stage::Committed));
                assert!(
                    !self.deleted.contains(&pack),
                    "blob {n} is in a deleted pack"
                );
            }
            if let Some(Place::Pending(by)) = place {
                // Or the blob would outlive its node's being given up on.
                let pending = self.runtime.block_on(index.pending_on(&node(by)));
                assert!(pending.unwrap().contains(&digest(n)));
            }
        }
        for (n, (pack, _)) in self.packs.iter().enumerate() {
            let state = self.runtime.block_on(index.pack(*pack)).unwrap();
            let stage = state.map(|state| match state {
                PackState::Allocated { .. } => Stage::Allocated,
                PackState::Committed { .. } => Stage::Committed,
                PackState::Retired { .. } => Stage::Retired,
            });
            assert_eq!(stage, self.applied.packs.get(&n).copied());
        }
    }
}

#[test]
fn histories_match_the_model() {
    let seen = Seen::default();
    let counts = seen.clone();
    hegel::Hegel::new(move |tc| {
        // Enough steps, whatever length is drawn, to get anywhere.
        hegel::stateful::machine(Machine::new(seen.clone()))
            .steps(60)
            .run(tc);
    })
    .settings(
        hegel::Settings::new()
            .test_cases(300)
            .database(hegel::Database::Disabled)
            .suppress_health_check(hegel::HealthCheck::all()),
    )
    .run();
    // A campaign that never gets to these proves nothing about them.
    let counts = counts.borrow();
    eprintln!("{counts:#?}");
    for what in [
        "an action served",
        "a commit of a lost pack",
        "a commit sent again",
        "a blob relocated",
        "a retirement refused",
        "a pack deleted",
        "a blob expired",
        "a crash with blobs",
    ] {
        assert!(counts.contains_key(what), "no history had {what}");
    }
}
