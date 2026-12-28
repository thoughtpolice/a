// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What each operation promises, one at a time.

use std::sync::Arc;

use crate::test_support::*;
use crate::*;

#[tokio::test]
async fn an_index_is_made_once_and_opened_after() {
    let mut env = Env::new().await;
    let id = env.index.store_id();
    let again = Index::create(&env.backend(), env.options()).await;
    assert!(matches!(again, Err(Error::Exists(_))));
    // Being refused did not stop the index that is there.
    env.index.see_node(node(1), "one").await.unwrap();

    env.crash().await;
    assert_eq!(env.index.store_id(), id);

    let empty = tempfile::tempdir().unwrap();
    let missing = slatedb_utils::Backend::LocalFs(empty.path().to_path_buf());
    let opened = Index::open(&missing, env.options()).await;
    assert!(matches!(opened, Err(Error::Missing(_))));
    assert_eq!(std::fs::read_dir(empty.path()).unwrap().count(), 0);
}

#[tokio::test]
async fn a_second_leader_stops_the_first() {
    let env = Env::new().await;
    let second = Index::open(&env.backend(), env.options()).await.unwrap();
    second
        .register(node(2), vec![inline(1)], None)
        .await
        .unwrap();
    second.flush().await;
    // The first finds out when it next writes something durably.
    let pack = env.index.allocate_pack(node(1)).await;
    if let Ok(pack) = pack {
        let write = env.index.submit(view::Op::CommitPack {
            pack,
            bytes: 100,
            entries: vec![],
        });
        if write.await.is_ok() {
            let _ = env.index.db_flush().await;
        }
    }
    tokio::time::timeout(std::time::Duration::from_secs(10), env.index.failed())
        .await
        .expect("the first leader is told");
}

#[tokio::test]
async fn an_action_needs_every_blob() {
    let env = Env::new().await;
    let blobs = vec![on_node(1), inline(2)];
    let stored = env
        .index
        .register(node(1), blobs.clone(), Some(action(1, &[1, 2, 3])))
        .await
        .unwrap();
    assert!(!stored, "nobody has blob 3");
    let found = env.index.action(&action_digest(1), &everyone).await;
    assert_eq!(found.unwrap(), None);
    // The blobs were still taken in.
    let missing = env
        .index
        .find_missing(&[digest(1), digest(2), digest(3)], &everyone)
        .await
        .unwrap();
    assert_eq!(missing, [digest(3)]);

    assert!(
        env.index
            .register(node(1), vec![on_node(3)], Some(action(1, &[1, 2, 3])))
            .await
            .unwrap()
    );
    let found = env
        .index
        .action(&action_digest(1), &everyone)
        .await
        .unwrap()
        .unwrap();
    assert_eq!((found.node, found.result), (node(1), vec![1; 3].into()));
    // Its node gone, blobs 1 and 3 cannot be read.
    let found = env.index.action(&action_digest(1), &nobody).await;
    assert_eq!(found.unwrap(), None);
}

#[tokio::test]
async fn a_digest_of_the_wrong_size_is_another_blob() {
    let env = Env::new().await;
    env.index
        .register(node(1), vec![inline(1)], None)
        .await
        .unwrap();
    let mut wrong = digest(1);
    wrong.size += 1;
    assert_eq!(env.index.locate(&[wrong]).await.unwrap(), [None]);

    let blob = NewBlob {
        digest: wrong,
        held: Held::Inline(data(1)),
    };
    let refused = env.index.register(node(1), vec![blob], None).await;
    assert!(matches!(refused, Err(Error::Invalid(_))));
}

#[tokio::test]
async fn blobs_are_settled_only_once_durable() {
    let env = Env::new().await;
    let blobs = [digest(1), digest(2)];
    env.index
        .register(node(1), vec![inline(1), on_node(2)], None)
        .await
        .unwrap();
    assert_eq!(env.index.settled(&blobs).await.unwrap(), [false, false]);
    env.index.flush().await;
    assert_eq!(env.index.settled(&blobs).await.unwrap(), [true, false]);
}

#[tokio::test]
async fn retired_packs_come_and_go_in_order() {
    let env = Env::flushing(Some(std::time::Duration::from_millis(1))).await;
    let index = &env.index;
    let unknown = blob_pack::PackId::from_bytes([1; 16]);
    let refused = index.commit_pack(unknown, 100, vec![entry(1)]).await;
    assert!(matches!(refused, Err(Error::NotAllocated(_))));

    index
        .register(node(1), vec![on_node(1), on_node(2)], None)
        .await
        .unwrap();
    let old = index.allocate_pack(node(1)).await.unwrap();
    let moved = index.commit_pack(old, 100, vec![entry(1), entry(2)]).await;
    assert_eq!(moved.unwrap(), 2);
    assert_eq!(index.pending_on(&node(1)).await.unwrap(), []);

    let holds = vec![digest(1), digest(2)];
    let refused = index.retire_pack(old, holds.clone()).await;
    assert!(matches!(
        refused,
        Err(Error::StillReferenced { blobs: 2, .. })
    ));
    assert!(matches!(
        index.forget_pack(old).await,
        Err(Error::NotRetired(_))
    ));

    env.advance(5);
    let new = index.allocate_pack(node(1)).await.unwrap();
    let moved = index
        .relocate(old, new, 100, vec![entry(1), entry(2)])
        .await;
    assert_eq!(moved.unwrap(), 2);
    index.retire_pack(old, holds).await.unwrap();

    // The old pack's commit, sent again, moves nothing back.
    let moved = index.commit_pack(old, 100, vec![entry(1), entry(2)]).await;
    assert_eq!(moved.unwrap(), 0);
    assert!(matches!(
        index.peek(&digest(1)).await,
        Some(Blob::Cold { pack, .. }) if pack == new
    ));

    let packs = index.packs(env.now() + 1).await.unwrap();
    assert_eq!(packs.iter().map(|p| p.0).collect::<Vec<_>>(), [old, new]);
    assert_eq!(index.packs(env.now()).await.unwrap().len(), 1);
    index.forget_pack(old).await.unwrap();
    assert_eq!(index.pack(old).await.unwrap(), None);

    assert_eq!(index.drop_cold(old, vec![digest(1)]).await.unwrap(), 0);
    assert_eq!(index.drop_cold(new, vec![digest(1)]).await.unwrap(), 1);
    assert_eq!(index.peek(&digest(1)).await, None);
}

#[tokio::test]
async fn a_forgotten_node_takes_only_what_it_alone_had() {
    let env = Env::new().await;
    let index = &env.index;
    index.see_node(node(1), "one").await.unwrap();
    index
        .register(node(1), vec![on_node(1), on_node(2), inline(3)], None)
        .await
        .unwrap();
    // Node 2 has blob 2 as well, and said so last.
    index
        .register(node(2), vec![on_node(2)], None)
        .await
        .unwrap();
    assert_eq!(index.nodes().await.unwrap()[0].name, "one");

    assert_eq!(index.forget_node(node(1)).await.unwrap(), 1);
    assert_eq!(index.nodes().await.unwrap(), []);
    let blobs = [digest(1), digest(2), digest(3)];
    let missing = index.find_missing(&blobs, &everyone).await.unwrap();
    assert_eq!(missing, [digest(1)]);
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn concurrent_requests_all_take_effect() {
    let env = Env::new().await;
    let index = Arc::new(env.index);
    let tasks: Vec<_> = (0..200u8)
        .map(|n| {
            let index = index.clone();
            tokio::spawn(async move {
                let blobs = vec![on_node(n), inline(n / 2)];
                let needs = [n, n / 2];
                let node = node(n % 4);
                assert!(
                    index
                        .register(node, blobs, Some(action(n, &needs)))
                        .await
                        .unwrap()
                );
                // What it wrote, it can read.
                let found = index.action(&action_digest(n), &everyone).await;
                assert!(found.unwrap().is_some());
            })
        })
        .collect();
    for task in tasks {
        task.await.unwrap();
    }
    let blobs: Vec<_> = (0..200).map(digest).collect();
    let missing = index.find_missing(&blobs, &everyone).await.unwrap();
    assert_eq!(missing, []);
}

#[tokio::test]
async fn what_is_used_lives_on_and_the_rest_expires() {
    let env = Env::new().await;
    let index = &env.index;
    index
        .register(
            node(1),
            vec![on_node(1), inline(2), inline(3)],
            Some(action(1, &[1, 2])),
        )
        .await
        .unwrap();

    // Before half-life a use writes nothing, and after it one is enough.
    env.advance(RETENTION * 6 / 10);
    let found = index.action(&action_digest(1), &everyone).await;
    assert!(found.unwrap().is_some());
    env.advance(RETENTION * 6 / 10);
    assert_eq!(index.peek(&digest(3)).await, None);
    let found = index.action(&action_digest(1), &everyone).await;
    assert!(found.unwrap().is_some());

    env.advance(RETENTION);
    let blobs = [digest(1), digest(2)];
    assert_eq!(index.locate(&blobs).await.unwrap(), [None, None]);
    let found = index.action(&action_digest(1), &everyone).await;
    assert_eq!(found.unwrap(), None);
}

#[tokio::test]
async fn being_moved_is_not_being_used() {
    let env = Env::flushing(Some(std::time::Duration::from_millis(1))).await;
    let index = &env.index;
    let old = index.allocate_pack(node(1)).await.unwrap();
    index.commit_pack(old, 100, vec![entry(1)]).await.unwrap();
    env.advance(RETENTION * 9 / 10);
    let new = index.allocate_pack(node(1)).await.unwrap();
    let moved = index.relocate(old, new, 100, vec![entry(1)]).await;
    assert_eq!(moved.unwrap(), 1);
    env.advance(RETENTION * 2 / 10);
    // Else GC would keep everything it ever moved.
    assert_eq!(index.peek(&digest(1)).await, None);
}

#[tokio::test]
async fn notes_live_as_long_as_they_are_used() {
    let env = Env::new().await;
    let keys = [b"one", b"two"].map(|key| bytes::Bytes::from_static(key));
    let notes = keys.iter().map(|key| (key.clone(), key.clone())).collect();
    env.index.put_notes(notes).await.unwrap();
    env.advance(RETENTION * 6 / 10);
    let found = env.index.notes(&keys[..1]).await.unwrap();
    assert_eq!(found, [Some(keys[0].clone())]);
    env.advance(RETENTION * 6 / 10);
    let found = env.index.notes(&keys).await.unwrap();
    assert_eq!(found, [Some(keys[0].clone()), None]);
}

#[tokio::test]
async fn a_node_disowns_only_what_it_was_thought_to_have() {
    let env = Env::new().await;
    let blobs = vec![on_node(1), inline(2)];
    env.index.register(node(1), blobs, None).await.unwrap();
    env.index
        .register(node(2), vec![on_node(3)], None)
        .await
        .unwrap();
    let all = vec![digest(1), digest(2), digest(3)];
    assert_eq!(env.index.disown(node(1), all.clone()).await.unwrap(), 1);
    let missing = env.index.find_missing(&all, &everyone).await.unwrap();
    assert_eq!(missing, [digest(1)]);
}

#[tokio::test]
async fn a_closed_index_refuses_changes() {
    let env = Env::new().await;
    env.index.close().await.unwrap();
    env.index.close().await.unwrap();
    let refused = env.index.see_node(node(1), "late").await;
    assert!(matches!(refused, Err(Error::Closed)));
}

#[tokio::test]
async fn a_blob_is_found_by_its_hash() {
    let env = Env::new().await;
    let blobs = vec![on_node(1), inline(2)];
    env.index.register(node(1), blobs, None).await.unwrap();
    let names = [1, 2, 3].map(|n| (digest(n).function, digest(n).hash));
    let found = env.index.find(&names).await.unwrap();
    let expected = [
        Some((digest(1), Blob::Pending(node(1)))),
        Some((digest(2), Blob::Inline(data(2)))),
        None,
    ];
    assert_eq!(found, expected);
    // Being found is being used.
    env.advance(RETENTION * 6 / 10);
    env.index.find(&names[..1]).await.unwrap();
    env.advance(RETENTION * 6 / 10);
    let found = env.index.find(&names).await.unwrap();
    assert_eq!(found, [expected[0].clone(), None, None]);
}
