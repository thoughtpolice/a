// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Hunt: generalized noisy culprit finding ("Rényi–Ulam" search) over graphs.
//!
//! Somewhere in a range of versions, the observable behavior of a program
//! changed: a test started failing, a benchmark regressed, an eval pass rate
//! dropped. This library finds the version that changed it -- like `git
//! bisect` -- but without assuming the observations are reliable. Each test
//! execution is treated as a noisy, one-bit measurement, evidence is combined
//! by Bayes rule into a posterior over "which version is the culprit?", and
//! probes are chosen to maximize expected information gain.
//!
//! It is a synthesis of four pieces of prior art:
//!
//! * "Flake Aware Culprit Finding" (Henderson et al., Google, ICST 2023): the
//!   Bayesian model over `n + 1` hypotheses (each suspect, plus "there is no
//!   culprit: the triggering failure was itself a flake"), with one-sided
//!   noise -- recovered here as [`Noise::flaky`].
//! * Its two-sided generalization: false FAILs on healthy versions *and*
//!   false PASSes on broken versions (e.g. a performance regression that only
//!   reproduces 85% of the time) -- [`Noise::error_rates`].
//! * `git bayesect` (hauntsaninja, 2026): when the two rates are *unknown*,
//!   put Beta priors on them and integrate them out in closed form
//!   (Beta-Bernoulli conjugacy) -- [`Rate::Beta`], [`Noise::learned`]. Also:
//!   probe selection by expected-entropy minimization, and credible sets.
//! * `scm-bisect` (git-branchless): searching arbitrary DAGs, not just linear
//!   ranges, through a minimal [`Graph`] trait -- a culprit hypothesis `h`
//!   predicts a broken observation at probe `k` iff `h` is an ancestor of `k`.
//!
//! # The model
//!
//! Fix a set of suspect nodes in a graph. The hypotheses are "suspect `h`
//! introduced the change" for each `h`, plus optionally "no culprit". Under
//! hypothesis `h`, an execution at node `k` is *broken* iff `h` is an
//! ancestor-or-equal of `k`, and the outcome is a coin flip:
//!
//! ```text
//!   Pr[FAIL at k | k healthy] = fail_when_healthy     (false positive rate)
//!   Pr[FAIL at k | k broken]  = fail_when_broken      (1 - false negative rate)
//! ```
//!
//! Each rate is either [`Rate::Fixed`] (known) or [`Rate::Beta`] (unknown,
//! integrated out). The classic searches are exact special cases:
//!
//! ```text
//!   deterministic bisection   fail_when_healthy = Fixed(0), fail_when_broken = Fixed(1)
//!   FACF (flake rate f)       fail_when_healthy = Fixed(f), fail_when_broken = Fixed(1)
//!   two-sided noise           Fixed(false_fail),            Fixed(1 - false_pass)
//!   git bayesect              Beta(a, b),                   Beta(a', b')
//! ```
//!
//! With `Fixed(0)` / `Fixed(1)` the updates are *exact*: a PASS at `k`
//! provably eliminates every hypothesis at-or-before `k`, so deterministic
//! mode performs real binary search and contradictory evidence is detected
//! outright ([`Conclusion::Inconsistent`]) instead of silently absorbed.
//!
//! # Driving a hunt
//!
//! [`Hunt`] is a sans-IO state machine: ask it where to probe, run your test
//! however you like, record what you saw.
//!
//! ```
//! use noisy_search::{Conclusion, Hunt, Noise, Outcome};
//!
//! // Stands in for running a real test: suspect 61 broke it.
//! let run_my_test_at = |node: usize| if node >= 61 { Outcome::Fail } else { Outcome::Pass };
//!
//! let mut hunt = Hunt::linear(100, Noise::deterministic());
//! while hunt.conclusion().is_none() {
//!     let probes = hunt.next_probes(4, &[]);     // 4 = run this many in parallel
//!     if probes.is_empty() { break }
//!     for node in probes {
//!         let outcome = run_my_test_at(node);
//!         hunt.record(node, outcome);
//!     }
//! }
//! assert!(matches!(hunt.conclusion(), Some(Conclusion::Culprit { node: 61, .. })));
//! ```
//!
//! Or use the bundled driver: `hunt.run(4, 400, |probes| ...)` loops exactly
//! like the above with an execution budget and returns a [`Report`].
//! Pipelined executors pass their outstanding probes as `in_flight` so
//! selection conditions on results not yet arrived. Persistence is just
//! [`Hunt::events`] out, [`Hunt::replay`] back in.
//!
//! # Rates nobody knows
//!
//! A `Fixed` rate that is wrong is worse than no rate. A search told that the
//! test flakes on 1% of runs, when it flakes on 20%, names the wrong version
//! in more than one hunt out of ten at a threshold of 0.99. [`Rate::Beta`]
//! on the healthy side, with the broken side still `Fixed(1)`, learns the
//! flake rate for a few executions more: a PASS still clears a version and
//! its ancestors for good, so every FAIL below one is a flake for certain,
//! and the estimate rests on clean data.
//!
//! Learning both rates assumes the least. With a culprit to find, it costs
//! two to four times the executions of a search that is told both, and it
//! names the right version as often. With none, it does not end by itself:
//! "no culprit" is hard to tell from a culprit that changes little (see
//! [`Noise::learned`]). [`Hunt::set_min_change`] says how little is too
//! little to matter, and the search then ends with "no culprit" once it is
//! sure that no version changes the failure rate by that much.
//!
//! # Untestable versions
//!
//! A version that cannot be tested at all (it does not build, say) is no
//! evidence either way: [`Hunt::mark_untestable`] takes it out of the
//! probing, and it stays a suspect. If the culprit turns out to sit next to
//! such versions, no probe can tell them apart, and the hunt ends with
//! [`Conclusion::Ambiguous`] naming all of them rather than re-probing their
//! neighbors for certainty that cannot come.
//!
//! # Scale
//!
//! Designed for search ranges up to roughly 10-20k suspects: ancestry is
//! cached as one bitset row per node (`n²` bits total) and info-gain
//! selection is `O(branches · n²/64)` per round. Posterior refresh after each
//! observation is `O(n)`.

mod beta;
mod graph;
mod hunt;
mod noise;
mod picker;
pub mod sim;

#[cfg(test)]
mod tests;

pub use graph::{AdjacencyDag, Graph, LinearGraph};
pub use hunt::{Conclusion, Event, Hunt, Hypothesis, Report, StopReason, Tally};
pub use noise::{Noise, Outcome, Rate};
pub use picker::Picker;
