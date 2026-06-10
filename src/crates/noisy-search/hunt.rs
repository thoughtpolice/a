// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Hypotheses, evidence, verdicts, and the hunt itself.

use std::collections::HashMap;

use crate::beta;
use crate::graph::{Graph, LinearGraph, Row, row_bits, row_from_mask, row_get};
use crate::noise::{Noise, Outcome, Rate, SideModel};
use crate::picker::Picker;

/// One entry in the hypothesis space.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub enum Hypothesis<N> {
    /// This node introduced the behavior change.
    Culprit(N),
    /// No node in the search range did; the triggering observation was noise.
    NoCulprit,
}

/// The replayable evidence log. Feed a saved log back through
/// [`Hunt::replay`] to reconstruct a hunt; this is the entire persistence
/// story.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Event<N> {
    Observed { node: N, outcome: Outcome },
    MarkedUntestable { node: N },
}

/// A hunt's verdict.
#[derive(Clone, Debug, PartialEq)]
pub enum Conclusion<N> {
    /// This node is the culprit, with the posterior probability backing it.
    Culprit { node: N, confidence: f64 },
    /// The behavior never changed in this range: the trigger was noise.
    NoCulprit { confidence: f64 },
    /// One of these hypotheses holds, with `confidence` between them, and no
    /// probe can say which: they predict the same outcome at every suspect
    /// that is still testable. This is what a culprit next to untestable
    /// nodes comes to (`git bisect`'s "the first bad commit could be any
    /// of"). `candidates` lists each one with its own probability, in
    /// suspect order, "no culprit" last.
    Ambiguous {
        candidates: Vec<(Hypothesis<N>, f64)>,
        confidence: f64,
    },
    /// The evidence is *impossible* under the stated noise model (e.g. a PASS
    /// below a FAIL with deterministic rates). The model is wrong, not the
    /// search: rerun with relaxed or `Beta` rates over the same event log.
    Inconsistent,
}

/// Why [`Hunt::run`] stopped.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StopReason {
    /// Some hypothesis reached the confidence threshold, or a group of
    /// them that no probe can split did ([`Conclusion::Ambiguous`]).
    ThresholdReached,
    /// The execution budget ran out first.
    BudgetExhausted,
    /// No probe could provide further information, short of the
    /// threshold; see [`Hunt::credible_set`] for what is left.
    ProbesExhausted,
    /// Evidence became impossible under the noise model.
    Inconsistent,
}

/// How the executions so far split under one hypothesis: on the versions it
/// considers broken, and on the ones it considers healthy. Under the
/// hypothesis that turns out right, these are the observed rates of the test,
/// with no prior mixed in.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Tally {
    pub broken_fails: usize,
    pub broken_passes: usize,
    pub healthy_fails: usize,
    pub healthy_passes: usize,
}

/// What a finished [`Hunt::run`] reports. `verdict` carries the current best
/// hypothesis even when `reason` is not `ThresholdReached`; check `reason`
/// before trusting it blindly.
#[derive(Clone, Debug)]
pub struct Report<N> {
    pub verdict: Conclusion<N>,
    pub reason: StopReason,
    pub executions: usize,
    pub rounds: usize,
}

/// A Bayesian culprit hunt over a fixed set of suspect nodes.
///
/// Construct with [`Hunt::new`] (or [`Hunt::linear`]), optionally adjust
/// priors and configuration, then alternate [`Hunt::next_probes`] /
/// [`Hunt::record`] until [`Hunt::conclusion`] returns `Some` -- or let
/// [`Hunt::run`] do the looping.
pub struct Hunt<G: Graph> {
    pub(crate) graph: G,
    pub(crate) suspects: Vec<G::Node>,
    pub(crate) index: HashMap<G::Node, usize>,
    pub(crate) rows: Vec<Row>,
    pub(crate) external_rows: HashMap<G::Node, Row>,
    /// Log prior weights over `n + 1` hypotheses; entry `n` is "no culprit".
    pub(crate) prior_ln: Vec<f64>,
    pub(crate) healthy: SideModel,
    pub(crate) broken: SideModel,
    pub(crate) threshold: f64,
    /// See [`Hunt::set_min_change`]; 0 when off.
    pub(crate) min_change: f64,
    pub(crate) picker: Picker,
    pub(crate) events: Vec<Event<G::Node>>,
    /// Evidence tallies per hypothesis: how many FAILs/PASSes landed on
    /// nodes that hypothesis considers broken resp. healthy. Entry `n` (no
    /// culprit) considers every node healthy, so its broken side stays zero.
    pub(crate) fails_b: Vec<u32>,
    pub(crate) passes_b: Vec<u32>,
    pub(crate) fails_h: Vec<u32>,
    pub(crate) passes_h: Vec<u32>,
    pub(crate) runs_at: Vec<u32>,
    pub(crate) untestable: Vec<bool>,
    /// Per hypothesis, a fingerprint of the set of testable suspects that
    /// would see it broken. Hypotheses with equal fingerprints predict the
    /// same outcome wherever a picker can still probe, so nothing separates
    /// them any more. `None` until a suspect is marked untestable: with
    /// every suspect testable, each hypothesis has a probe that tells it
    /// from any other (its own node), and there is nothing to compute.
    pub(crate) fingerprints: Option<Vec<u128>>,
    pub(crate) executions: usize,
    /// Current posterior over `n + 1` hypotheses; `None` once the evidence
    /// has zero probability under the model (the `Inconsistent` state).
    pub(crate) posterior: Option<Vec<f64>>,
}

impl Hunt<LinearGraph> {
    /// A hunt over the linear range `0..n`, in the style of `git bisect`:
    /// node 0 is the oldest suspect, `n - 1` the newest.
    pub fn linear(n: usize, noise: Noise) -> Hunt<LinearGraph> {
        Hunt::new(LinearGraph, 0..n, noise)
    }
}

impl<G: Graph> Hunt<G> {
    /// Start a hunt over `suspects` (every node is initially an equally
    /// likely culprit, and "no culprit" gets one suspect's worth of prior).
    /// For [`Picker::Quantiles`] the suspect order must be topological;
    /// [`Picker::InfoGain`] does not care.
    pub fn new(graph: G, suspects: impl IntoIterator<Item = G::Node>, noise: Noise) -> Hunt<G> {
        noise.validate();
        let suspects: Vec<G::Node> = suspects.into_iter().collect();
        let n = suspects.len();
        assert!(n > 0, "need at least one suspect");
        let mut index = HashMap::with_capacity(n);
        for (i, s) in suspects.iter().enumerate() {
            assert!(index.insert(s.clone(), i).is_none(), "duplicate suspect");
        }
        let rows: Vec<Row> = suspects
            .iter()
            .map(|s| {
                let row = row_from_mask(&graph.ancestor_mask(s, &suspects));
                debug_assert!(row_get(&row, index[s]), "is_ancestor must be reflexive");
                row
            })
            .collect();
        let mut hunt = Hunt {
            graph,
            suspects,
            index,
            rows,
            external_rows: HashMap::new(),
            prior_ln: vec![0.0; n + 1],
            healthy: SideModel::new(noise.fail_when_healthy),
            broken: SideModel::new(noise.fail_when_broken),
            threshold: 0.99,
            min_change: 0.0,
            picker: Picker::InfoGain { beam: 64 },
            events: Vec::new(),
            fails_b: vec![0; n + 1],
            passes_b: vec![0; n + 1],
            fails_h: vec![0; n + 1],
            passes_h: vec![0; n + 1],
            runs_at: vec![0; n],
            untestable: vec![false; n],
            fingerprints: None,
            executions: 0,
            posterior: None,
        };
        hunt.refresh();
        hunt
    }

    // -- configuration ------------------------------------------------------

    /// Stop once some hypothesis exceeds this posterior probability
    /// (default 0.99).
    pub fn set_threshold(&mut self, threshold: f64) {
        assert!(
            threshold > 0.0 && threshold <= 1.0,
            "threshold must be in (0, 1]"
        );
        self.threshold = threshold;
    }

    /// Let a search with a rate to learn end when there is nothing to find
    /// (default 0.0, which is off).
    ///
    /// With a `Beta` rate on the broken side, "no culprit" alone never
    /// clears the threshold: a culprit that barely changes how often the
    /// test fails explains the same executions, and there is one such
    /// hypothesis per suspect. With a `min_change` above 0 the search also
    /// concludes [`Conclusion::NoCulprit`] once it is `threshold` sure that
    /// there is no culprit, or only one whose two rates are less than
    /// `min_change` apart ([`Hunt::unchanged_probability`]). The confidence
    /// it reports is that probability.
    ///
    /// The cost of that verdict grows as `min_change` shrinks and as the
    /// test gets noisier, since a smaller difference between two rates takes
    /// more executions to rule out. A culprit that changes the failure rate
    /// by less than `min_change` can be missed. One that changes it by more
    /// is found as before: in simulated hunts over 500 versions with a
    /// `min_change` of 0.2, the share of right answers and the executions
    /// they took were the same as without it.
    ///
    /// Has no effect when both rates are `Fixed`.
    pub fn set_min_change(&mut self, min_change: f64) {
        assert!(
            (0.0..1.0).contains(&min_change),
            "min_change must be in [0, 1)"
        );
        self.min_change = min_change;
    }

    /// Choose the probe-selection strategy (default `InfoGain { beam: 64 }`).
    pub fn set_picker(&mut self, picker: Picker) {
        if let Picker::InfoGain { beam } = picker {
            assert!(beam >= 1, "beam must be at least 1");
        }
        self.picker = picker;
    }

    /// Set one suspect's unnormalized prior weight (default 1.0). Weight 0
    /// exonerates the node entirely -- it is no longer a hypothesis, though
    /// probing it can still be informative about its neighbors.
    pub fn set_prior_weight(&mut self, node: &G::Node, weight: f64) {
        assert!(
            weight >= 0.0 && weight.is_finite(),
            "prior weight must be finite and non-negative"
        );
        let i = *self
            .index
            .get(node)
            .expect("prior weight for a non-suspect node");
        self.prior_ln[i] = weight.ln();
        self.refresh();
    }

    /// Set the unnormalized prior weight of the "no culprit" hypothesis
    /// (default 1.0, one suspect's worth, as in FACF). Weight 0 asserts that
    /// a culprit definitely exists in the range, as `git bisect` and
    /// `git bayesect` assume.
    ///
    /// The default makes "no culprit" less likely the longer the range is.
    /// Where failures that are pure flakes are common, a weight of
    /// `n * p / (1 - p)` gives it the prior probability `p` whatever the
    /// number `n` of suspects. A larger weight costs about one execution
    /// when there is a culprit, and keeps a few flakes at the newest
    /// version from being taken for one.
    pub fn set_no_culprit_weight(&mut self, weight: f64) {
        assert!(
            weight >= 0.0 && weight.is_finite(),
            "prior weight must be finite and non-negative"
        );
        let n = self.suspects.len();
        self.prior_ln[n] = weight.ln();
        self.refresh();
    }

    // -- evidence -----------------------------------------------------------

    /// Record one observed execution. The node need not be a suspect: an
    /// observation anywhere with known ancestry is valid evidence (e.g. a
    /// FAIL at a descendant of the whole range bears on every hypothesis).
    /// Never fails; impossible evidence surfaces as
    /// [`Conclusion::Inconsistent`].
    pub fn record(&mut self, node: G::Node, outcome: Outcome) {
        self.ensure_row(&node);
        self.events.push(Event::Observed {
            node: node.clone(),
            outcome,
        });
        self.apply_observation(&node, outcome);
        self.refresh();
    }

    /// Mark a suspect as impossible to test (build broken, artifacts gone).
    /// It stays a hypothesis -- unlike a zero prior weight -- but pickers
    /// stop proposing it; if the culprit hides in an untestable region, the
    /// hunt ends with [`Conclusion::Ambiguous`] naming the region.
    pub fn mark_untestable(&mut self, node: &G::Node) {
        self.events
            .push(Event::MarkedUntestable { node: node.clone() });
        if let Some(&i) = self.index.get(node) {
            self.set_untestable(i);
        }
    }

    /// Whether [`Hunt::mark_untestable`] was called for this suspect.
    pub fn is_untestable(&self, node: &G::Node) -> bool {
        self.index.get(node).is_some_and(|&i| self.untestable[i])
    }

    fn set_untestable(&mut self, i: usize) {
        if self.untestable[i] {
            return;
        }
        self.untestable[i] = true;
        let rows = &self.rows;
        let fingerprints = self.fingerprints.get_or_insert_with(|| {
            // Zobrist hashing: a hypothesis' fingerprint is the XOR of one
            // random key per testable suspect that sees it broken. Equal
            // sets give equal fingerprints, and different sets collide with
            // probability 2^-128.
            let mut fingerprints = vec![0u128; rows.len() + 1];
            for (k, row) in rows.iter().enumerate() {
                let key = row_key(k);
                for h in row_bits(row) {
                    fingerprints[h] ^= key;
                }
            }
            fingerprints
        });
        // Suspect `i` is out of the testable set: take its key back out.
        let key = row_key(i);
        for h in row_bits(&rows[i]) {
            fingerprints[h] ^= key;
        }
    }

    /// Retract the most recent event, returning it.
    pub fn undo(&mut self) -> Option<Event<G::Node>> {
        let event = self.events.pop()?;
        self.rebuild();
        Some(event)
    }

    /// The full evidence log, oldest first.
    pub fn events(&self) -> &[Event<G::Node>] {
        &self.events
    }

    /// Apply a saved evidence log (see [`Hunt::events`]).
    pub fn replay(&mut self, events: impl IntoIterator<Item = Event<G::Node>>) {
        for event in events {
            match event {
                Event::Observed { node, outcome } => self.record(node, outcome),
                Event::MarkedUntestable { node } => self.mark_untestable(&node),
            }
        }
    }

    fn ensure_row(&mut self, node: &G::Node) {
        if self.index.contains_key(node) || self.external_rows.contains_key(node) {
            return;
        }
        let row = row_from_mask(&self.graph.ancestor_mask(node, &self.suspects));
        self.external_rows.insert(node.clone(), row);
    }

    fn apply_observation(&mut self, node: &G::Node, outcome: Outcome) {
        self.executions += 1;
        let n = self.suspects.len();
        let row = match self.index.get(node) {
            Some(&i) => {
                self.runs_at[i] += 1;
                self.rows[i].clone()
            }
            None => self.external_rows[node].clone(),
        };
        for h in 0..n {
            match (outcome, row_get(&row, h)) {
                (Outcome::Fail, true) => self.fails_b[h] += 1,
                (Outcome::Pass, true) => self.passes_b[h] += 1,
                (Outcome::Fail, false) => self.fails_h[h] += 1,
                (Outcome::Pass, false) => self.passes_h[h] += 1,
            }
        }
        match outcome {
            Outcome::Fail => self.fails_h[n] += 1,
            Outcome::Pass => self.passes_h[n] += 1,
        }
    }

    /// Recompute all evidence tallies from the event log (after `undo`).
    fn rebuild(&mut self) {
        let n = self.suspects.len();
        self.fails_b = vec![0; n + 1];
        self.passes_b = vec![0; n + 1];
        self.fails_h = vec![0; n + 1];
        self.passes_h = vec![0; n + 1];
        self.runs_at = vec![0; n];
        self.untestable = vec![false; n];
        self.fingerprints = None;
        self.executions = 0;
        let events = std::mem::take(&mut self.events);
        for event in &events {
            match event {
                Event::Observed { node, outcome } => self.apply_observation(node, *outcome),
                Event::MarkedUntestable { node } => {
                    if let Some(&i) = self.index.get(node) {
                        self.set_untestable(i);
                    }
                }
            }
        }
        self.events = events;
        self.refresh();
    }

    /// Fold the prior and all evidence into the posterior. Everything stays
    /// in log space until the final normalization, so long hunts cannot
    /// underflow.
    fn refresh(&mut self) {
        assert!(
            self.prior_ln.iter().any(|p| p.is_finite()),
            "prior has no support: every hypothesis has weight zero"
        );
        self.healthy.grow(self.executions);
        self.broken.grow(self.executions);
        let n = self.suspects.len();
        let mut log_post = Vec::with_capacity(n + 1);
        let mut max = f64::NEG_INFINITY;
        for h in 0..=n {
            let mut lp = self.prior_ln[h];
            if lp.is_finite() {
                lp += self.broken.log_marginal(self.fails_b[h], self.passes_b[h]);
                lp += self.healthy.log_marginal(self.fails_h[h], self.passes_h[h]);
            }
            max = max.max(lp);
            log_post.push(lp);
        }
        if max == f64::NEG_INFINITY {
            self.posterior = None;
            return;
        }
        let mut sum = 0.0;
        for lp in &mut log_post {
            *lp = (*lp - max).exp();
            sum += *lp;
        }
        for lp in &mut log_post {
            *lp /= sum;
        }
        self.posterior = Some(log_post);
    }

    // -- inspection ---------------------------------------------------------

    /// The suspect nodes, in the order given at construction. The posterior
    /// is indexed the same way, with one extra trailing entry.
    pub fn suspects(&self) -> &[G::Node] {
        &self.suspects
    }

    /// Total executions recorded so far.
    pub fn executions(&self) -> usize {
        self.executions
    }

    /// `false` once the evidence is impossible under the noise model.
    pub fn is_consistent(&self) -> bool {
        self.posterior.is_some()
    }

    /// The posterior over `suspects().len() + 1` hypotheses: entry `i` is
    /// `Pr[suspect i is the culprit]` and the final entry is
    /// `Pr[no culprit]`. `None` when inconsistent.
    pub fn posterior(&self) -> Option<&[f64]> {
        self.posterior.as_deref()
    }

    /// The most probable hypothesis and its probability.
    pub fn best(&self) -> Option<(Hypothesis<G::Node>, f64)> {
        let post = self.posterior.as_ref()?;
        let (i, p) = argmax(post);
        Some((self.hypothesis(i), p))
    }

    /// Posterior Shannon entropy in bits; 0 when inconsistent.
    pub fn entropy(&self) -> f64 {
        let Some(post) = &self.posterior else {
            return 0.0;
        };
        post.iter()
            .map(|&p| if p > 0.0 { -p * p.log2() } else { 0.0 })
            .sum()
    }

    /// The smallest set of hypotheses whose total probability reaches
    /// `mass`, most probable first: "the culprit is one of these, with
    /// `mass` confidence". This is the honest answer when probing cannot
    /// fully separate hypotheses (untestable zones, exhausted budgets).
    pub fn credible_set(&self, mass: f64) -> Vec<(Hypothesis<G::Node>, f64)> {
        let Some(post) = &self.posterior else {
            return Vec::new();
        };
        let mut order: Vec<usize> = (0..post.len()).collect();
        order.sort_by(|&a, &b| post[b].total_cmp(&post[a]));
        let mut out = Vec::new();
        let mut total = 0.0;
        for i in order {
            if total >= mass {
                break;
            }
            total += post[i];
            out.push((self.hypothesis(i), post[i]));
        }
        out
    }

    /// The verdict, if the hunt is over: `Some(Culprit | NoCulprit)` once a
    /// hypothesis clears the confidence threshold, `Some(Ambiguous)` once a
    /// group that no probe can split does, `Some(Inconsistent)` if the
    /// evidence is impossible, `None` while the hunt should continue.
    pub fn conclusion(&self) -> Option<Conclusion<G::Node>> {
        let Some(post) = &self.posterior else {
            return Some(Conclusion::Inconsistent);
        };
        let (i, confidence) = argmax(post);
        if confidence < self.threshold {
            if self.min_change > 0.0
                && let Some(confidence) =
                    self.unchanged(post, self.min_change, Some(self.threshold))
            {
                return Some(Conclusion::NoCulprit { confidence });
            }
            return self.ambiguity(post);
        }
        Some(match self.hypothesis(i) {
            Hypothesis::Culprit(node) => Conclusion::Culprit { node, confidence },
            Hypothesis::NoCulprit => Conclusion::NoCulprit { confidence },
        })
    }

    /// The probability that nothing in the range changes how often the test
    /// fails by `margin` or more: that there is no culprit, or one whose two
    /// rates are less than `margin` apart. `None` when inconsistent.
    ///
    /// A culprit under which every version that can be tested is broken
    /// counts as no change when the healthy rate is one to learn: there is
    /// then no execution, and never will be one, to tell its single rate
    /// from that of "no culprit". A bug from before the range is such a
    /// culprit, and so is the oldest suspect of a linear range that has no
    /// version before it. The same goes for a culprit under which no
    /// testable version is broken, when the broken rate is one to learn.
    ///
    /// With both rates `Fixed` this is the probability of "no culprit": a
    /// pair of rates that was given is taken at its word, however close.
    pub fn unchanged_probability(&self, margin: f64) -> Option<f64> {
        let post = self.posterior.as_ref()?;
        Some(
            self.unchanged(post, margin, None)
                .expect("no bar to fall short of"),
        )
    }

    /// [`Hunt::unchanged_probability`] for `post`. With a `bar`, gives up
    /// and returns `None` as soon as the probability cannot reach it, which
    /// in a hunt that is closing in on a culprit is at once.
    fn unchanged(&self, post: &[f64], margin: f64, bar: Option<f64>) -> Option<f64> {
        let n = self.suspects.len();
        let learning = matches!(self.healthy.rate, Rate::Beta { .. })
            || matches!(self.broken.rate, Rate::Beta { .. });
        if !learning {
            return bar.is_none_or(|bar| post[n] >= bar).then_some(post[n]);
        }
        // The hypotheses between two versions that were run count the same
        // executions on each side, so there are far fewer tallies than
        // hypotheses.
        let mut seen: HashMap<[u32; 4], f64> = HashMap::new();
        let (always_broken, never_broken) = self.one_sided();
        let free_healthy = matches!(self.healthy.rate, Rate::Beta { .. });
        let free_broken = matches!(self.broken.rate, Rate::Beta { .. });
        let mut changed = 0.0;
        for h in 0..n {
            if post[h] <= 0.0 {
                continue;
            }
            if (free_healthy && row_get(&always_broken, h))
                || (free_broken && row_get(&never_broken, h))
            {
                continue;
            }
            let tally = [
                self.fails_h[h],
                self.passes_h[h],
                self.fails_b[h],
                self.passes_b[h],
            ];
            let within = *seen.entry(tally).or_insert_with(|| {
                beta::within(
                    self.healthy.rate,
                    (tally[0], tally[1]),
                    self.broken.rate,
                    (tally[2], tally[3]),
                    margin,
                )
            });
            changed += post[h] * (1.0 - within);
            if bar.is_some_and(|bar| 1.0 - changed < bar) {
                return None;
            }
        }
        Some((1.0 - changed).clamp(0.0, 1.0))
    }

    /// The culprits under which every testable suspect is broken, and those
    /// under which none is, as bit rows over the hypotheses.
    fn one_sided(&self) -> (Row, Row) {
        let n = self.suspects.len();
        let words = n.div_ceil(64);
        let mut every = vec![u64::MAX; words];
        let mut any = vec![0u64; words];
        for (row, _) in self
            .rows
            .iter()
            .zip(&self.untestable)
            .filter(|(_, untestable)| !**untestable)
        {
            for (word, bits) in row.iter().enumerate() {
                every[word] &= bits;
                any[word] |= bits;
            }
        }
        let never = any.iter().map(|bits| !bits).collect();
        (every, never)
    }

    /// The most probable group of hypotheses that no probe can split, if it
    /// clears the threshold where none of its members does alone.
    ///
    /// Without this a hunt with the culprit next to an untestable node would
    /// go on re-probing the neighbors: each repeat still shaves a little off
    /// the *other* hypotheses, so the expected gain stays above zero for a
    /// long time while the question that matters cannot be answered at all.
    fn ambiguity(&self, post: &[f64]) -> Option<Conclusion<G::Node>> {
        let fingerprints = self.fingerprints.as_ref()?;
        let mut mass: HashMap<u128, f64> = HashMap::new();
        for (h, &p) in post.iter().enumerate() {
            if p > 0.0 {
                *mass.entry(fingerprints[h]).or_default() += p;
            }
        }
        // In hypothesis order, so that a tie goes to the same group each
        // time.
        let mut best: Option<(u128, f64)> = None;
        for (h, &p) in post.iter().enumerate() {
            if p <= 0.0 {
                continue;
            }
            let total = mass[&fingerprints[h]];
            if best.is_none_or(|(_, most)| total > most) {
                best = Some((fingerprints[h], total));
            }
        }
        let (group, total) = best?;
        let in_group = |h: usize| post[h] > 0.0 && fingerprints[h] == group;
        // Rounding can leave the sum of a group that holds everything a hair
        // under one, which a threshold of 1.0 would never accept.
        let alone = (0..post.len()).all(|h| post[h] == 0.0 || in_group(h));
        let confidence = if alone { 1.0 } else { total.min(1.0) };
        if confidence < self.threshold {
            return None;
        }
        let candidates: Vec<_> = (0..post.len())
            .filter(|&h| in_group(h))
            .map(|h| (self.hypothesis(h), post[h]))
            .collect();
        (candidates.len() > 1).then_some(Conclusion::Ambiguous {
            candidates,
            confidence,
        })
    }

    /// The executions recorded so far, counted the way `hypothesis` sees
    /// them. "No culprit" considers every version healthy. Panics for a
    /// culprit that is not a suspect.
    pub fn tally(&self, hypothesis: &Hypothesis<G::Node>) -> Tally {
        let h = match hypothesis {
            Hypothesis::Culprit(node) => {
                *self.index.get(node).expect("tally for a non-suspect node")
            }
            Hypothesis::NoCulprit => self.suspects.len(),
        };
        Tally {
            broken_fails: self.fails_b[h] as usize,
            broken_passes: self.passes_b[h] as usize,
            healthy_fails: self.fails_h[h] as usize,
            healthy_passes: self.passes_h[h] as usize,
        }
    }

    /// Current point estimates of the two noise rates,
    /// `(fail_when_healthy, fail_when_broken)`, blending `Beta` knobs with
    /// the evidence (posterior-weighted predictive rates). `Fixed` knobs are
    /// returned as-is. `None` when inconsistent.
    pub fn estimated_rates(&self) -> Option<(f64, f64)> {
        let post = self.posterior.as_ref()?;
        Some(self.plugin_rates(post))
    }

    fn hypothesis(&self, i: usize) -> Hypothesis<G::Node> {
        if i == self.suspects.len() {
            Hypothesis::NoCulprit
        } else {
            Hypothesis::Culprit(self.suspects[i].clone())
        }
    }

    /// Posterior-weighted predictive rates, used as plug-in scalars during
    /// selection (the same approximation `git bayesect` makes: exact for
    /// `Fixed` knobs, posterior-mean for `Beta` knobs).
    fn plugin_rates(&self, post: &[f64]) -> (f64, f64) {
        match (self.healthy.rate, self.broken.rate) {
            (Rate::Fixed(h), Rate::Fixed(b)) => (h, b),
            _ => {
                let n = self.suspects.len();
                let mut ph = 0.0;
                let mut pb = 0.0;
                for h in 0..=n {
                    ph += post[h] * self.healthy.predictive(self.fails_h[h], self.passes_h[h]);
                    pb += post[h] * self.broken.predictive(self.fails_b[h], self.passes_b[h]);
                }
                (ph, pb)
            }
        }
    }

    // -- driver -------------------------------------------------------------

    /// Drive the hunt to completion: repeatedly request up to `parallelism`
    /// probes, hand them to `oracle` (which may execute them concurrently),
    /// and record the outcomes, stopping at a conclusion, an empty probe
    /// set, or `budget` total executions.
    pub fn run(
        &mut self,
        parallelism: usize,
        budget: usize,
        mut oracle: impl FnMut(&[G::Node]) -> Vec<(G::Node, Outcome)>,
    ) -> Report<G::Node> {
        assert!(parallelism >= 1, "parallelism must be at least 1");
        let mut rounds = 0;
        let executions_before = self.executions;
        let reason = loop {
            if !self.is_consistent() {
                break StopReason::Inconsistent;
            }
            if self.conclusion().is_some() {
                break StopReason::ThresholdReached;
            }
            let spent = self.executions - executions_before;
            if spent >= budget {
                break StopReason::BudgetExhausted;
            }
            let probes = self.next_probes(parallelism.min(budget - spent), &[]);
            if probes.is_empty() {
                break StopReason::ProbesExhausted;
            }
            let results = oracle(&probes);
            if results.is_empty() {
                break StopReason::ProbesExhausted;
            }
            rounds += 1;
            for (node, outcome) in results {
                self.record(node, outcome);
            }
        };
        // Short of a conclusion, the best single hypothesis so far.
        let verdict = self.conclusion().unwrap_or_else(|| match self.best() {
            None => Conclusion::Inconsistent,
            Some((Hypothesis::Culprit(node), confidence)) => {
                Conclusion::Culprit { node, confidence }
            }
            Some((Hypothesis::NoCulprit, confidence)) => Conclusion::NoCulprit { confidence },
        });
        Report {
            verdict,
            reason,
            executions: self.executions - executions_before,
            rounds,
        }
    }
}

/// The key of suspect `k` in the hypotheses' fingerprints: 128 bits that
/// look random and are the same in every run (two rounds of SplitMix64).
fn row_key(k: usize) -> u128 {
    fn mix(mut z: u64) -> u64 {
        z = z.wrapping_add(0x9E37_79B9_7F4A_7C15);
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }
    let low = mix(k as u64);
    let high = mix(low ^ 0x6A09_E667_F3BC_C908);
    (high as u128) << 64 | low as u128
}

fn argmax(xs: &[f64]) -> (usize, f64) {
    let mut best = 0;
    for i in 1..xs.len() {
        if xs[i] > xs[best] {
            best = i;
        }
    }
    (best, xs[best])
}
