// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Writes the fuzz targets' seed corpora: keys and roots, real pack tails
//! for the commit check, and byte strings for the structure-aware targets.
//!
//! Usage: fuzz-seeds keys|tails|structured OUT_DIR

use std::path::Path;

use arbitrary::Unstructured;
use blob_pack::PackId;

#[path = "common.rs"]
mod common;

fn id(n: u8) -> PackId {
    PackId::new(1_700_000_000_000 + n as u64, [n; 10]).expect("in range")
}

/// Inputs for the key target: `arbitrary` reads a `String` as a length
/// and its bytes, so each seed spells a root, an ID and a tail.
fn keys() -> Vec<(String, Vec<u8>)> {
    let cases = [
        ("empty", "", "packs/0a/x"),
        ("root", "stores/main", "stores/main/packs/01/0123"),
        ("trailing", "a/b/", ".tmp.000.1"),
        ("dots", "a/../b", "packs/zz/"),
        ("pack", "", "packs/05/018bcfe5680505050505050505050505"),
    ];
    cases
        .iter()
        .map(|(name, root, tail)| {
            let mut input = Vec::new();
            input.extend_from_slice(&(root.len() as u32).to_le_bytes());
            input.extend_from_slice(root.as_bytes());
            input.extend_from_slice(id(5).as_bytes());
            input.push(3);
            input.extend_from_slice(&(tail.len() as u32).to_le_bytes());
            input.extend_from_slice(tail.as_bytes());
            (name.to_string(), input)
        })
        .collect()
}

/// Inputs for the check target: a flag, then a real pack's tail with its
/// claim and length, or bytes that build one.
fn tails() -> Vec<(String, Vec<u8>)> {
    let mut out = Vec::new();
    for n in 0..4u8 {
        let noise = common::noise(n as u64 + 1, 64 + 32 * n as usize);
        let mut u = Unstructured::new(&noise);
        let pack = common::pack(&mut u, id(n));
        let claim = cold_tier::PackClaim::of_pack(&pack).expect("a pack");
        let mut input = vec![1];
        input.extend_from_slice(id(n).as_bytes());
        input.extend_from_slice(&claim.len.to_le_bytes());
        input.extend_from_slice(&claim.footer_len.to_le_bytes());
        input.extend_from_slice(&claim.footer_crc32c.to_le_bytes());
        input.push(1);
        input.extend_from_slice(&pack[(claim.len - claim.tail_len()) as usize..]);
        out.push((format!("tail-{n}"), input));
        let mut built = vec![0];
        built.extend_from_slice(&noise);
        out.push((format!("built-{n}"), built));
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
    out.push(("ramp-512".into(), (0..512).map(|i| i as u8).collect()));
    out
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let [_, kind, dir] = &args[..] else {
        panic!("usage: fuzz-seeds keys|tails|structured OUT_DIR");
    };
    let seeds = match kind.as_str() {
        "keys" => keys(),
        "tails" => tails(),
        "structured" => structured(),
        other => panic!("unknown corpus {other}"),
    };
    let dir = Path::new(dir);
    std::fs::create_dir_all(dir).unwrap();
    for (name, bytes) in seeds {
        std::fs::write(dir.join(name), bytes).unwrap();
    }
}
