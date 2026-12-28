// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Where every blob is, and what every action produced.
//!
//! The index is one SlateDB database holding metadata alone. A blob's
//! bytes are in some node's hot store, or in a pack in the cold tier; only
//! blobs of at most [`INLINE_MAX`] bytes are kept here, in their records.
//!
//! # Records
//!
//! The first byte of a key says what it is of, and each kind has an LSM
//! tree of its own ([`slatedb_utils::segments`]):
//!
//! | Prefix | Key | Value |
//! | --- | --- | --- |
//! | `b` | digest function, hash | the blob's size and where it is: [`Blob`] |
//! | `a` | digest function, action hash | the result, and every blob it needs |
//! | `p` | pack ID, so ordered by time | [`PackState`] |
//! | `q` | node, digest function, hash | the size of a blob pending on that node |
//! | `n` | node ID | the node's name, and when it was last seen |
//! | `x` | whatever the caller chose | a note of the caller's |
//! | `m` | `format` | the layout version and the store's ID |
//!
//! Blobs, actions and notes expire a retention period after they were last
//! used. A use that finds a record past half of that rewrites it.
//!
//! # Writes
//!
//! One task makes every change. It takes all the
//! requests waiting, applies them in order to one batch, and writes that,
//! so a check and the change that relies on it cannot be separated by
//! another writer, and no transactions are needed. A request is answered
//! at one of two levels:
//!
//! - **applied**: visible to every later read of this process, but lost if
//!   it crashes in the next moment. Enough for all a client waits for.
//! - **durable**: on disk or in the bucket, with every change before it.
//!   Needed before a copy of a blob is dropped on the change's strength.
//!
//! # Rules
//!
//! The index keeps these, whatever its callers do:
//!
//! - an action's record is stored only if every blob it needs has one;
//! - an action is served only if every blob it needs can be read now:
//!   inline, cold, or pending on a node that is live;
//! - a record points only into committed packs, and a pack is retired only
//!   when no live record points into it.
//!
//! These are its callers':
//!
//! - commit a pack only once it is wholly in the cold tier;
//! - drop a node's dirty copy of a blob only once [`Index::commit_pack`]
//!   has returned, or [`Index::settled`] says the blob needs it no more;
//! - delete a pack from the cold tier only once [`Index::retire_pack`] has
//!   returned and any location read before that is no longer in use.

mod error;
mod record;
mod store;
mod view;
mod writer;

pub use error::{Error, Result};
pub use record::{Blob, INLINE_MAX, NodeId, PackState, StoreId};
pub use store::{Action, Clock, Index, Liveness, NodeRecord, Options};
pub use view::{Held, NewAction, NewBlob};

#[cfg(test)]
mod test_crash;
#[cfg(test)]
mod test_index;
#[cfg(test)]
mod test_model;
#[cfg(test)]
mod test_record;
#[cfg(test)]
mod test_support;
