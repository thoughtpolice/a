// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The distribution of a rate that is being learned.
//!
//! The search itself never needs more of a `Beta` rate than its marginal
//! likelihood, which telescopes into sums of logarithms. Asking how far
//! apart two learned rates can still be takes the distribution function.

use crate::noise::Rate;

/// `ln Γ(x)` for `x > 0`, by the Lanczos approximation (g = 7, 9 terms),
/// good to about 15 digits.
fn ln_gamma(x: f64) -> f64 {
    const COEFFICIENTS: [f64; 9] = [
        0.999_999_999_999_809_9,
        676.520_368_121_885_1,
        -1_259.139_216_722_402_8,
        771.323_428_777_653_1,
        -176.615_029_162_140_6,
        12.507_343_278_686_905,
        -0.138_571_095_265_720_12,
        9.984_369_578_019_572e-6,
        1.505_632_735_149_311_6e-7,
    ];
    if x < 0.5 {
        // Reflection, to stay where the series converges.
        let pi = std::f64::consts::PI;
        return (pi / (pi * x).sin()).ln() - ln_gamma(1.0 - x);
    }
    let x = x - 1.0;
    let t = x + 7.5;
    let mut sum = COEFFICIENTS[0];
    for (i, coefficient) in COEFFICIENTS.iter().enumerate().skip(1) {
        sum += coefficient / (x + i as f64);
    }
    0.5 * (2.0 * std::f64::consts::PI).ln() + (x + 0.5) * t.ln() - t + sum.ln()
}

/// The distribution function of `Beta(a, b)` at `x`: the regularized
/// incomplete beta function `I_x(a, b)`.
pub(crate) fn beta_cdf(x: f64, a: f64, b: f64) -> f64 {
    if x <= 0.0 {
        return 0.0;
    }
    if x >= 1.0 {
        return 1.0;
    }
    let front =
        (ln_gamma(a + b) - ln_gamma(a) - ln_gamma(b) + a * x.ln() + b * (1.0 - x).ln()).exp();
    // The continued fraction converges fast below the mean, so above it the
    // mirror image is used.
    if x < (a + 1.0) / (a + b + 2.0) {
        front * continued_fraction(x, a, b) / a
    } else {
        1.0 - front * continued_fraction(1.0 - x, b, a) / b
    }
}

/// The continued fraction of the incomplete beta function, by the modified
/// Lentz method.
fn continued_fraction(x: f64, a: f64, b: f64) -> f64 {
    const TINY: f64 = 1e-300;
    let keep = |value: f64| if value.abs() < TINY { TINY } else { value };
    let mut c = 1.0;
    let mut d = 1.0 / keep(1.0 - (a + b) * x / (a + 1.0));
    let mut fraction = d;
    for m in 1..500 {
        let m = f64::from(m);
        let even = m * (b - m) * x / ((a + 2.0 * m - 1.0) * (a + 2.0 * m));
        d = 1.0 / keep(1.0 + even * d);
        c = keep(1.0 + even / c);
        fraction *= d * c;
        let odd = -(a + m) * (a + b + m) * x / ((a + 2.0 * m) * (a + 2.0 * m + 1.0));
        d = 1.0 / keep(1.0 + odd * d);
        c = keep(1.0 + odd / c);
        let step = d * c;
        fraction *= step;
        if (step - 1.0).abs() < 1e-13 {
            break;
        }
    }
    fraction
}

/// The probability that a rate is at most `x`, after `fails` and `passes`
/// on its side. A `Fixed` rate is where it was put, whatever was seen.
fn rate_cdf(rate: Rate, fails: u32, passes: u32, x: f64) -> f64 {
    match rate {
        Rate::Fixed(at) => {
            if x >= at {
                1.0
            } else {
                0.0
            }
        }
        Rate::Beta { alpha, beta } => {
            beta_cdf(x, alpha + f64::from(fails), beta + f64::from(passes))
        }
    }
}

/// The probability that the two rates are less than `margin` apart, after
/// the given `(fails, passes)` on each side.
///
/// The healthy rate is cut into cells, each weighted by the probability
/// that the rate falls in it, and the broken rate is asked how likely it is
/// to lie within the margin of the cell's middle. Only distribution
/// functions are used, so a density that is unbounded at 0 or 1, as that of
/// the Jeffreys prior is, does no harm.
pub(crate) fn within(
    healthy: Rate,
    healthy_runs: (u32, u32),
    broken: Rate,
    broken_runs: (u32, u32),
    margin: f64,
) -> f64 {
    let healthy_cdf = |x: f64| rate_cdf(healthy, healthy_runs.0, healthy_runs.1, x);
    let broken_cdf = |x: f64| rate_cdf(broken, broken_runs.0, broken_runs.1, x);
    // A rate that is fixed needs no cells: the other one is asked directly.
    match (healthy, broken) {
        (Rate::Fixed(healthy), Rate::Fixed(broken)) => {
            return if (healthy - broken).abs() < margin {
                1.0
            } else {
                0.0
            };
        }
        (Rate::Fixed(at), _) => return broken_cdf(at + margin) - broken_cdf(at - margin),
        (_, Rate::Fixed(at)) => return healthy_cdf(at + margin) - healthy_cdf(at - margin),
        _ => {}
    }
    const CELLS: usize = 64;
    let mut total = 0.0;
    let mut below = 0.0;
    for cell in 0..CELLS {
        let upper = (cell + 1) as f64 / CELLS as f64;
        let upto = healthy_cdf(upper);
        let weight = upto - below;
        below = upto;
        if weight <= 0.0 {
            continue;
        }
        let middle = (cell as f64 + 0.5) / CELLS as f64;
        total += weight * (broken_cdf(middle + margin) - broken_cdf(middle - margin));
    }
    total.clamp(0.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn close(a: f64, b: f64) -> bool {
        (a - b).abs() < 1e-9
    }

    #[test]
    fn ln_gamma_matches_factorials() {
        assert!(close(ln_gamma(1.0), 0.0));
        assert!(close(ln_gamma(5.0), 24f64.ln()));
        assert!(close(ln_gamma(0.5), std::f64::consts::PI.sqrt().ln()));
        assert!(close(ln_gamma(11.0), 3_628_800f64.ln()));
    }

    #[test]
    fn beta_cdf_matches_closed_forms() {
        for x in [0.01, 0.2, 0.5, 0.77, 0.99] {
            // Beta(1, 1) is uniform, Beta(2, 1) has density 2x, and
            // Beta(1, 3) is the minimum of three uniforms.
            assert!(close(beta_cdf(x, 1.0, 1.0), x));
            assert!(close(beta_cdf(x, 2.0, 1.0), x * x));
            assert!(close(beta_cdf(x, 1.0, 3.0), 1.0 - (1.0 - x).powi(3)));
            // The Jeffreys prior is the arcsine distribution.
            let arcsine = 2.0 / std::f64::consts::PI * x.sqrt().asin();
            assert!(close(beta_cdf(x, 0.5, 0.5), arcsine));
            // Swapping the parameters mirrors the distribution.
            assert!(close(
                beta_cdf(x, 3.5, 40.5),
                1.0 - beta_cdf(1.0 - x, 40.5, 3.5)
            ));
        }
        assert_eq!(beta_cdf(0.0, 2.0, 3.0), 0.0);
        assert_eq!(beta_cdf(1.0, 2.0, 3.0), 1.0);
        // Large counts: Beta(200.5, 800.5) sits tightly around 0.2.
        assert!(beta_cdf(0.15, 200.5, 800.5) < 1e-4);
        assert!(beta_cdf(0.25, 200.5, 800.5) > 1.0 - 1e-4);
    }

    #[test]
    fn within_matches_what_can_be_worked_out_by_hand() {
        let uniform = Rate::Beta {
            alpha: 1.0,
            beta: 1.0,
        };
        // Two independent uniforms are within m of each other with
        // probability 1 - (1 - m)^2.
        for margin in [0.1, 0.25, 0.5] {
            let expected = 1.0 - (1.0 - margin) * (1.0 - margin);
            let got = within(uniform, (0, 0), uniform, (0, 0), margin);
            assert!(
                (got - expected).abs() < 2e-3,
                "{margin}: {got} vs {expected}"
            );
        }
        // A fixed healthy rate of 0 leaves the broken rate alone to decide:
        // after 20 passes on Beta(1, 1), P(rate < 0.2) = 1 - 0.8^21.
        let got = within(Rate::Fixed(0.0), (0, 0), uniform, (0, 20), 0.2);
        assert!((got - (1.0 - 0.8f64.powi(21))).abs() < 1e-6, "{got}");
        // Rates that the runs put far apart are not close.
        let jeffreys = Rate::Beta {
            alpha: 0.5,
            beta: 0.5,
        };
        assert!(within(jeffreys, (1, 40), jeffreys, (30, 10), 0.2) < 1e-3);
        // Rates that the runs put together are.
        assert!(within(jeffreys, (20, 180), jeffreys, (22, 178), 0.2) > 0.999);
    }
}
