// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Graphs.

use std::collections::HashMap;
use std::hash::Hash;

/// The version graph being searched. The only required notion is ancestry,
/// which must be reflexive: every node is its own ancestor. A culprit at `h`
/// breaks an observation at `k` iff `is_ancestor(h, k)`; the linear range
/// `0..n` is the special case `h <= k`.
///
/// Ancestry queries are assumed infallible: back the graph with precomputed
/// data rather than fallible I/O. The engine asks `O(n)` queries per distinct
/// probed node (or `O(n²)` total via the default `ancestor_mask`); back-ends
/// with cheap reachability sets should override the batch method.
pub trait Graph {
    /// Node identifiers; cheap to clone.
    type Node: Clone + Eq + Hash;

    /// Whether `ancestor` is an ancestor of (or equal to) `descendant`.
    fn is_ancestor(&self, ancestor: &Self::Node, descendant: &Self::Node) -> bool;

    /// For one probe site, which of `hypotheses` are its ancestors-or-equal.
    fn ancestor_mask(&self, probe: &Self::Node, hypotheses: &[Self::Node]) -> Vec<bool> {
        hypotheses
            .iter()
            .map(|h| self.is_ancestor(h, probe))
            .collect()
    }
}

/// The classic linear history `0, 1, 2, ...` where `a` precedes `b` iff
/// `a <= b`.
#[derive(Clone, Copy, Debug, Default)]
pub struct LinearGraph;

impl Graph for LinearGraph {
    type Node = usize;

    fn is_ancestor(&self, ancestor: &usize, descendant: &usize) -> bool {
        ancestor <= descendant
    }

    fn ancestor_mask(&self, probe: &usize, hypotheses: &[usize]) -> Vec<bool> {
        hypotheses.iter().map(|h| h <= probe).collect()
    }
}

/// A ready-made DAG backed by a parent adjacency map, for callers without a
/// native graph type. Ancestry is resolved by upward depth-first walks.
#[derive(Clone, Debug)]
pub struct AdjacencyDag<N: Clone + Eq + Hash> {
    parents: HashMap<N, Vec<N>>,
}

impl<N: Clone + Eq + Hash> AdjacencyDag<N> {
    pub fn new(parent_edges: impl IntoIterator<Item = (N, N)>) -> AdjacencyDag<N> {
        let mut parents: HashMap<N, Vec<N>> = HashMap::new();
        for (child, parent) in parent_edges {
            parents.entry(child).or_default().push(parent);
        }
        AdjacencyDag { parents }
    }
}

impl<N: Clone + Eq + Hash> Graph for AdjacencyDag<N> {
    type Node = N;

    fn is_ancestor(&self, ancestor: &N, descendant: &N) -> bool {
        if ancestor == descendant {
            return true;
        }
        let mut stack = vec![descendant];
        let mut seen: Vec<&N> = Vec::new();
        while let Some(node) = stack.pop() {
            for parent in self.parents.get(node).map_or(&[][..], Vec::as_slice) {
                if parent == ancestor {
                    return true;
                }
                if !seen.contains(&parent) {
                    seen.push(parent);
                    stack.push(parent);
                }
            }
        }
        false
    }
}

// Ancestor bitset rows: bit `h` of the row for probe `k` is set iff
// hypothesis `h` predicts a broken execution at `k`.

pub(crate) type Row = Vec<u64>;

pub(crate) fn row_from_mask(mask: &[bool]) -> Row {
    let mut row = vec![0u64; mask.len().div_ceil(64)];
    for (i, &m) in mask.iter().enumerate() {
        if m {
            row[i / 64] |= 1 << (i % 64);
        }
    }
    row
}

pub(crate) fn row_get(row: &[u64], i: usize) -> bool {
    row[i / 64] >> (i % 64) & 1 == 1
}

/// The hypotheses whose bits are set, in ascending order.
pub(crate) fn row_bits(row: &[u64]) -> impl Iterator<Item = usize> + '_ {
    row.iter().enumerate().flat_map(|(wi, &word)| {
        let mut w = word;
        std::iter::from_fn(move || {
            if w == 0 {
                return None;
            }
            let bit = w.trailing_zeros() as usize;
            w &= w - 1;
            Some(wi * 64 + bit)
        })
    })
}

/// Total probability mass of the hypotheses whose bits are set.
pub(crate) fn masked_sum(row: &[u64], probs: &[f64]) -> f64 {
    let mut sum = 0.0;
    for (wi, &word) in row.iter().enumerate() {
        let mut w = word;
        while w != 0 {
            sum += probs[wi * 64 + w.trailing_zeros() as usize];
            w &= w - 1;
        }
    }
    sum
}
