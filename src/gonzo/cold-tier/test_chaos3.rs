// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The S3 backend against chaos3, straight and through presigned grants
//! held by a node with no credentials: the shared suite and the model.
//!
//! Buck starts one chaos3 server per scenario (see BUILD) and
//! `chaos3_scenario` selects the scenario's tests. A scenario with faults
//! holds one test, which owns the server's fault budget and runs the
//! suite in both configurations and then the model.

// Each scenario compiles only its own tests, leaving some helpers unused;
// the healthy scenario uses them all, so it keeps the lints.
#![cfg_attr(not(chaos3_scenario = "healthy"), allow(dead_code, unused_imports))]

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use hegel::TestCase;

use super::test_model::run_machine;
#[cfg(not(chaos3_scenario = "healthy"))]
use super::test_model::{block_on, run_cases};
#[cfg(not(chaos3_scenario = "healthy"))]
use super::test_suite::run_all;
use super::test_suite::suite_tests;
use super::test_support::*;
use crate::*;

/// A fresh name for each model case, so each gets a root of its own.
fn model_env(grants: bool, faulty: bool) -> Env {
    static CASE: AtomicU64 = AtomicU64::new(0);
    let n = CASE.fetch_add(1, Ordering::Relaxed);
    Env::s3(&format!("model-{grants}-{n}"), grants, faulty)
}

/// The lines of the server's log that report injected faults.
#[cfg(not(chaos3_scenario = "healthy"))]
fn fault_lines() -> Vec<String> {
    let log = std::env::var("CHAOS3_LOG")
        .ok()
        .and_then(|path| std::fs::read_to_string(path).ok())
        .unwrap_or_default();
    log.lines()
        .filter(|l| {
            l.contains("action=Error")
                || l.contains("action=Truncate")
                || l.contains("action=Delay")
                || l.contains("truncat")
        })
        .map(str::to_string)
        .collect()
}

#[cfg(chaos3_scenario = "healthy")]
mod direct {
    use super::*;
    suite_tests!(|name| Env::s3(name, false, false));
}

#[cfg(chaos3_scenario = "healthy")]
mod presigned {
    use super::*;
    suite_tests!(|name| Env::s3(name, true, false));
}

#[cfg(chaos3_scenario = "healthy")]
#[hegel::test(test_cases = 40, database = None)]
fn the_model_holds_for_s3(tc: TestCase) {
    run_machine(tc, 30, || model_env(false, false));
}

#[cfg(chaos3_scenario = "healthy")]
#[hegel::test(test_cases = 40, database = None)]
fn the_model_holds_through_presigned_grants(tc: TestCase) {
    run_machine(tc, 30, || model_env(true, false));
}

/// S3 itself refuses an expired presigned request, whatever expiry the
/// grant claims, and the refusal maps to an expired grant.
#[cfg(chaos3_scenario = "healthy")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn the_bucket_refuses_expired_grants() {
    let env = Env::s3("expired", false, false);
    let id = id(1);
    let bytes = pack(id, 1, 3, 100);
    env.put(id, bytes.clone()).await.unwrap();
    let grant = env
        .tier
        .grant(id, Access::Read, Duration::from_secs(1))
        .unwrap();
    let create = env
        .tier
        .grant(self::id(2), Access::Create, Duration::from_secs(1))
        .unwrap();
    tokio::time::sleep(Duration::from_millis(2100)).await;
    let holder = super::test_suite::grant_holder(&env);
    assert_kind(
        holder.read(&grant, ByteRange::Offset(0)).await,
        ErrorKind::Expired,
    );

    // A holder whose clock says otherwise sends it, and S3 says no.
    let extended = Grant {
        expires_at: std::time::SystemTime::now() + HOUR,
        ..grant.clone()
    };
    assert_kind(
        holder.read(&extended, ByteRange::Offset(0)).await,
        ErrorKind::Expired,
    );
    let extended = Grant {
        expires_at: std::time::SystemTime::now() + HOUR,
        ..create
    };
    let error = holder.put(&extended, bytes.clone()).await.unwrap_err();
    assert_eq!(error.kind(), ErrorKind::Expired, "{error}");
    let Via::Presigned(request) = &grant.via else {
        unreachable!()
    };
    let query = request.url.split_once('?').unwrap().1;
    assert!(!format!("{error} {error:?}").contains(query));
    assert_eq!(env.stat(self::id(2)).await.unwrap(), None);
}

/// One slow request, a PUT or a GET the server stalls for four seconds,
/// while many others go through.
#[cfg(not(chaos3_scenario = "healthy"))]
async fn slow_requests_hold_up_nothing_else(env: &Env) {
    use bytes::Bytes;
    use std::time::Instant;

    let ids: Vec<_> = (0..12).map(|n| id(500 + n)).collect();
    let packs: Vec<Bytes> = ids
        .iter()
        .map(|&id| pack(id, id.timestamp_ms(), 4, 2000))
        .collect();

    // The server's first PUT is the slow one.
    let tier = env.tier.clone();
    let (slow_id, slow_pack) = (ids[0], packs[0].clone());
    let slow = tokio::spawn(async move { tier.put(slow_id, slow_pack).await });
    tokio::time::sleep(Duration::from_millis(300)).await;
    let started = Instant::now();
    let puts = ids[1..]
        .iter()
        .zip(&packs[1..])
        .map(|(&id, bytes)| env.tier.put(id, bytes.clone()));
    for result in futures::future::join_all(puts).await {
        result.unwrap();
    }
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "{:?}",
        started.elapsed()
    );
    assert!(!slow.is_finished(), "the slow PUT was not slow");
    slow.await.unwrap().unwrap();

    // And its first GET.
    let tier = env.tier.clone();
    let slow = tokio::spawn(async move { tier.read(slow_id, ByteRange::Offset(0)).await });
    tokio::time::sleep(Duration::from_millis(300)).await;
    let started = Instant::now();
    let reads = ids[1..]
        .iter()
        .map(|&id| env.tier.read(id, ByteRange::Suffix(100)));
    for (result, bytes) in futures::future::join_all(reads)
        .await
        .into_iter()
        .zip(&packs[1..])
    {
        assert_eq!(result.unwrap().bytes, bytes.slice(bytes.len() - 100..));
    }
    assert!(
        started.elapsed() < Duration::from_secs(3),
        "{:?}",
        started.elapsed()
    );
    assert!(!slow.is_finished(), "the slow GET was not slow");
    assert_eq!(slow.await.unwrap().unwrap().bytes, packs[0]);
}

#[cfg(chaos3_scenario = "slow")]
#[test]
fn slow_requests_do_not_hold_up_others_and_the_suite_passes() {
    block_on(async {
        slow_requests_hold_up_nothing_else(&Env::s3("slow", false, false)).await;
        // After the stalls, a tenth of GETs and PUTs are delayed.
        run_all(|name| Env::s3(&format!("slow-direct-{name}"), false, false)).await;
        run_all(|name| Env::s3(&format!("slow-presigned-{name}"), true, false)).await;
    });
    run_cases(10, 25, |n| {
        Env::s3(&format!("slow-model-{n}"), n % 2 == 1, false)
    });
}

/// The server cuts the first two GET bodies short. A holder that neither
/// retries nor resumes sees the reads fail, never short bytes; then
/// everything passes with the usual retries and resumption.
#[cfg(chaos3_scenario = "body_truncated")]
#[test]
fn truncated_bodies_are_caught_or_resumed() {
    block_on(async {
        let env = Env::s3("truncated", true, false);
        let id = id(600);
        let bytes = pack(id, 600, 30, 4000);
        assert!(bytes.len() > 4 * 4096);
        env.tier.put(id, bytes.clone()).await.unwrap();
        let holder = Holder::new().with_presigned(
            s3_client::ClientBuilder::new()
                .with_max_attempts(1)
                .build_presigned()
                .unwrap(),
        );
        let grant = env.tier.grant(id, Access::Read, HOUR).unwrap();
        let mut failed = 0;
        for _ in 0..4 {
            match holder.read(&grant, ByteRange::Offset(0)).await {
                Ok(read) => assert_eq!(read.bytes, bytes),
                Err(e) => {
                    assert_eq!(e.kind(), ErrorKind::Unavailable, "{e}");
                    failed += 1;
                }
            }
        }
        assert!(failed >= 1, "no truncated body reached the holder");
        run_all(|name| Env::s3(&format!("truncated-direct-{name}"), false, false)).await;
        run_all(|name| Env::s3(&format!("truncated-presigned-{name}"), true, false)).await;
    });
    run_cases(10, 25, |n| {
        Env::s3(&format!("truncated-model-{n}"), n % 2 == 1, false)
    });
}

/// Writes that take effect and then fail: the holder's replayed PUT finds
/// its own pack, which the commit check confirms; the leader's own PUT and
/// multipart completion reconcile inside the client.
#[cfg(chaos3_scenario = "put_after_commit")]
#[test]
fn writes_that_fail_after_commit_are_confirmed() {
    block_on(async {
        let env = Env::s3("after-commit", false, true);
        let holder = super::test_suite::grant_holder(&env);
        // The first PUT goes through untouched.
        let first = id(700);
        env.tier.put(first, pack(first, 700, 2, 100)).await.unwrap();

        // The second, a holder's, commits and fails; its retry fails its
        // own precondition.
        let id = id(701);
        let bytes = pack(id, 701, 10, 3000);
        let grant = env.tier.grant(id, Access::Create, HOUR).unwrap();
        assert_kind(
            holder.put(&grant, bytes.clone()).await,
            ErrorKind::AlreadyExists,
        );
        let footer = check_pack(env.tier.as_ref(), id, &claim(&bytes))
            .await
            .unwrap();
        assert_eq!(footer.meta.id, id);

        // The third, the leader's, does the same, and the client
        // recognizes its own bytes.
        let third = self::id(702);
        let bytes = pack(third, 702, 4, 300);
        env.tier.put(third, bytes.clone()).await.unwrap();
        assert_eq!(env.read_whole(third).await.unwrap(), bytes);

        // The first completion commits and fails; the retry finds the
        // upload consumed and the pack its own.
        let big = self::id(703);
        let (whole, parts) = streamed_pack(big, 703, env.part_len as usize + 10, env.part_len);
        env.multipart(big, &whole, &parts).await.unwrap();
        assert_eq!(env.read_whole(big).await.unwrap(), whole);

        run_all(|name| Env::s3(&format!("after-commit-direct-{name}"), false, true)).await;
        run_all(|name| Env::s3(&format!("after-commit-presigned-{name}"), true, true)).await;
    });
    run_cases(10, 25, |n| {
        Env::s3(&format!("after-commit-model-{n}"), n % 2 == 1, true)
    });
}

/// chaos3's adversarial profile under the whole suite, straight and
/// through grants, and then the model, with every operation's outcome
/// checked against what the model allows.
#[cfg(chaos3_scenario = "storage_v1")]
#[test]
fn the_suite_and_the_model_survive_storage_chaos() {
    block_on(async {
        run_all(|name| Env::s3(&format!("chaos-direct-{name}"), false, true)).await;
        run_all(|name| Env::s3(&format!("chaos-presigned-{name}"), true, true)).await;
    });
    run_cases(12, 25, |n| {
        Env::s3(&format!("chaos-model-{n}"), n % 2 == 1, true)
    });
    let faults = fault_lines();
    eprintln!("{} fault lines in the chaos3 log", faults.len());
    assert!(
        faults.len() > 100,
        "the campaign injected only {} faults",
        faults.len()
    );
}
