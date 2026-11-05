// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Pieces the fuzz targets share: IDs and packs built from fuzz input,
//! and a runtime for the directory backend.

#![allow(dead_code)]

use std::sync::OnceLock;

use arbitrary::Unstructured;
use blob_pack::{
    CompressionPolicy, Digest, DigestFunction, PackBuilder, PackConfig, PackId, PackMeta,
};
use bytes::Bytes;

/// `len` incompressible bytes from `seed`.
pub fn noise(seed: u64, len: usize) -> Vec<u8> {
    let mut state = seed | 1;
    let mut out = Vec::with_capacity(len + 8);
    while out.len() < len {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        out.extend_from_slice(&state.to_le_bytes());
    }
    out.truncate(len);
    out
}

/// Any pack ID.
pub fn any_id(u: &mut Unstructured) -> PackId {
    PackId::from_bytes(u.arbitrary().unwrap_or_default())
}

/// One of a few pack IDs over three shards, so operations collide.
pub fn few_id(u: &mut Unstructured) -> PackId {
    let n = u.int_in_range(0..=5u8).unwrap_or(0);
    let mut random = [0; 10];
    random[0] = n;
    random[9] = [0x00, 0x3c, 0xff][n as usize % 3];
    PackId::new(1_700_000_000_000 + n as u64, random).expect("in range")
}

/// The shards [`few_id`] uses.
pub const FEW_SHARDS: [u8; 3] = [0x00, 0x3c, 0xff];

fn config(compress: bool) -> PackConfig {
    PackConfig {
        target_len: 1 << 20,
        own_pack_min: 1 << 20,
        part_len: 1024,
        compression: compress.then(|| CompressionPolicy {
            sample_len: 512,
            ..Default::default()
        }),
        verify_digests: true,
    }
}

/// A real pack `id` of a few small blobs drawn from the input.
pub fn pack(u: &mut Unstructured, id: PackId) -> Bytes {
    let meta = PackMeta::new(id, u.arbitrary().unwrap_or(0));
    let mut builder =
        PackBuilder::new(meta, config(u.arbitrary().unwrap_or(false))).expect("valid");
    for _ in 0..u.int_in_range(0..=4).unwrap_or(0) {
        let len = u.int_in_range(0..=2000).unwrap_or(0);
        let data = if u.arbitrary().unwrap_or(false) {
            noise(u.arbitrary().unwrap_or(1), len)
        } else {
            vec![u.arbitrary().unwrap_or(b'a'); len]
        };
        let digest = Digest::of(DigestFunction::SHA256, &data).expect("supported");
        builder.add(digest, &data).expect("matching digest");
    }
    builder.finish().bytes
}

/// A single-blob pack `id` cut into parts of `part_len`, as for a
/// multipart upload.
pub fn streamed(u: &mut Unstructured, id: PackId, part_len: u64) -> (Bytes, Vec<Bytes>) {
    let len = u.int_in_range(0..=4000).unwrap_or(10);
    let data = noise(u.arbitrary().unwrap_or(1), len);
    let digest = Digest::of(DigestFunction::SHA256, &data).expect("supported");
    let config = PackConfig {
        part_len,
        ..config(false)
    };
    let mut writer =
        blob_pack::StreamWriter::new(PackMeta::new(id, 0), digest, &config).expect("valid");
    writer.write(&data).expect("within the size");
    let mut parts: Vec<Bytes> = Vec::new();
    while let Some(part) = writer.next_part() {
        parts.push(part.bytes);
    }
    parts.extend(
        writer
            .finish()
            .expect("complete")
            .parts
            .into_iter()
            .map(|p| p.bytes),
    );
    let whole: Vec<u8> = parts.iter().flat_map(|p| p.iter().copied()).collect();
    (whole.into(), parts)
}

/// The runtime the directory backend runs on.
pub fn runtime() -> &'static tokio::runtime::Runtime {
    static RT: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RT.get_or_init(|| {
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .expect("a runtime")
    })
}
