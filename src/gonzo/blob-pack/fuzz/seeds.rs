// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Writes the fuzz targets' seed corpora: real packs (raw and zstd, empty,
//! single and multi-entry, streamed), entry inputs taken from them, and
//! byte strings for the structure-aware targets.
//!
//! Usage: fuzz-seeds packs|entries|structured OUT_DIR

use std::path::Path;

use blob_pack::*;

#[path = "common.rs"]
mod common;

fn text(len: usize) -> Vec<u8> {
    b"pack entry footer zstd range blob crc\n"
        .iter()
        .copied()
        .cycle()
        .take(len)
        .collect()
}

fn packs() -> Vec<(String, Vec<u8>)> {
    let meta = |n: u64| {
        PackMeta::new(
            PackId::new(1_700_000_000_000 + n, [n as u8; 10]).unwrap(),
            n,
        )
    };
    let small = PackConfig {
        target_len: 1 << 16,
        part_len: 4096,
        compression: Some(CompressionPolicy {
            sample_len: 4096,
            ..Default::default()
        }),
        ..Default::default()
    };
    let raw = PackConfig {
        compression: None,
        ..small.clone()
    };
    let cases: Vec<(&str, &PackConfig, Vec<Vec<u8>>)> = vec![
        ("empty", &raw, vec![]),
        ("raw-one", &raw, vec![common::noise(1, 40)]),
        (
            "raw-many",
            &raw,
            vec![vec![], common::noise(2, 5), common::noise(3, 300), vec![]],
        ),
        ("zstd-one", &small, vec![text(2000)]),
        (
            "mixed",
            &small,
            vec![
                text(500),
                common::noise(4, 200),
                vec![0; 100],
                vec![],
                text(9000),
            ],
        ),
    ];
    let mut out: Vec<(String, Vec<u8>)> = cases
        .into_iter()
        .enumerate()
        .map(|(i, (name, config, blobs))| {
            (
                name.to_string(),
                common::build(meta(i as u64), config, &blobs).bytes.to_vec(),
            )
        })
        .collect();
    for (name, blob) in [
        ("streamed-raw", common::noise(5, 9000)),
        ("streamed-zstd", text(9000)),
    ] {
        let parts = common::stream(meta(9), &small, &blob, &[1000]);
        out.push((name.to_string(), common::join(&parts).to_vec()));
    }
    out
}

/// One input for the entry target per entry of each seed pack: the
/// location, the size, flags 0 (the CRC as recorded), a split byte, the
/// stored bytes.
fn entries() -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    for (name, bytes) in packs() {
        let pack = Pack::verify(bytes.into()).unwrap();
        for (i, entry) in pack.entries().iter().enumerate() {
            let mut input = entry.location.to_bytes().to_vec();
            input.extend_from_slice(&entry.digest.size.to_le_bytes());
            input.push(0);
            input.push(i as u8 * 3);
            input.extend_from_slice(&pack.stored(i).unwrap());
            out.push((format!("{name}-{i}"), input));
        }
    }
    out
}

fn structured() -> Vec<(String, Vec<u8>)> {
    let mut out: Vec<(String, Vec<u8>)> = [16, 64, 256, 1024, 4096]
        .into_iter()
        .map(|n| (format!("noise-{n}"), common::noise(n as u64, n)))
        .collect();
    out.push(("zeros-256".into(), vec![0; 256]));
    out.push(("ones-256".into(), vec![0xff; 256]));
    out.extend(
        packs()
            .into_iter()
            .map(|(name, bytes)| (format!("pack-{name}"), bytes)),
    );
    out
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let [_, kind, dir] = &args[..] else {
        panic!("usage: fuzz-seeds packs|entries|structured OUT_DIR");
    };
    let seeds = match kind.as_str() {
        "packs" => packs(),
        "entries" => entries(),
        "structured" => structured(),
        other => panic!("unknown corpus {other}"),
    };
    let dir = Path::new(dir);
    std::fs::create_dir_all(dir).unwrap();
    for (name, bytes) in seeds {
        std::fs::write(dir.join(name), bytes).unwrap();
    }
}
