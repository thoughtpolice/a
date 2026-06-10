// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Outcomes and noise rates.

#[allow(unused_imports)] // for the doc links
use crate::hunt::{Conclusion, Hunt};

/// One observed execution result. `Fail` means "the behavior being hunted was
/// observed" (test failed, benchmark regressed); `Pass` means it was not.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Outcome {
    Pass,
    Fail,
}

/// A Bernoulli rate that is either known exactly or unknown with a Beta
/// prior. `Beta { alpha, beta }` reads as pseudo-counts: `alpha` prior FAILs
/// and `beta` prior PASSes, so its mean is `alpha / (alpha + beta)`. Unknown
/// rates are integrated out of the likelihood in closed form (the
/// Beta-Bernoulli conjugacy trick from `git bayesect`), so the search *learns*
/// the rate as evidence accumulates.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Rate {
    Fixed(f64),
    Beta { alpha: f64, beta: f64 },
}

impl Rate {
    /// An unknown rate believed to be around `mean`, weighted as strongly as
    /// `strength` real observations.
    pub fn beta_mean(mean: f64, strength: f64) -> Rate {
        assert!(
            (0.0..=1.0).contains(&mean) && strength > 0.0,
            "invalid Beta mean/strength"
        );
        Rate::Beta {
            alpha: mean * strength,
            beta: (1.0 - mean) * strength,
        }
    }

    pub(crate) fn validate(&self, what: &str) {
        match *self {
            Rate::Fixed(p) => assert!(
                (0.0..=1.0).contains(&p),
                "{what}: Fixed rate must be in [0, 1]"
            ),
            Rate::Beta { alpha, beta } => {
                assert!(
                    alpha > 0.0 && beta > 0.0,
                    "{what}: Beta parameters must be positive"
                )
            }
        }
    }
}

/// The two-sided noise model: how often an execution FAILs on a healthy
/// version, and how often it FAILs on a broken one. Every classic search is a
/// setting of these two knobs (see the module docs for the full table).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Noise {
    /// `Pr[FAIL | version healthy]`: the false-positive (flake) rate.
    pub fail_when_healthy: Rate,
    /// `Pr[FAIL | version broken]`: one minus the false-negative rate.
    pub fail_when_broken: Rate,
}

impl Noise {
    /// Perfectly reliable observations: classic binary search. PASS and FAIL
    /// are both hard evidence, and contradictions are reported as
    /// [`Conclusion::Inconsistent`].
    pub fn deterministic() -> Noise {
        Noise {
            fail_when_healthy: Rate::Fixed(0.0),
            fail_when_broken: Rate::Fixed(1.0),
        }
    }

    /// The FACF paper's model: a healthy version flakily FAILs with
    /// probability `flake_rate`, but a broken version never PASSes.
    pub fn flaky(flake_rate: f64) -> Noise {
        Noise {
            fail_when_healthy: Rate::Fixed(flake_rate),
            fail_when_broken: Rate::Fixed(1.0),
        }
    }

    /// Two-sided noise by error rates: `false_fail` is the chance a healthy
    /// version FAILs, `false_pass` the chance a broken version PASSes (e.g. a
    /// perf regression that only reproduces `1 - false_pass` of the time).
    ///
    /// A `false_pass` that is a guess should be a high one. Too high costs
    /// executions. Too low is taken at its word: every PASS on a broken
    /// version counts for more than it is worth, and the hunt names a later
    /// version with confidence.
    pub fn error_rates(false_fail: f64, false_pass: f64) -> Noise {
        Noise {
            fail_when_healthy: Rate::Fixed(false_fail),
            fail_when_broken: Rate::Fixed(1.0 - false_pass),
        }
    }

    /// A behavior-frequency change: the observation fired at `rate_before`
    /// per run on old code and `rate_after` on changed code ("my test went
    /// from failing 10% of the time to 30%").
    pub fn behavior_change(rate_before: f64, rate_after: f64) -> Noise {
        Noise {
            fail_when_healthy: Rate::Fixed(rate_before),
            fail_when_broken: Rate::Fixed(rate_after),
        }
    }

    /// Both rates unknown, with Jeffreys `Beta(1/2, 1/2)` priors: `git
    /// bayesect`'s default. The search infers the rates while it hunts; see
    /// [`Hunt::estimated_rates`] for what it has learned.
    ///
    /// Caveat: with fully symmetric rate priors, "no culprit" is only weakly
    /// identifiable -- a culprit whose broken rate happens to equal the
    /// healthy rate explains the same data. If flaky triggers are a real
    /// possibility, point the knobs in a direction ([`Rate::beta_mean`],
    /// e.g. broken leaning high); if a change point certainly exists,
    /// disable the hypothesis with [`Hunt::set_no_culprit_weight`]`(0.0)` as
    /// bayesect assumes.
    pub fn learned() -> Noise {
        Noise {
            fail_when_healthy: Rate::Beta {
                alpha: 0.5,
                beta: 0.5,
            },
            fail_when_broken: Rate::Beta {
                alpha: 0.5,
                beta: 0.5,
            },
        }
    }

    pub(crate) fn validate(&self) {
        self.fail_when_healthy.validate("fail_when_healthy");
        self.fail_when_broken.validate("fail_when_broken");
    }
}

/// Per-side likelihood machinery. For a `Fixed` rate the log-likelihood of
/// `f` FAILs and `p` PASSes is `f ln r + p ln (1-r)`. For a `Beta` rate the
/// marginal `B(α+f, β+p) / B(α, β)` telescopes into prefix sums of
/// `ln(α+i)`-style terms, cached here -- O(1) per hypothesis, no `lgamma`.
#[derive(Clone, Debug)]
pub(crate) struct SideModel {
    pub(crate) rate: Rate,
    ln_fail: Vec<f64>,
    ln_pass: Vec<f64>,
    ln_all: Vec<f64>,
}

impl SideModel {
    pub(crate) fn new(rate: Rate) -> SideModel {
        SideModel {
            rate,
            ln_fail: vec![0.0],
            ln_pass: vec![0.0],
            ln_all: vec![0.0],
        }
    }

    /// Extend the prefix-sum tables to cover counts up to `upto`.
    pub(crate) fn grow(&mut self, upto: usize) {
        let Rate::Beta { alpha, beta } = self.rate else {
            return;
        };
        while self.ln_fail.len() <= upto {
            let i = (self.ln_fail.len() - 1) as f64;
            self.ln_fail
                .push(self.ln_fail.last().unwrap() + (alpha + i).ln());
            self.ln_pass
                .push(self.ln_pass.last().unwrap() + (beta + i).ln());
            self.ln_all
                .push(self.ln_all.last().unwrap() + (alpha + beta + i).ln());
        }
    }

    /// Log-likelihood of observing exactly these counts on this side.
    /// `-inf` means the evidence is impossible under the stated rate.
    pub(crate) fn log_marginal(&self, fails: u32, passes: u32) -> f64 {
        match self.rate {
            Rate::Fixed(r) => {
                let mut ll = 0.0;
                if fails > 0 {
                    if r == 0.0 {
                        return f64::NEG_INFINITY;
                    }
                    ll += fails as f64 * r.ln();
                }
                if passes > 0 {
                    if r == 1.0 {
                        return f64::NEG_INFINITY;
                    }
                    ll += passes as f64 * (1.0 - r).ln();
                }
                ll
            }
            Rate::Beta { .. } => {
                let (f, p) = (fails as usize, passes as usize);
                self.ln_fail[f] + self.ln_pass[p] - self.ln_all[f + p]
            }
        }
    }

    /// Posterior-predictive FAIL probability after these counts.
    pub(crate) fn predictive(&self, fails: u32, passes: u32) -> f64 {
        match self.rate {
            Rate::Fixed(r) => r,
            Rate::Beta { alpha, beta } => {
                (alpha + fails as f64) / (alpha + beta + (fails + passes) as f64)
            }
        }
    }
}
