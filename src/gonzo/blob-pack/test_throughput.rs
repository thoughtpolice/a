// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Rough throughput of building and reading 32 MiB packs, run by hand in
//! release mode:
//!
//! ```console
//! $ buck2 test -c project.buildmode=release //src/gonzo/blob-pack:tests -- \
//!     --ignored throughput --nocapture
//! ```

use std::time::Instant;

use super::test_helpers::*;
use crate::*;

fn report(what: &str, bytes: u64, started: Instant) {
    let seconds = started.elapsed().as_secs_f64();
    println!(
        "{what:<44} {:>8.1} MiB/s ({:.1} ms)",
        bytes as f64 / (1 << 20) as f64 / seconds,
        seconds * 1000.0
    );
}

/// Blobs of `kind` of 64 KiB each, filling a 32 MiB pack.
fn blobs(kind: Kind) -> Vec<(Digest, Vec<u8>)> {
    (0..512)
        .map(|i| {
            let data = blob(kind, i, 64 * 1024);
            (blake3(&data), data)
        })
        .collect()
}

#[test]
#[ignore = "a measurement; run by hand in release mode"]
fn throughput() {
    let plan_config = PlanConfig::default();
    for (label, kind) in [("incompressible", Kind::Noise), ("text", Kind::Text)] {
        let blobs = blobs(kind);
        let total: u64 = blobs.iter().map(|(d, _)| d.size).sum();
        for verify in [false, true] {
            let config = PackConfig {
                verify_digests: verify,
                ..Default::default()
            };
            let started = Instant::now();
            let mut builder = PackBuilder::new(meta(1), config).unwrap();
            for (digest, data) in &blobs {
                builder.add(*digest, data).unwrap();
            }
            let pack = builder.finish();
            report(
                &format!("build {label}, verify digests {verify}"),
                total,
                started,
            );
            if !verify {
                continue;
            }
            println!("  pack {} bytes for {} of blobs", pack.bytes.len(), total);
            let started = Instant::now();
            let parsed = Pack::verify(pack.bytes.clone()).unwrap();
            report(
                &format!("verify CRCs {label}"),
                pack.bytes.len() as u64,
                started,
            );

            let started = Instant::now();
            for i in 0..parsed.entries().len() {
                parsed.read(i).unwrap();
            }
            report(&format!("read entries {label}"), total, started);

            let started = Instant::now();
            let reader = PackReader::open(pack.bytes.clone(), pack.bytes.len() as u64).unwrap();
            reader.read_all(&plan_config, false).unwrap();
            report(&format!("planned reads {label}"), total, started);

            let started = Instant::now();
            reader.read_all(&plan_config, true).unwrap();
            report(&format!("planned reads + BLAKE3 {label}"), total, started);
        }
        let data: Vec<u8> = blobs.iter().flat_map(|(_, d)| d.iter().copied()).collect();
        let digest = blake3(&data);
        let started = Instant::now();
        let (parts, _) = stream(meta(2), &PackConfig::default(), digest, &data, &[1 << 20]);
        report(
            &format!("stream 32 MiB {label} in 1 MiB writes"),
            total,
            started,
        );
        println!("  {} parts", parts.len());
    }
}
