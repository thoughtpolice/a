// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Two machines, on this one.

use std::sync::atomic::{AtomicUsize, Ordering};

use bytes::Bytes;
use futures::StreamExt as _;
use storage::StoreError;

use super::*;

const F: DigestFn = DigestFn::Sha256;

/// Has some blobs, one of which is not what it says, and one of which it
/// fails to read to the end.
#[derive(Default)]
struct Shelf {
    blobs: Mutex<HashMap<Digest, Vec<Result<Bytes, ()>>>>,
    opened: AtomicUsize,
}

impl Shelf {
    fn put(&self, digest: Digest, pieces: Vec<Result<Bytes, ()>>) {
        self.blobs.lock().unwrap().insert(digest, pieces);
    }
}

#[async_trait]
impl Holder for Shelf {
    async fn open(&self, _: DigestFn, digest: &Digest) -> Result<Option<BlobStream>> {
        self.opened.fetch_add(1, Ordering::Relaxed);
        let blob = self.blobs.lock().unwrap().get(digest).cloned();
        Ok(blob.map(|pieces| {
            let pieces = pieces
                .into_iter()
                .map(|p| p.map_err(|()| StoreError::Internal("a bad disk".into())));
            futures::stream::iter(pieces).boxed()
        }))
    }
}

async fn endpoint() -> Endpoint {
    mesh::bind_hosts(
        &[mesh::PEERS],
        mesh::SecretKey::generate(),
        iroh_dial::Global::none(),
        &mesh::Transport::default(),
    )
    .await
    .unwrap()
}

struct Pair {
    shelf: Arc<Shelf>,
    holder: Endpoint,
    reader: Arc<Reader>,
    dir: tempfile::TempDir,
}

impl Pair {
    async fn new() -> Self {
        let (holder, reader) = (endpoint().await, endpoint().await);
        let key = JoinKey::generate();
        let shelf = Arc::new(Shelf::default());
        let streams = mesh::PEERS.serve(holder.clone(), vec![key.clone()]);
        tokio::spawn(serve(streams, shelf.clone()));
        Pair {
            shelf,
            holder,
            reader: Arc::new(Reader::new(reader, key)),
            dir: tempfile::tempdir().unwrap(),
        }
    }

    async fn read(&self, digest: &Digest, name: &str) -> Result<Option<Vec<u8>>> {
        let path = self.dir.path().join(name);
        let holder = iroh_utils::dialable_addr(&self.holder);
        if self.reader.read(&holder, F, digest, &path).await? {
            Ok(Some(std::fs::read(path)?))
        } else {
            assert!(!path.exists());
            Ok(None)
        }
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn blobs_of_every_size_arrive_whole() {
    let pair = Pair::new().await;
    let lens = [0, 1, 4097, PIECE, PIECE + 1, 5 * PIECE + 3];
    for (len, shrinks) in lens.into_iter().flat_map(|len| [(len, true), (len, false)]) {
        let data: Bytes = if shrinks {
            (0..len).map(|i| (i / 7) as u8).collect()
        } else {
            noise(len).into()
        };
        let digest = F.digest(&data);
        let pieces = data.chunks(300_000).map(|p| Ok(data.slice_ref(p)));
        pair.shelf.put(digest, pieces.collect());
        let name = format!("{len}-{shrinks}");
        let read = pair.read(&digest, &name).await.unwrap();
        assert!(read.as_deref() == Some(&data[..]), "{name}");
    }
}

/// Bytes that do not compress.
fn noise(len: usize) -> Vec<u8> {
    let blocks = (0..len.div_ceil(32)).flat_map(|n| F.digest(&n.to_le_bytes()).hash);
    blocks.take(len).collect()
}

#[test]
fn only_what_shrinks_is_compressed() {
    let text = b"the same few words, ".repeat(1000);
    assert!(shrink(text.clone()).unwrap().len() < text.len() / 20);
    let noise = noise(PIECE);
    assert!(shrink(noise.clone()).unwrap() == noise);
}

#[hegel::test(database = None)]
fn a_piece_arrives_as_it_was_or_not_at_all(tc: hegel::TestCase) {
    use hegel::generators as gs;

    let words = tc.draw(gs::vecs(gs::binary().max_size(40)).min_size(1).max_size(20));
    let times = tc.draw(gs::integers::<usize>().min_value(1).max_value(200));
    let piece = words.concat().repeat(times);
    let sent = shrink(piece.clone()).unwrap();
    assert!(sent.len() <= piece.len());
    assert_eq!(expand(sent.clone(), piece.len()).unwrap(), piece);

    // However it is damaged, it does not become larger than it should be.
    let mut damaged = sent;
    if !damaged.is_empty() {
        let at = tc.draw(gs::integers::<usize>().max_value(damaged.len() - 1));
        damaged[at] ^= tc.draw(gs::integers::<u8>().min_value(1));
        damaged.truncate(tc.draw(gs::integers::<usize>().max_value(damaged.len())));
    }
    if let Ok(got) = expand(damaged, piece.len()) {
        assert_eq!(got.len(), piece.len());
    }
}

#[tokio::test(flavor = "multi_thread")]
async fn a_blob_that_is_not_right_is_not_taken() {
    let pair = Pair::new().await;
    let data = Bytes::from_static(b"what was asked for");
    let digest = F.digest(&data);
    assert_eq!(pair.read(&digest, "missing").await.unwrap(), None);

    let other = Bytes::from_static(b"what is sent insted");
    pair.shelf.put(digest, vec![Ok(other.slice(1..))]);
    let e = pair.read(&digest, "other").await.unwrap_err();
    assert!(format!("{e:#}").contains("it sent"), "{e:#}");

    pair.shelf.put(digest, vec![Ok(data.slice(..5)), Err(())]);
    pair.read(&digest, "cut").await.unwrap_err();

    let short = Bytes::from_static(b"what was");
    pair.shelf.put(digest, vec![Ok(short)]);
    pair.read(&digest, "short").await.unwrap_err();

    // None of which costs the connection.
    pair.shelf.put(digest, vec![Ok(data.clone())]);
    let read = pair.read(&digest, "right").await.unwrap();
    assert_eq!(read.as_deref(), Some(&data[..]));
}

#[tokio::test(flavor = "multi_thread")]
async fn many_reads_share_a_connection_and_outlive_it() {
    let pair = Arc::new(Pair::new().await);
    let digests: Vec<Digest> = (0..2000u32)
        .map(|n| {
            let data = Bytes::from(n.to_le_bytes().repeat(2000));
            let digest = F.digest(&data);
            pair.shelf.put(digest, vec![Ok(data)]);
            digest
        })
        .collect();
    let all = futures::stream::iter(digests.iter().enumerate())
        .map(async |(n, digest)| pair.read(digest, &n.to_string()).await)
        .buffer_unordered(500)
        .try_collect::<Vec<_>>()
        .await
        .unwrap();
    assert!(all.iter().all(Option::is_some));
    let connection = |pair: &Pair| {
        let connections = pair.reader.connections.lock().unwrap();
        assert_eq!(connections.len(), 1);
        connections.values().next().unwrap().clone()
    };
    let slot = connection(&pair);
    let lost = slot.lock().await.clone().unwrap();
    lost.close(0u32.into(), b"");
    assert!(pair.read(&digests[0], "again").await.unwrap().is_some());
}

#[tokio::test]
async fn a_request_reads_back() {
    let digest = Digest::new([7; 32], 1 << 40);
    for function in [DigestFn::Sha256, DigestFn::Blake3, DigestFn::Sha256Tree] {
        let sent = request(function, &digest).unwrap();
        assert_eq!(parse(&sent).unwrap(), (function, digest));
    }
    assert!(parse(&[0xff; REQUEST]).is_err());
}
