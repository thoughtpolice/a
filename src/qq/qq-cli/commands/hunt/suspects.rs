// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The revisions a hunt suspects, and who descends from whom among them.

use std::collections::HashMap;

use futures::TryStreamExt as _;
use jj_cli::cli_util::{RevisionArg, WorkspaceCommandHelper};
use jj_cli::command_error::{CommandError, internal_error, user_error};
use jj_cli::ui::Ui;
use jj_lib::backend::CommitId;
use jj_lib::commit::Commit;
use jj_lib::repo::Repo as _;
use noisy_search::Graph;

// -------------------------------------------------------------------------------------------------

/// The revisions under suspicion, as slots of the search: the bases first,
/// then the range, parents before children.
pub(crate) struct Suspects {
    /// The revisions the range grows from: parents of its revisions that are
    /// not in it themselves. Each takes a slot, for the hypothesis that the
    /// test broke before the range. The root commit is never one, as it has
    /// nothing to test.
    pub bases: Vec<Commit>,
    pub range: Vec<Commit>,
}

impl Suspects {
    pub fn slots(&self) -> usize {
        self.bases.len() + self.range.len()
    }

    pub fn commit(&self, slot: usize) -> &Commit {
        match slot.checked_sub(self.bases.len()) {
            None => &self.bases[slot],
            Some(index) => &self.range[index],
        }
    }

    pub fn is_base(&self, slot: usize) -> bool {
        slot < self.bases.len()
    }

    /// Position in the range, counted from 1; 0 for a base.
    pub fn position(&self, slot: usize) -> usize {
        (slot + 1).saturating_sub(self.bases.len())
    }

    /// "12/30", or "base".
    pub fn label(&self, slot: usize) -> String {
        if self.is_base(slot) {
            self.base_name(slot)
        } else {
            format!("{}/{}", self.position(slot), self.range.len())
        }
    }

    /// The same without the total, and with a name for the slot past the
    /// last revision.
    pub fn name(&self, slot: usize) -> String {
        if slot == self.slots() {
            "no-culprit".to_string()
        } else if self.is_base(slot) {
            self.base_name(slot)
        } else {
            self.position(slot).to_string()
        }
    }

    fn base_name(&self, slot: usize) -> String {
        if self.bases.len() == 1 {
            "base".to_string()
        } else {
            format!("base {}", slot + 1)
        }
    }
}

// -------------------------------------------------------------------------------------------------

/// Ancestry among the slots of the search. A revision has the bug if the
/// culprit is the revision itself or one of its ancestors, which is all the
/// search needs to know about the shape of the history.
pub(crate) struct History {
    /// One row of bits per slot: bit `a` of row `d` says that slot `a` is
    /// slot `d` or an ancestor of it.
    ancestors: Vec<Vec<u64>>,
}

impl Graph for History {
    type Node = usize;

    fn is_ancestor(&self, ancestor: &usize, descendant: &usize) -> bool {
        self.ancestors[*descendant][ancestor / 64] >> (ancestor % 64) & 1 == 1
    }
}

fn set_bit(row: &mut [u64], slot: usize) {
    row[slot / 64] |= 1 << (slot % 64);
}

// -------------------------------------------------------------------------------------------------

pub(crate) async fn resolve_suspects(
    ui: &Ui,
    workspace_command: &WorkspaceCommandHelper,
    revision_args: &[RevisionArg],
) -> Result<(Suspects, History), CommandError> {
    let expression = workspace_command.parse_union_revsets(ui, revision_args)?;

    let mut range: Vec<Commit> = expression
        .evaluate_to_commits()
        .await?
        .try_collect()
        .await?;

    // Reverse to get oldest-to-newest order (position 0 = oldest). The
    // revset lists every revision before its parents.
    range.reverse();

    if range.is_empty() {
        return Err(user_error("The revision range is empty"));
    }

    let repo = workspace_command.repo();
    let store = repo.store();
    let root_id = store.root_commit_id();
    if range.iter().any(|commit| commit.id() == root_id) {
        return Err(user_error(
            "The range includes the root commit, which cannot be tested",
        ));
    }

    // The bases, in the order the range runs into them.
    let in_range: HashMap<&CommitId, usize> = range
        .iter()
        .enumerate()
        .map(|(index, commit)| (commit.id(), index))
        .collect();
    let mut base_ids: Vec<&CommitId> = Vec::new();
    for commit in &range {
        for parent_id in commit.parent_ids() {
            if parent_id != root_id
                && !in_range.contains_key(parent_id)
                && !base_ids.contains(&parent_id)
            {
                base_ids.push(parent_id);
            }
        }
    }
    let mut bases = Vec::with_capacity(base_ids.len());
    for id in &base_ids {
        bases.push(store.get_commit_async(id).await?);
    }
    let base_slots: HashMap<&CommitId, usize> = base_ids
        .iter()
        .enumerate()
        .map(|(slot, id)| (*id, slot))
        .collect();

    let slots = bases.len() + range.len();
    let words = slots.div_ceil(64);
    let mut ancestors: Vec<Vec<u64>> = Vec::with_capacity(slots);

    // What a base descends from is a question for the index: the way there
    // runs outside the range. Mostly the answer is nothing, but two bases
    // can be related, and a range in several pieces can have a revision
    // that is older than one of them.
    let index = repo.index();
    for (slot, base) in base_ids.iter().enumerate() {
        let mut row = vec![0; words];
        set_bit(&mut row, slot);
        for (other, candidate) in base_ids.iter().enumerate() {
            if other != slot && index.is_ancestor(candidate, base).await? {
                set_bit(&mut row, other);
            }
        }
        for (index_in_range, candidate) in range.iter().enumerate() {
            if index.is_ancestor(candidate.id(), base).await? {
                set_bit(&mut row, bases.len() + index_in_range);
            }
        }
        ancestors.push(row);
    }

    // A revision in the range descends from itself, its parents, and
    // whatever they descend from. Every parent is either in the range, and
    // earlier in it, or a base, or the root.
    for (index_in_range, commit) in range.iter().enumerate() {
        let mut row = vec![0; words];
        set_bit(&mut row, bases.len() + index_in_range);
        for parent_id in commit.parent_ids() {
            let parent_slot = if let Some(&parent_index) = in_range.get(parent_id) {
                if parent_index >= index_in_range {
                    return Err(internal_error(
                        "The revisions in the range are not in topological order",
                    ));
                }
                bases.len() + parent_index
            } else if let Some(&slot) = base_slots.get(parent_id) {
                slot
            } else {
                continue;
            };
            for (word, parent_word) in row.iter_mut().zip(&ancestors[parent_slot]) {
                *word |= parent_word;
            }
        }
        ancestors.push(row);
    }

    Ok((Suspects { bases, range }, History { ancestors }))
}
