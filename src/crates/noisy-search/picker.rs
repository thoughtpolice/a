// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Choosing where to probe next.

use crate::graph::{Graph, Row, masked_sum, row_from_mask, row_get};
use crate::hunt::Hunt;
use crate::noise::{Outcome, Rate};

/// How the next probe sites are chosen.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Picker {
    /// Greedily pick the probe maximizing expected information gain about
    /// the hypothesis, conditioning each pick in a batch on the possible
    /// outcomes of the previous ones (so batches stay diverse, and repeat
    /// probes emerge exactly when deflaking is the most informative move).
    /// Branch enumeration is capped at the `beam` highest-probability
    /// outcome branches. Correct under fully two-sided noise.
    InfoGain { beam: usize },
    /// The FACF paper's `NextRuns` (Algorithm 3): cut the posterior CDF, in
    /// suspect order, at `k` evenly spaced quantiles, preferring an untried
    /// predecessor. O(n) and paper-faithful, but only sound when
    /// `fail_when_broken` is `Fixed(1)` and suspects were supplied in
    /// topological order.
    Quantiles,
}

/// One outcome branch of the selection lookahead: a hypothetical extension
/// of the evidence, with the posterior it implies and the per-hypothesis
/// counts it added. Carrying counts -- not just probabilities -- keeps
/// `Beta` knobs honest while speculating: each hypothetical observation
/// shifts the per-hypothesis predictive rates exactly as a real one would.
struct Branch {
    weight: f64,
    post: Vec<f64>,
    fails_b: Vec<u32>,
    passes_b: Vec<u32>,
    fails_h: Vec<u32>,
    passes_h: Vec<u32>,
}

/// Posterior-weighted predictive rates and entropies for one branch; see
/// `Hunt::branch_tables`.
struct BranchTables {
    w_fail_broken: Vec<f64>,
    w_fail_healthy: Vec<f64>,
    e_broken: Vec<f64>,
    e_healthy: Vec<f64>,
    sum_w_fail_healthy: f64,
    sum_e_healthy: f64,
}

impl<G: Graph> Hunt<G> {
    // -- probe selection ----------------------------------------------------

    /// Choose up to `k` probe sites (repeats mean "run it again to deflake").
    /// `in_flight` lists probes already running but unreported; selection
    /// conditions on their possible outcomes so a pipelined executor is not
    /// handed redundant work. Empty means nothing informative is left to run
    /// (or the hunt is inconsistent / already concluded).
    pub fn next_probes(&self, k: usize, in_flight: &[G::Node]) -> Vec<G::Node> {
        let Some(post) = &self.posterior else {
            return Vec::new();
        };
        if k == 0 {
            return Vec::new();
        }
        let picks = match self.picker {
            Picker::InfoGain { beam } => self.pick_info_gain(post, k, in_flight, beam),
            Picker::Quantiles => self.pick_quantiles(post, k),
        };
        picks
            .into_iter()
            .map(|i| self.suspects[i].clone())
            .collect()
    }

    /// Per-branch model tables: the predictive FAIL probability of each
    /// hypothesis (at a node it considers broken resp. healthy) and its
    /// entropy, pre-weighted by the branch posterior. Scoring one candidate
    /// is then a handful of masked bitset sums: the expected gain of probing
    /// at row `R` is `H(p_fail)` minus the posterior-weighted conditional
    /// entropies, where `p_fail = Σ_{h in R} w_fail_broken[h] + Σ_{h not in
    /// R} w_fail_healthy[h]`.
    ///
    /// Under `Fixed` knobs the predictives are the knobs themselves and this
    /// is exactly the mutual-information selection of the two-sided FACF
    /// generalization. Under `Beta` knobs each hypothesis carries its own
    /// posterior-mean rates (`git bayesect`'s plug-in), so the lookahead
    /// learns as it speculates.
    fn branch_tables(&self, branch: &Branch) -> BranchTables {
        let count = self.suspects.len() + 1;
        let mut tables = BranchTables {
            w_fail_broken: Vec::with_capacity(count),
            w_fail_healthy: Vec::with_capacity(count),
            e_broken: Vec::with_capacity(count),
            e_healthy: Vec::with_capacity(count),
            sum_w_fail_healthy: 0.0,
            sum_e_healthy: 0.0,
        };
        for h in 0..count {
            let pb = self.broken.predictive(
                self.fails_b[h] + branch.fails_b[h],
                self.passes_b[h] + branch.passes_b[h],
            );
            let ph = self.healthy.predictive(
                self.fails_h[h] + branch.fails_h[h],
                self.passes_h[h] + branch.passes_h[h],
            );
            let w = branch.post[h];
            tables.w_fail_broken.push(w * pb);
            tables.w_fail_healthy.push(w * ph);
            tables.e_broken.push(w * entropy_bits(pb));
            tables.e_healthy.push(w * entropy_bits(ph));
        }
        tables.sum_w_fail_healthy = tables.w_fail_healthy.iter().sum();
        tables.sum_e_healthy = tables.e_healthy.iter().sum();
        tables
    }

    /// Expected information gain (in bits) of probing at `row`, within one
    /// branch.
    fn branch_gain(row: &Row, tables: &BranchTables) -> f64 {
        let p_fail = masked_sum(row, &tables.w_fail_broken)
            + (tables.sum_w_fail_healthy - masked_sum(row, &tables.w_fail_healthy));
        let conditional = masked_sum(row, &tables.e_broken)
            + (tables.sum_e_healthy - masked_sum(row, &tables.e_healthy));
        entropy_bits(p_fail) - conditional
    }

    /// Split every branch on the two possible outcomes of a probe at `row`,
    /// then keep the `beam` most probable branches (a deterministic
    /// alternative to sampling: exact enumeration is O(2^k) per batch
    /// without it).
    fn split_and_prune(&self, branches: Vec<Branch>, row: &Row, beam: usize) -> Vec<Branch> {
        let n = self.suspects.len();
        let mut out = Vec::with_capacity(branches.len() * 2);
        for branch in &branches {
            let tables = self.branch_tables(branch);
            let p_fail = masked_sum(row, &tables.w_fail_broken)
                + (tables.sum_w_fail_healthy - masked_sum(row, &tables.w_fail_healthy));
            for (outcome, p_outcome) in [(Outcome::Fail, p_fail), (Outcome::Pass, 1.0 - p_fail)] {
                if branch.weight * p_outcome <= 0.0 {
                    continue;
                }
                // Per-hypothesis posterior update: the FAIL weight is
                // already `post[h] * p_fail(h)`, so the PASS weight is the
                // complement.
                let mut post = vec![0.0; n + 1];
                let mut sum = 0.0;
                for h in 0..=n {
                    let w_fail = if h < n && row_get(row, h) {
                        tables.w_fail_broken[h]
                    } else {
                        tables.w_fail_healthy[h]
                    };
                    post[h] = match outcome {
                        Outcome::Fail => w_fail,
                        Outcome::Pass => branch.post[h] - w_fail,
                    };
                    sum += post[h];
                }
                if sum <= 0.0 {
                    continue;
                }
                for p in &mut post {
                    *p /= sum;
                }
                let mut next = Branch {
                    weight: branch.weight * p_outcome,
                    post,
                    fails_b: branch.fails_b.clone(),
                    passes_b: branch.passes_b.clone(),
                    fails_h: branch.fails_h.clone(),
                    passes_h: branch.passes_h.clone(),
                };
                for h in 0..n {
                    match (outcome, row_get(row, h)) {
                        (Outcome::Fail, true) => next.fails_b[h] += 1,
                        (Outcome::Pass, true) => next.passes_b[h] += 1,
                        (Outcome::Fail, false) => next.fails_h[h] += 1,
                        (Outcome::Pass, false) => next.passes_h[h] += 1,
                    }
                }
                match outcome {
                    Outcome::Fail => next.fails_h[n] += 1,
                    Outcome::Pass => next.passes_h[n] += 1,
                }
                out.push(next);
            }
        }
        out.sort_by(|a, b| b.weight.total_cmp(&a.weight));
        out.truncate(beam.max(1));
        let total: f64 = out.iter().map(|b| b.weight).sum();
        if total > 0.0 {
            for b in &mut out {
                b.weight /= total;
            }
        }
        out
    }

    /// The first testable suspect at or past the median of the culprit mass
    /// (the flake-aware generalization of "probe the middle").
    fn median_testable(&self, post: &[f64]) -> Option<usize> {
        let n = self.suspects.len();
        let culprit_mass: f64 = post[..n].iter().sum();
        if culprit_mass <= 0.0 {
            return None;
        }
        let mut cumulative = 0.0;
        let mut crossed = false;
        let mut last_testable = None;
        for c in 0..n {
            cumulative += post[c];
            if cumulative >= culprit_mass * 0.5 {
                crossed = true;
            }
            if !self.untestable[c] {
                last_testable = Some(c);
                if crossed {
                    return Some(c);
                }
            }
        }
        last_testable
    }

    fn pick_info_gain(
        &self,
        post: &[f64],
        k: usize,
        in_flight: &[G::Node],
        beam: usize,
    ) -> Vec<usize> {
        let n = self.suspects.len();
        let zeros = || vec![0u32; n + 1];
        let mut branches = vec![Branch {
            weight: 1.0,
            post: post.to_vec(),
            fails_b: zeros(),
            passes_b: zeros(),
            fails_h: zeros(),
            passes_h: zeros(),
        }];
        for node in in_flight {
            let row = match self.index.get(node) {
                Some(&i) => self.rows[i].clone(),
                None => match self.external_rows.get(node) {
                    Some(row) => row.clone(),
                    None => row_from_mask(&self.graph.ancestor_mask(node, &self.suspects)),
                },
            };
            branches = self.split_and_prune(branches, &row, beam);
        }
        let learning = matches!(self.healthy.rate, Rate::Beta { .. })
            || matches!(self.broken.rate, Rate::Beta { .. });
        let mut picks: Vec<usize> = Vec::new();
        while picks.len() < k {
            let tables: Vec<BranchTables> =
                branches.iter().map(|b| self.branch_tables(b)).collect();
            let mut best = usize::MAX;
            let mut best_gain = 1e-12;
            for c in 0..n {
                if self.untestable[c] {
                    continue;
                }
                let gain: f64 = branches
                    .iter()
                    .zip(&tables)
                    .map(|(b, t)| b.weight * Self::branch_gain(&self.rows[c], t))
                    .sum();
                if gain > best_gain {
                    best_gain = gain;
                    best = c;
                }
            }
            if best == usize::MAX {
                // With symmetric, still-unlearned Beta knobs the one-step
                // outcome distribution can be identical under every
                // hypothesis, making every gain exactly zero -- yet probing
                // is still worthwhile, because the observation starts the
                // per-side rate posteriors diverging. Bootstrap with one
                // median probe (git bayesect's tie-break); afterwards the
                // branch counts differ per side and gains turn positive.
                match (
                    learning && in_flight.is_empty() && picks.is_empty(),
                    self.median_testable(post),
                ) {
                    (true, Some(c)) => best = c,
                    _ => break,
                }
            }
            picks.push(best);
            branches = self.split_and_prune(branches, &self.rows[best], beam);
        }
        picks
    }

    /// FACF Algorithm 3: walk the posterior CDF in suspect order and pick
    /// the suspects crossing each of `k` evenly spaced quantile thresholds,
    /// preferring an untried predecessor that may still hold mass (the PASS
    /// right before a culprit is what ultimately confirms it, so go looking
    /// for it early). Repeats of one suspect are intentional deflaking.
    fn pick_quantiles(&self, post: &[f64], k: usize) -> Vec<usize> {
        let n = self.suspects.len();
        let mut cdf = Vec::with_capacity(n);
        let mut total = 0.0;
        for &p in &post[..n] {
            total += p;
            cdf.push(total);
        }
        let mut picks = Vec::new();
        let mut t = 1;
        for c in 0..n {
            while t <= k && cdf[c] >= t as f64 / (k + 1) as f64 {
                t += 1;
                let prefer_prev = c > 0
                    && !self.untestable[c - 1]
                    && self.runs_at[c - 1] == 0
                    && !picks.contains(&(c - 1))
                    && cdf[c - 1] > 0.0;
                let choice = if prefer_prev { c - 1 } else { c };
                if !self.untestable[choice] {
                    picks.push(choice);
                }
            }
            if t > k {
                break;
            }
        }
        picks
    }
}

/// Binary entropy in bits.
fn entropy_bits(p: f64) -> f64 {
    let term = |x: f64| if x <= 0.0 { 0.0 } else { -x * x.log2() };
    term(p) + term(1.0 - p)
}
