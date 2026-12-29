// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What a node keeps, whatever happens to it.

use std::collections::HashMap;
use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::Ordering::Relaxed;
use std::time::Duration;

use bytes::Bytes;
use futures::TryStreamExt as _;
use hegel::TestCase;
use hegel::generators as gs;

use protos::build::bazel::remote::execution::v2::{
    ActionResult, OutputDirectory, OutputFile, Tree,
};
use reapi_cas::{ContentDigest, Digest, DigestFn};
use reapi_exec::Blobs as _;
use reflink_cache::Held;
use storage::{AssetEntry, Store};

use crate::{Node, Options};

pub(crate) const MIB: usize = 1 << 20;
const F: DigestFn = DigestFn::Sha256;

/// `len` bytes that `seed` decides, half of them easy to compress.
pub(crate) fn blob(seed: u8, len: usize) -> Bytes {
    let mut x = u64::from(seed) + 1;
    (0..len)
        .map(|i| {
            x = x
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            if (i / 1000) % 2 == 0 {
                (x >> 56) as u8
            } else {
                seed
            }
        })
        .collect()
}

/// Options for a node whose packer runs only when told to.
pub(crate) fn quiet() -> Options {
    let mut options = Options::new(1 << 40);
    options.cool = Duration::from_secs(24 * 60 * 60);
    options.index.database.disk_reserve_bytes = Some(0);
    options
}

async fn open(dir: &Path) -> Arc<Node> {
    Node::open(dir, quiet()).await.unwrap()
}

async fn put(node: &Node, data: &Bytes) -> ContentDigest {
    let digest = ContentDigest::compute(F, data);
    node.cas_put_verified_blobs(vec![(digest, data.clone())])
        .await
        .unwrap();
    digest
}

async fn get(node: &Node, digest: &ContentDigest) -> Option<Bytes> {
    node.cas_get_blob(digest).await.unwrap()
}

async fn stream(node: &Arc<Node>, digest: &ContentDigest, offset: u64) -> Option<(u64, Vec<u8>)> {
    let (size, pieces) = node.clone().cas_read_blob(digest, offset).await.unwrap()?;
    let pieces: Vec<Bytes> = pieces.try_collect().await.unwrap();
    Some((size, pieces.concat()))
}

fn held(node: &Node, data: &Bytes) -> Option<Held> {
    node.hot.files.has(F, &F.digest(data))
}

/// Evict the blob, which must be clean.
async fn evict(node: &Node, data: &Bytes) {
    assert_eq!(held(node, data), Some(Held::Clean));
    assert!(node.hot.files.discard(F, &F.digest(data)).await.unwrap());
}

fn copy_tree(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap() {
        // A running database may delete a file meanwhile.
        let Ok(entry) = entry else { continue };
        let to = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &to);
        } else if let Err(e) = std::fs::copy(entry.path(), &to) {
            assert_eq!(e.kind(), std::io::ErrorKind::NotFound);
        }
    }
}

/// A node in a directory of its own, which can crash.
struct Env {
    dir: tempfile::TempDir,
    node: Arc<Node>,
}

impl Env {
    async fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let node = open(dir.path()).await;
        Env { dir, node }
    }

    async fn reopen(&mut self) {
        self.node.close().await.unwrap();
        self.node = open(self.dir.path()).await;
    }

    /// Go on from what is on disk now, as if the process had died.
    async fn crash(&mut self) {
        let dir = tempfile::tempdir().unwrap();
        copy_tree(self.dir.path(), dir.path());
        self.node.close().await.unwrap();
        self.node = open(dir.path()).await;
        self.dir = dir;
    }
}

const SIZES: [usize; 7] = [0, 1, 4096, 4097, MIB, MIB + 1, 20 * MIB + 3];

#[tokio::test]
async fn blobs_of_every_size_are_kept_in_every_place() {
    let mut env = Env::new().await;
    let blobs: Vec<_> = SIZES.iter().map(|len| blob(1, *len)).collect();
    for data in &blobs {
        let digest = put(&env.node, data).await;
        assert_eq!(get(&env.node, &digest).await.as_ref(), Some(data));
    }
    let check = async |node: &Arc<Node>| {
        for data in &blobs {
            let digest = ContentDigest::compute(F, data);
            let len = data.len() as u64;
            for offset in [0, len / 2, len, len + 1] {
                let rest = data.get(offset as usize..).unwrap_or_default();
                let (size, read) = stream(node, &digest, offset).await.unwrap();
                assert_eq!(size, len);
                assert!(read == rest, "{len} bytes from {offset}");
            }
        }
    };
    check(&env.node).await;
    env.node.hot.pack_all().await.unwrap();
    assert_eq!(env.node.hot.files.usage().dirty_files, 0);
    check(&env.node).await;
    for data in blobs.iter().filter(|data| data.len() > 4096) {
        evict(&env.node, data).await;
        let digest = ContentDigest::compute(F, data);
        assert_eq!(get(&env.node, &digest).await.as_ref(), Some(data));
    }
    check(&env.node).await;
    env.reopen().await;
    check(&env.node).await;
}

#[tokio::test]
async fn every_digest_function_can_be_packed() {
    let env = Env::new().await;
    for function in [DigestFn::Sha256, DigestFn::Blake3, DigestFn::Sha256Tree] {
        for len in [5000, 17 * MIB] {
            let data = blob(2, len);
            let digest = ContentDigest::compute(function, &data);
            env.node
                .cas_put_verified_blobs(vec![(digest, data.clone())])
                .await
                .unwrap();
            env.node.hot.pack_all().await.unwrap();
            let sized = function.digest(&data);
            assert!(env.node.hot.files.discard(function, &sized).await.unwrap());
            assert!(get(&env.node, &digest).await == Some(data));
        }
    }
}

#[tokio::test]
async fn a_blob_is_there_only_once_all_of_it_has_arrived() {
    let env = Env::new().await;
    for len in [10, 5000, 3 * MIB + 7] {
        let data = blob(3, len);
        let digest = ContentDigest::compute(F, &data);

        let mut cut = env.node.cas_writer(F);
        cut.write(&data[..len - 1]).await.unwrap();
        assert!(cut.finish(Some(&digest)).await.is_err());
        let mut dropped = env.node.cas_writer(F);
        dropped.write(&data).await.unwrap();
        drop(dropped);
        assert_eq!(get(&env.node, &digest).await, None);

        let mut whole = env.node.cas_writer(F);
        for piece in data.chunks(70_000) {
            whole.write(piece).await.unwrap();
        }
        let written = whole.finish(Some(&digest)).await.unwrap();
        assert_eq!(written, (digest, len));
        assert!(get(&env.node, &digest).await == Some(data));
    }
    let left = std::fs::read_dir(env.dir.path().join("incoming")).unwrap();
    assert_eq!(left.count(), 0);
}

#[tokio::test]
async fn only_what_is_new_is_stored() {
    let env = Env::new().await;
    let (a, b) = (blob(1, 100), blob(2, 9000));
    let blobs = [&a, &b, &a].map(|data| (ContentDigest::compute(F, data), data.clone()));
    let node = &env.node;
    assert_eq!(
        node.cas_put_verified_blobs(blobs.to_vec()).await.unwrap(),
        2
    );
    assert_eq!(
        node.cas_put_verified_blobs(blobs.to_vec()).await.unwrap(),
        0
    );
    node.hot.pack_all().await.unwrap();
    assert_eq!(
        node.cas_put_verified_blobs(blobs.to_vec()).await.unwrap(),
        0
    );
    assert_eq!(held(node, &b), Some(Held::Clean));
}

#[tokio::test]
async fn a_lost_index_costs_only_what_was_in_it() {
    let mut env = Env::new().await;
    let (dirty, clean) = (blob(1, 9000), blob(2, 9000));
    let clean_digest = put(&env.node, &clean).await;
    env.node.hot.pack_all().await.unwrap();
    let dirty_digest = put(&env.node, &dirty).await;
    env.node.close().await.unwrap();
    std::fs::remove_dir_all(env.dir.path().join("index")).unwrap();

    env.node = open(env.dir.path()).await;
    assert_eq!(get(&env.node, &dirty_digest).await, Some(dirty));
    // Nothing says which pack this is in; that a file is left is luck.
    assert_eq!(get(&env.node, &clean_digest).await, None);
    // So storing it again has to make that file the copy that counts.
    put(&env.node, &clean).await;
    assert_eq!(held(&env.node, &clean), Some(Held::Dirty));
    assert_eq!(get(&env.node, &clean_digest).await, Some(clean));
}

/// Change a byte in the middle of the only file under `dir`.
fn damage(dir: &Path) {
    let mut found = Vec::new();
    let mut dirs = vec![dir.to_path_buf()];
    while let Some(dir) = dirs.pop() {
        for entry in std::fs::read_dir(dir).unwrap() {
            let path = entry.unwrap().path();
            if path.is_dir() {
                dirs.push(path);
            } else {
                found.push(path);
            }
        }
    }
    let [path] = &found[..] else {
        panic!("{found:?}");
    };
    let mut data = std::fs::read(path).unwrap();
    let middle = data.len() / 2;
    data[middle] ^= 1;
    std::fs::remove_file(path).unwrap();
    std::fs::write(path, data).unwrap();
}

#[tokio::test]
async fn a_damaged_file_is_never_packed() {
    for len in [9000, 17 * MIB] {
        let env = Env::new().await;
        let data = blob(1, len);
        let digest = put(&env.node, &data).await;
        damage(&env.dir.path().join("files/dirty"));
        env.node.hot.pack_all().await.unwrap();
        assert_eq!(get(&env.node, &digest).await, None);
        put(&env.node, &data).await;
        env.node.hot.pack_all().await.unwrap();
        evict(&env.node, &data).await;
        assert!(get(&env.node, &digest).await == Some(data));
    }
}

#[tokio::test]
async fn a_damaged_pack_is_a_miss_and_not_a_wrong_blob() {
    for len in [9000, 17 * MIB] {
        let env = Env::new().await;
        let data = blob(1, len);
        let digest = put(&env.node, &data).await;
        env.node.hot.pack_all().await.unwrap();
        evict(&env.node, &data).await;
        damage(&env.dir.path().join("cold/packs"));
        assert_eq!(get(&env.node, &digest).await, None);
        assert_eq!(env.node.cas_blobs_fresh(&[digest]).await.unwrap(), [false]);
        put(&env.node, &data).await;
        assert!(get(&env.node, &digest).await == Some(data));
    }
}

#[tokio::test]
async fn an_action_is_found_while_all_it_made_is_there() {
    let env = Env::new().await;
    let node = &env.node;
    let (file, in_tree) = (blob(1, 9000), blob(2, 9000));
    let proto = |data: &Bytes| Some(F.digest(data).to_proto());
    let tree = Tree {
        root: Some(protos::build::bazel::remote::execution::v2::Directory {
            files: vec![protos::build::bazel::remote::execution::v2::FileNode {
                name: "in_tree".into(),
                digest: proto(&in_tree),
                ..Default::default()
            }],
            ..Default::default()
        }),
        ..Default::default()
    };
    let tree = Bytes::from(prost::Message::encode_to_vec(&tree));
    let result = ActionResult {
        output_files: vec![OutputFile {
            path: "file".into(),
            digest: proto(&file),
            ..Default::default()
        }],
        output_directories: vec![OutputDirectory {
            path: "dir".into(),
            tree_digest: proto(&tree),
            ..Default::default()
        }],
        stdout_digest: proto(&Bytes::new()),
        ..Default::default()
    };
    let action = ContentDigest::compute(F, b"an action");

    put(node, &file).await;
    put(node, &tree).await;
    assert!(!node.put_action_result(&action, &result).await.unwrap());
    assert_eq!(node.action_result(&action).await.unwrap(), None);
    put(node, &in_tree).await;
    assert!(node.put_action_result(&action, &result).await.unwrap());
    let encoded = Bytes::from(prost::Message::encode_to_vec(&result));
    assert_eq!(
        node.action_result(&action).await.unwrap(),
        Some(encoded.clone())
    );
    node.hot.pack_all().await.unwrap();
    evict(node, &in_tree).await;
    assert_eq!(node.action_result(&action).await.unwrap(), Some(encoded));

    damage(&env.dir.path().join("cold/packs"));
    let lost = [&file, &in_tree].map(|data| ContentDigest::compute(F, data));
    evict(node, &file).await;
    let reads = [get(node, &lost[0]).await, get(node, &lost[1]).await];
    assert!(reads.contains(&None));
    assert_eq!(node.action_result(&action).await.unwrap(), None);
}

#[tokio::test]
async fn git_blobs_and_assets_are_remembered() {
    let mut env = Env::new().await;
    let data = blob(1, 9000);
    let digest = ContentDigest::compute(F, &data);
    let id = [7; 20];
    let blobs = vec![(digest, data.clone(), Some(id))];
    assert_eq!(env.node.cas_put_git_blobs(blobs.clone()).await.unwrap(), 0);
    assert_eq!(env.node.cas_put_git_blobs(blobs).await.unwrap(), 1);
    let entry = AssetEntry {
        digest_hash: digest.hash,
        digest_size_bytes: 9000,
        created_at: 1,
        expires_at: 0,
        is_directory: false,
        qualifiers: vec![("a".into(), "b".into())],
    };
    env.node
        .asset_put(F, "https://x", &entry.qualifiers, &entry)
        .await
        .unwrap();
    env.reopen().await;
    let record = env.node.git_blob(F, &id).await.unwrap().unwrap();
    assert_eq!((record.digest, record.size), (digest, 9000));
    assert_eq!(
        env.node.git_blob(DigestFn::Blake3, &id).await.unwrap(),
        None
    );
    let found = env
        .node
        .asset_get(F, "https://x", &entry.qualifiers)
        .await
        .unwrap();
    assert_eq!(found.map(|e| e.digest_hash), Some(digest.hash));
    assert!(
        env.node
            .asset_get(F, "https://x", &[])
            .await
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn a_worker_moves_its_outputs_in_and_reads_its_inputs() {
    let env = Env::new().await;
    let scratch = tempfile::tempdir_in(env.dir.path()).unwrap();
    let data = blob(1, 9000);
    let digest = F.digest(&data);
    let output = scratch.path().join("output");
    std::fs::write(&output, &data).unwrap();
    assert_eq!(env.node.find_missing(F, &[digest]).await.unwrap(), [digest]);
    let blobs = vec![(digest, reapi_exec::Blob::File(output.clone()))];
    env.node.write_blobs(F, blobs).await.unwrap();
    assert!(!output.exists());
    assert_eq!(env.node.find_missing(F, &[digest]).await.unwrap(), []);

    let input = scratch.path().join("input");
    let absent = Digest::new([9; 32], 5);
    env.node
        .read_to_files(F, vec![(digest, input.clone())])
        .await
        .unwrap();
    assert_eq!(std::fs::read(input).unwrap(), data);
    let blobs = vec![(absent, scratch.path().join("absent"))];
    let error = env.node.read_to_files(F, blobs).await.unwrap_err();
    assert_eq!(reapi_exec::missing(&error), Some(&[absent][..]));
    let error = env.node.read_blobs(F, &[digest, absent]).await.unwrap_err();
    assert_eq!(reapi_exec::missing(&error), Some(&[absent][..]));
}

/// More is stored than may be dirty, or even kept, at once.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn uploads_outrun_the_hot_store() {
    let dir = tempfile::tempdir().unwrap();
    let mut options = quiet();
    options.hot_bytes = 16 * MIB as u64;
    let node = Node::open(dir.path(), options).await.unwrap();
    let blobs: Vec<_> = (0..64).map(|n| blob(n, MIB + usize::from(n))).collect();
    let puts = blobs.iter().map(|data| put(&node, data));
    let all = futures::future::join_all(puts);
    let digests = tokio::time::timeout(Duration::from_secs(60), all)
        .await
        .unwrap();
    for (digest, data) in digests.iter().zip(&blobs) {
        assert!(get(&node, digest).await.as_ref() == Some(data));
    }
    let usage = node.hot.files.usage();
    assert!(
        usage.clean_bytes + usage.dirty_bytes <= 20 * MIB as u64,
        "{usage:?}"
    );
    node.close().await.unwrap();
}

/// Many clients, or one that does not know its own mind, store the same
/// blobs at once: each is stored once, and is there when any call says so.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn blobs_stored_by_many_at_once_are_stored_once() {
    let env = Env::new().await;
    let blobs: Vec<_> = (0..40).map(|n| blob(n, 5000 + usize::from(n))).collect();
    let digests: Vec<_> = blobs.iter().map(|b| ContentDigest::compute(F, b)).collect();
    let batches = (0..32).map(|n| {
        // Each has most of them, in an order of its own.
        let mut batch: Vec<_> = digests.iter().copied().zip(blobs.iter().cloned()).collect();
        batch.rotate_left(n);
        batch.truncate(30);
        let node = env.node.clone();
        tokio::spawn(async move {
            let named: Vec<_> = batch.iter().map(|(digest, _)| *digest).collect();
            let new = node.cas_put_verified_blobs(batch).await.unwrap();
            assert!(
                node.cas_blobs_fresh(&named)
                    .await
                    .unwrap()
                    .iter()
                    .all(|f| *f)
            );
            new
        })
    });
    let new = futures::future::try_join_all(batches).await.unwrap();
    assert_eq!(new.iter().sum::<usize>(), blobs.len());
    assert!(env.node.hot.arriving.lock().unwrap().is_empty());
}

/// A call that is dropped, or fails, leaves its blobs to who waits.
#[tokio::test]
async fn a_blob_given_up_is_stored_by_who_waits() {
    let env = Env::new().await;
    let data = blob(1, 9000);
    let digest = F.digest(&data);
    let source = || crate::take::Source::Memory(data.clone());
    let (given_up, _) = env.node.hot.claim(F, &[(digest, source())]);
    let mut waits = std::pin::pin!(put(&env.node, &data));
    let early = tokio::time::timeout(Duration::from_millis(100), &mut waits).await;
    assert!(early.is_err(), "it waits for the claim");
    drop(given_up);
    let stored = waits.await;
    assert!(get(&env.node, &stored).await.as_ref() == Some(&data));
}

#[tokio::test]
async fn files_are_packed_once_they_have_cooled() {
    let dir = tempfile::tempdir().unwrap();
    let mut options = quiet();
    options.cool = Duration::from_millis(50);
    let node = Node::open(dir.path(), options).await.unwrap();
    let data = blob(1, 9000);
    put(&node, &data).await;
    let packed = async {
        while held(&node, &data) != Some(Held::Clean) {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    };
    tokio::time::timeout(Duration::from_secs(30), packed)
        .await
        .unwrap();
}

/// Whatever is done to a node, in any order: what it has is right, what it
/// says it has it has, and a file it was given outlives a crash.
#[hegel::test(test_cases = 60, database = None)]
fn a_node_keeps_what_it_was_given(tc: TestCase) {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let blobs: Vec<Bytes> = [10, 4096, 5000, 70_000, MIB + 9]
            .into_iter()
            .enumerate()
            .map(|(n, len)| blob(n as u8, len))
            .collect();
        let mut env = Env::new().await;
        // Whether each blob stored may be lost to a crash.
        let mut stored: HashMap<usize, bool> = HashMap::new();
        for _ in 0..tc.draw(gs::integers::<usize>().min_value(1).max_value(20)) {
            let n = tc.draw(gs::integers::<usize>().max_value(blobs.len() - 1));
            let digest = ContentDigest::compute(F, &blobs[n]);
            match tc.draw(gs::integers::<u8>().max_value(9)) {
                0..=3 => {
                    put(&env.node, &blobs[n]).await;
                    let small = blobs[n].len() <= index::INLINE_MAX;
                    stored.entry(n).or_insert(small);
                }
                4 => env.node.hot.pack_all().await.unwrap(),
                5 | 6 => {
                    if held(&env.node, &blobs[n]) == Some(Held::Clean) {
                        evict(&env.node, &blobs[n]).await;
                    }
                }
                7 => {
                    env.reopen().await;
                    stored.values_mut().for_each(|fragile| *fragile = false);
                }
                8 => {
                    env.crash().await;
                    stored.retain(|_, fragile| !*fragile);
                    // What was fragile may be there or not.
                    for (n, data) in blobs.iter().enumerate() {
                        let digest = ContentDigest::compute(F, data);
                        if get(&env.node, &digest).await.is_some() {
                            stored.entry(n).or_insert(true);
                        }
                    }
                }
                _ => {
                    let read = get(&env.node, &digest).await;
                    assert!(
                        read.as_ref() == stored.get(&n).map(|_| &blobs[n]),
                        "blob {n}"
                    );
                }
            }
            for (n, data) in blobs.iter().enumerate() {
                let digest = ContentDigest::compute(F, data);
                let fresh = env.node.cas_blobs_fresh(&[digest]).await.unwrap();
                assert_eq!(fresh, [stored.contains_key(&n)], "blob {n}");
            }
        }
        for (n, data) in blobs.iter().enumerate() {
            let read = get(&env.node, &ContentDigest::compute(F, data)).await;
            assert!(read.as_ref() == stored.get(&n).map(|_| data), "blob {n}");
        }
        env.node.close().await.unwrap();
    });
}

/// Another node, as far as this one can tell.
#[derive(Default)]
struct Other {
    gone: std::sync::atomic::AtomicBool,
    blobs: std::sync::Mutex<HashMap<Digest, Bytes>>,
    reads: std::sync::atomic::AtomicUsize,
}

const OTHER: index::NodeId = index::NodeId([7; 32]);

#[async_trait::async_trait]
impl crate::Peers for Other {
    fn is_live(&self, node: &index::NodeId) -> bool {
        *node == OTHER && !self.gone.load(Relaxed)
    }

    async fn read(
        &self,
        node: &index::NodeId,
        _: DigestFn,
        digest: &Digest,
        path: &Path,
    ) -> anyhow::Result<bool> {
        self.reads.fetch_add(1, Relaxed);
        anyhow::ensure!(self.is_live(node), "nobody answers");
        let blob = self.blobs.lock().unwrap().get(digest).cloned();
        if let Some(blob) = &blob {
            std::fs::write(path, blob)?;
        }
        Ok(blob.is_some())
    }
}

impl Other {
    /// Store `data` on this node, and say so in `node`'s index.
    async fn put(&self, node: &Node, data: &Bytes) -> ContentDigest {
        let digest = F.digest(data);
        self.blobs.lock().unwrap().insert(digest, data.clone());
        let blob = index::NewBlob {
            digest: crate::key(F, &digest),
            held: index::Held::OnNode,
        };
        let index = &node.local.index;
        index.register(OTHER, vec![blob], None).await.unwrap();
        digest.content(F)
    }
}

#[tokio::test]
async fn what_another_node_has_is_read_from_it_while_it_is_there() {
    let env = Env::new().await;
    let node = &env.node;
    let other = Arc::new(Other::default());
    let small = blob(1, 9000);
    let large = blob(2, 3 * MIB);
    let digests = [other.put(node, &small).await, other.put(node, &large).await];
    assert_eq!(node.cas_blobs_fresh(&digests).await.unwrap(), [false; 2]);
    node.set_peers(other.clone());
    assert_eq!(node.cas_blobs_fresh(&digests).await.unwrap(), [true; 2]);
    // Uploading it again stores nothing.
    let again = vec![(digests[0], small.clone())];
    assert_eq!(node.cas_put_verified_blobs(again).await.unwrap(), 0);

    for _ in 0..2 {
        assert_eq!(get(node, &digests[0]).await.as_ref(), Some(&small));
        let (_, read) = stream(node, &digests[1], 5).await.unwrap();
        assert!(read == large[5..]);
    }
    assert_eq!(other.reads.load(Relaxed), 2, "each once");
    assert_eq!(held(node, &small), Some(Held::Clean));

    // A copy here can be read, but may be evicted, so it promises nothing.
    other.gone.store(true, Relaxed);
    assert_eq!(node.cas_blobs_fresh(&digests).await.unwrap(), [false; 2]);
    // Uploaded again, it is this node's.
    put(node, &small).await;
    assert_eq!(held(node, &small), Some(Held::Dirty));
    assert_eq!(get(node, &digests[0]).await, Some(small));
}

#[tokio::test]
async fn a_blob_another_node_lost_is_a_miss() {
    let env = Env::new().await;
    let node = &env.node;
    let other = Arc::new(Other::default());
    node.set_peers(other.clone());
    let digest = other.put(node, &blob(1, 9000)).await;
    other.blobs.lock().unwrap().clear();
    assert_eq!(node.cas_blobs_fresh(&[digest]).await.unwrap(), [true]);
    assert_eq!(get(node, &digest).await, None);
    assert_eq!(node.cas_blobs_fresh(&[digest]).await.unwrap(), [false]);
}
