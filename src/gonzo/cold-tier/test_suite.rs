// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The one suite every configuration passes: each backend, straight or
//! through grants, healthy or under faults. [`suite_tests!`] instantiates
//! it as separate tests, and [`run_all`] runs it in one, for the fault
//! scenarios whose budgets one test must own.

#![allow(dead_code)]

use std::sync::Arc;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use blob_pack::{MIN_PACK_LEN, PackId};
use bytes::Bytes;

use super::test_support::*;
use crate::*;

/// Ranges of a pack of `len` bytes worth reading, with what each selects
/// or `None` where the range starts at or past the end.
fn ranges(len: u64) -> Vec<(ByteRange, Option<std::ops::Range<u64>>)> {
    vec![
        (ByteRange::Offset(0), Some(0..len)),
        (ByteRange::Bounded(0..1), Some(0..1)),
        (ByteRange::Bounded(3..len / 2), Some(3..len / 2)),
        (ByteRange::Bounded(len - 1..len), Some(len - 1..len)),
        (ByteRange::Bounded(len - 5..len + 100), Some(len - 5..len)),
        (ByteRange::Offset(len - 7), Some(len - 7..len)),
        (ByteRange::Suffix(32), Some(len - 32..len)),
        (ByteRange::Suffix(len), Some(0..len)),
        (ByteRange::Suffix(len + 1000), Some(0..len)),
        (ByteRange::Bounded(len..len + 1), None),
        (ByteRange::Bounded(len + 10..len + 20), None),
        (ByteRange::Offset(len), None),
    ]
}

/// A holder for the grant tests: the configuration's own, or one that
/// can carry out its backend's grants.
pub fn grant_holder(env: &Env) -> Holder {
    if let Some(holder) = &env.holder {
        return holder.clone();
    }
    match &env.backend {
        Backend::Dir { tier, .. } => {
            Holder::new().with_proxy(Arc::new(Loopback::new([tier.clone()])))
        }
        Backend::S3 { .. } => Holder::new().with_presigned(
            s3_client::ClientBuilder::new()
                .with_timeout(Some(Duration::from_secs(30)))
                .build_presigned()
                .unwrap(),
        ),
    }
}

/// A pack reads back whole and by every kind of range, and stats report
/// its length; a missing pack is not found.
pub async fn put_read_stat(env: &Env) {
    let id = id(1);
    let bytes = pack(id, 1, 12, 3000);
    let len = bytes.len() as u64;
    env.put(id, bytes.clone()).await.unwrap();

    let stat = env.stat(id).await.unwrap().expect("the pack exists");
    assert_eq!(stat.len, len);
    assert!(stat.modified.is_some());
    for (range, expected) in ranges(len) {
        let read = env.read(id, range.clone()).await;
        match expected {
            Some(expected) => {
                let read = read.unwrap_or_else(|e| panic!("{range:?}: {e}"));
                assert_eq!(read.range, expected, "{range:?}");
                assert_eq!(read.pack_len, len);
                let (start, end) = (expected.start as usize, expected.end as usize);
                assert_eq!(read.bytes, bytes.slice(start..end), "{range:?}");
            }
            None => assert_kind(read, ErrorKind::InvalidRange),
        }
    }
    assert_kind(
        env.read(id, ByteRange::Bounded(5..5)).await,
        ErrorKind::Invalid,
    );
    assert_kind(env.read(id, ByteRange::Suffix(0)).await, ErrorKind::Invalid);

    let missing = self::id(2);
    assert_eq!(env.stat(missing).await.unwrap(), None);
    assert_kind(
        env.read(missing, ByteRange::Offset(0)).await,
        ErrorKind::NotFound,
    );
    assert_kind(
        env.read(missing, ByteRange::Suffix(32)).await,
        ErrorKind::NotFound,
    );
    assert_kind(env.put(missing, Bytes::new()).await, ErrorKind::Invalid);
    assert_eq!(env.stat(missing).await.unwrap(), None);
}

/// A pack ID is written once: a second put, of other bytes or the same,
/// finds the first and leaves it alone.
pub async fn puts_are_create_only(env: &Env) {
    let id = id(10);
    let first = pack(id, 10, 3, 500);
    env.put(id, first.clone()).await.unwrap();
    let other = pack(id, 11, 5, 900);
    assert_kind(env.put(id, other).await, ErrorKind::AlreadyExists);
    if !env.faulty {
        // Under faults, putting the same bytes again is indistinguishable
        // from a replay of the first put, which is a success.
        assert_kind(env.put(id, first.clone()).await, ErrorKind::AlreadyExists);
    }
    assert_eq!(env.read_whole(id).await.unwrap(), first);
}

/// Deleting removes a pack, and deleting what is not there succeeds.
pub async fn delete_is_idempotent(env: &Env) {
    let id = id(20);
    let bytes = pack(id, 20, 2, 100);
    env.put(id, bytes.clone()).await.unwrap();
    env.delete(id).await.unwrap();
    assert_eq!(env.stat(id).await.unwrap(), None);
    assert_kind(
        env.read(id, ByteRange::Offset(0)).await,
        ErrorKind::NotFound,
    );
    env.delete(id).await.unwrap();
    env.delete(self::id(21)).await.unwrap();
    // The store allows an ID again once its pack is gone; it is the leader
    // that never reuses one.
    env.put(id, bytes.clone()).await.unwrap();
    assert_eq!(env.read_whole(id).await.unwrap(), bytes);
}

/// Listings find every pack with its size and time, shard by shard and
/// over all 256, and report whatever else is in a shard.
pub async fn listing_finds_packs_and_reports_the_rest(env: &Env) {
    let shards = [0x00u8, 0x0a, 0x0a, 0x7f, 0xff];
    let mut written = Vec::new();
    for (n, &shard) in shards.iter().enumerate() {
        let id = id_in(30 + n as u64, shard);
        let bytes = pack(id, 30 + n as u64, n + 1, 700);
        env.put(id, bytes.clone()).await.unwrap();
        written.push((id, bytes.len() as u64));
    }
    written.sort();

    // Things in a shard that are not packs.
    let layout = env.layout();
    let wrong_shard = format!("{}{}", layout.shard_prefix(0x0a), id_in(99, 0x0b));
    let foreign = [
        format!("{}not-a-pack", layout.shard_prefix(0x0a)),
        format!("{}{}", layout.shard_prefix(0x0a), "0".repeat(31)),
        format!(
            "{}{}",
            layout.shard_prefix(0x0a),
            id_in(98, 0x0a).to_string().to_uppercase()
        ),
        wrong_shard,
    ];
    let temporary = format!("{}{TEMP_PREFIX}left-behind", layout.shard_prefix(0x7f));
    for key in foreign.iter().chain([&temporary]) {
        env.plant(key, b"stray").await;
    }

    let shard = env.list_shard(0x0a).await.unwrap();
    let ids: Vec<PackId> = shard.packs.iter().map(|l| l.id).collect();
    let expected: Vec<PackId> = written
        .iter()
        .map(|(id, _)| *id)
        .filter(|id| id.shard() == 0x0a)
        .collect();
    assert_eq!(ids, expected);
    let mut other: Vec<&str> = shard.other.iter().map(|o| o.key.as_str()).collect();
    other.sort();
    let mut planted: Vec<&str> = foreign.iter().map(String::as_str).collect();
    planted.sort();
    assert_eq!(other, planted);
    assert!(shard.other.iter().all(|o| !o.temporary && o.len == 5));

    let with_temp = env.list_shard(0x7f).await.unwrap();
    assert_eq!(with_temp.packs.len(), 1);
    assert_eq!(with_temp.other.len(), 1);
    assert_eq!(with_temp.other[0].key, temporary);
    assert!(with_temp.other[0].temporary);
    assert_eq!(env.list_shard(0x55).await.unwrap(), Listing::default());

    let all = env.list_all().await.unwrap();
    let found: Vec<(PackId, u64)> = all.packs.iter().map(|l| (l.id, l.len)).collect();
    assert_eq!(found, written);
    assert!(all.packs.iter().all(|l| l.modified.is_some()));
    assert_eq!(all.other.len(), foreign.len() + 1);
}

/// A large pack goes up in parts, in any order, a part uploaded again
/// replacing the first, and comes back whole and checked.
pub async fn multipart_uploads(env: &Env) {
    let id = id(40);
    let (bytes, parts) = streamed_pack(id, 40, 2 * env.part_len as usize + 1000, env.part_len);
    assert_eq!(parts.len(), 3);
    let upload = env.create_upload(id).await.unwrap();
    assert_eq!(upload.pack, id);
    // Nothing is visible until the upload completes.
    assert_eq!(env.stat(id).await.unwrap(), None);

    let mut tags = vec![None, None, None];
    for i in [2usize, 0, 1] {
        tags[i] = Some(
            env.upload_part(&upload, i as u32 + 1, parts[i].clone())
                .await
                .unwrap(),
        );
    }
    // A part uploaded again replaces what was there.
    let wrong = Bytes::from(noise(41, parts[1].len()));
    env.upload_part(&upload, 2, wrong).await.unwrap();
    tags[1] = Some(env.upload_part(&upload, 2, parts[1].clone()).await.unwrap());
    let tags: Vec<PartTag> = tags.into_iter().map(Option::unwrap).collect();
    assert_eq!(tags.iter().map(|t| t.number).collect::<Vec<_>>(), [1, 2, 3]);
    assert_eq!(env.stat(id).await.unwrap(), None);

    env.complete(&upload, &tags, &bytes).await.unwrap();
    assert_eq!(env.read_whole(id).await.unwrap(), bytes);
    let footer = env.check(id, &claim(&bytes)).await.unwrap();
    assert_eq!(footer.meta.id, id);
    assert_eq!(footer.entries.len(), 1);
    // The upload is consumed.
    assert_kind(
        env.upload_part(&upload, 1, parts[0].clone()).await,
        ErrorKind::NotFound,
    );
    env.abort(&upload).await.unwrap();

    // A pack of one part.
    let small = self::id(42);
    let (bytes, parts) = streamed_pack(small, 42, 3000, env.part_len);
    assert_eq!(parts.len(), 1);
    env.multipart(small, &bytes, &parts).await.unwrap();
    assert_eq!(env.read_whole(small).await.unwrap(), bytes);
}

/// Uploads that cannot complete fail as S3's do, and leave nothing.
pub async fn multipart_misuse(env: &Env) {
    let id = id(50);
    let (bytes, parts) = streamed_pack(id, 50, env.part_len as usize + 500, env.part_len);
    assert_eq!(parts.len(), 2);
    let len = bytes.len() as u64;
    let upload = env.create_upload(id).await.unwrap();
    let one = env.upload_part(&upload, 1, parts[0].clone()).await.unwrap();
    let two = env.upload_part(&upload, 2, parts[1].clone()).await.unwrap();

    // Misnumbered, empty and unknown-part lists are refused.
    for list in [
        vec![],
        vec![two.clone(), one.clone()],
        vec![
            one.clone(),
            PartTag {
                number: 3,
                ..two.clone()
            },
        ],
    ] {
        assert_kind(
            env.tier.complete_upload(&upload, &list, len).await,
            ErrorKind::Invalid,
        );
    }
    // A tag that is not the part's.
    let forged = PartTag {
        e_tag: one.e_tag.replace(|c: char| c.is_ascii_hexdigit(), "0"),
        ..one.clone()
    };
    assert_kind(
        env.tier
            .complete_upload(&upload, &[forged, two.clone()], len)
            .await,
        ErrorKind::Invalid,
    );
    // A part never uploaded.
    let three = PartTag {
        number: 3,
        e_tag: two.e_tag.clone(),
    };
    assert_kind(
        env.tier
            .complete_upload(&upload, &[one.clone(), two.clone(), three], len)
            .await,
        ErrorKind::Invalid,
    );
    assert_kind(
        env.tier.upload_part(&upload, 0, parts[0].clone()).await,
        ErrorKind::Invalid,
    );
    assert_kind(
        env.tier
            .upload_part(&upload, MAX_PARTS + 1, parts[0].clone())
            .await,
        ErrorKind::Invalid,
    );
    assert_eq!(env.stat(id).await.unwrap(), None);

    // A part but the last under the smallest part size.
    let small = Bytes::from(noise(51, 1000));
    let tiny = env.upload_part(&upload, 1, small).await.unwrap();
    assert_kind(
        env.tier
            .complete_upload(&upload, &[tiny, two.clone()], len)
            .await,
        ErrorKind::Invalid,
    );

    // Aborting ends the upload, and aborting again succeeds.
    env.abort(&upload).await.unwrap();
    env.abort(&upload).await.unwrap();
    assert_kind(
        env.upload_part(&upload, 1, parts[0].clone()).await,
        ErrorKind::NotFound,
    );
    let one = PartTag { number: 1, ..one };
    assert_kind(
        env.complete(&upload, &[one, two], &bytes).await,
        ErrorKind::NotFound,
    );
    assert_eq!(env.stat(id).await.unwrap(), None);

    // An upload never made.
    let unknown = Upload {
        upload_id: format!("{}.0000000000000000", id),
        ..upload.clone()
    };
    assert_kind(
        env.upload_part(&unknown, 1, parts[0].clone()).await,
        ErrorKind::NotFound,
    );
    env.abort(&unknown).await.unwrap();

    // Completing onto a pack fails, keeps the pack and leaves the upload.
    let existing = self::id(52);
    let first = pack(existing, 52, 2, 100);
    env.put(existing, first.clone()).await.unwrap();
    let upload = env.create_upload(existing).await.unwrap();
    let tags = vec![
        env.upload_part(&upload, 1, parts[0].clone()).await.unwrap(),
        env.upload_part(&upload, 2, parts[1].clone()).await.unwrap(),
    ];
    assert_kind(
        env.complete(&upload, &tags, &bytes).await,
        ErrorKind::AlreadyExists,
    );
    assert_eq!(env.read_whole(existing).await.unwrap(), first);
    env.abort(&upload).await.unwrap();
}

/// The commit check accepts exactly the pack claimed.
pub async fn commit_check(env: &Env) {
    let id = id(60);
    let bytes = pack(id, 60, 20, 2000);
    let good = claim(&bytes);
    assert_kind(env.check(id, &good).await, ErrorKind::NotFound);
    env.put(id, bytes.clone()).await.unwrap();
    let footer = env.check(id, &good).await.unwrap();
    let parsed = blob_pack::Pack::verify(bytes.clone()).unwrap();
    assert_eq!(&footer, parsed.footer());

    for wrong in [
        PackClaim {
            len: good.len + 1,
            ..good
        },
        PackClaim {
            len: good.len - 1,
            ..good
        },
        PackClaim {
            footer_crc32c: good.footer_crc32c ^ 1,
            ..good
        },
        PackClaim {
            footer_len: good.footer_len + 62,
            ..good
        },
    ] {
        assert_kind(env.check(id, &wrong).await, ErrorKind::Mismatch);
    }
    for impossible in [
        PackClaim {
            len: MIN_PACK_LEN - 1,
            ..good
        },
        PackClaim {
            footer_len: 3,
            ..good
        },
        PackClaim {
            footer_len: good.len,
            ..good
        },
    ] {
        assert_kind(env.check(id, &impossible).await, ErrorKind::Invalid);
    }

    // Another pack's bytes under this ID: its footer names the other.
    let other = self::id(61);
    let theirs = pack(other, 61, 20, 2000);
    let impostor = self::id(62);
    env.put(impostor, theirs.clone()).await.unwrap();
    assert_kind(
        env.check(impostor, &claim(&theirs)).await,
        ErrorKind::Mismatch,
    );

    // Bytes that are not a pack at all, and a pack cut short.
    let garbage = self::id(63);
    env.put(garbage, Bytes::from(noise(63, bytes.len())))
        .await
        .unwrap();
    assert_kind(env.check(garbage, &good).await, ErrorKind::Mismatch);
    let short = self::id(64);
    let cut = pack(short, 64, 20, 2000);
    env.put(short, cut.slice(..cut.len() - 1)).await.unwrap();
    assert_kind(env.check(short, &claim(&cut)).await, ErrorKind::Mismatch);
}

/// Grants work for what they grant and nothing else.
pub async fn grants_used_and_misused(env: &Env) {
    let holder = grant_holder(env);
    let tier = env.tier.as_ref();
    let id = id(70);
    let bytes = pack(id, 70, 6, 3000);
    let len = bytes.len() as u64;

    // Create, then commit after checking.
    let create = tier.grant(id, Access::Create, HOUR).unwrap();
    assert_eq!(create.pack, id);
    let (put, _) = env
        .definite("put", || holder.put(&create, bytes.clone()))
        .await;
    match put {
        Ok(()) => {}
        // A replay of this put found itself; the check settles it.
        Err(e) if env.faulty && e.kind() == ErrorKind::AlreadyExists => {}
        Err(e) => panic!("{e}"),
    }
    env.check(id, &claim(&bytes)).await.unwrap();

    // A read grant reads any range.
    let read = tier.grant(id, Access::Read, HOUR).unwrap();
    for (range, expected) in ranges(len) {
        let (got, _) = env
            .definite("read", || holder.read(&read, range.clone()))
            .await;
        match expected {
            Some(expected) => {
                let got = got.unwrap();
                assert_eq!(got.range, expected);
                assert_eq!(got.pack_len, len);
                assert_eq!(
                    got.bytes,
                    bytes.slice(expected.start as usize..expected.end as usize)
                );
            }
            None => assert_kind(got, ErrorKind::InvalidRange),
        }
    }

    // A create grant over a pack finds it, and leaves it alone.
    let again = tier.grant(id, Access::Create, HOUR).unwrap();
    let (result, _) = env
        .definite("put", || holder.put(&again, Bytes::from(noise(71, 500))))
        .await;
    assert_kind(result, ErrorKind::AlreadyExists);
    assert_eq!(env.read_whole(id).await.unwrap(), bytes);

    // Grants used for something else are refused before anything is sent.
    assert_kind(holder.put(&read, bytes.clone()).await, ErrorKind::Refused);
    assert_kind(
        holder.upload_part(&read, bytes.clone()).await,
        ErrorKind::Refused,
    );
    assert_kind(
        holder.read(&create, ByteRange::Offset(0)).await,
        ErrorKind::Refused,
    );

    // Altered grants are refused: relabeled, redirected, or extended.
    let fresh = self::id(72);
    let relabeled = Grant {
        access: Access::Create,
        ..tier.grant(fresh, Access::Read, HOUR).unwrap()
    };
    assert_kind(
        holder.put(&relabeled, bytes.clone()).await,
        ErrorKind::Refused,
    );
    let redirected = Grant {
        pack: fresh,
        ..tier.grant(id, Access::Read, HOUR).unwrap()
    };
    assert_kind(
        holder.read(&redirected, ByteRange::Offset(0)).await,
        ErrorKind::Refused,
    );
    let as_part = Grant {
        access: Access::UploadPart {
            upload_id: "u".into(),
            part: 1,
        },
        ..tier.grant(fresh, Access::Create, HOUR).unwrap()
    };
    assert_kind(
        holder.upload_part(&as_part, bytes.clone()).await,
        ErrorKind::Refused,
    );
    assert_eq!(env.stat(fresh).await.unwrap(), None);

    // An expired grant is refused, by the holder's clock first.
    let aged = Grant {
        expires_at: UNIX_EPOCH + Duration::from_secs(1),
        ..tier.grant(id, Access::Read, HOUR).unwrap()
    };
    assert_kind(
        holder.read(&aged, ByteRange::Offset(0)).await,
        ErrorKind::Expired,
    );
    let aged = Grant {
        expires_at: SystemTime::now() - Duration::from_secs(1),
        ..tier.grant(fresh, Access::Create, HOUR).unwrap()
    };
    assert_kind(holder.put(&aged, bytes.clone()).await, ErrorKind::Expired);
    assert_eq!(env.stat(fresh).await.unwrap(), None);

    // Lifetimes are a second to a week.
    for lifetime in [
        Duration::ZERO,
        Duration::from_millis(999),
        MAX_GRANT_LIFETIME * 2,
    ] {
        assert_kind(tier.grant(id, Access::Read, lifetime), ErrorKind::Invalid);
    }
    let grant = tier
        .grant(id, Access::Read, Duration::from_secs(60))
        .unwrap();
    let left = grant.expires_at.duration_since(SystemTime::now()).unwrap();
    assert!(
        left <= Duration::from_secs(60) && left > Duration::from_secs(50),
        "{left:?}"
    );

    // Part grants upload parts, and only to an open upload.
    let big = self::id(73);
    let (whole, parts) = streamed_pack(big, 73, env.part_len as usize + 100, env.part_len);
    let upload = env.create_upload(big).await.unwrap();
    let mut tags = Vec::new();
    for (i, part) in parts.iter().enumerate() {
        let access = Access::UploadPart {
            upload_id: upload.upload_id.clone(),
            part: i as u32 + 1,
        };
        let grant = tier.grant(big, access, HOUR).unwrap();
        let (tag, _) = env
            .definite("upload part", || holder.upload_part(&grant, part.clone()))
            .await;
        tags.push(tag.unwrap());
    }
    env.complete(&upload, &tags, &whole).await.unwrap();
    env.check(big, &claim(&whole)).await.unwrap();
    let access = Access::UploadPart {
        upload_id: upload.upload_id.clone(),
        part: 1,
    };
    let late = tier.grant(big, access, HOUR).unwrap();
    let (result, _) = env
        .definite("upload part", || {
            holder.upload_part(&late, parts[0].clone())
        })
        .await;
    assert_kind(result, ErrorKind::NotFound);

    // Neither Debug output nor errors show what grants access.
    for grant in [&read, &create, &late] {
        let debug = format!("{grant:?}");
        match &grant.via {
            Via::Presigned(request) => {
                let query = request.url.split_once('?').unwrap().1;
                assert!(!debug.contains(query), "{debug}");
                assert!(!debug.contains("X-Amz-Signature"), "{debug}");
            }
            Via::Node { token, .. } => assert!(!debug.contains(&hex::encode(token)), "{debug}"),
        }
    }
    let error = holder.put(&relabeled, bytes.clone()).await.unwrap_err();
    let text = format!("{error} {error:?}");
    assert!(!text.contains("X-Amz-Signature"), "{text}");
}

/// Of concurrent puts of one ID, exactly one wins and the rest find it.
pub async fn concurrent_puts_of_one_id(env: &Env) {
    let id = id(80);
    let candidates: Vec<Bytes> = (0..12).map(|n| pack(id, 800 + n, 3, 2000)).collect();
    let results =
        futures::future::join_all(candidates.iter().map(|b| env.put(id, b.clone()))).await;
    let winners: Vec<usize> = (0..results.len()).filter(|&i| results[i].is_ok()).collect();
    assert_eq!(winners.len(), 1, "{results:?}");
    for (i, result) in results.iter().enumerate() {
        if i != winners[0] {
            assert_eq!(
                result.as_ref().unwrap_err().kind(),
                ErrorKind::AlreadyExists
            );
        }
    }
    assert_eq!(env.read_whole(id).await.unwrap(), candidates[winners[0]]);
}

/// A read racing a delete reads the whole pack or finds nothing.
pub async fn reads_race_deletes(env: &Env) {
    for round in 0..4u64 {
        let id = id(90 + round);
        let bytes = pack(id, 90 + round, 30, 4000);
        env.put(id, bytes.clone()).await.unwrap();
        let readers = (0..16).map(|n| {
            let range = if n % 2 == 0 {
                ByteRange::Offset(0)
            } else {
                ByteRange::Suffix(1 + n * 100)
            };
            async move { (range.clone(), env.read_once(id, range).await) }
        });
        let delete = async {
            tokio::time::sleep(Duration::from_millis(round)).await;
            env.delete(id).await.unwrap();
        };
        let (reads, ()) = futures::join!(futures::future::join_all(readers), delete);
        for (range, read) in reads {
            match read {
                Ok(read) => {
                    let expected = crate::tier::resolve_range(&range, bytes.len() as u64).unwrap();
                    assert_eq!(read.range, expected);
                    assert_eq!(
                        read.bytes,
                        bytes.slice(expected.start as usize..expected.end as usize)
                    );
                }
                Err(e) if e.kind() == ErrorKind::NotFound => {}
                Err(e) if env.faulty && e.kind().is_retryable() => {}
                Err(e) => panic!("{e}"),
            }
        }
        assert_eq!(env.stat(id).await.unwrap(), None);
    }
}

/// Many range reads of one pack at once all come back right.
pub async fn parallel_range_reads(env: &Env) {
    let id = id(100);
    let bytes = pack(id, 100, 60, 8000);
    let len = bytes.len() as u64;
    env.put(id, bytes.clone()).await.unwrap();
    let reads = (0..128u64).map(|n| {
        let start = n.wrapping_mul(7919) % len;
        let end = (start + 1 + n.wrapping_mul(104729) % 20_000).min(len);
        let range = ByteRange::Bounded(start..end);
        async move { (start..end, env.read(id, range).await.unwrap()) }
    });
    let results = futures::future::join_all(reads).await;
    for (range, read) in results {
        assert_eq!(read.range, range);
        assert_eq!(
            read.bytes,
            bytes.slice(range.start as usize..range.end as usize)
        );
    }
}

/// Every suite test in one, in order, each on a configuration of its
/// own from `make`; configurations share the faults that `make` gives
/// them, such as a chaos3 server's budget or a directory campaign.
pub async fn run_all(make: impl Fn(&str) -> Env) {
    let mut retries = 0;
    let mut reconciled = 0;
    macro_rules! each {
        ($($test:ident),*) => {$(
            let env = make(stringify!($test));
            $test(&env).await;
            retries += env.retries.load(std::sync::atomic::Ordering::Relaxed);
            reconciled += env.reconciled.load(std::sync::atomic::Ordering::Relaxed);
        )*};
    }
    each!(
        put_read_stat,
        puts_are_create_only,
        delete_is_idempotent,
        listing_finds_packs_and_reports_the_rest,
        multipart_uploads,
        multipart_misuse,
        commit_check,
        grants_used_and_misused,
        concurrent_puts_of_one_id,
        reads_race_deletes,
        parallel_range_reads
    );
    eprintln!(
        "the suite: {retries} failed attempts retried, {reconciled} creates confirmed by \
         reading back"
    );
}

/// Instantiate the suite as one test per function, for a configuration
/// made by `$make(name)`. The chaos3 scenarios with faults run the suite
/// through [`run_all`] instead.
#[allow(unused_macros)]
macro_rules! suite_tests {
    ($make:expr) => {
        $crate::test_suite::suite_tests!(@each $make,
            put_read_stat,
            puts_are_create_only,
            delete_is_idempotent,
            listing_finds_packs_and_reports_the_rest,
            multipart_uploads,
            multipart_misuse,
            commit_check,
            grants_used_and_misused,
            concurrent_puts_of_one_id,
            reads_race_deletes,
            parallel_range_reads
        );
    };
    (@each $make:expr, $($name:ident),*) => {
        $(
            #[tokio::test(flavor = "multi_thread", worker_threads = 4)]
            async fn $name() {
                let env = ($make)(stringify!($name));
                $crate::test_suite::$name(&env).await;
            }
        )*
    };
}

#[allow(unused_imports)]
pub(crate) use suite_tests;
