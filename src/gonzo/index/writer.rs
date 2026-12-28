// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The write loop: the one task that changes the index.

use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};

use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};
use slatedb::config::{PutOptions, ReadOptions, Ttl};
use slatedb::{WriteBatch, WriteHandle};
use slatedb_utils::DurableDb;
use tokio::sync::{mpsc, oneshot};

use crate::error::{Error, Result};
use crate::store::Clock;
use crate::view::{Op, Outcome, Row, View};

/// Requests that may wait for the loop; past this, callers wait to ask.
const QUEUE: usize = 4096;

/// Most records one turn reads, or a little more: what bounds a batch.
const TURN_READS: usize = 32 * 1024;

/// Reads under way at once. Most are answered from memory.
pub(crate) const READS: usize = 64;

/// A change that has been applied, though it may not be durable yet.
pub(crate) struct Applied {
    pub outcome: Outcome,
    /// The last write as of this change. Writes become durable in order.
    write: Option<WriteHandle>,
}

impl Applied {
    /// Wait until the change, and everything it was based on, is durable.
    pub async fn durable(self) -> Result<Outcome> {
        if let Some(write) = &self.write {
            write.await_durable().await?;
        }
        Ok(self.outcome)
    }
}

struct Request {
    op: Op,
    reply: oneshot::Sender<Result<Applied>>,
}

/// Where to send changes. The loop ends once this is closed, and what was
/// sent before that is done.
pub(crate) struct Writer(Mutex<Option<mpsc::Sender<Request>>>);

impl Writer {
    pub fn spawn(
        db: Arc<DurableDb>,
        clock: Clock,
        retention: i64,
    ) -> (Self, tokio::task::JoinHandle<()>) {
        let (requests, waiting) = mpsc::channel(QUEUE);
        let task = tokio::spawn(run(db, clock, retention, waiting));
        (Writer(Mutex::new(Some(requests))), task)
    }

    fn sender(&self) -> std::sync::MutexGuard<'_, Option<mpsc::Sender<Request>>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Take no more changes.
    pub fn close(&self) {
        self.sender().take();
    }

    /// Make a change, returning once it is applied.
    pub async fn submit(&self, op: Op) -> Result<Applied> {
        let (reply, answer) = oneshot::channel();
        let requests = self.sender().clone().ok_or(Error::Closed)?;
        requests
            .send(Request { op, reply })
            .await
            .map_err(|_| Error::Closed)?;
        answer.await.map_err(|_| Error::Closed)?
    }
}

/// The record at `key`, unless it has expired.
pub(crate) async fn read(
    db: &DurableDb,
    key: &[u8],
    options: &ReadOptions,
    now: i64,
) -> Result<Option<Row>> {
    // SlateDB drops an expired record only once compaction reaches it.
    Ok(db
        .db()
        .get_key_value_with_options(key, options)
        .await?
        .map(|kv| Row {
            value: kv.value,
            expires: kv.expire_ts,
        })
        .filter(|row| row.expires.is_none_or(|at| at > now)))
}

async fn run(
    db: Arc<DurableDb>,
    clock: Clock,
    retention: i64,
    mut waiting: mpsc::Receiver<Request>,
) {
    let mut last: Option<WriteHandle> = None;
    while let Some(first) = waiting.recv().await {
        let mut keys: HashSet<Bytes> = first.op.reads().into_iter().collect();
        let mut turn = vec![first];
        while keys.len() < TURN_READS && turn.len() < QUEUE {
            let Ok(request) = waiting.try_recv() else {
                break;
            };
            keys.extend(request.op.reads());
            turn.push(request);
        }

        let (ops, replies): (Vec<_>, Vec<_>) = turn.into_iter().map(|r| (r.op, r.reply)).unzip();
        // A reply nobody waits for any more is fine: the change is made.
        match take_turn(&db, clock(), retention, keys, ops, &mut last).await {
            Ok(outcomes) => {
                for (reply, outcome) in replies.into_iter().zip(outcomes) {
                    let write = last.clone();
                    let _ = reply.send(outcome.map(|outcome| Applied { outcome, write }));
                }
            }
            Err(e) => {
                tracing::error!("writing to the index failed: {e}");
                for reply in replies {
                    let _ = reply.send(Err(e.clone()));
                }
            }
        }
    }
}

/// Apply `ops`, and write what they changed as one batch. The outer error
/// is one that failed them all; each has its own outcome otherwise.
async fn take_turn(
    db: &DurableDb,
    now: i64,
    retention: i64,
    keys: HashSet<Bytes>,
    ops: Vec<Op>,
    last: &mut Option<WriteHandle>,
) -> Result<Vec<Result<Outcome>>> {
    let options = ReadOptions::default();
    let rows: HashMap<Bytes, Option<Row>> = futures::stream::iter(keys)
        .map(|key| async {
            let row = read(db, &key, &options, now).await?;
            Ok::<_, Error>((key, row))
        })
        .buffer_unordered(READS)
        .try_collect()
        .await?;

    let mut view = View::new(rows, now, retention);
    let outcomes = ops.into_iter().map(|op| view.apply(op)).collect();

    let mut batch = WriteBatch::new();
    for (key, row) in view.into_changes() {
        match row {
            Some(Row { value, expires }) => {
                let ttl = expires.map_or(Ttl::NoExpiry, Ttl::ExpireAtMillis);
                batch.put_bytes_with_options(key, value, &PutOptions { ttl });
            }
            None => batch.delete(key),
        }
    }
    if !batch.is_empty() {
        *last = Some(db.db().write(batch).await?);
    }
    Ok(outcomes)
}
