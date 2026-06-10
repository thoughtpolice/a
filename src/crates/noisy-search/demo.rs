// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A tour of every search the model subsumes.

use noisy_search::sim::{Rng, SimulatedTest, verdict_matches};
use noisy_search::{AdjacencyDag, Conclusion, Graph, Hunt, Hypothesis, Noise, Outcome, Rate};

#[global_allocator]
static GLOBAL_ALLOCATOR: mimalloc::MiMalloc = mimalloc::MiMalloc;

fn main() {
    println!("hunt: generalized noisy culprit finding");
    demo_flaky_culprit();
    demo_no_culprit();
    demo_learned_rates();
    demo_dag();
    demo_deterministic();
    demo_monte_carlo();
}

fn describe(verdict: &Conclusion<usize>) -> String {
    match verdict {
        Conclusion::Culprit { node, confidence } => {
            format!(
                "culprit is suspect {node} ({:.1}% confident)",
                confidence * 100.0
            )
        }
        Conclusion::NoCulprit { confidence } => {
            format!(
                "no culprit, the trigger was noise ({:.1}% confident)",
                confidence * 100.0
            )
        }
        Conclusion::Ambiguous {
            candidates,
            confidence,
        } => {
            format!(
                "one of {} hypotheses no probe can split ({:.1}% confident)",
                candidates.len(),
                confidence * 100.0
            )
        }
        Conclusion::Inconsistent => "evidence impossible under the noise model".to_string(),
    }
}

/// FACF's home turf: a real culprit hiding behind a 15% flake rate. Flaky
/// FAILs cost extra runs but cannot send the hunt down the wrong half the
/// way they derail a classic bisection.
fn demo_flaky_culprit() {
    println!("\n--- flaky test, real culprit (FACF model) ---\n");
    let (n, flake, culprit) = (20, 0.15, 13);
    println!(
        "  {n} suspects, {:.0}% flake rate; the true culprit is suspect {culprit}\n",
        flake * 100.0
    );
    let mut sim = SimulatedTest {
        culprit: Some(culprit),
        fail_healthy: flake,
        fail_broken: 1.0,
        rng: Rng(0xFACF),
    };
    let mut hunt = Hunt::linear(n, Noise::flaky(flake));
    let mut runs = 0;
    let report = hunt.run(1, 200, |probes| {
        let results = sim.batch(probes);
        for (s, o) in &results {
            runs += 1;
            println!("  run {runs:>2}: suspect {s:>2} -> {o:?}");
        }
        results
    });
    println!(
        "\n  verdict: {} after {} executions",
        describe(&report.verdict),
        report.executions
    );
}

/// The breakage that triggered the hunt was itself a flake. Under the FACF
/// model a broken test never passes, so passes where the failure was seen
/// rapidly favor the no-culprit hypothesis.
fn demo_no_culprit() {
    println!("\n--- flaky test, no culprit at all ---\n");
    let (n, flake) = (20, 0.15);
    println!(
        "  {n} suspects, {:.0}% flake rate; nothing is actually broken\n",
        flake * 100.0
    );
    let mut sim = SimulatedTest {
        culprit: None,
        fail_healthy: flake,
        fail_broken: 1.0,
        rng: Rng(0xF1A4E),
    };
    let mut hunt = Hunt::linear(n, Noise::flaky(flake));
    let report = hunt.run(1, 200, |probes| sim.batch(probes));
    println!(
        "  verdict: {} after {} executions",
        describe(&report.verdict),
        report.executions
    );
}

/// git bayesect's home turf: a perf regression that reproduces only 85% of
/// the time, on top of a 20% baseline flake rate -- and neither rate is
/// known up front. Beta knobs learn them during the hunt.
fn demo_learned_rates() {
    println!("\n--- perf regression, unknown rates (bayesect model) ---\n");
    let (n, culprit) = (40, 23);
    println!(
        "  {n} suspects; true rates: 20% fail when healthy, 85% when broken (unknown to the hunt)"
    );
    println!("  the true culprit is suspect {culprit}; probing 4 at a time\n");
    let mut sim = SimulatedTest {
        culprit: Some(culprit),
        fail_healthy: 0.20,
        fail_broken: 0.85,
        rng: Rng(0xBA7E5),
    };
    let mut hunt = Hunt::linear(n, Noise::learned());
    hunt.set_threshold(0.95);
    let report = hunt.run(4, 400, |probes| sim.batch(probes));
    println!(
        "  verdict: {} after {} executions in {} rounds",
        describe(&report.verdict),
        report.executions,
        report.rounds
    );
    if let Some((ph, pb)) = hunt.estimated_rates() {
        println!(
            "  learned rates: {:.0}% fail when healthy, {:.0}% when broken",
            ph * 100.0,
            pb * 100.0
        );
    }
    let set = hunt.credible_set(0.95);
    let labels: Vec<String> = set
        .iter()
        .map(|(h, p)| match h {
            Hypothesis::Culprit(s) => format!("s{s} {:.1}%", p * 100.0),
            Hypothesis::NoCulprit => format!("none {:.1}%", p * 100.0),
        })
        .collect();
    println!("  95% credible set: {}", labels.join(", "));
}

/// A merge-bearing DAG, searched directly -- no flattening. The culprit sits
/// on a side branch; ancestry decides which observations implicate it.
fn demo_dag() {
    println!("\n--- DAG with a merge, deterministic test ---\n");
    println!("  a-b-c---f-g   culprit is 'e', on the side branch");
    println!("     \\d-e/\n");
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
    let mut hunt = Hunt::new(dag.clone(), suspects, Noise::deterministic());
    let report = hunt.run(1, 50, |probes| {
        probes
            .iter()
            .map(|&node| {
                let outcome = if dag.is_ancestor(&"e", &node) {
                    Outcome::Fail
                } else {
                    Outcome::Pass
                };
                println!("  probe {node} -> {outcome:?}");
                (node, outcome)
            })
            .collect()
    });
    match report.verdict {
        Conclusion::Culprit { node, confidence } => {
            println!(
                "\n  verdict: culprit is '{node}' ({:.1}% confident)",
                confidence * 100.0
            )
        }
        other => println!("\n  verdict: {other:?}"),
    }
}

/// Both knobs Fixed at the extremes: the posterior support *is* the bisection
/// interval, every probe is the median, and log2(n) executions finish it.
fn demo_deterministic() {
    println!("\n--- deterministic test: plain binary search falls out ---\n");
    let (n, culprit) = (64usize, 41);
    let mut hunt = Hunt::linear(n, Noise::deterministic());
    hunt.set_no_culprit_weight(0.0);
    let mut probed = Vec::new();
    let report = hunt.run(1, 50, |probes| {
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
    println!("  {n} suspects, culprit {culprit}: probed {probed:?}");
    println!(
        "  verdict: {} in {} executions (log2({n}) = {})",
        describe(&report.verdict),
        report.executions,
        n.ilog2()
    );
}

/// Accuracy/cost across many simulated hunts, in the spirit of the FACF
/// paper's evaluation: 60% of ranges have a real culprit, 40% were flaky
/// triggers.
fn demo_monte_carlo() {
    println!("\n--- monte carlo: two-sided noise, known and learned ---\n");
    println!("  true rates everywhere: 20% fail when healthy, 85% when broken\n");
    let (trials, n) = (300, 50);
    let directional = Noise {
        fail_when_healthy: Rate::beta_mean(0.2, 2.0),
        fail_when_broken: Rate::beta_mean(0.8, 2.0),
    };
    // Symmetric Jeffreys priors cannot tell "no culprit" from "culprit with
    // an unchanged rate" (see Noise::learned), so that row plays bayesect's
    // game: a change point is known to exist.
    for (label, noise, no_culprit, culprit_share) in [
        (
            "known rates, mixed ranges",
            Noise::error_rates(0.20, 0.15),
            1.0,
            0.6,
        ),
        (
            "learned w/ directional priors, mixed",
            directional,
            1.0,
            0.6,
        ),
        (
            "learned w/ Jeffreys, culprit exists",
            Noise::learned(),
            0.0,
            1.0,
        ),
    ] {
        let mut rng = Rng(0x5EED ^ label.len() as u64);
        let mut correct = 0;
        let mut executions = 0usize;
        for t in 0..trials {
            let culprit = rng.chance(culprit_share).then(|| rng.below(n));
            let mut sim = SimulatedTest {
                culprit,
                fail_healthy: 0.20,
                fail_broken: 0.85,
                rng: Rng(0xC0FFEE ^ ((t as u64) << 8)),
            };
            let mut hunt = Hunt::linear(n, noise);
            hunt.set_threshold(0.95);
            hunt.set_no_culprit_weight(no_culprit);
            let report = hunt.run(2, 300, |probes| sim.batch(probes));
            correct += verdict_matches(&report.verdict, &sim.truth()) as usize;
            executions += report.executions;
        }
        println!(
            "  {label:<38} {:>5.1}% accurate, {:>5.1} mean executions",
            100.0 * correct as f64 / trials as f64,
            executions as f64 / trials as f64,
        );
    }
    println!("\n  ({trials} hunts per row, {n} suspects each)");
}
