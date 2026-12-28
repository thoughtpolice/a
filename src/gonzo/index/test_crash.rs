// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What a crash may and may not take.

use std::time::Duration;

use crate::test_support::*;
use crate::*;

#[tokio::test]
async fn a_committed_pack_survives_a_crash() {
    let mut env = Env::flushing(Some(Duration::from_millis(20))).await;
    env.index
        .register(node(1), vec![on_node(1)], Some(action(1, &[1])))
        .await
        .unwrap();
    let pack = env.index.allocate_pack(node(1)).await.unwrap();
    env.index
        .commit_pack(pack, 100, vec![entry(1)])
        .await
        .unwrap();
    // The node may have dropped its copy by now.
    env.crash().await;
    let found = env.index.action(&action_digest(1), &nobody).await;
    assert!(found.unwrap().is_some());
}

#[tokio::test]
async fn sending_a_commit_again_waits_for_the_first() {
    let mut env = Env::new().await;
    let pack = env.index.allocate_pack(node(1)).await.unwrap();
    let commit = view::Op::CommitPack {
        pack,
        bytes: 100,
        entries: vec![entry(1)],
    };
    env.index.submit(commit).await.unwrap();
    // The second changes nothing, but its answer promises what the
    // first's would have.
    {
        let again = env.index.commit_pack(pack, 100, vec![entry(1)]);
        tokio::pin!(again);
        let early = tokio::time::timeout(Duration::from_millis(100), &mut again).await;
        assert!(early.is_err(), "answered before anything was durable");
        env.index.flush().await;
        assert_eq!(again.await.unwrap(), 0);
    }
    env.crash().await;
    assert!(env.index.peek(&digest(1)).await.is_some());
}

#[tokio::test]
async fn what_was_not_durable_goes_together() {
    let mut env = Env::new().await;
    env.index
        .register(node(1), vec![on_node(1)], None)
        .await
        .unwrap();
    env.index.flush().await;
    env.index
        .register(node(1), vec![on_node(2)], Some(action(1, &[1, 2])))
        .await
        .unwrap();
    let pack = env.index.allocate_pack(node(1)).await.unwrap();
    env.crash().await;

    assert!(env.index.peek(&digest(1)).await.is_some());
    assert_eq!(env.index.peek(&digest(2)).await, None);
    let found = env.index.action(&action_digest(1), &everyone).await;
    assert_eq!(found.unwrap(), None);
    // A pack whose allocation was lost cannot be committed: the sweep may
    // delete it at any time.
    let refused = env.index.commit_pack(pack, 100, vec![entry(2)]).await;
    assert!(matches!(refused, Err(Error::NotAllocated(_))));
}

#[tokio::test]
async fn closing_keeps_everything() {
    let mut env = Env::new().await;
    env.index
        .register(node(1), vec![inline(1)], None)
        .await
        .unwrap();
    let (backend, options) = (env.backend(), env.options());
    let index = std::mem::replace(&mut env.index, Env::new().await.index);
    index.close().await.unwrap();
    let index = Index::open(&backend, options).await.unwrap();
    assert_eq!(index.peek(&digest(1)).await, Some(Blob::Inline(data(1))));
}
