// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use crate::sim::{Rng, SimulatedTest, verdict_matches};
use crate::*;

fn drive(
    hunt: &mut Hunt<LinearGraph>,
    sim: &mut SimulatedTest,
    parallelism: usize,
    budget: usize,
) -> Report<usize> {
    hunt.run(parallelism, budget, |probes| sim.batch(probes))
}

/// With deterministic noise and no-culprit disabled, the hunt *is*
/// binary search: every probe halves the viable interval and the answer
/// arrives with certainty in at most ceil(log2(n)) executions.
#[test]
fn deterministic_is_binary_search() {
    for culprit in [0, 1, 17, 41, 63] {
        let mut hunt = Hunt::linear(64, Noise::deterministic());
        hunt.set_no_culprit_weight(0.0);
        let mut probed = Vec::new();
        let report = hunt.run(1, 100, |probes| {
            probed.extend_from_slice(probes);
            probes
                .iter()
                .map(|&s| {
                    (
                        s,
                        if s >= culprit {
                            Outcome::Fail
                        } else {
                            Outcome::Pass
                        },
                    )
                })
                .collect()
        });
        assert_eq!(report.reason, StopReason::ThresholdReached);
        assert_eq!(
            report.verdict,
            Conclusion::Culprit {
                node: culprit,
                confidence: 1.0
            }
        );
        assert!(
            report.executions <= 6,
            "culprit {culprit}: {} executions, probed {probed:?}",
            report.executions
        );
        let unique: std::collections::HashSet<usize> = probed.iter().copied().collect();
        assert_eq!(
            unique.len(),
            probed.len(),
            "deterministic search must never repeat a probe"
        );
    }
}

/// All-PASS evidence under the deterministic model concludes NoCulprit:
/// pure bisect usage still degrades gracefully when nothing is broken.
#[test]
fn deterministic_no_culprit() {
    let mut hunt = Hunt::linear(16, Noise::deterministic());
    let report = hunt.run(1, 100, |probes| {
        probes.iter().map(|&s| (s, Outcome::Pass)).collect()
    });
    assert!(matches!(report.verdict, Conclusion::NoCulprit { confidence } if confidence == 1.0));
}

/// Hand-checked Bayes updates against the FACF paper's equations, on 3
/// suspects with flake rate 0.1 and the uniform prior over 4 hypotheses.
#[test]
fn facf_updates_match_paper() {
    let mut hunt = Hunt::linear(3, Noise::flaky(0.1));

    // FAIL at suspect 1 (Equations 10-12): hypotheses 0,1 explain it
    // certainly, hypotheses 2,no-culprit only as a flake.
    // Pr[F] = 0.25 + 0.25 + 0.1*(0.25 + 0.25) = 0.55
    hunt.record(1, Outcome::Fail);
    let post = hunt.posterior().unwrap().to_vec();
    let expect = [0.25 / 0.55, 0.25 / 0.55, 0.025 / 0.55, 0.025 / 0.55];
    for (got, want) in post.iter().zip(expect) {
        assert!((got - want).abs() < 1e-12, "got {post:?}, want {expect:?}");
    }

    // PASS at suspect 0 (Equations 7-9): impossible if culprit <= 0,
    // certain-up-to-flake for the rest; relative masses are preserved.
    hunt.record(0, Outcome::Pass);
    let post = hunt.posterior().unwrap().to_vec();
    let rest = expect[1] + expect[2] + expect[3];
    let expect = [0.0, expect[1] / rest, expect[2] / rest, expect[3] / rest];
    for (got, want) in post.iter().zip(expect) {
        assert!((got - want).abs() < 1e-12, "got {got}, want {want}");
    }
}

/// The quantile picker reproduces FACF Algorithm 3 on a uniform
/// posterior, including the probe-the-untried-predecessor refinement.
#[test]
fn quantile_picker_matches_facf() {
    let mut hunt = Hunt::linear(20, Noise::flaky(0.15));
    hunt.set_picker(Picker::Quantiles);
    // Uniform over 21 hypotheses: the CDF over suspects crosses 1/2 at
    // suspect 10; its predecessor is untried, so Algorithm 3 probes 9.
    assert_eq!(hunt.next_probes(1, &[]), vec![9]);
    // After a FAIL at 9 the posterior CDF crosses 1/2 at some suspect c;
    // its predecessor is still untried, so Algorithm 3 probes c - 1.
    hunt.record(9, Outcome::Fail);
    let probe = hunt.next_probes(1, &[])[0];
    let post = hunt.posterior().unwrap();
    let mut cumulative = 0.0;
    let crossing = (0..20)
        .find(|&c| {
            cumulative += post[c];
            cumulative >= 0.5
        })
        .unwrap();
    assert_eq!(
        probe,
        crossing - 1,
        "expected the untried predecessor of the median"
    );
}

/// One-sided noise, real culprits and flake-only ranges: accuracy and
/// cost in the ballpark the FACF paper reports (>=95% accurate at these
/// settings; the seed makes this exact and reproducible).
#[test]
fn facf_monte_carlo() {
    let (trials, n, flake) = (200, 50, 0.20);
    let mut rng = Rng(2026);
    let mut correct = 0;
    let mut executions = 0;
    for _ in 0..trials {
        let culprit = rng.chance(0.6).then(|| rng.below(n));
        let mut sim = SimulatedTest {
            culprit,
            fail_healthy: flake,
            fail_broken: 1.0,
            rng: Rng(rng.next_u64()),
        };
        let mut hunt = Hunt::linear(n, Noise::flaky(flake));
        let report = drive(&mut hunt, &mut sim, 1, 300);
        correct += verdict_matches(&report.verdict, &sim.truth()) as usize;
        executions += report.executions;
    }
    let accuracy = correct as f64 / trials as f64;
    assert!(accuracy >= 0.95, "accuracy {accuracy} too low");
    assert!(
        executions / trials < 60,
        "mean executions {} too high",
        executions / trials
    );
}

/// Fully two-sided noise with known rates, including parallel batches.
#[test]
fn two_sided_monte_carlo() {
    let (trials, n) = (150, 64);
    let mut rng = Rng(0xFACF);
    let mut correct = 0;
    for t in 0..trials {
        let culprit = rng.chance(0.6).then(|| rng.below(n));
        let mut sim = SimulatedTest {
            culprit,
            fail_healthy: 0.20,
            fail_broken: 0.85,
            rng: Rng(0x5EED ^ ((t as u64) << 8)),
        };
        let mut hunt = Hunt::linear(n, Noise::error_rates(0.20, 0.15));
        hunt.set_threshold(0.95);
        let report = drive(&mut hunt, &mut sim, 4, 400);
        correct += verdict_matches(&report.verdict, &sim.truth()) as usize;
    }
    let accuracy = correct as f64 / trials as f64;
    assert!(accuracy >= 0.90, "accuracy {accuracy} too low");
}

/// bayesect's case: the rates are not known. Beta knobs must still find
/// the change point, and the rate estimates must land near the truth.
#[test]
fn learned_rates_monte_carlo() {
    let (trials, n) = (100, 40);
    let mut rng = Rng(0xBA7E5);
    let mut hits = 0;
    for t in 0..trials {
        let culprit = rng.below(n - 8) + 4;
        let mut sim = SimulatedTest {
            culprit: Some(culprit),
            fail_healthy: 0.15,
            fail_broken: 0.90,
            rng: Rng(0xFEED ^ ((t as u64) << 8)),
        };
        let mut hunt = Hunt::linear(n, Noise::learned());
        hunt.set_threshold(0.90);
        let report = drive(&mut hunt, &mut sim, 2, 300);
        let in_credible_set = hunt
            .credible_set(0.90)
            .iter()
            .any(|(h, _)| *h == Hypothesis::Culprit(culprit));
        hits += (verdict_matches(&report.verdict, &sim.truth()) || in_credible_set) as usize;
    }
    let rate = hits as f64 / trials as f64;
    assert!(rate >= 0.85, "credible-set hit rate {rate} too low");

    let mut sim = SimulatedTest {
        culprit: Some(20),
        fail_healthy: 0.15,
        fail_broken: 0.90,
        rng: Rng(7),
    };
    let mut hunt = Hunt::linear(40, Noise::learned());
    hunt.set_threshold(0.95);
    drive(&mut hunt, &mut sim, 2, 600);
    let (ph, pb) = hunt.estimated_rates().unwrap();
    assert!(
        (ph - 0.15).abs() < 0.15,
        "healthy rate estimate {ph} far from 0.15"
    );
    assert!(
        (pb - 0.90).abs() < 0.15,
        "broken rate estimate {pb} far from 0.90"
    );
}

/// Searching a real DAG: the culprit on a side branch is identified, and
/// probes at the merge point implicate both parents' histories.
#[test]
fn dag_with_merge() {
    let dag = AdjacencyDag::new([
        ("b", "a"),
        ("c", "b"),
        ("d", "b"),
        ("e", "d"),
        ("f", "c"),
        ("f", "e"),
        ("g", "f"),
    ]);
    assert!(dag.is_ancestor(&"a", &"g"));
    assert!(dag.is_ancestor(&"e", &"f"));
    assert!(!dag.is_ancestor(&"c", &"e"));

    for culprit in ["a", "c", "e", "f", "g"] {
        let dag = dag.clone();
        let mut hunt = Hunt::new(
            dag.clone(),
            ["a", "b", "c", "d", "e", "f", "g"],
            Noise::deterministic(),
        );
        let report = hunt.run(1, 50, |probes| {
            probes
                .iter()
                .map(|&n| {
                    (
                        n,
                        if dag.is_ancestor(&culprit, &n) {
                            Outcome::Fail
                        } else {
                            Outcome::Pass
                        },
                    )
                })
                .collect()
        });
        assert_eq!(
            report.verdict,
            Conclusion::Culprit {
                node: culprit,
                confidence: 1.0
            }
        );
    }
}

/// Observations at nodes outside the suspect set are valid evidence: a
/// FAIL at a descendant of the whole range shifts mass away from
/// no-culprit, a PASS at an ancestor of the range is uninformative.
#[test]
fn observations_outside_suspects() {
    let mut hunt = Hunt::new(LinearGraph, 10..20, Noise::flaky(0.2));
    let before = hunt.posterior().unwrap().to_vec();

    hunt.record(5, Outcome::Pass);
    let after = hunt.posterior().unwrap().to_vec();
    for (b, a) in before.iter().zip(&after) {
        assert!(
            (b - a).abs() < 1e-12,
            "ancestor PASS must not move the posterior"
        );
    }

    let no_culprit_before = after[after.len() - 1];
    hunt.record(25, Outcome::Fail);
    let post = hunt.posterior().unwrap();
    assert!(
        post[post.len() - 1] < no_culprit_before,
        "descendant FAIL must penalize no-culprit"
    );
}

/// Untestable nodes are never probed; when the culprit hides among them
/// the hunt ends naming the untestable zone, with the ambiguity split
/// across it -- git bisect's skipped-range answer, quantified.
#[test]
fn untestable_culprit_reports_credible_set() {
    let culprit = 8;
    let mut hunt = Hunt::linear(16, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    hunt.mark_untestable(&culprit);
    assert!(hunt.is_untestable(&culprit) && !hunt.is_untestable(&9));
    let mut probed = Vec::new();
    let report = hunt.run(1, 100, |probes| {
        probed.extend_from_slice(probes);
        probes
            .iter()
            .map(|&s| {
                (
                    s,
                    if s >= culprit {
                        Outcome::Fail
                    } else {
                        Outcome::Pass
                    },
                )
            })
            .collect()
    });
    assert!(!probed.contains(&culprit), "untestable node was probed");
    assert_eq!(report.reason, StopReason::ThresholdReached);
    assert_eq!(
        report.verdict,
        Conclusion::Ambiguous {
            candidates: vec![(Hypothesis::Culprit(8), 0.5), (Hypothesis::Culprit(9), 0.5)],
            confidence: 1.0,
        }
    );
    let set: Vec<Hypothesis<usize>> = hunt
        .credible_set(0.99)
        .into_iter()
        .map(|(h, _)| h)
        .collect();
    assert_eq!(set.len(), 2);
    assert!(set.contains(&Hypothesis::Culprit(8)) && set.contains(&Hypothesis::Culprit(9)));
}

/// Impossible evidence under deterministic rates is detected, not
/// absorbed: a PASS strictly above a FAIL leaves no viable hypothesis.
#[test]
fn contradiction_is_inconsistent() {
    let mut hunt = Hunt::linear(8, Noise::deterministic());
    hunt.record(3, Outcome::Fail);
    assert!(hunt.is_consistent());
    hunt.record(5, Outcome::Pass);
    assert!(!hunt.is_consistent());
    assert_eq!(hunt.conclusion(), Some(Conclusion::Inconsistent));
    assert!(hunt.next_probes(4, &[]).is_empty());

    // The same evidence under a noisy model is merely surprising.
    let mut hunt = Hunt::linear(8, Noise::error_rates(0.1, 0.1));
    hunt.record(3, Outcome::Fail);
    hunt.record(5, Outcome::Pass);
    assert!(hunt.is_consistent());
}

/// Exonerating the true culprit (prior weight 0) under deterministic
/// noise leaves the contradiction nowhere to hide.
#[test]
fn exonerating_the_culprit_is_inconsistent() {
    let mut hunt = Hunt::linear(8, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    hunt.set_prior_weight(&4, 0.0);
    hunt.record(3, Outcome::Pass);
    hunt.record(4, Outcome::Fail);
    assert!(!hunt.is_consistent());
}

/// undo() exactly reverts the last event; replaying a saved log
/// reproduces the posterior bit-for-bit.
#[test]
fn undo_and_replay_roundtrip() {
    let mut sim = SimulatedTest {
        culprit: Some(11),
        fail_healthy: 0.25,
        fail_broken: 0.9,
        rng: Rng(99),
    };
    let mut hunt = Hunt::linear(32, Noise::error_rates(0.25, 0.10));
    for _ in 0..12 {
        let probes = hunt.next_probes(1, &[]);
        for (node, outcome) in sim.batch(&probes) {
            hunt.record(node, outcome);
        }
    }
    hunt.mark_untestable(&3);

    let snapshot = hunt.posterior().unwrap().to_vec();
    hunt.record(7, Outcome::Fail);
    hunt.undo();
    assert_eq!(hunt.posterior().unwrap(), snapshot.as_slice());

    let mut replayed = Hunt::linear(32, Noise::error_rates(0.25, 0.10));
    replayed.replay(hunt.events().to_vec());
    assert_eq!(replayed.posterior().unwrap(), hunt.posterior().unwrap());
    assert_eq!(replayed.executions(), hunt.executions());
}

/// The posterior stays a probability distribution through arbitrary
/// evidence, and zero-weight suspects stay at exactly zero.
#[test]
fn posterior_invariants() {
    let mut rng = Rng(0xD157);
    let mut hunt = Hunt::linear(24, Noise::error_rates(0.3, 0.2));
    hunt.set_prior_weight(&5, 0.0);
    hunt.set_prior_weight(&13, 3.0);
    for _ in 0..200 {
        let node = rng.below(24);
        let outcome = if rng.chance(0.5) {
            Outcome::Pass
        } else {
            Outcome::Fail
        };
        hunt.record(node, outcome);
        let post = hunt.posterior().unwrap();
        let sum: f64 = post.iter().sum();
        assert!((sum - 1.0).abs() < 1e-9, "posterior sums to {sum}");
        assert!(
            post.iter()
                .all(|&p| (0.0..=1.0).contains(&p) && p.is_finite())
        );
        assert_eq!(post[5], 0.0, "exonerated suspect regained mass");
    }
}

/// In-flight conditioning: while the median is outstanding, the next
/// probe must be a different node (the quartiles), not the same median
/// again -- that is what keeps a pipelined executor busy with
/// non-redundant work.
#[test]
fn in_flight_conditioning_diversifies() {
    let mut hunt = Hunt::linear(64, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    let first = hunt.next_probes(1, &[])[0];
    let second = hunt.next_probes(1, &[first])[0];
    assert_ne!(
        first, second,
        "conditioned pick repeated the in-flight probe"
    );

    // For a *flaky* test, re-probing the same site can legitimately be
    // the best use of a second worker (deflaking); just require it not
    // to panic and to return something.
    let mut flaky = Hunt::linear(8, Noise::flaky(0.4));
    flaky.record(3, Outcome::Fail);
    assert!(!flaky.next_probes(1, &[3]).is_empty());
}

/// Batch selection is outcome-conditioned: a deterministic batch of k
/// covers k distinct sites (parallel bisection), it does not deflake.
#[test]
fn batches_diversify_under_determinism() {
    let mut hunt = Hunt::linear(64, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    let probes = hunt.next_probes(3, &[]);
    assert_eq!(probes.len(), 3);
    let unique: std::collections::HashSet<usize> = probes.iter().copied().collect();
    assert_eq!(
        unique.len(),
        3,
        "deterministic batch repeated a probe: {probes:?}"
    );
}

/// Priors steer the search: a heavily favored suspect is probed first
/// and confirmed cheaply when it really is the culprit.
#[test]
fn priors_steer_probing() {
    let mut uniform = Hunt::linear(50, Noise::flaky(0.1));
    let mut hinted = Hunt::linear(50, Noise::flaky(0.1));
    hinted.set_prior_weight(&37, 25.0);

    let run = |hunt: &mut Hunt<LinearGraph>| {
        let mut sim = SimulatedTest {
            culprit: Some(37),
            fail_healthy: 0.1,
            fail_broken: 1.0,
            rng: Rng(1234),
        };
        drive(hunt, &mut sim, 1, 300)
    };
    let baseline = run(&mut uniform);
    let report = run(&mut hinted);
    assert!(verdict_matches(&report.verdict, &Hypothesis::Culprit(37)));
    assert!(
        report.executions <= baseline.executions,
        "hinted hunt ({}) should not cost more than uniform ({})",
        report.executions,
        baseline.executions
    );
}

/// Rate constructors compose to the documented equivalences.
#[test]
fn noise_constructors() {
    assert_eq!(Noise::deterministic(), Noise::error_rates(0.0, 0.0));
    assert_eq!(Noise::flaky(0.15), Noise::error_rates(0.15, 0.0));
    assert_eq!(
        Noise::behavior_change(0.1, 0.3),
        Noise {
            fail_when_healthy: Rate::Fixed(0.1),
            fail_when_broken: Rate::Fixed(0.3),
        }
    );
    let r = Rate::beta_mean(0.75, 8.0);
    assert_eq!(
        r,
        Rate::Beta {
            alpha: 6.0,
            beta: 2.0
        }
    );
}

// ---------------------------------------------------------------------------
// Untestable suspects: what a hunt can and cannot tell apart, checked against
// brute force.

/// The hypotheses, as posterior indices with `n` for "no culprit", that no
/// testable suspect can tell from `truth`. `broken(h, k)` says whether a
/// culprit at suspect `h` breaks suspect `k`.
fn indistinguishable(
    n: usize,
    truth: usize,
    testable: &[bool],
    broken: impl Fn(usize, usize) -> bool,
) -> Vec<usize> {
    let breaks = |h: usize, k: usize| h < n && broken(h, k);
    (0..=n)
        .filter(|&h| {
            (0..n)
                .filter(|&k| testable[k])
                .all(|k| breaks(h, k) == breaks(truth, k))
        })
        .collect()
}

/// Checks a deterministic hunt's verdict against the set of hypotheses that
/// cannot be told from the truth: a set of one is named outright, a larger
/// one is named whole, with the uniform prior shared out evenly.
fn assert_names_exactly<N: Clone + PartialEq + std::fmt::Debug>(
    report: &Report<N>,
    expected: &[usize],
    suspects: &[N],
    context: &str,
) {
    let hypothesis = |h: usize| match suspects.get(h) {
        Some(node) => Hypothesis::Culprit(node.clone()),
        None => Hypothesis::NoCulprit,
    };
    assert_eq!(report.reason, StopReason::ThresholdReached, "{context}");
    match (&report.verdict, expected) {
        (Conclusion::Culprit { node, confidence }, [only]) => {
            assert_eq!(
                hypothesis(*only),
                Hypothesis::Culprit(node.clone()),
                "{context}"
            );
            assert_eq!(*confidence, 1.0, "{context}");
        }
        (Conclusion::NoCulprit { confidence }, [only]) => {
            assert_eq!(*only, suspects.len(), "{context}");
            assert_eq!(*confidence, 1.0, "{context}");
        }
        (
            Conclusion::Ambiguous {
                candidates,
                confidence,
            },
            [_, _, ..],
        ) => {
            assert_eq!(*confidence, 1.0, "{context}");
            let named: Vec<_> = candidates.iter().map(|(h, _)| h.clone()).collect();
            let wanted: Vec<_> = expected.iter().map(|&h| hypothesis(h)).collect();
            assert_eq!(named, wanted, "{context}");
            for (_, share) in candidates {
                assert!(
                    (share - 1.0 / expected.len() as f64).abs() < 1e-12,
                    "{context}: share {share}"
                );
            }
        }
        (verdict, _) => panic!("{context}: verdict {verdict:?}, expected hypotheses {expected:?}"),
    }
}

/// Every culprit, and none, under every set of untestable suspects, on short
/// deterministic ranges. The hunt names the culprit exactly when a testable
/// suspect pins it down, and otherwise names exactly the hypotheses that no
/// testable suspect can tell from the truth. It never probes an untestable
/// suspect, and a threshold of 1.0 does not stall it.
#[test]
fn untestable_exhaustive_linear() {
    for n in 1..=7usize {
        let suspects: Vec<usize> = (0..n).collect();
        for truth in 0..=n {
            for mask in 0..1u32 << n {
                let testable: Vec<bool> = (0..n).map(|k| mask >> k & 1 == 0).collect();
                let context = format!("n = {n}, truth = {truth}, testable = {testable:?}");
                let mut hunt = Hunt::linear(n, Noise::deterministic());
                hunt.set_threshold(1.0);
                for k in (0..n).filter(|&k| !testable[k]) {
                    hunt.mark_untestable(&k);
                }
                let report = hunt.run(1, 100, |probes| {
                    probes
                        .iter()
                        .map(|&k| {
                            assert!(testable[k], "{context}: probed untestable suspect {k}");
                            (
                                k,
                                if truth <= k {
                                    Outcome::Fail
                                } else {
                                    Outcome::Pass
                                },
                            )
                        })
                        .collect()
                });
                let expected = indistinguishable(n, truth, &testable, |h, k| h <= k);
                assert_names_exactly(&report, &expected, &suspects, &context);
                assert!(
                    report.executions <= n,
                    "{context}: {} executions",
                    report.executions
                );
            }
        }
    }
}

/// The same on a graph with a merge, where "next to" an untestable node is
/// a matter of ancestry rather than position.
#[test]
fn untestable_exhaustive_dag() {
    let dag = AdjacencyDag::new([
        ("b", "a"),
        ("c", "b"),
        ("d", "b"),
        ("e", "d"),
        ("f", "c"),
        ("f", "e"),
        ("g", "f"),
    ]);
    let suspects = ["a", "b", "c", "d", "e", "f", "g"];
    let n = suspects.len();
    for truth in 0..=n {
        for mask in 0..1u32 << n {
            let testable: Vec<bool> = (0..n).map(|k| mask >> k & 1 == 0).collect();
            let context = format!("truth = {truth}, testable = {testable:?}");
            let mut hunt = Hunt::new(dag.clone(), suspects, Noise::deterministic());
            hunt.set_threshold(1.0);
            for k in (0..n).filter(|&k| !testable[k]) {
                hunt.mark_untestable(&suspects[k]);
            }
            let breaks = |h: usize, k: usize| dag.is_ancestor(&suspects[h], &suspects[k]);
            let report = hunt.run(1, 100, |probes| {
                probes
                    .iter()
                    .map(|&node| {
                        let k = suspects.iter().position(|&s| s == node).unwrap();
                        assert!(testable[k], "{context}: probed untestable suspect {node}");
                        (
                            node,
                            if truth < n && breaks(truth, k) {
                                Outcome::Fail
                            } else {
                                Outcome::Pass
                            },
                        )
                    })
                    .collect()
            });
            let expected = indistinguishable(n, truth, &testable, breaks);
            assert_names_exactly(&report, &expected, &suspects, &context);
        }
    }
}

/// With nothing testable there is nothing to run, and the hunt says so
/// before the first probe.
#[test]
fn everything_untestable_concludes_without_a_run() {
    let mut hunt = Hunt::linear(4, Noise::flaky(0.1));
    for k in 0..4 {
        hunt.mark_untestable(&k);
    }
    assert!(hunt.next_probes(1, &[]).is_empty());
    match hunt.conclusion() {
        Some(Conclusion::Ambiguous {
            candidates,
            confidence,
        }) => {
            assert_eq!(candidates.len(), 5);
            assert_eq!(confidence, 1.0);
        }
        other => panic!("expected an ambiguous verdict, got {other:?}"),
    }
    assert_eq!(hunt.executions(), 0);
}

/// An untestable suspect away from the culprit changes nothing about the
/// answer.
#[test]
fn untestable_away_from_culprit_changes_nothing() {
    let mut hunt = Hunt::linear(16, Noise::deterministic());
    hunt.mark_untestable(&2);
    hunt.mark_untestable(&13);
    let report = hunt.run(1, 100, |probes| {
        probes
            .iter()
            .map(|&s| (s, if s >= 8 { Outcome::Fail } else { Outcome::Pass }))
            .collect()
    });
    assert_eq!(
        report.verdict,
        Conclusion::Culprit {
            node: 8,
            confidence: 1.0
        }
    );
}

fn holds_truth(verdict: &Conclusion<usize>, truth: &Hypothesis<usize>) -> bool {
    match verdict {
        Conclusion::Ambiguous { candidates, .. } => candidates.iter().any(|(h, _)| h == truth),
        other => verdict_matches(other, truth),
    }
}

/// With flakes in the picture the same holds statistically. A hunt with
/// untestable suspects ends by itself, long before the budget and without
/// re-probing the neighbors of an untestable culprit for certainty that
/// cannot come, and its verdict holds the truth.
#[test]
fn untestable_with_flakes_terminates() {
    let (trials, n, flake) = (300, 20, 0.1);
    let mut rng = Rng(0x5C1F);
    let mut held = 0;
    let mut ambiguous = 0;
    let mut executions = 0;
    for trial in 0..trials {
        let culprit = rng.chance(0.8).then(|| rng.below(n));
        let mut hunt = Hunt::linear(n, Noise::flaky(flake));
        hunt.set_threshold(0.9);
        let mut testable = vec![true; n];
        for _ in 0..1 + rng.below(3) {
            // Half of the time right on the culprit, where it matters.
            let k = match culprit {
                Some(c) if rng.chance(0.5) => c,
                _ => rng.below(n),
            };
            testable[k] = false;
            hunt.mark_untestable(&k);
        }
        let mut sim = SimulatedTest {
            culprit,
            fail_healthy: flake,
            fail_broken: 1.0,
            rng: Rng(rng.next_u64()),
        };
        let report = hunt.run(1, 300, |probes| {
            assert!(
                probes.iter().all(|&k| testable[k]),
                "trial {trial}: probed an untestable suspect"
            );
            sim.batch(probes)
        });
        assert_eq!(report.reason, StopReason::ThresholdReached, "trial {trial}");
        held += holds_truth(&report.verdict, &sim.truth()) as usize;
        ambiguous += matches!(report.verdict, Conclusion::Ambiguous { .. }) as usize;
        executions += report.executions;
    }
    assert!(
        held as f64 / trials as f64 >= 0.9,
        "the verdict held the truth in only {held} of {trials} hunts"
    );
    assert!(
        ambiguous > trials / 10,
        "only {ambiguous} ambiguous verdicts: the test is not testing much"
    );
    assert!(
        executions / trials < 10,
        "mean executions {} too high",
        executions / trials
    );
}

/// Whatever the evidence, a hunt that has not concluded has somewhere to
/// probe, and it is a testable suspect. The answers here come from a coin,
/// not from any ground truth.
#[test]
fn undecided_hunts_have_a_probe() {
    let mut rng = Rng(0x57A11);
    for noise in [
        Noise::deterministic(),
        Noise::flaky(0.2),
        Noise::error_rates(0.2, 0.3),
    ] {
        for round in 0..400 {
            let n = 2 + rng.below(11);
            let mut hunt = Hunt::linear(n, noise);
            hunt.set_threshold(0.9);
            let testable: Vec<bool> = (0..n).map(|_| !rng.chance(0.25)).collect();
            for k in (0..n).filter(|&k| !testable[k]) {
                hunt.mark_untestable(&k);
            }
            for step in 0..60 {
                if hunt.conclusion().is_some() {
                    break;
                }
                let probes = hunt.next_probes(1, &[]);
                let context =
                    format!("{noise:?}, round {round}, step {step}, testable = {testable:?}");
                assert_eq!(
                    probes.len(),
                    1,
                    "{context}: undecided with nothing to probe"
                );
                assert!(
                    testable[probes[0]],
                    "{context}: proposed an untestable suspect"
                );
                let outcome = if rng.chance(0.5) {
                    Outcome::Pass
                } else {
                    Outcome::Fail
                };
                hunt.record(probes[0], outcome);
            }
        }
    }
}

/// A prior that makes "no culprit" the favorite still leaves the hunt
/// something to do: under the FACF model one PASS at the newest suspect
/// settles it.
#[test]
fn no_culprit_prior_still_probes() {
    let mut hunt = Hunt::linear(2, Noise::flaky(0.1));
    hunt.set_threshold(0.9);
    hunt.set_no_culprit_weight(3.0);
    let post = hunt.posterior().unwrap();
    assert!((post[2] - 0.6).abs() < 1e-12);
    assert_eq!(hunt.conclusion(), None);
    assert_eq!(hunt.next_probes(1, &[]), vec![1]);
    hunt.record(1, Outcome::Pass);
    assert_eq!(
        hunt.conclusion(),
        Some(Conclusion::NoCulprit { confidence: 1.0 })
    );
}

/// Marking a suspect untestable is an event like any other: undo takes the
/// verdict it led to back, and a replayed log arrives at it again.
#[test]
fn untestable_survives_undo_and_replay() {
    let mut hunt = Hunt::linear(4, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    hunt.record(1, Outcome::Pass);
    hunt.record(3, Outcome::Fail);
    assert_eq!(hunt.conclusion(), None);
    hunt.mark_untestable(&2);
    let ambiguous = Conclusion::Ambiguous {
        candidates: vec![(Hypothesis::Culprit(2), 0.5), (Hypothesis::Culprit(3), 0.5)],
        confidence: 1.0,
    };
    assert_eq!(hunt.conclusion(), Some(ambiguous.clone()));

    let mut replayed = Hunt::linear(4, Noise::deterministic());
    replayed.set_no_culprit_weight(0.0);
    replayed.replay(hunt.events().to_vec());
    assert_eq!(replayed.conclusion(), Some(ambiguous));

    assert_eq!(hunt.undo(), Some(Event::MarkedUntestable { node: 2 }));
    assert!(!hunt.is_untestable(&2));
    assert_eq!(hunt.conclusion(), None);
    assert_eq!(hunt.next_probes(1, &[]), vec![2]);
}

// ---------------------------------------------------------------------------

/// The reason for the second knob. A bug that shows on half the runs breaks
/// the FACF model, where one PASS on a broken version clears the real
/// culprit for good and a later version takes the blame. Saying how often
/// the bug hides puts the hunt back on it.
#[test]
fn intermittent_bug_needs_the_false_pass_rate() {
    let (trials, n) = (200, 30);
    let hunt_all = |noise: Noise| {
        let mut rng = Rng(0x1D7E);
        let mut correct = 0;
        let mut executions = 0;
        for _ in 0..trials {
            let culprit = rng.below(n);
            let mut sim = SimulatedTest {
                culprit: Some(culprit),
                fail_healthy: 0.05,
                fail_broken: 0.5,
                rng: Rng(rng.next_u64()),
            };
            let mut hunt = Hunt::linear(n, noise);
            hunt.set_threshold(0.95);
            let report = hunt.run(1, 500, |probes| sim.batch(probes));
            correct += verdict_matches(&report.verdict, &sim.truth()) as usize;
            executions += report.executions;
        }
        (
            correct as f64 / trials as f64,
            executions as f64 / trials as f64,
        )
    };
    let (one_sided, _) = hunt_all(Noise::flaky(0.05));
    let (two_sided, cost) = hunt_all(Noise::error_rates(0.05, 0.5));
    assert!(
        one_sided < 0.5,
        "the one-sided model found {one_sided} of intermittent bugs"
    );
    assert!(
        two_sided >= 0.9,
        "the two-sided model found only {two_sided} of intermittent bugs"
    );
    assert!(
        cost < 40.0,
        "the two-sided model took {cost} executions on average"
    );
}

/// The tally of a hypothesis is the executions as it sees them: on the
/// versions at or after its culprit, and on the ones before.
#[test]
fn tally_splits_the_runs_by_hypothesis() {
    let mut hunt = Hunt::linear(6, Noise::flaky(0.2));
    for (node, outcome) in [
        (1, Outcome::Pass),
        (2, Outcome::Fail),
        (3, Outcome::Fail),
        (3, Outcome::Pass),
        (5, Outcome::Fail),
    ] {
        hunt.record(node, outcome);
    }
    assert_eq!(
        hunt.tally(&Hypothesis::Culprit(3)),
        Tally {
            broken_fails: 2,
            broken_passes: 1,
            healthy_fails: 1,
            healthy_passes: 1,
        }
    );
    assert_eq!(
        hunt.tally(&Hypothesis::NoCulprit),
        Tally {
            broken_fails: 0,
            broken_passes: 0,
            healthy_fails: 3,
            healthy_passes: 2,
        }
    );
    hunt.undo();
    assert_eq!(hunt.tally(&Hypothesis::Culprit(3)).broken_fails, 1);
}

/// Runs `trials` hunts over `n` suspects on a test that fails by chance on
/// `flake_rate` of its runs and always fails once broken. With a culprit, it
/// sits at a random suspect. Returns the share of hunts that end with the
/// right verdict, and the mean number of executions.
fn flaky_hunts(
    n: usize,
    trials: usize,
    flake_rate: f64,
    with_culprit: bool,
    configure: impl Fn(&mut Hunt<LinearGraph>),
    noise: Noise,
) -> (f64, f64) {
    let mut rng = Rng(0xF1A4E);
    let mut correct = 0;
    let mut executions = 0;
    for _ in 0..trials {
        let culprit = with_culprit.then(|| rng.below(n));
        let mut sim = SimulatedTest {
            culprit,
            fail_healthy: flake_rate,
            fail_broken: 1.0,
            rng: Rng(rng.next_u64()),
        };
        let mut hunt = Hunt::linear(n, noise);
        hunt.set_threshold(0.99);
        configure(&mut hunt);
        let report = hunt.run(1, 500, |probes| sim.batch(probes));
        correct += (report.reason == StopReason::ThresholdReached
            && verdict_matches(&report.verdict, &sim.truth())) as usize;
        executions += report.executions;
    }
    (
        correct as f64 / trials as f64,
        executions as f64 / trials as f64,
    )
}

/// The flake rate with a Beta prior, and a broken version that always fails.
fn flake_rate_learned() -> Noise {
    Noise {
        fail_when_healthy: Rate::beta_mean(0.1, 4.0),
        fail_when_broken: Rate::Fixed(1.0),
    }
}

/// A flake rate that is given and wrong costs answers; one that is learned
/// costs executions. On a test that flakes on 20% of its runs, a search told
/// 1% is wrong in about one hunt out of eight at a threshold of 0.99. One
/// that learns the rate is right, and on a test that never flakes it pays
/// for that with a few executions over what a bisection takes.
#[test]
fn a_learned_flake_rate_survives_a_flakier_test() {
    let (n, trials) = (30, 300);
    let plain = |_: &mut Hunt<LinearGraph>| {};

    let (told_too_low, _) = flaky_hunts(n, trials, 0.2, true, plain, Noise::flaky(0.01));
    let (learned, cost) = flaky_hunts(n, trials, 0.2, true, plain, flake_rate_learned());
    assert!(
        told_too_low < 0.95,
        "a flake rate of 1% was right in {told_too_low} of hunts on a test that flakes at 20%"
    );
    assert!(
        learned >= 0.98,
        "a learned flake rate was right in only {learned} of hunts"
    );
    assert!(cost < 15.0, "a learned flake rate took {cost} executions");

    let (steady, cost) = flaky_hunts(n, trials, 0.0, true, plain, flake_rate_learned());
    assert_eq!(steady, 1.0);
    assert!(
        cost < 10.0,
        "a learned flake rate took {cost} executions on a test that never flakes"
    );
}

/// With one suspect's worth of prior, "no culprit" starts out nearly ruled
/// out in a long range, and a few flakes at the newest version pass for a
/// culprit. A prior that does not shrink with the range guards against that,
/// for about one execution more when there is a culprit.
#[test]
fn a_larger_no_culprit_prior_guards_against_pure_flakes() {
    let (n, trials) = (30, 300);
    let one_suspect = |_: &mut Hunt<LinearGraph>| {};
    let a_quarter = |hunt: &mut Hunt<LinearGraph>| hunt.set_no_culprit_weight(30.0 * 0.25 / 0.75);

    let (light, _) = flaky_hunts(n, trials, 0.2, false, one_suspect, flake_rate_learned());
    let (heavy, _) = flaky_hunts(n, trials, 0.2, false, a_quarter, flake_rate_learned());
    assert!(
        heavy >= 0.98,
        "a prior of 25% saw through only {heavy} of pure flakes"
    );
    assert!(
        light < heavy,
        "one suspect's worth of prior saw through {light} of pure flakes, a quarter {heavy}"
    );

    let (_, cost_light) = flaky_hunts(n, trials, 0.2, true, one_suspect, flake_rate_learned());
    let (found, cost_heavy) = flaky_hunts(n, trials, 0.2, true, a_quarter, flake_rate_learned());
    assert!(
        found >= 0.98,
        "a prior of 25% found only {found} of culprits"
    );
    assert!(
        cost_heavy < cost_light + 2.0,
        "a prior of 25% took {cost_heavy} executions, against {cost_light}"
    );
}

/// Runs `trials` hunts over `n` suspects that learn both rates, on a test
/// that fails on `fail_healthy` of its runs without the bug and on
/// `fail_broken` with it. Returns how many named the right culprit, how
/// many ended with "no culprit", and the mean number of executions.
fn learning_hunts(
    n: usize,
    trials: usize,
    (fail_healthy, fail_broken): (f64, f64),
    with_culprit: bool,
    min_change: f64,
    budget: usize,
) -> (usize, usize, f64) {
    let mut rng = Rng(0x5EED);
    let (mut right, mut none, mut executions) = (0, 0, 0);
    for _ in 0..trials {
        let culprit = with_culprit.then(|| rng.below(n));
        let mut sim = SimulatedTest {
            culprit,
            fail_healthy,
            fail_broken,
            rng: Rng(rng.next_u64()),
        };
        let mut hunt = Hunt::linear(n, Noise::learned());
        hunt.set_no_culprit_weight(n as f64 * 0.25 / 0.75);
        hunt.set_min_change(min_change);
        let report = hunt.run(1, budget, |probes| sim.batch(probes));
        executions += report.executions;
        if report.reason != StopReason::ThresholdReached {
            continue;
        }
        match report.verdict {
            Conclusion::Culprit { node, .. } => right += (Some(node) == culprit) as usize,
            Conclusion::NoCulprit { .. } => none += 1,
            _ => {}
        }
    }
    (right, none, executions as f64 / trials as f64)
}

/// A search that learns both rates cannot settle on "no culprit" alone: a
/// culprit that changes next to nothing explains the same executions. Told
/// how small a change is too small to matter, it ends by itself, sooner on a
/// test that is steady than on one that flakes.
#[test]
fn a_search_that_learns_both_rates_ends_when_nothing_changes() {
    let (n, trials) = (40, 20);

    let (_, none, _) = learning_hunts(n, trials, (0.0, 1.0), false, 0.0, 120);
    assert_eq!(none, 0, "ended with no culprit without a min_change");

    let (right, none, steady) = learning_hunts(n, trials, (0.0, 1.0), false, 0.2, 120);
    assert_eq!((right, none), (0, trials));
    assert!(steady < 35.0, "{steady} executions on a steady test");

    let (right, none, flaky) = learning_hunts(n, trials, (0.1, 1.0), false, 0.2, 600);
    assert_eq!(right, 0, "named a culprit where there is none");
    assert!(none >= trials - 1, "only {none} ended with no culprit");
    assert!(
        flaky > steady,
        "{flaky} executions on a flaky test, {steady} on a steady one"
    );
}

/// The same margin leaves a hunt with something to find alone: a bug that
/// shows on 60% of the runs of a test that flakes on 20% of them is 40
/// points of change, and is named as often as without the margin.
#[test]
fn a_min_change_does_not_hide_a_culprit() {
    let (n, trials) = (40, 30);
    let (without, _, _) = learning_hunts(n, trials, (0.2, 0.6), true, 0.0, 800);
    let (with, none, _) = learning_hunts(n, trials, (0.2, 0.6), true, 0.2, 800);
    assert!(
        with >= trials - 2,
        "only {with} of {trials} named the culprit"
    );
    assert!(
        with + 1 >= without,
        "{with} with the margin, {without} without"
    );
    assert!(none <= 1, "{none} hunts took a culprit for no change");
}

/// How likely it is that nothing changes, in the cases that can be worked
/// out by hand.
#[test]
fn unchanged_probability_follows_the_rates() {
    // Rates that are given are taken at their word: only "no culprit"
    // counts as no change.
    let mut told = Hunt::linear(8, Noise::error_rates(0.1, 0.8));
    told.record(7, Outcome::Pass);
    let no_culprit = *told.posterior().unwrap().last().unwrap();
    assert_eq!(told.unchanged_probability(0.5), Some(no_culprit));
    told.set_min_change(0.5);
    assert_eq!(told.conclusion(), None);

    // Before any execution, two rates that could be anything are probably
    // not within 0.2 of each other.
    let mut learning = Hunt::linear(8, Noise::learned());
    let before = learning.unchanged_probability(0.2).unwrap();
    assert!(before < 0.6, "{before}");
    // Passes at both ends put every culprit's two rates near each other.
    for _ in 0..30 {
        learning.record(7, Outcome::Pass);
        learning.record(0, Outcome::Pass);
    }
    let after = learning.unchanged_probability(0.2).unwrap();
    assert!(after > 0.99, "{after}");
    assert_eq!(learning.conclusion(), None, "off until a min_change is set");
    learning.set_min_change(0.2);
    assert!(matches!(
        learning.conclusion(),
        Some(Conclusion::NoCulprit { confidence }) if confidence == after
    ));
    // A margin of nothing makes every culprit a change, but for the one
    // that breaks every version: no execution can tell that from "no
    // culprit".
    let post = learning.posterior().unwrap();
    let one_rate = post[8] + post[0];
    let none = learning.unchanged_probability(0.0).unwrap();
    assert!((none - one_rate).abs() < 1e-12, "{none} vs {one_rate}");
}
