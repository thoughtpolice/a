// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! How many operations a second the index does on this machine: actions
//! registered with their outputs, looked up again, and FindMissingBlobs
//! over blobs that are there.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant};

use anyhow::Result;
use blob_pack::{Digest, DigestFunction};
use bytes::Bytes;
use clap::Parser;
use index::{Held, Index, NewAction, NewBlob, NodeId, Options};
use loadgen::{Driver, Model, Plan, Recorder, Rng, Workload};
use slatedb_utils::Backend;

#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

#[derive(Parser)]
struct Args {
    /// An empty directory for the index.
    dir: PathBuf,
    #[arg(long, default_value_t = 64)]
    concurrency: usize,
    #[arg(long, default_value_t = 10)]
    seconds: u64,
    /// Outputs in the hot store per action, besides one inline.
    #[arg(long, default_value_t = 3)]
    outputs: u64,
}

const NODE: NodeId = NodeId([1; 32]);

struct Builds {
    index: Arc<Index>,
    outputs: u64,
    next: AtomicU64,
}

/// The `n`th digest of a kind: random as real ones are, without hashing.
fn digest(kind: u64, n: u64) -> Digest {
    let mut rng = Rng::new(kind << 56 | n);
    let mut hash = [0; 32];
    for word in hash.chunks_mut(8) {
        word.copy_from_slice(&rng.next_u64().to_le_bytes());
    }
    Digest::new(DigestFunction::SHA256, hash, 300)
}

impl Workload for Builds {
    type State = Rng;

    fn state(&self, worker: usize) -> Rng {
        Rng::new(worker as u64)
    }

    async fn step(&self, rng: &mut Rng, rec: &mut Recorder) {
        let n = self.next.fetch_add(1, Ordering::Relaxed);
        let mut needs: Vec<_> = (0..self.outputs)
            .map(|i| digest(1, n * self.outputs + i))
            .collect();
        let mut blobs: Vec<_> = needs
            .iter()
            .map(|&digest| NewBlob {
                digest,
                held: Held::OnNode,
            })
            .collect();
        let small = digest(2, n);
        needs.push(small);
        blobs.push(NewBlob {
            digest: small,
            held: Held::Inline(Bytes::from(vec![b'x'; 300])),
        });
        let action = NewAction {
            digest: digest(3, n),
            needs: needs.clone(),
            result: Bytes::from(vec![b'r'; 400]),
        };
        let started = Instant::now();
        let stored = self.index.register(NODE, blobs, Some(action)).await;
        rec.outcome("register", started, &stored, |_| 0, |e| e.to_string());

        let live = |_: &NodeId| true;
        let started = Instant::now();
        let missing = self.index.find_missing(&needs, &live).await;
        rec.outcome("find-missing", started, &missing, |_| 0, |e| e.to_string());
        rec.verify(missing.is_ok_and(|m| m.is_empty()), || {
            format!("the blobs of action {n} are missing")
        });

        // An action of long ago, or one that is not there yet.
        let old = rng.next_u64() % (n + 1);
        let started = Instant::now();
        let found = self.index.action(&digest(3, old), &live).await;
        rec.outcome("action", started, &found, |_| 0, |e| e.to_string());
    }
}

#[tokio::main]
async fn main() -> Result<()> {
    let args = Args::parse();
    let index = Index::create(&Backend::LocalFs(args.dir), Options::default()).await?;
    let index = Arc::new(index);
    let mut driver = Driver::new(
        Builds {
            index: index.clone(),
            outputs: args.outputs,
            next: AtomicU64::new(0),
        },
        1,
    );
    let model = Model::Closed {
        concurrency: args.concurrency,
        think: Duration::ZERO,
    };
    let plan = Plan {
        warmup: Duration::from_secs(1),
        duration: Duration::from_secs(args.seconds),
        ops: None,
        quiet: true,
    };
    let out = driver.run(&model, &plan, 0).await;
    loadgen::report("index", &out);
    drop(driver);
    index.close().await?;
    Ok(())
}
