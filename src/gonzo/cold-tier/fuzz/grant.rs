// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Node grants as they arrive from the network: a directory tier accepts
//! a grant only if it issued it unaltered, for the operation asked, and
//! refuses every grant built from input and every change to any field of
//! one it issued.

#![no_main]

// ASan must own allocations in address-sanitized targets so its redzones
// are effective; coverage-only targets use the repository allocator.
#[cfg(not(fozzie_asan))]
#[global_allocator]
static GLOBAL: mimalloc::MiMalloc = mimalloc::MiMalloc;

mod common;

use std::sync::OnceLock;
use std::time::{Duration, UNIX_EPOCH};

use arbitrary::Unstructured;
use cold_tier::{Access, ColdTier, DirOptions, DirTier, ErrorKind, Grant, Layout, Operation, Via};

const NODE: &[u8] = b"fuzz-node";

fn tier() -> &'static DirTier {
    static TIER: OnceLock<(tempfile::TempDir, DirTier)> = OnceLock::new();
    &TIER
        .get_or_init(|| {
            let temp = tempfile::tempdir().expect("a temporary directory");
            let options = DirOptions {
                node: NODE.to_vec(),
                grant_key: Some([9; 32]),
                ..Default::default()
            };
            let tier = DirTier::open(temp.path(), Layout::new("").expect("valid"), options)
                .expect("opens");
            (temp, tier)
        })
        .1
}

fn access(u: &mut Unstructured) -> Access {
    match u.int_in_range(0..=2u8).unwrap_or(0) {
        0 => Access::Read,
        1 => Access::Create,
        _ => Access::UploadPart {
            upload_id: u.arbitrary().unwrap_or_default(),
            part: u.int_in_range(1..=10_000).unwrap_or(1),
        },
    }
}

fn operation(access: &Access) -> Operation {
    match access {
        Access::Read => Operation::Read,
        Access::Create => Operation::Put,
        Access::UploadPart { .. } => Operation::UploadPart,
    }
}

fn run(data: &[u8]) {
    let mut u = Unstructured::new(data);
    let tier = tier();
    if u.arbitrary().unwrap_or(false) {
        // A grant made up from the input.
        let node = if u.arbitrary().unwrap_or(true) {
            NODE.to_vec()
        } else {
            u.arbitrary().unwrap_or_default()
        };
        let access = access(&mut u);
        let grant = Grant {
            pack: common::any_id(&mut u),
            access: access.clone(),
            expires_at: UNIX_EPOCH + Duration::from_millis(u.arbitrary::<u64>().unwrap_or(0) >> 16),
            via: Via::Node {
                node,
                token: u.arbitrary().unwrap_or_default(),
            },
        };
        let error = tier
            .check_grant(&grant, operation(&access))
            .expect_err("forged");
        assert!(matches!(
            error.kind(),
            ErrorKind::Refused | ErrorKind::Expired
        ));
        return;
    }

    // A grant the tier issued, then one field changed.
    let pack = common::any_id(&mut u);
    let granted = access(&mut u);
    let lifetime = Duration::from_secs(u.int_in_range(1..=7 * 24 * 3600).unwrap_or(3600));
    let grant = tier.grant(pack, granted.clone(), lifetime).expect("issues");
    tier.check_grant(&grant, operation(&granted))
        .expect("its own grant");
    let Via::Node { token, .. } = &grant.via else {
        panic!("a directory tier issues node grants");
    };
    let text = format!("{grant:?}");
    assert!(!text.contains(&hex_of(token)), "{text}");

    let mut altered = grant.clone();
    match u.int_in_range(0..=5u8).unwrap_or(0) {
        0 => {
            let mut bytes = *pack.as_bytes();
            let at = u.int_in_range(0..=15usize).unwrap_or(0);
            bytes[at] ^= u.int_in_range(1..=255u8).unwrap_or(1);
            altered.pack = blob_pack::PackId::from_bytes(bytes);
        }
        1 => altered.access = access(&mut u),
        2 => {
            let ms = u.int_in_range(1..=1u64 << 40).unwrap_or(1);
            altered.expires_at = if u.arbitrary().unwrap_or(true) {
                grant.expires_at + Duration::from_millis(ms)
            } else {
                grant.expires_at - Duration::from_millis(ms.min(1 << 30))
            };
        }
        3 => {
            let mut token = *token;
            let at = u.int_in_range(0..=31usize).unwrap_or(0);
            token[at] ^= u.int_in_range(1..=255u8).unwrap_or(1);
            altered.via = Via::Node {
                node: NODE.to_vec(),
                token,
            };
        }
        4 => {
            altered.via = Via::Node {
                node: u.arbitrary().unwrap_or_default(),
                token: *token,
            };
        }
        _ => {
            // Asked for another operation.
            let wanted = access(&mut u);
            if operation(&wanted) != operation(&granted) {
                let error = tier
                    .check_grant(&grant, operation(&wanted))
                    .expect_err("other op");
                assert_eq!(error.kind(), ErrorKind::Refused);
            }
            return;
        }
    }
    if altered != grant {
        let error = tier
            .check_grant(&altered, operation(&altered.access))
            .expect_err("altered");
        assert!(
            matches!(error.kind(), ErrorKind::Refused | ErrorKind::Expired),
            "{error}"
        );
        let text = format!("{error} {error:?}");
        assert!(!text.contains(&hex_of(token)), "{text}");
    }
}

fn hex_of(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fozzie::fuzz_target!(|data: &[u8]| {
    run(data);
});
