// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Properties of the pure parts: keys and their parsing, range
//! resolution, claims and the commit check, grant MACs, and how S3's
//! errors map onto the crate's kinds.

use std::time::{Duration, SystemTime, UNIX_EPOCH};

use blob_pack::{FOOTER_ENTRY_LEN, PackId, TRAILER_LEN};
use bytes::Bytes;
use hegel::Generator as _;
use hegel::TestCase;
use hegel::generators as gs;

use super::test_model_core::expected_range;
use super::test_support::*;
use crate::grant::GrantKey;
use crate::tier::resolve_range;
use crate::*;

fn draw_id(tc: &TestCase) -> PackId {
    PackId::new(
        tc.draw(gs::integers::<u64>().max_value(blob_pack::MAX_PACK_ID_TIMESTAMP_MS)),
        tc.draw(gs::arrays::<_, u8, 10>(gs::integers::<u8>())),
    )
    .unwrap()
}

/// A valid root: up to three segments of key-safe characters.
fn draw_root(tc: &TestCase) -> String {
    let segment = gs::text()
        .alphabet("abcxyz019-_.")
        .min_size(1)
        .max_size(8)
        .filter(|s: &String| s != "." && s != "..");
    let segments = tc.draw(gs::vecs(segment).max_size(3));
    segments.join("/")
}

#[hegel::test(test_cases = 1000, database = None)]
fn every_pack_has_one_key_and_every_key_one_pack(tc: TestCase) {
    let root = draw_root(&tc);
    let layout = Layout::new(&root).unwrap();
    let id = draw_id(&tc);
    let key = layout.key(id);
    assert_eq!(layout.classify(&key), KeyKind::Pack(id));
    assert_eq!(layout.pack_id(&key), Some(id));
    assert!(key.starts_with(&layout.shard_prefix(id.shard())));
    assert!(key.starts_with(&layout.packs_prefix()));
    let expected = if root.is_empty() {
        format!("packs/{:02x}/{id}", id.shard())
    } else {
        format!("{root}/packs/{:02x}/{id}", id.shard())
    };
    assert_eq!(key, expected);
    // A trailing slash names the same root.
    if !root.is_empty() {
        assert_eq!(Layout::new(&format!("{root}/")).unwrap(), layout);
    }
    // The key with any one character changed is not this pack's.
    let at = tc.draw(gs::integers::<usize>().max_value(key.len() - 1));
    let mut altered = key.clone().into_bytes();
    altered[at] = tc.draw(gs::sampled_from(&b"0aF/.x"[..]));
    if let Ok(altered) = String::from_utf8(altered)
        && altered != key
    {
        assert_ne!(layout.classify(&altered), KeyKind::Pack(id));
    }
}

#[hegel::test(test_cases = 1000, database = None)]
fn any_key_classifies_without_failing(tc: TestCase) {
    let layout = Layout::new(&draw_root(&tc)).unwrap();
    let prefix = tc.draw(gs::sampled_from(vec![
        String::new(),
        layout.packs_prefix(),
        layout.shard_prefix(tc.draw(gs::integers::<u8>())),
    ]));
    let tail = tc.draw(gs::one_of(vec![
        gs::text().max_size(40).boxed(),
        gs::text()
            .alphabet("0123456789abcdefABCDEF./")
            .max_size(40)
            .boxed(),
        gs::just(draw_id(&tc).to_string()).boxed(),
        gs::just(format!("{TEMP_PREFIX}{}", draw_id(&tc))).boxed(),
    ]));
    let key = format!("{prefix}{tail}");
    match layout.classify(&key) {
        KeyKind::Pack(id) => assert_eq!(layout.key(id), key),
        KeyKind::Temporary => {
            let name = key.rsplit('/').next().unwrap();
            assert!(name.starts_with(TEMP_PREFIX));
            assert!(key.starts_with(&layout.packs_prefix()));
        }
        KeyKind::Foreign => assert!(key.starts_with(&layout.packs_prefix())),
        KeyKind::Outside => assert!(!key.starts_with(&layout.packs_prefix())),
    }
}

#[test]
fn roots_are_validated() {
    for good in ["", "a", "a/b", "stores/main/", "x.y/z-1_2"] {
        Layout::new(good).unwrap();
    }
    for bad in [
        "/", "/a", "a//b", "a/./b", "a/../b", "..", ".", "a\\b", "a\nb", "a/\0",
    ] {
        assert_kind(Layout::new(bad), ErrorKind::Invalid);
    }
    let layout = Layout::new("").unwrap();
    // A shard with letters in it, so that case matters.
    let id = id_in(1, 0xab);
    for key in [
        "packs".to_string(),
        "packs/".to_string(),
        format!("packs/{:02x}", id.shard()),
        format!("packs/{:02X}/{id}", id.shard()),
        format!("packs/{:03x}/{id}", id.shard()),
        format!("packs/{:02x}/{id}/", id.shard()),
        format!("packs//{id}"),
        format!("other/{:02x}/{id}", id.shard()),
    ] {
        assert_ne!(layout.classify(&key), KeyKind::Pack(id), "{key}");
    }
}

fn draw_range(tc: &TestCase) -> ByteRange {
    let n = || gs::integers::<u64>().max_value(1 << 20);
    match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => {
            let a = tc.draw(n());
            let b = tc.draw(n());
            ByteRange::Bounded(a..b)
        }
        1 => ByteRange::Offset(tc.draw(n())),
        _ => ByteRange::Suffix(tc.draw(n())),
    }
}

#[hegel::test(test_cases = 1000, database = None)]
fn ranges_resolve_as_the_model_says(tc: TestCase) {
    let range = draw_range(&tc);
    let len = tc.draw(gs::one_of(vec![
        gs::integers::<u64>().max_value(1 << 20).boxed(),
        gs::sampled_from(vec![0, 1, 2]).boxed(),
    ]));
    let ours = resolve_range(&range, len).map_err(|e| e.kind());
    assert_eq!(ours, expected_range(&range, len), "{range:?} of {len}");
    // And as S3 does, where S3 serves the range at all.
    if let Ok(selected) = &ours {
        assert_eq!(range.resolve(len).unwrap(), *selected);
    }
}

#[hegel::test(test_cases = 300, database = None)]
fn the_commit_check_accepts_exactly_the_claimed_pack(tc: TestCase) {
    let id = draw_id(&tc);
    let blobs = tc.draw(gs::integers::<usize>().max_value(20));
    let bytes = pack(id, tc.draw(gs::integers::<u64>()), blobs, 3000);
    let len = bytes.len() as u64;
    let claim = PackClaim::of_pack(&bytes).unwrap();
    assert_eq!(claim.len, len);
    assert_eq!(claim.footer_len, 28 + FOOTER_ENTRY_LEN * blobs as u64);

    // Any tail at least the claimed one passes, and gives the footer.
    let extra = tc.draw(gs::integers::<u64>().max_value(len - claim.tail_len()));
    let tail = &bytes[(len - claim.tail_len() - extra) as usize..];
    let footer = check_tail(id, &claim, tail, len).unwrap();
    assert_eq!(
        &footer,
        blob_pack::Pack::verify(bytes.clone()).unwrap().footer()
    );
    // A claim made from any suffix holding the trailer is the same.
    let from = tc.draw(gs::integers::<u64>().min_value(TRAILER_LEN).max_value(len));
    assert_eq!(
        PackClaim::of_tail(&bytes[(len - from) as usize..], len).unwrap(),
        claim
    );

    // Under another ID, or with a stored length that differs, it fails.
    let other = draw_id(&tc);
    if other != id {
        assert_kind(check_tail(other, &claim, tail, len), ErrorKind::Mismatch);
    }
    assert_kind(check_tail(id, &claim, tail, len + 1), ErrorKind::Mismatch);
    // A tail short of the claim fails.
    let short = &bytes[(len - claim.tail_len() + 1) as usize..];
    assert_kind(check_tail(id, &claim, short, len), ErrorKind::Mismatch);

    // Any flipped bit in the claimed tail is caught.
    let mut damaged = tail.to_vec();
    let bit = tc.draw(gs::integers::<usize>().max_value(claim.tail_len() as usize * 8 - 1));
    let at = damaged.len() - claim.tail_len() as usize + bit / 8;
    damaged[at] ^= 1 << (bit % 8);
    let result = check_tail(id, &claim, &damaged, len);
    assert_kind(result, ErrorKind::Mismatch);

    // Any changed claim is refused, as a mismatch or as impossible.
    let mut wrong = claim;
    match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => wrong.footer_crc32c ^= 1 << tc.draw(gs::integers::<u32>().max_value(31)),
        1 => wrong.len = tc.draw(gs::integers::<u64>().filter(move |&n| n != len)),
        _ => {
            wrong.footer_len =
                tc.draw(gs::integers::<u64>().filter(move |&n| n != claim.footer_len))
        }
    }
    let kind = check_tail(id, &wrong, &bytes, len).unwrap_err().kind();
    assert!(
        matches!(kind, ErrorKind::Mismatch | ErrorKind::Invalid),
        "{kind}"
    );
}

#[hegel::test(test_cases = 1000, database = None)]
fn grant_macs_cover_every_field(tc: TestCase) {
    let key = GrantKey(tc.draw(gs::arrays::<_, u8, 32>(gs::integers::<u8>())));
    let node = tc.draw(gs::vecs(gs::integers::<u8>()).max_size(40));
    let pack = draw_id(&tc);
    let access = |tc: &TestCase| match tc.draw(gs::integers::<u8>().max_value(2)) {
        0 => Access::Read,
        1 => Access::Create,
        _ => Access::UploadPart {
            upload_id: tc.draw(gs::text().max_size(30)),
            part: tc.draw(gs::integers::<u32>()),
        },
    };
    let granted = access(&tc);
    let ms = tc.draw(gs::integers::<u64>().max_value(1 << 50));
    let expires = UNIX_EPOCH + Duration::from_millis(ms);
    let token = key.sign(&node, pack, &granted, expires);
    assert!(key.verify(&node, pack, &granted, expires, &token));

    let other_access = access(&tc);
    let other_node = tc.draw(gs::vecs(gs::integers::<u8>()).max_size(40));
    let other_pack = draw_id(&tc);
    let other_ms = tc.draw(gs::integers::<u64>().max_value(1 << 50));
    let other_expires = UNIX_EPOCH + Duration::from_millis(other_ms);
    let same =
        other_access == granted && other_node == node && other_pack == pack && other_ms == ms;
    let accepted = key.verify(
        &other_node,
        other_pack,
        &other_access,
        other_expires,
        &token,
    );
    assert_eq!(accepted, same);
    let other_key = GrantKey(tc.draw(gs::arrays::<_, u8, 32>(gs::integers::<u8>())));
    if other_key.0 != key.0 {
        assert!(!other_key.verify(&node, pack, &granted, expires, &token));
    }
}

#[test]
fn expiries_are_whole_milliseconds() {
    let now = UNIX_EPOCH + Duration::new(1_700_000_000, 123_456_789);
    let at = crate::grant::expiry(now, Duration::from_secs(3600));
    assert_eq!(at, UNIX_EPOCH + Duration::from_millis(1_700_003_600_123));
    assert!(SystemTime::now() > at);
}

fn s3_status(status: u16, body: &str) -> s3_client::Error {
    let status = reqwest::StatusCode::from_u16(status).unwrap();
    let kind = match status.as_u16() {
        404 => s3_client::ErrorKind::NotFound,
        412 => s3_client::ErrorKind::PreconditionFailed,
        403 => s3_client::ErrorKind::PermissionDenied,
        401 => s3_client::ErrorKind::Unauthenticated,
        409 => s3_client::ErrorKind::Conflict,
        _ => s3_client::ErrorKind::Other,
    };
    s3_client::Error::Status {
        kind,
        status,
        url: "http://s3/bucket/packs/0a/x?<redacted>".into(),
        body: body.into(),
    }
}

#[test]
fn s3_errors_map_onto_the_same_kinds() {
    use ErrorKind::*;
    let denied = "<Error><Code>AccessDenied</Code><Message>Access Denied</Message></Error>";
    let expired = "<Error><Code>AccessDenied</Code><Message>Request has expired</Message></Error>";
    for (status, body, read, write) in [
        (404, "", NotFound, NotFound),
        (412, "", AlreadyExists, AlreadyExists),
        (403, denied, Refused, Refused),
        (403, expired, Expired, Expired),
        (401, "", Refused, Refused),
        (416, "", InvalidRange, InvalidRange),
        (
            400,
            "<Error><Code>EntityTooSmall</Code></Error>",
            Invalid,
            Invalid,
        ),
        (409, "", Unavailable, OutcomeUnknown),
        (429, "", Unavailable, OutcomeUnknown),
        (500, "", Unavailable, OutcomeUnknown),
        (503, "", Unavailable, OutcomeUnknown),
        (301, "", Other, Other),
    ] {
        for presigned in [false, true] {
            let r = crate::s3::from_s3(s3_status(status, body), "op", false, presigned);
            assert_eq!(r.kind(), read, "{status} read");
            let w = crate::s3::from_s3(s3_status(status, body), "op", true, presigned);
            assert_eq!(w.kind(), write, "{status} write");
        }
    }
    let invalid = s3_client::Error::Invalid {
        message: "no valid Content-Length in response".into(),
        source: None,
    };
    assert_eq!(
        crate::s3::from_s3(invalid, "op", true, false).kind(),
        OutcomeUnknown
    );
}

#[test]
fn presigned_errors_keep_only_status_and_code() {
    let body = "<Error><Code>SignatureDoesNotMatch</Code>\
        <SignatureProvided>deadbeefcafe</SignatureProvided>\
        <CanonicalRequest>GET /k X-Amz-Credential=AKIA</CanonicalRequest></Error>";
    let error = crate::s3::from_s3(s3_status(403, body), "presigned read", false, true);
    let text = format!("{error} {error:?}");
    assert!(text.contains("SignatureDoesNotMatch"), "{text}");
    assert!(text.contains("403"), "{text}");
    for secret in ["deadbeefcafe", "AKIA", "CanonicalRequest"] {
        assert!(!text.contains(secret), "{text}");
    }
    // With credentials, the whole error is kept as the source.
    let error = crate::s3::from_s3(s3_status(403, body), "read", false, false);
    assert!(std::error::Error::source(&error).is_some());
}

#[test]
fn errors_show_their_kind_and_rebuild_from_it() {
    let error = Error::new(ErrorKind::NotFound, "read of pack x: no such pack");
    assert_eq!(
        error.to_string(),
        "read of pack x: no such pack (not found)"
    );
    let rebuilt = Error::new(error.kind(), error.message());
    assert_eq!(rebuilt.kind(), ErrorKind::NotFound);
    assert!(ErrorKind::Unavailable.is_retryable());
    assert!(ErrorKind::OutcomeUnknown.is_retryable());
    assert!(!ErrorKind::AlreadyExists.is_retryable());
    let _ = Bytes::new();
}
