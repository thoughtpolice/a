// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Indexes that tests can crash.

use std::path::Path;
use std::sync::Arc;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::Duration;

use blob_pack::{Codec, Digest, DigestFunction, Entry, Location, crc32c};
use bytes::Bytes;
use slatedb_utils::{Backend, OpenOptions, settings};

use crate::*;

pub const RETENTION: i64 = 1_000_000;

/// An index in a directory, with a clock of its own.
pub struct Env {
    dir: tempfile::TempDir,
    pub clock: Arc<AtomicI64>,
    flush: Option<Duration>,
    pub index: Index,
}

fn options(clock: &Arc<AtomicI64>, flush: Option<Duration>, backend: &Backend) -> Options {
    let mut settings = settings::tuned(backend);
    // Only what a test asks for reaches the disk.
    settings.flush_interval = flush;
    settings.garbage_collector_options = None;
    let clock = clock.clone();
    Options {
        retention: Duration::from_millis(RETENTION as u64),
        database: OpenOptions {
            settings: Some(settings),
            disable_compactor: true,
            block_cache_bytes: Some(1 << 20),
            meta_cache_bytes: Some(1 << 20),
            disk_reserve_bytes: Some(0),
            max_write_wait: Some(Duration::ZERO),
            ..Default::default()
        },
        clock: Arc::new(move || clock.load(Ordering::Relaxed)),
    }
}

fn copy_tree(from: &Path, to: &Path) {
    std::fs::create_dir_all(to).unwrap();
    for entry in std::fs::read_dir(from).unwrap() {
        let entry = entry.unwrap();
        let to = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &to);
        } else {
            std::fs::copy(entry.path(), to).unwrap();
        }
    }
}

impl Env {
    /// Nothing is made durable until [`Index::flush`] is called.
    pub async fn new() -> Self {
        Self::flushing(None).await
    }

    pub async fn flushing(flush: Option<Duration>) -> Self {
        let dir = tempfile::tempdir().unwrap();
        // SlateDB drops what has expired by the real clock, so this one
        // starts there and only runs ahead.
        let clock = Arc::new(AtomicI64::new(slatedb_utils::now_millis()));
        let backend = Backend::LocalFs(dir.path().to_path_buf());
        let index = Index::create(&backend, options(&clock, flush, &backend))
            .await
            .unwrap();
        Env {
            dir,
            clock,
            flush,
            index,
        }
    }

    pub fn backend(&self) -> Backend {
        Backend::LocalFs(self.dir.path().to_path_buf())
    }

    pub fn options(&self) -> Options {
        options(&self.clock, self.flush, &self.backend())
    }

    pub fn now(&self) -> i64 {
        self.clock.load(Ordering::Relaxed)
    }

    pub fn advance(&self, ms: i64) {
        self.clock.fetch_add(ms, Ordering::Relaxed);
    }

    /// Lose the process: what comes back is what the disk had just now.
    pub async fn crash(&mut self) {
        let dir = tempfile::tempdir().unwrap();
        copy_tree(self.dir.path(), dir.path());
        self.dir = dir;
        self.index = Index::open(&self.backend(), self.options()).await.unwrap();
    }
}

pub fn node(n: u8) -> NodeId {
    NodeId([n; 32])
}

pub fn data(n: u8) -> Bytes {
    Bytes::from(vec![n; 10 + usize::from(n)])
}

pub fn digest(n: u8) -> Digest {
    Digest::of(DigestFunction::SHA256, &data(n)).unwrap()
}

/// Digests that are not of blobs.
pub fn action_digest(n: u8) -> Digest {
    Digest::of(DigestFunction::SHA256, &[b'a', n]).unwrap()
}

/// An entry for blob `n`, as if a pack held it.
pub fn entry(n: u8) -> Entry {
    let data = data(n);
    Entry {
        digest: digest(n),
        location: Location {
            offset: 36 + 1000 * u64::from(n),
            stored_len: data.len() as u64,
            codec: Codec::Raw,
            crc32c: crc32c(&data),
        },
    }
}

pub fn on_node(n: u8) -> NewBlob {
    let held = Held::OnNode;
    NewBlob {
        digest: digest(n),
        held,
    }
}

pub fn inline(n: u8) -> NewBlob {
    let held = Held::Inline(data(n));
    NewBlob {
        digest: digest(n),
        held,
    }
}

pub fn action(n: u8, needs: &[u8]) -> NewAction {
    NewAction {
        digest: action_digest(n),
        needs: needs.iter().map(|&n| digest(n)).collect(),
        result: Bytes::from(vec![n; 3]),
    }
}

pub fn everyone(_: &NodeId) -> bool {
    true
}

pub fn nobody(_: &NodeId) -> bool {
    false
}
