// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Simulated tests with a known answer: for trying a noise model out before
//! spending real executions on it, and for this crate's demo and tests.

use crate::hunt::{Conclusion, Hypothesis};
use crate::noise::Outcome;

/// SplitMix64: a tiny seedable PRNG so simulations need no dependencies and
/// always reproduce.
pub struct Rng(pub u64);

impl Rng {
    pub fn next_u64(&mut self) -> u64 {
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        z ^ (z >> 31)
    }

    pub fn next_f64(&mut self) -> f64 {
        (self.next_u64() >> 11) as f64 / (1u64 << 53) as f64
    }

    pub fn chance(&mut self, p: f64) -> bool {
        self.next_f64() < p
    }

    pub fn below(&mut self, n: usize) -> usize {
        (self.next_u64() % n as u64) as usize
    }
}

/// A simulated test over the linear range with known ground truth: suspects
/// at or after the culprit FAIL with `fail_broken`, healthy suspects FAIL
/// with `fail_healthy`.
pub struct SimulatedTest {
    pub culprit: Option<usize>,
    pub fail_healthy: f64,
    pub fail_broken: f64,
    pub rng: Rng,
}

impl SimulatedTest {
    pub fn observe(&mut self, suspect: usize) -> Outcome {
        let broken = self.culprit.is_some_and(|c| suspect >= c);
        let p = if broken {
            self.fail_broken
        } else {
            self.fail_healthy
        };
        if self.rng.chance(p) {
            Outcome::Fail
        } else {
            Outcome::Pass
        }
    }

    pub fn batch(&mut self, probes: &[usize]) -> Vec<(usize, Outcome)> {
        probes.iter().map(|&s| (s, self.observe(s))).collect()
    }

    pub fn truth(&self) -> Hypothesis<usize> {
        match self.culprit {
            Some(c) => Hypothesis::Culprit(c),
            None => Hypothesis::NoCulprit,
        }
    }
}

pub fn verdict_matches(conclusion: &Conclusion<usize>, truth: &Hypothesis<usize>) -> bool {
    match (conclusion, truth) {
        (Conclusion::Culprit { node, .. }, Hypothesis::Culprit(c)) => node == c,
        (Conclusion::NoCulprit { .. }, Hypothesis::NoCulprit) => true,
        _ => false,
    }
}
