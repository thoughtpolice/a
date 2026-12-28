// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What a change does to the records, as a pure function of them.
//!
//! The write loop reads every record a turn's requests may touch into a
//! [`View`], applies the requests to it one after another, and writes out
//! what changed. Nothing here waits or does I/O.

use std::collections::{HashMap, HashSet};

use blob_pack::{Digest, Entry, PackId};
use bytes::Bytes;

use crate::error::{Error, Result};
use crate::record::{
    ActionRecord, Blob, BlobRecord, NodeId, PackState, action_key, blob_key, encode_node,
    encode_pending, node_key, pack_key, pending_key,
};

/// How a node has a blob it registers.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Held {
    /// The blob itself, of at most [`INLINE_MAX`](crate::INLINE_MAX)
    /// bytes, for the index to keep.
    Inline(Bytes),
    /// In the node's hot store.
    OnNode,
}

/// A blob a node has.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewBlob {
    pub digest: Digest,
    pub held: Held,
}

/// What an action produced.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct NewAction {
    pub digest: Digest,
    /// Every blob the result names, and every file in the trees it names.
    pub needs: Vec<Digest>,
    /// The encoded `ActionResult`.
    pub result: Bytes,
}

/// A change to the index.
#[derive(Clone, Debug)]
pub(crate) enum Op {
    Register {
        node: NodeId,
        blobs: Vec<NewBlob>,
        action: Option<NewAction>,
    },
    /// Rewrite those of these records past half their life.
    Touch {
        keys: Vec<Bytes>,
    },
    AllocatePack {
        pack: PackId,
        node: NodeId,
    },
    CommitPack {
        pack: PackId,
        bytes: u64,
        entries: Vec<Entry>,
    },
    /// Commit `to`, which holds copies of what is live in `from`.
    Relocate {
        from: PackId,
        to: PackId,
        bytes: u64,
        entries: Vec<Entry>,
    },
    /// `holds` is everything in the pack.
    RetirePack {
        pack: PackId,
        holds: Vec<Digest>,
    },
    ForgetPack {
        pack: PackId,
    },
    /// The pack's copies of these blobs are no good.
    DropCold {
        pack: PackId,
        digests: Vec<Digest>,
    },
    SeeNode {
        node: NodeId,
        name: String,
    },
    /// The node is gone, and these blobs with it.
    Unpend {
        node: NodeId,
        digests: Vec<Digest>,
    },
    ForgetNode {
        node: NodeId,
    },
    /// Keys and values, the keys with their prefix.
    PutNotes {
        notes: Vec<(Bytes, Bytes)>,
    },
}

/// What came of a change.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub(crate) struct Outcome {
    /// Whether [`Op::Register`] stored its action.
    pub action_stored: bool,
    /// How many blob records now point somewhere else.
    pub moved: usize,
}

impl Op {
    /// The keys of the records [`View::apply`] will look at.
    pub fn reads(&self) -> Vec<Bytes> {
        match self {
            Op::Register { blobs, action, .. } => blobs
                .iter()
                .map(|b| &b.digest)
                .chain(action.iter().flat_map(|a| &a.needs))
                .map(blob_key)
                .collect(),
            Op::Touch { keys } => keys.clone(),
            Op::AllocatePack { pack, .. } | Op::ForgetPack { pack } => vec![pack_key(*pack)],
            Op::CommitPack { pack, entries, .. } => entries
                .iter()
                .map(|e| blob_key(&e.digest))
                .chain([pack_key(*pack)])
                .collect(),
            Op::Relocate { to, entries, .. } => entries
                .iter()
                .map(|e| blob_key(&e.digest))
                .chain([pack_key(*to)])
                .collect(),
            Op::RetirePack { pack, holds } => holds
                .iter()
                .map(blob_key)
                .chain([pack_key(*pack)])
                .collect(),
            Op::DropCold { digests, .. } | Op::Unpend { digests, .. } => {
                digests.iter().map(blob_key).collect()
            }
            Op::SeeNode { .. } | Op::ForgetNode { .. } | Op::PutNotes { .. } => Vec::new(),
        }
    }
}

/// A record's value, and when it expires, in ms since the epoch.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct Row {
    pub value: Bytes,
    pub expires: Option<i64>,
}

impl Row {
    /// Whether less than half of `retention` is left.
    pub fn past_half_life(&self, now: i64, retention: i64) -> bool {
        self.expires
            .is_some_and(|at| at.saturating_sub(now) < retention / 2)
    }

    pub fn blob(&self) -> Option<BlobRecord> {
        let record = BlobRecord::decode(&self.value);
        if record.is_none() {
            // As good as missing: whoever needs the blob makes it again.
            tracing::error!("a blob's record does not decode");
        }
        record
    }
}

/// The records a turn looks at, as its changes so far leave them.
pub(crate) struct View {
    rows: HashMap<Bytes, Option<Row>>,
    changed: HashSet<Bytes>,
    now: i64,
    retention: i64,
}

impl View {
    /// `rows` has every key the turn's changes read, live records only.
    pub fn new(rows: HashMap<Bytes, Option<Row>>, now: i64, retention: i64) -> Self {
        View {
            rows,
            changed: HashSet::new(),
            now,
            retention,
        }
    }

    /// Every record that changed, as it should now be, or `None` to
    /// delete it.
    pub fn into_changes(mut self) -> impl Iterator<Item = (Bytes, Option<Row>)> {
        self.changed.into_iter().map(move |key| {
            let row = self.rows.remove(&key).flatten();
            (key, row)
        })
    }

    fn get(&self, key: &Bytes) -> Option<&Row> {
        self.rows
            .get(key)
            .expect("Op::reads names every key a change reads")
            .as_ref()
    }

    fn set(&mut self, key: Bytes, row: Option<Row>) {
        self.changed.insert(key.clone());
        self.rows.insert(key, row);
    }

    /// Write a record that never expires.
    fn keep(&mut self, key: Bytes, value: Bytes) {
        let expires = None;
        self.set(key, Some(Row { value, expires }));
    }

    /// Write a record that expires if it is not used.
    fn lease(&mut self, key: Bytes, value: Bytes) {
        let expires = Some(self.now.saturating_add(self.retention));
        self.set(key, Some(Row { value, expires }));
    }

    fn blob(&self, digest: &Digest) -> Option<BlobRecord> {
        self.get(&blob_key(digest))?
            .blob()
            .filter(|record| record.size == digest.size)
    }

    fn touch(&mut self, key: Bytes) {
        if let Some(row) = self.get(&key)
            && row.past_half_life(self.now, self.retention)
        {
            let value = row.value.clone();
            self.lease(key, value);
        }
    }

    fn pack(&self, pack: PackId) -> Option<PackState> {
        PackState::decode(&self.get(&pack_key(pack))?.value)
    }

    /// Point a blob's record somewhere, for a full retention period.
    fn place(&mut self, digest: &Digest, was: Option<&Blob>, blob: Blob) {
        if let Some(Blob::Pending(node)) = was {
            self.set(pending_key(node, digest), None);
        }
        if let Blob::Pending(node) = &blob {
            self.keep(pending_key(node, digest), encode_pending(digest));
        }
        let size = digest.size;
        self.lease(blob_key(digest), BlobRecord { size, blob }.encode());
    }

    /// Make a change, or refuse it and change nothing.
    pub fn apply(&mut self, op: Op) -> Result<Outcome> {
        let mut outcome = Outcome::default();
        match op {
            Op::Register {
                node,
                blobs,
                action,
            } => {
                for NewBlob { digest, held } in blobs {
                    let was = self.blob(&digest).map(|record| record.blob);
                    match (&was, held) {
                        // These need nobody's copy.
                        (Some(Blob::Inline(_) | Blob::Cold { .. }), _) => {
                            self.touch(blob_key(&digest));
                        }
                        (_, Held::Inline(data)) => {
                            self.place(&digest, was.as_ref(), Blob::Inline(data));
                        }
                        // Of several nodes with a copy, the last to say so
                        // is the likeliest to be there still.
                        (_, Held::OnNode) => {
                            self.place(&digest, was.as_ref(), Blob::Pending(node));
                        }
                    }
                }
                if let Some(action) = action
                    && action.needs.iter().all(|need| self.blob(need).is_some())
                {
                    let record = ActionRecord {
                        node,
                        at: self.now,
                        needs: action.needs,
                        result: action.result,
                    };
                    self.lease(action_key(&action.digest), record.encode());
                    outcome.action_stored = true;
                }
            }

            Op::Touch { keys } => keys.into_iter().for_each(|key| self.touch(key)),

            Op::AllocatePack { pack, node } => {
                if self.pack(pack).is_some() {
                    return Err(Error::Invalid(format!("pack {pack} is allocated already")));
                }
                let at = self.now;
                self.keep(pack_key(pack), PackState::Allocated { node, at }.encode());
            }

            Op::CommitPack {
                pack,
                bytes,
                entries,
            } => {
                if !self.commit(pack, bytes, &entries)? {
                    return Ok(outcome);
                }
                for Entry { digest, location } in entries {
                    let was = self.blob(&digest).map(|record| record.blob);
                    if let Some(Blob::Inline(_) | Blob::Cold { .. }) = was {
                        continue;
                    }
                    // Whichever node it was pending on, it is here now. A
                    // blob with no record expired, or its node was given
                    // up on, while it was packed; it may as well be found.
                    self.place(&digest, was.as_ref(), Blob::Cold { pack, location });
                    outcome.moved += 1;
                }
            }

            Op::Relocate {
                from,
                to,
                bytes,
                entries,
            } => {
                if !self.commit(to, bytes, &entries)? {
                    return Ok(outcome);
                }
                for Entry { digest, location } in entries {
                    let Some(record) = self.blob(&digest) else {
                        continue;
                    };
                    if !matches!(record.blob, Blob::Cold { pack, .. } if pack == from) {
                        continue;
                    }
                    // Being moved is not being used: it expires when it
                    // would have.
                    let key = blob_key(&digest);
                    let expires = self.get(&key).and_then(|row| row.expires);
                    let blob = Blob::Cold { pack: to, location };
                    let size = digest.size;
                    let value = BlobRecord { size, blob }.encode();
                    self.set(key, Some(Row { value, expires }));
                    outcome.moved += 1;
                }
            }

            Op::RetirePack { pack, holds } => {
                match self.pack(pack) {
                    None => return Err(Error::NotAllocated(pack)),
                    Some(PackState::Retired { .. }) => return Ok(outcome),
                    Some(PackState::Allocated { .. } | PackState::Committed { .. }) => {}
                }
                let blobs = holds
                    .iter()
                    .filter_map(|digest| self.blob(digest))
                    .filter(|r| matches!(r.blob, Blob::Cold { pack: p, .. } if p == pack))
                    .count();
                if blobs > 0 {
                    return Err(Error::StillReferenced { pack, blobs });
                }
                let at = self.now;
                self.keep(pack_key(pack), PackState::Retired { at }.encode());
            }

            Op::ForgetPack { pack } => match self.pack(pack) {
                None => {}
                Some(PackState::Retired { .. }) => self.set(pack_key(pack), None),
                Some(_) => return Err(Error::NotRetired(pack)),
            },

            Op::DropCold { pack, digests } => {
                for digest in digests {
                    if matches!(
                        self.blob(&digest),
                        Some(BlobRecord { blob: Blob::Cold { pack: p, .. }, .. }) if p == pack
                    ) {
                        self.set(blob_key(&digest), None);
                        outcome.moved += 1;
                    }
                }
            }

            Op::SeeNode { node, name } => {
                self.keep(node_key(&node), encode_node(&name, self.now));
            }

            Op::Unpend { node, digests } => {
                for digest in digests {
                    if self.blob(&digest).map(|r| r.blob) == Some(Blob::Pending(node)) {
                        self.set(blob_key(&digest), None);
                        outcome.moved += 1;
                    }
                    self.set(pending_key(&node, &digest), None);
                }
            }

            Op::ForgetNode { node } => self.set(node_key(&node), None),

            Op::PutNotes { notes } => {
                for (key, value) in notes {
                    self.lease(key, value);
                }
            }
        }
        Ok(outcome)
    }

    /// Mark an allocated pack committed. False if it was already: a commit
    /// whose answer was lost, sent again. Its blobs may have moved on to
    /// other packs since, and must not be moved back.
    fn commit(&mut self, pack: PackId, bytes: u64, entries: &[Entry]) -> Result<bool> {
        match self.pack(pack) {
            None => Err(Error::NotAllocated(pack)),
            Some(PackState::Committed { .. } | PackState::Retired { .. }) => Ok(false),
            Some(PackState::Allocated { .. }) => {
                let entries = u32::try_from(entries.len())
                    .map_err(|_| Error::Invalid(format!("pack {pack} has too many entries")))?;
                self.keep(
                    pack_key(pack),
                    PackState::Committed { bytes, entries }.encode(),
                );
                Ok(true)
            }
        }
    }
}
