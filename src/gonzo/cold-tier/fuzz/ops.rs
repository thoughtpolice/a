// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Structure-aware and differential: operation sequences from the input
//! run on a directory tier in a fresh temporary directory, straight or
//! through node grants, with faults the input places at chosen steps, and
//! every outcome is checked against the model the state machine tests use.
//! At the end, with faults off, every pack is looked at and must agree.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

// The model refers to the crate's API through `crate::`.
#[allow(unused_imports)]
use cold_tier::*;

#[path = "../test_model_core.rs"]
mod model;

use std::sync::Arc;
use std::time::Duration;

use arbitrary::Unstructured;
use blob_pack::PackId;
use bytes::Bytes;
use faultline::{Action, Injector};
use model::{Model, Slot};

const PART_LEN: u64 = 1024;
const HOUR: Duration = Duration::from_secs(3600);

struct Run {
    tier: DirTier,
    holder: Holder,
    faults: Injector<DirFault>,
    model: Model,
}

impl Run {
    fn block_on<F: std::future::Future>(&self, future: F) -> F::Output {
        common::runtime().block_on(future)
    }

    /// Settle a `Maybe` slot by looking until a look succeeds; faults
    /// have finite budgets, so this ends.
    fn resolve(&mut self, id: PackId) {
        while let Slot::Maybe(_) = self.model.slot(id) {
            let stat = self.block_on(self.tier.stat(id));
            self.model.stat(id, &stat);
        }
    }

    /// Retry a step the model does not track until it succeeds.
    fn until_ok<T>(&self, mut op: impl FnMut() -> Result<T>) -> T {
        loop {
            match op() {
                Ok(value) => return value,
                Err(e) if self.model.tolerated(&e) => {}
                Err(e) => panic!("{e}"),
            }
        }
    }

    fn range(&self, u: &mut Unstructured, len: u64) -> ByteRange {
        let at = |u: &mut Unstructured| -> u64 {
            match u.int_in_range(0..=2u8).unwrap_or(0) {
                0 => u.int_in_range(0..=len + 5).unwrap_or(0),
                1 => len,
                _ => u.arbitrary().unwrap_or(0),
            }
        };
        match u.int_in_range(0..=2u8).unwrap_or(0) {
            0 => {
                let start = at(u);
                let n: u64 = u.int_in_range(0..=len + 5).unwrap_or(1);
                ByteRange::Bounded(start..start.saturating_add(n))
            }
            1 => ByteRange::Offset(at(u)),
            _ => ByteRange::Suffix(at(u)),
        }
    }

    fn step(&mut self, u: &mut Unstructured) {
        let id = common::few_id(u);
        let through = u.arbitrary().unwrap_or(false);
        match u.int_in_range(0..=8u8).unwrap_or(0) {
            0 => {
                self.resolve(id);
                let bytes = common::pack(u, id);
                let result = if through {
                    let grant = self.tier.grant(id, Access::Create, HOUR).expect("grants");
                    self.block_on(self.holder.put(&grant, bytes.clone()))
                } else {
                    self.block_on(self.tier.put(id, bytes.clone()))
                };
                self.model.create(id, &bytes, &result);
            }
            1 => {
                let len = match self.model.slot(id) {
                    Slot::Present(b) | Slot::Maybe(b) => b.len() as u64,
                    Slot::Absent => 100,
                };
                let range = self.range(u, len);
                let result = if through {
                    let grant = self.tier.grant(id, Access::Read, HOUR).expect("grants");
                    self.block_on(self.holder.read(&grant, range.clone()))
                } else {
                    self.block_on(self.tier.read(id, range.clone()))
                };
                self.model.read(id, &range, &result);
            }
            2 => {
                let result = self.block_on(self.tier.stat(id));
                self.model.stat(id, &result);
            }
            3 => {
                let result = self.block_on(self.tier.delete(id));
                self.model.delete(id, &result);
            }
            4 => {
                let shard = common::FEW_SHARDS[u.int_in_range(0..=2usize).unwrap_or(0)];
                let result = self.block_on(self.tier.list_shard(shard));
                self.model.list(&[shard], &result);
            }
            5 => self.multipart(u, id, through),
            6 => {
                self.resolve(id);
                let (bytes, matching) = match self.model.slot(id) {
                    Slot::Present(b) => (b, u.arbitrary().unwrap_or(true)),
                    _ => (common::pack(u, id), false),
                };
                let mut claim = PackClaim::of_pack(&bytes).expect("a pack");
                if !matching {
                    claim.footer_crc32c ^= u.int_in_range(1..=u32::MAX).unwrap_or(1);
                }
                let result = self.block_on(check_pack(&self.tier, id, &claim));
                self.model.check(id, matching, &result);
            }
            7 => {
                // Nothing is in flight between steps, so everything
                // temporary is stale.
                self.until_ok(|| self.block_on(self.tier.clean(Duration::ZERO)));
            }
            _ => {
                // A grant used for what it does not grant.
                let grant = self.tier.grant(id, Access::Read, HOUR).expect("grants");
                let result = self.block_on(self.holder.put(&grant, Bytes::from_static(b"x")));
                assert_eq!(result.expect_err("refused").kind(), ErrorKind::Refused);
            }
        }
    }

    fn multipart(&mut self, u: &mut Unstructured, id: PackId, through: bool) {
        self.resolve(id);
        let (bytes, parts) = common::streamed(u, id, PART_LEN);
        let upload = self.until_ok(|| self.block_on(self.tier.create_upload(id)));
        let mut tags = Vec::new();
        for (i, part) in parts.iter().enumerate() {
            let number = i as u32 + 1;
            let tag = self.until_ok(|| {
                if through {
                    let access = Access::UploadPart {
                        upload_id: upload.upload_id.clone(),
                        part: number,
                    };
                    let grant = self.tier.grant(id, access, HOUR)?;
                    self.block_on(self.holder.upload_part(&grant, part.clone()))
                } else {
                    self.block_on(self.tier.upload_part(&upload, number, part.clone()))
                }
            });
            tags.push(tag);
        }
        if u.arbitrary().unwrap_or(false) {
            self.until_ok(|| self.block_on(self.tier.abort_upload(&upload)));
            let result = self.block_on(self.tier.complete_upload(
                &upload,
                &tags,
                bytes.len() as u64,
            ));
            match result {
                Err(e) if e.kind() == ErrorKind::NotFound || self.model.tolerated(&e) => {}
                other => panic!("completing an aborted upload: {other:?}"),
            }
            return;
        }
        let result = self.block_on(
            self.tier
                .complete_upload(&upload, &tags, bytes.len() as u64),
        );
        self.model.create(id, &bytes, &result);
        self.until_ok(|| self.block_on(self.tier.abort_upload(&upload)));
    }
}

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let temp = tempfile::tempdir().expect("a temporary directory");
    let faults: Injector<DirFault> = Injector::new();
    let faulty = u.ratio(1, 3).unwrap_or(false);
    if faulty {
        for _ in 0..u.int_in_range(1..=3).unwrap_or(1) {
            let point = FAULT_POINTS[u.choose_index(FAULT_POINTS.len()).unwrap_or(0)];
            // Cleanup steps after a commit may leave temporary files,
            // which the model would see as strays.
            if point.ends_with("unlink_temp") || point.ends_with("cleanup") {
                continue;
            }
            let fault = match u.int_in_range(0..=2u8).unwrap_or(0) {
                0 => DirFault::Fail,
                1 => DirFault::FailAfter,
                _ => DirFault::Short(u.int_in_range(1..=64).unwrap_or(1)),
            };
            let times = u.int_in_range(1..=3).unwrap_or(1);
            faults
                .point(point)
                .set(Action::Return(fault).times(times))
                .expect("a known point");
        }
    }
    let options = DirOptions {
        node: b"fuzz".to_vec(),
        min_part_len: PART_LEN,
        publish: if u.arbitrary().unwrap_or(true) {
            Publish::Rename
        } else {
            Publish::Link
        },
        faults: faults.clone(),
        ..Default::default()
    };
    let tier =
        DirTier::open(temp.path(), Layout::new("r").expect("valid"), options).expect("opens");
    let holder = Holder::new().with_proxy(Arc::new(Loopback::new([tier.clone()])));
    let mut run = Run {
        tier,
        holder,
        faults,
        model: Model::new(faulty, false),
    };
    for _ in 0..u.int_in_range(1..=40).unwrap_or(1) {
        if u.is_empty() {
            break;
        }
        run.step(&mut u);
    }

    // With faults off, every pack must be as the model says.
    run.faults.clear();
    for shard in common::FEW_SHARDS {
        let listing = run.block_on(run.tier.list_shard(shard));
        run.model.list(&[shard], &listing);
    }
    let ids: Vec<PackId> = run.model.packs.keys().copied().collect();
    for id in ids {
        let read = run.block_on(run.tier.read(id, ByteRange::Offset(0)));
        run.model.read(id, &ByteRange::Offset(0), &read);
    }
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
