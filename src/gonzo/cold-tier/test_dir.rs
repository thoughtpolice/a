// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The directory backend: the shared suite and model straight, through
//! node grants, with `link` publishing and under a seeded fault campaign;
//! then each step's faults, crashes at every step, the node's own grant
//! checks, a slow read, and cleaning up.

use std::sync::Arc;
use std::time::{Duration, SystemTime};

use blob_pack::PackId;
use bytes::Bytes;
use faultline::{Action, Injector, Probability};
use hegel::TestCase;
use hegel::generators as gs;

use super::test_model::{block_on, run_machine};
use super::test_suite::suite_tests;
use super::test_support::*;
use crate::*;

mod direct {
    use super::*;
    suite_tests!(|name| Env::dir(name, false, None));
}

mod through_node {
    use super::*;
    suite_tests!(|name| Env::dir(name, true, None));
}

mod linked {
    use super::*;
    suite_tests!(|name| Env::dir_with(name, false, None, Publish::Link));
}

#[hegel::test(test_cases = 400, database = None)]
fn the_model_holds_for_a_directory(tc: TestCase) {
    run_machine(tc, 40, || Env::dir("model", false, None));
}

#[hegel::test(test_cases = 300, database = None)]
fn the_model_holds_through_node_grants(tc: TestCase) {
    run_machine(tc, 40, || Env::dir("model", true, None));
}

#[hegel::test(test_cases = 100, database = None)]
fn the_model_holds_when_publishing_by_link(tc: TestCase) {
    run_machine(tc, 40, || {
        Env::dir_with("model", false, None, Publish::Link)
    });
}

/// The directory's counterpart of chaos3's storage-v1: every step fails
/// now and then, before or after it takes effect, reads come back short,
/// and steps yield or stall. Effects that stop the process (crashes, torn
/// writes) and damage (a file ending early) have tests of their own.
fn campaign(seed: u64) -> Injector<DirFault> {
    let faults = Injector::with_seed(seed);
    let p = |x: f64| Probability::new(x).unwrap();
    for &name in FAULT_POINTS {
        // Cleanup failures after a commit leave work for `clean` that the
        // shared suite would see as stray state.
        if matches!(
            name,
            "dir.complete.cleanup" | "dir.put.unlink_temp" | "dir.complete.unlink_temp"
        ) {
            continue;
        }
        let plan = if name == "dir.read.pread" {
            Action::Return(DirFault::Fail)
                .chance(p(0.05))
                .or_else(
                    Action::Return(DirFault::Short(1 + (seed as usize % 4000))).chance(p(0.25)),
                )
                .or_else(Action::Sleep(Duration::from_millis(2)).chance(p(0.02)))
                .or_else(Action::Yield.chance(p(0.1)))
        } else {
            Action::Return(DirFault::Fail)
                .chance(p(0.06))
                .or_else(Action::Return(DirFault::FailAfter).chance(p(0.04)))
                .or_else(Action::Sleep(Duration::from_millis(2)).chance(p(0.02)))
                .or_else(Action::Yield.chance(p(0.1)))
        };
        faults.point(name).set(plan).unwrap();
    }
    faults
}

/// The campaign's seed, pinned so that it is a regression test; set
/// `COLD_TIER_FAULT_SEED` to sweep others by hand.
fn campaign_seed() -> u64 {
    std::env::var("COLD_TIER_FAULT_SEED")
        .ok()
        .and_then(|s| s.parse().ok())
        .unwrap_or(42)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_suite_passes_under_the_fault_campaign() {
    let seed = campaign_seed();
    for grants in [false, true] {
        let faults = campaign(seed);
        super::test_suite::run_all(|name| Env::dir(name, grants, Some(faults.clone()))).await;
        let hit: u64 = FAULT_POINTS
            .iter()
            .map(|name| faults.point(name).snapshot().triggered)
            .sum();
        eprintln!("seed {seed}, grants {grants}: {hit} faults injected");
        assert!(hit > 100, "the campaign injected only {hit} faults");
    }
}

#[hegel::test(test_cases = 300, database = None)]
fn the_model_holds_under_the_fault_campaign(tc: TestCase) {
    let seed = campaign_seed().wrapping_add(tc.draw(gs::integers::<u64>().max_value(1 << 20)));
    let grants = tc.draw(gs::booleans());
    run_machine(tc, 40, || {
        Env::dir("campaign", grants, Some(campaign(seed)))
    });
}

/// A configuration whose `point` fails once with `fault`.
fn faulty(point: &str, fault: DirFault) -> (Env, faultline::Guard<DirFault>) {
    let faults = Injector::new();
    let env = Env::dir("faults", false, Some(faults.clone()));
    let guard = faults
        .point(point)
        .scoped(Action::Return(fault).times(1))
        .unwrap();
    (env, guard)
}

fn dir_tier(env: &Env) -> &DirTier {
    match &env.backend {
        Backend::Dir { tier, .. } => tier,
        Backend::S3 { .. } => unreachable!(),
    }
}

/// What a listing of every shard holds besides packs.
async fn strays(env: &Env) -> Vec<Unlisted> {
    list_all(env.tier.as_ref(), 16).await.unwrap().other
}

/// After a failed put, the pack is there whole (`present`) or not at
/// all, and no temporary file is left.
async fn assert_put_left(env: &Env, id: PackId, bytes: &Bytes, present: bool) {
    let stat = env.tier.stat(id).await.unwrap();
    if present {
        assert_eq!(
            env.tier.read(id, ByteRange::Offset(0)).await.unwrap().bytes,
            *bytes
        );
    } else {
        assert_eq!(stat, None);
    }
    assert_eq!(strays(env).await, vec![]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn put_faults_fail_with_the_right_kind_at_every_step() {
    use DirFault::*;
    use ErrorKind::*;
    let cases = [
        ("dir.mkdir", Fail, Unavailable, false),
        ("dir.mkdir", FailAfter, Unavailable, false),
        ("dir.put.create", Fail, Unavailable, false),
        ("dir.put.create", FailAfter, Unavailable, false),
        ("dir.put.write", Fail, Unavailable, false),
        ("dir.put.write", FailAfter, Unavailable, false),
        ("dir.put.sync", Fail, Unavailable, false),
        ("dir.put.sync", FailAfter, Unavailable, false),
        ("dir.put.publish", Fail, Unavailable, false),
        ("dir.put.publish", FailAfter, OutcomeUnknown, true),
        ("dir.put.sync_dir", Fail, OutcomeUnknown, true),
        ("dir.put.sync_dir", FailAfter, OutcomeUnknown, true),
    ];
    for (point, fault, kind, present) in cases {
        let (env, guard) = faulty(point, fault.clone());
        let id = id(1);
        let bytes = pack(id, 1, 3, 1000);
        let result = env.tier.put(id, bytes.clone()).await;
        assert_eq!(
            guard.snapshot().triggered,
            1,
            "{point} {fault:?} was never reached"
        );
        assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}");
        assert_put_left(&env, id, &bytes, present).await;
        // Trying again settles it either way.
        let again = env.tier.put(id, bytes.clone()).await;
        if present {
            assert_kind(again, AlreadyExists);
        } else {
            again.unwrap();
        }
        assert_put_left(&env, id, &bytes, true).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_failed_unlink_after_linking_leaves_only_a_temporary_file() {
    let faults = Injector::new();
    let env = Env::dir_with("link", false, Some(faults.clone()), Publish::Link);
    let _guard = faults
        .point("dir.put.unlink_temp")
        .scoped(Action::Return(DirFault::Fail).times(1))
        .unwrap();
    let id = id(2);
    let bytes = pack(id, 2, 2, 100);
    env.tier.put(id, bytes.clone()).await.unwrap();
    assert_eq!(env.read_whole(id).await.unwrap(), bytes);
    let left = strays(&env).await;
    assert_eq!(left.len(), 1);
    assert!(left[0].temporary, "{left:?}");
    // Young temporary files may be writes in progress, so they stay.
    let tier = dir_tier(&env);
    assert_eq!(tier.clean(HOUR).await.unwrap(), Cleaned::default());
    assert_eq!(tier.clean(Duration::ZERO).await.unwrap().temporary_files, 1);
    assert_put_left(&env, id, &bytes, true).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn read_faults_are_retried_reported_or_caught() {
    let id = id(3);
    let bytes = pack(id, 3, 40, 3000);
    // Short reads are read again until the range is full.
    for n in [1, 7, 4096] {
        let faults = Injector::new();
        let env = Env::dir("reads", false, Some(faults.clone()));
        env.tier.put(id, bytes.clone()).await.unwrap();
        let _guard = faults
            .point("dir.read.pread")
            .scoped(Action::Return(DirFault::Short(n)).times(5))
            .unwrap();
        assert_eq!(
            env.tier.read(id, ByteRange::Offset(0)).await.unwrap().bytes,
            bytes
        );
        let suffix = env.tier.read(id, ByteRange::Suffix(100)).await.unwrap();
        assert_eq!(suffix.bytes, bytes.slice(bytes.len() - 100..));
    }
    for (point, fault, kind) in [
        ("dir.read.open", DirFault::Fail, ErrorKind::Unavailable),
        ("dir.read.open", DirFault::FailAfter, ErrorKind::Unavailable),
        ("dir.read.pread", DirFault::Fail, ErrorKind::Unavailable),
        (
            "dir.read.pread",
            DirFault::FailAfter,
            ErrorKind::Unavailable,
        ),
        // A file that ends before its length is damaged, not transient.
        ("dir.read.pread", DirFault::Eof, ErrorKind::Other),
        ("dir.stat", DirFault::Fail, ErrorKind::Unavailable),
        ("dir.list", DirFault::Fail, ErrorKind::Unavailable),
    ] {
        let (env, guard) = faulty(point, fault.clone());
        env.tier.put(id, bytes.clone()).await.unwrap();
        let result = match point {
            "dir.stat" => env.tier.stat(id).await.map(|_| ()),
            "dir.list" => env.tier.list_shard(id.shard()).await.map(|_| ()),
            _ => env.tier.read(id, ByteRange::Offset(0)).await.map(|_| ()),
        };
        assert_eq!(guard.snapshot().triggered, 1, "{point} {fault:?}");
        assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}");
        assert_eq!(env.read_whole(id).await.unwrap(), bytes);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn delete_faults_fail_with_the_right_kind() {
    for (point, fault, kind, gone) in [
        (
            "dir.delete.unlink",
            DirFault::Fail,
            ErrorKind::Unavailable,
            false,
        ),
        (
            "dir.delete.unlink",
            DirFault::FailAfter,
            ErrorKind::OutcomeUnknown,
            true,
        ),
        (
            "dir.delete.sync_dir",
            DirFault::Fail,
            ErrorKind::OutcomeUnknown,
            true,
        ),
        (
            "dir.delete.sync_dir",
            DirFault::FailAfter,
            ErrorKind::OutcomeUnknown,
            true,
        ),
    ] {
        let (env, guard) = faulty(point, fault.clone());
        let id = id(4);
        let bytes = pack(id, 4, 2, 100);
        env.tier.put(id, bytes.clone()).await.unwrap();
        let result = env.tier.delete(id).await;
        assert_eq!(guard.snapshot().triggered, 1);
        assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}");
        assert_eq!(env.tier.stat(id).await.unwrap().is_none(), gone);
        env.tier.delete(id).await.unwrap();
        assert_eq!(env.tier.stat(id).await.unwrap(), None);
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn multipart_faults_fail_with_the_right_kind() {
    use DirFault::*;
    use ErrorKind::*;
    // (point, fault, kind, the part or pack took effect)
    let part_cases = [
        ("dir.part.create", Fail, Unavailable, false),
        ("dir.part.write", Fail, Unavailable, false),
        ("dir.part.write", FailAfter, Unavailable, false),
        ("dir.part.sync", Fail, Unavailable, false),
        ("dir.part.publish", Fail, Unavailable, false),
        ("dir.part.publish", FailAfter, OutcomeUnknown, true),
        ("dir.part.sync_dir", Fail, OutcomeUnknown, true),
    ];
    for (point, fault, kind, took) in part_cases {
        let (env, guard) = faulty(point, fault.clone());
        let id = id(5);
        let (bytes, parts) = streamed_pack(id, 5, 1000, env.part_len);
        let upload = env.tier.create_upload(id).await.unwrap();
        let result = env.tier.upload_part(&upload, 1, parts[0].clone()).await;
        assert_eq!(guard.snapshot().triggered, 1);
        assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}");
        let tag = PartTag {
            number: 1,
            e_tag: format!("{:08x}-{:x}", blob_pack::crc32c(&parts[0]), parts[0].len()),
        };
        let len = bytes.len() as u64;
        let completed = env
            .tier
            .complete_upload(&upload, std::slice::from_ref(&tag), len)
            .await;
        if took {
            completed.unwrap();
            assert_eq!(env.read_whole(id).await.unwrap(), bytes);
        } else {
            assert_kind(completed, Invalid);
            assert_eq!(env.tier.stat(id).await.unwrap(), None);
        }
        assert_eq!(strays(&env).await, vec![]);
    }

    let complete_cases = [
        ("dir.complete.copy", Fail, Some(Unavailable), false),
        ("dir.complete.copy", FailAfter, Some(Unavailable), false),
        ("dir.complete.sync", Fail, Some(Unavailable), false),
        ("dir.complete.publish", Fail, Some(Unavailable), false),
        (
            "dir.complete.publish",
            FailAfter,
            Some(OutcomeUnknown),
            true,
        ),
        ("dir.complete.sync_dir", Fail, Some(OutcomeUnknown), true),
        // The pack is durable before the staged parts go, so failing to
        // remove them only leaves work for `clean`.
        ("dir.complete.cleanup", Fail, None, true),
        ("dir.complete.cleanup", FailAfter, None, true),
    ];
    for (point, fault, kind, took) in complete_cases {
        let (env, guard) = faulty(point, fault.clone());
        let id = id(6);
        let (bytes, parts) = streamed_pack(id, 6, env.part_len as usize + 10, env.part_len);
        let upload = env.tier.create_upload(id).await.unwrap();
        let mut tags = Vec::new();
        for (i, part) in parts.iter().enumerate() {
            tags.push(
                env.tier
                    .upload_part(&upload, i as u32 + 1, part.clone())
                    .await
                    .unwrap(),
            );
        }
        let len = bytes.len() as u64;
        let result = env.tier.complete_upload(&upload, &tags, len).await;
        assert_eq!(guard.snapshot().triggered, 1, "{point}");
        match kind {
            Some(kind) => assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}"),
            None => result.unwrap(),
        }
        assert_eq!(strays(&env).await, vec![], "{point} {fault:?}");
        if took {
            assert_eq!(env.read_whole(id).await.unwrap(), bytes);
        } else {
            // The upload is still there to complete.
            assert_eq!(env.tier.stat(id).await.unwrap(), None);
            env.tier.complete_upload(&upload, &tags, len).await.unwrap();
            assert_eq!(env.read_whole(id).await.unwrap(), bytes);
        }
        env.tier.abort_upload(&upload).await.unwrap();
        dir_tier(&env).clean(Duration::ZERO).await.unwrap();
        assert_eq!(uploads_left(&env), 0);
    }

    for (point, fault, kind) in [
        ("dir.upload.create", Fail, Unavailable),
        ("dir.upload.create", FailAfter, OutcomeUnknown),
        ("dir.abort", Fail, Unavailable),
        ("dir.abort", FailAfter, OutcomeUnknown),
    ] {
        let (env, guard) = faulty(point, fault.clone());
        let id = id(7);
        let result = match point {
            "dir.upload.create" => env.tier.create_upload(id).await.map(|_| ()),
            _ => {
                let upload = env.tier.create_upload(id).await.unwrap();
                let result = env.tier.abort_upload(&upload).await;
                // Aborting again always ends it.
                env.tier.abort_upload(&upload).await.unwrap();
                assert_kind(
                    env.tier
                        .upload_part(&upload, 1, Bytes::from_static(b"x"))
                        .await,
                    NotFound,
                );
                result
            }
        };
        assert_eq!(guard.snapshot().triggered, 1);
        assert_eq!(result.unwrap_err().kind(), kind, "{point} {fault:?}");
        dir_tier(&env).clean(Duration::ZERO).await.unwrap();
        assert_eq!(uploads_left(&env), 0);
    }
}

/// How many entries the uploads directory holds.
fn uploads_left(env: &Env) -> usize {
    let Backend::Dir { base, .. } = &env.backend else {
        unreachable!()
    };
    std::fs::read_dir(base.join("store").join(UPLOADS))
        .unwrap()
        .count()
}

/// The operations a crash can interrupt.
#[derive(Clone, Copy, Debug)]
enum Interrupted {
    Put,
    Complete,
    Part,
    Delete,
}

/// The steps an operation visits, in order.
fn steps_of(op: Interrupted, publish: Publish) -> Vec<&'static str> {
    let mut steps: Vec<&str> = match op {
        Interrupted::Put => vec![
            "dir.mkdir",
            "dir.put.create",
            "dir.put.write",
            "dir.put.sync",
            "dir.put.publish",
            "dir.put.unlink_temp",
            "dir.put.sync_dir",
        ],
        Interrupted::Complete => vec![
            "dir.mkdir",
            "dir.complete.copy",
            "dir.complete.sync",
            "dir.complete.publish",
            "dir.complete.unlink_temp",
            "dir.complete.sync_dir",
            "dir.complete.cleanup",
        ],
        Interrupted::Part => vec![
            "dir.part.create",
            "dir.part.write",
            "dir.part.sync",
            "dir.part.publish",
            "dir.part.sync_dir",
        ],
        Interrupted::Delete => vec!["dir.delete.unlink", "dir.delete.sync_dir"],
    };
    if publish == Publish::Rename {
        steps.retain(|s| !s.ends_with("unlink_temp"));
    }
    steps
}

/// Crash `op` at `point` with `fault`, reopen the directory, clean it,
/// and check that the pack is absent or whole, that nothing temporary
/// is left, and that the operation can be finished afterwards.
async fn crash_and_reopen(op: Interrupted, point: &str, fault: DirFault, publish: Publish) {
    let faults = Injector::new();
    let env = Env::dir_with("crash", false, Some(faults.clone()), publish);
    let id = id(8);
    let (bytes, parts) = streamed_pack(id, 8, env.part_len as usize + 77, env.part_len);
    let mut setup_upload = None;
    match op {
        Interrupted::Delete => env.tier.put(id, bytes.clone()).await.unwrap(),
        Interrupted::Complete | Interrupted::Part => {
            let upload = env.tier.create_upload(id).await.unwrap();
            let mut tags = Vec::new();
            let n = if matches!(op, Interrupted::Part) {
                1
            } else {
                parts.len()
            };
            for (i, part) in parts.iter().take(n).enumerate() {
                tags.push(
                    env.tier
                        .upload_part(&upload, i as u32 + 1, part.clone())
                        .await
                        .unwrap(),
                );
            }
            setup_upload = Some((upload, tags));
        }
        Interrupted::Put => {}
    }
    let guard = faults
        .point(point)
        .scoped(Action::Return(fault.clone()).times(1))
        .unwrap();
    let len = bytes.len() as u64;
    let result = match (op, &setup_upload) {
        (Interrupted::Put, _) => env.tier.put(id, bytes.clone()).await,
        (Interrupted::Delete, _) => env.tier.delete(id).await,
        (Interrupted::Complete, Some((upload, tags))) => {
            env.tier.complete_upload(upload, tags, len).await
        }
        (Interrupted::Part, Some((upload, _))) => env
            .tier
            .upload_part(upload, 2, parts[1].clone())
            .await
            .map(|_| ()),
        _ => unreachable!(),
    };
    assert_eq!(
        guard.snapshot().triggered,
        1,
        "{op:?} never reached {point} ({fault:?})"
    );
    assert!(result.is_err(), "{op:?} at {point} ({fault:?}) succeeded");
    drop(guard);

    // The process died. Open the directory again and clean it.
    let Backend::Dir { base, .. } = &env.backend else {
        unreachable!()
    };
    let options = DirOptions {
        node: NODE.to_vec(),
        min_part_len: DIR_PART_LEN,
        publish,
        ..Default::default()
    };
    let reopened = DirTier::open(base, Layout::new("store").unwrap(), options).unwrap();
    let present = match reopened.stat(id).await.unwrap() {
        Some(stat) => {
            assert_eq!(stat.len, len, "{op:?} at {point}: a partial pack");
            let read = reopened.read(id, ByteRange::Offset(0)).await.unwrap();
            assert!(read.bytes == bytes, "{op:?} at {point}: a damaged pack");
            true
        }
        None => false,
    };
    let cleaned = reopened.clean(Duration::ZERO).await.unwrap();
    let left = list_all(&reopened, 16).await.unwrap();
    assert_eq!(left.other, vec![], "{op:?} at {point}: {cleaned:?}");
    assert_eq!(uploads_left(&env), 0, "{op:?} at {point}");

    // Finish what the crash interrupted.
    match op {
        Interrupted::Put | Interrupted::Complete | Interrupted::Part => {
            let finished = reopened.put(id, bytes.clone()).await;
            if present {
                assert_kind(finished, ErrorKind::AlreadyExists);
            } else {
                finished.unwrap();
            }
            assert_eq!(
                reopened.read(id, ByteRange::Offset(0)).await.unwrap().bytes,
                bytes
            );
        }
        Interrupted::Delete => {
            reopened.delete(id).await.unwrap();
            assert_eq!(reopened.stat(id).await.unwrap(), None);
        }
    }
    assert!(!matches!(op, Interrupted::Part) || !present);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_crash_at_any_step_leaves_a_pack_whole_or_absent() {
    let mut runs = 0;
    for publish in [Publish::Rename, Publish::Link] {
        for op in [
            Interrupted::Put,
            Interrupted::Complete,
            Interrupted::Part,
            Interrupted::Delete,
        ] {
            for point in steps_of(op, publish) {
                let mut faults = vec![DirFault::Crash, DirFault::CrashAfter];
                if point.ends_with(".write") {
                    faults.push(DirFault::Torn);
                }
                for fault in faults {
                    crash_and_reopen(op, point, fault, publish).await;
                    runs += 1;
                }
            }
        }
    }
    assert_eq!(runs, 84);
}

/// Puts and deletes of a few IDs, the last of them crashing at a drawn
/// step, then a reopen and a clean: every pack the earlier operations
/// left is there whole, the crashed one is as it was before or after,
/// and nothing temporary is left.
#[hegel::test(test_cases = 200, database = None)]
fn crashes_in_random_sequences_lose_nothing_written(tc: TestCase) {
    let faults: Injector<DirFault> = Injector::new();
    let publish = tc.draw(gs::sampled_from(vec![Publish::Rename, Publish::Link]));
    let env = Env::dir_with("crashes", false, Some(faults.clone()), publish);
    let mut state = std::collections::BTreeMap::<PackId, Bytes>::new();
    let ops = tc.draw(gs::integers::<usize>().min_value(1).max_value(12));
    let mut crashed = None;
    for n in 0..ops {
        let id = id_in(
            tc.draw(gs::integers::<u64>().max_value(4)),
            [0x10, 0x20][n % 2],
        );
        let delete = tc.draw(gs::weighted_booleans(0.3));
        let bytes = pack(id, tc.draw(gs::integers::<u64>()), 3, 2000);
        let guard = (n + 1 == ops).then(|| {
            let op = if delete {
                Interrupted::Delete
            } else {
                Interrupted::Put
            };
            let point = tc.draw(gs::sampled_from(steps_of(op, publish)));
            let mut kinds = vec![DirFault::Crash, DirFault::CrashAfter];
            // A torn write is a fault of writes only.
            if point.ends_with(".write") {
                kinds.push(DirFault::Torn);
            }
            let fault = tc.draw(gs::sampled_from(kinds));
            faults
                .point(point)
                .scoped(Action::Return(fault).times(1))
                .unwrap()
        });
        let result = if delete {
            block_on(env.tier.delete(id))
        } else {
            block_on(env.tier.put(id, bytes.clone()))
        };
        // A crash at a step the operation never reached, or after a step
        // that failed by itself (unlinking a pack that is not there), is
        // no crash.
        if result.is_err() && guard.is_some_and(|g| g.snapshot().triggered == 1) {
            let before = state.get(&id).cloned();
            let after = match (delete, &before) {
                (true, _) => None,
                (false, Some(old)) => Some(old.clone()),
                (false, None) => Some(bytes),
            };
            crashed = Some((id, before, after));
            state.remove(&id);
            break;
        }
        match (delete, result) {
            (true, Ok(())) => {
                state.remove(&id);
            }
            (false, Ok(())) => {
                assert!(state.insert(id, bytes).is_none(), "{id} was replaced");
            }
            (false, Err(e)) if e.kind() == ErrorKind::AlreadyExists => {
                assert!(state.contains_key(&id));
            }
            (_, Err(e)) => panic!("{e}"),
        }
    }

    let Backend::Dir { base, .. } = &env.backend else {
        unreachable!()
    };
    let options = DirOptions {
        publish,
        ..Default::default()
    };
    let reopened = DirTier::open(base, Layout::new("store").unwrap(), options).unwrap();
    block_on(reopened.clean(Duration::ZERO)).unwrap();
    let listing = block_on(list_all(&reopened, 16)).unwrap();
    assert_eq!(listing.other, vec![]);
    let read = |id: PackId| match block_on(reopened.read(id, ByteRange::Offset(0))) {
        Ok(read) => Some(read.bytes),
        Err(e) if e.kind() == ErrorKind::NotFound => None,
        Err(e) => panic!("{e}"),
    };
    let mut expected: Vec<PackId> = state.keys().copied().collect();
    for (&id, bytes) in &state {
        assert_eq!(read(id).as_ref(), Some(bytes), "{id} changed");
    }
    if let Some((id, before, after)) = crashed {
        let now = read(id);
        assert!(
            now == before || now == after,
            "{id} is neither as it was nor as written"
        );
        if now.is_some() {
            expected.push(id);
        }
    }
    expected.sort();
    let mut listed: Vec<PackId> = listing.packs.iter().map(|l| l.id).collect();
    listed.sort();
    assert_eq!(listed, expected);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_node_checks_its_own_grants() {
    let env = Env::dir("grants", false, None);
    let tier = dir_tier(&env).clone();
    let id = id(9);
    let bytes = pack(id, 9, 3, 300);
    tier.put(id, bytes.clone()).await.unwrap();
    let read = tier.grant(id, Access::Read, HOUR).unwrap();
    assert_eq!(
        tier.serve_read(&read, ByteRange::Offset(0))
            .await
            .unwrap()
            .bytes,
        bytes
    );

    let refused = |result: Result<RangeRead>| assert_kind(result, ErrorKind::Refused);
    // Used for another operation, straight at the node.
    assert_kind(
        tier.serve_put(&read, bytes.clone()).await,
        ErrorKind::Refused,
    );
    assert_kind(
        tier.serve_upload_part(&read, bytes.clone()).await,
        ErrorKind::Refused,
    );
    // Any field changed: the pack, the access, the expiry, the node, the
    // token.
    let altered = [
        Grant {
            pack: self::id(10),
            ..read.clone()
        },
        Grant {
            access: Access::Create,
            ..read.clone()
        },
        Grant {
            expires_at: read.expires_at + Duration::from_secs(1),
            ..read.clone()
        },
        Grant {
            via: Via::Node {
                node: b"node-2".to_vec(),
                token: [0; 32],
            },
            ..read.clone()
        },
    ];
    for grant in &altered {
        refused(tier.serve_read(grant, ByteRange::Offset(0)).await);
    }
    let Via::Node { token, .. } = &read.via else {
        unreachable!()
    };
    for byte in [0, 13, 31] {
        let mut token = *token;
        token[byte] ^= 0x40;
        let forged = Grant {
            via: Via::Node {
                node: NODE.to_vec(),
                token,
            },
            ..read.clone()
        };
        refused(tier.serve_read(&forged, ByteRange::Offset(0)).await);
    }
    // A grant another tier issued, even for the same node name.
    let other = Env::dir("other", false, None);
    let foreign = dir_tier(&other).grant(id, Access::Read, HOUR).unwrap();
    refused(tier.serve_read(&foreign, ByteRange::Offset(0)).await);
    // A presigned grant is not the node's to carry out.
    let presigned = Grant {
        via: Via::Presigned(s3_client::PresignedRequest {
            method: "GET".into(),
            url: "http://127.0.0.1:1/b/k".into(),
            headers: vec![],
            expires_at: chrono::Utc::now(),
        }),
        ..read.clone()
    };
    refused(tier.serve_read(&presigned, ByteRange::Offset(0)).await);
    // Through a proxy to a node it has no route to.
    let lost = Holder::new().with_proxy(Arc::new(Loopback::default()));
    assert_kind(
        lost.read(&read, ByteRange::Offset(0)).await,
        ErrorKind::Unavailable,
    );
    // Errors never show the token.
    let error = tier
        .serve_read(&altered[0], ByteRange::Offset(0))
        .await
        .unwrap_err();
    assert!(!format!("{error} {error:?} {read:?}").contains(&hex::encode(token)));

    // The node's own clock ends a grant, whatever the holder thinks.
    let short = tier
        .grant(id, Access::Read, Duration::from_secs(1))
        .unwrap();
    tokio::time::sleep(Duration::from_millis(1100)).await;
    assert_kind(
        tier.serve_read(&short, ByteRange::Offset(0)).await,
        ErrorKind::Expired,
    );
    let holder = Holder::new().with_proxy(Arc::new(Loopback::new([tier.clone()])));
    assert_kind(
        holder.read(&short, ByteRange::Offset(0)).await,
        ErrorKind::Expired,
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn grants_survive_a_reopen_with_the_same_key() {
    let temp = tempfile::tempdir().unwrap();
    let layout = Layout::new("").unwrap();
    let options = |key: Option<[u8; 32]>| DirOptions {
        node: NODE.to_vec(),
        grant_key: key,
        ..Default::default()
    };
    let key = [7; 32];
    let tier = DirTier::open(temp.path(), layout.clone(), options(Some(key))).unwrap();
    let id = id(11);
    let bytes = pack(id, 11, 1, 10);
    tier.put(id, bytes.clone()).await.unwrap();
    let grant = tier.grant(id, Access::Read, HOUR).unwrap();
    let same = DirTier::open(temp.path(), layout.clone(), options(Some(key))).unwrap();
    assert_eq!(
        same.serve_read(&grant, ByteRange::Offset(0))
            .await
            .unwrap()
            .bytes,
        bytes
    );
    let fresh = DirTier::open(temp.path(), layout, options(None)).unwrap();
    assert_kind(
        fresh.serve_read(&grant, ByteRange::Offset(0)).await,
        ErrorKind::Refused,
    );
    // An empty root puts packs straight under the base.
    assert!(
        temp.path()
            .join(PACKS)
            .join(format!("{:02x}", id.shard()))
            .join(id.to_string())
            .is_file()
    );
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_slow_read_holds_up_nothing_else() {
    let faults = Injector::new();
    let env = Env::dir("slow", false, Some(faults.clone()));
    let id = id(12);
    let bytes = pack(id, 12, 20, 5000);
    env.tier.put(id, bytes.clone()).await.unwrap();
    let guard = faults
        .point("dir.read.pread")
        .scoped(Action::Pause.times(1))
        .unwrap();
    let tier = env.tier.clone();
    let slow = tokio::spawn(async move { tier.read(id, ByteRange::Offset(0)).await });
    tokio::time::timeout(Duration::from_secs(10), guard.wait_for_pauses(1))
        .await
        .unwrap();
    // The paused read holds one blocking thread; everything else goes on.
    let started = std::time::Instant::now();
    let others = (0..64u64).map(|n| {
        let range = ByteRange::Bounded(n * 10..n * 10 + 100);
        let env = &env;
        async move { env.tier.read(id, range).await.unwrap() }
    });
    let reads = futures::future::join_all(others).await;
    let other = self::id(13);
    env.tier.put(other, bytes.clone()).await.unwrap();
    env.tier.list_shard(id.shard()).await.unwrap();
    assert_eq!(reads.len(), 64);
    assert!(!slow.is_finished(), "the paused read finished early");
    assert!(started.elapsed() < Duration::from_secs(5));
    drop(guard);
    let read = tokio::time::timeout(Duration::from_secs(10), slow)
        .await
        .unwrap()
        .unwrap()
        .unwrap();
    assert_eq!(read.bytes, bytes);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn clean_removes_only_what_is_stale() {
    let env = Env::dir("clean", false, None);
    let tier = dir_tier(&env).clone();
    let id = id(14);
    let bytes = pack(id, 14, 2, 100);
    tier.put(id, bytes.clone()).await.unwrap();
    let shard = env.layout().shard_prefix(id.shard());
    env.plant(&format!("{shard}{TEMP_PREFIX}crashed"), b"partial")
        .await;
    env.plant(&format!("{shard}not-temporary"), b"x").await;
    let upload = tier.create_upload(self::id(15)).await.unwrap();
    tier.upload_part(&upload, 1, Bytes::from_static(b"part"))
        .await
        .unwrap();

    // Nothing is stale yet.
    assert_eq!(tier.clean(HOUR).await.unwrap(), Cleaned::default());
    tier.upload_part(&upload, 2, Bytes::from_static(b"part"))
        .await
        .unwrap();
    let cleaned = tier.clean(Duration::ZERO).await.unwrap();
    assert_eq!(
        cleaned,
        Cleaned {
            temporary_files: 1,
            uploads: 1
        }
    );
    assert_kind(
        tier.upload_part(&upload, 3, Bytes::from_static(b"part"))
            .await,
        ErrorKind::NotFound,
    );
    // Packs and foreign files stay.
    assert_eq!(env.read_whole(id).await.unwrap(), bytes);
    let left = strays(&env).await;
    assert_eq!(left.len(), 1);
    assert!(!left[0].temporary);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn upload_ids_never_reach_a_path() {
    let env = Env::dir("ids", false, None);
    let id = id(16);
    let real = env.tier.create_upload(id).await.unwrap();
    for bad in [
        "../../packs",
        "",
        ".",
        &format!("{id}"),
        &format!("{id}.{}", "0".repeat(15)),
        &format!("{id}.{}", "g".repeat(16)),
        &format!("{id}.0000000000000000/x"),
        &format!(
            "{}.{}",
            self::id(17),
            real.upload_id.split_once('.').unwrap().1
        ),
    ] {
        let upload = Upload {
            upload_id: bad.to_string(),
            ..real.clone()
        };
        assert_kind(
            env.tier
                .upload_part(&upload, 1, Bytes::from_static(b"x"))
                .await,
            ErrorKind::NotFound,
        );
        assert_kind(
            env.tier
                .complete_upload(
                    &upload,
                    &[PartTag {
                        number: 1,
                        e_tag: "x".into(),
                    }],
                    1,
                )
                .await,
            ErrorKind::NotFound,
        );
        env.tier.abort_upload(&upload).await.unwrap();
    }
    // The real upload is untouched.
    env.tier
        .upload_part(&real, 1, Bytes::from_static(b"x"))
        .await
        .unwrap();
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn roots_keep_tiers_apart() {
    let temp = tempfile::tempdir().unwrap();
    let a = DirTier::open(
        temp.path(),
        Layout::new("a").unwrap(),
        DirOptions::default(),
    )
    .unwrap();
    let b = DirTier::open(
        temp.path(),
        Layout::new("a/b/").unwrap(),
        DirOptions::default(),
    )
    .unwrap();
    let id = id(18);
    a.put(id, pack(id, 18, 1, 10)).await.unwrap();
    assert_eq!(b.stat(id).await.unwrap(), None);
    b.put(id, pack(id, 19, 1, 10)).await.unwrap();
    assert_eq!(list_all(&a, 8).await.unwrap().packs.len(), 1);
    assert_eq!(list_all(&b, 8).await.unwrap().packs.len(), 1);
    assert!(SystemTime::now() > SystemTime::UNIX_EPOCH);
}
