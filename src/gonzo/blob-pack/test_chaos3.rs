// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Real packs through S3, against chaos3: small packs go up with a
//! presigned PUT and a large one as a multipart upload of presigned parts,
//! the way nodes will offload; then entries come back through planned
//! ranged GETs and whole reads of presigned URLs, and every byte is
//! checked.
//!
//! Buck starts one chaos3 server per scenario (see BUILD), and
//! `chaos3_scenario` selects the scenario's expectations. Faults may make
//! any one request fail; the workflow retries as a node would, and what it
//! finally accepts must be exactly what was written.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use bytes::Bytes;
use futures::StreamExt as _;
use s3_client::{
    ByteRange, Client, ClientBuilder, ErrorKind, GetObject, ObjectAttributes, PresignedClient,
    PresignedRequest, PutObject, WriteCondition,
};

use super::test_helpers::*;
use crate::*;

fn chaos3_client() -> Client {
    let var = |name: &str| {
        std::env::var(name).unwrap_or_else(|_| {
            panic!("{name} is unset: run this through `buck2 test`, which starts chaos3")
        })
    };
    ClientBuilder::from_env()
        .with_endpoint(var("CHAOS3_ENDPOINT"))
        .with_bucket(var("CHAOS3_BUCKET"))
        .with_allow_http(true)
        .with_timeout(Some(Duration::from_secs(20)))
        .build()
        .expect("chaos3 client configuration is valid")
}

/// A client with no credentials, for requests the leader presigned. With
/// `attempts` of 1 it neither retries nor resumes bodies, so every fault
/// reaches the pack checks and the workflow's own retries.
fn holder(attempts: Option<usize>) -> PresignedClient {
    let mut builder = ClientBuilder::new().with_timeout(Some(Duration::from_secs(20)));
    if let Some(attempts) = attempts {
        builder = builder.with_max_attempts(attempts);
    }
    builder
        .build_presigned()
        .expect("presigned client configuration is valid")
}

const HOUR: Duration = Duration::from_secs(3600);

/// How often the workflow tries an operation before giving up: generous,
/// as the storage-v1 campaign fails a large share of requests.
const ATTEMPTS: usize = 40;

/// S3's smallest part but the last.
const PART_LEN: u64 = 5 << 20;

fn key(id: PackId) -> String {
    format!("{}/packs/{:02x}/{id}", std::process::id(), id.shard())
}

/// Failed attempts the workflow retried, and PUTs confirmed by reading
/// back, reported at the end so a run shows the faults it rode out.
static RETRIED: AtomicUsize = AtomicUsize::new(0);
static CONFIRMED: AtomicUsize = AtomicUsize::new(0);

/// Retry `op` until it succeeds, as long as the error may be transient.
async fn retry<T, F, Fut>(what: &str, mut op: F) -> T
where
    F: FnMut() -> Fut,
    Fut: std::future::Future<Output = Result<T, String>>,
{
    let mut last = String::new();
    for attempt in 0..ATTEMPTS {
        match op().await {
            Ok(value) => return value,
            Err(error) => {
                RETRIED.fetch_add(1, Ordering::Relaxed);
                last = error;
                tokio::time::sleep(Duration::from_millis(20 * (attempt as u64 + 1).min(10))).await;
            }
        }
    }
    panic!("{what} kept failing: {last}");
}

/// Upload a finished pack with a presigned PUT that only creates. A PUT
/// that failed after it took effect leaves its object in place, and the
/// retry then fails its precondition; reading the object back tells
/// whether it is this pack.
async fn put_pack(client: &Client, holder: &PresignedClient, id: PackId, bytes: Bytes) {
    let create = PutObject {
        condition: WriteCondition::Absent,
        attributes: ObjectAttributes {
            content_type: Some("application/x-gzpack".into()),
            ..Default::default()
        },
        ..Default::default()
    };
    let put = client.presign_put_object(&key(id), &create, HOUR).unwrap();
    let get = client.presign_get_object(&key(id), HOUR).unwrap();
    retry("put pack", || {
        let (put, get, bytes) = (put.clone(), get.clone(), bytes.clone());
        async move {
            match holder.put_object(&put, bytes.clone()).await {
                Ok(_) => Ok(()),
                Err(e) if e.kind() == ErrorKind::PreconditionFailed => {
                    let there = read_whole(holder, &get).await?;
                    assert_eq!(there, bytes, "another object holds this pack's key");
                    CONFIRMED.fetch_add(1, Ordering::Relaxed);
                    Ok(())
                }
                Err(e) => Err(e.to_string()),
            }
        }
    })
    .await;
}

/// Stream one blob into a pack of its own, uploading each part through a
/// presigned `UploadPart` as soon as it fills, without holding the pack.
async fn put_streamed(
    client: &Client,
    holder: &PresignedClient,
    meta: PackMeta,
    config: &PackConfig,
    data: &[u8],
) -> (Entry, u64) {
    let key = key(meta.id);
    let upload_id = retry("create upload", || async {
        client
            .create_multipart_upload(&key, &PutObject::default())
            .await
            .map_err(|e| e.to_string())
    })
    .await;
    let send = |part: Part| {
        let request = client
            .presign_upload_part(&key, &upload_id, part.number as usize, HOUR)
            .unwrap();
        async move {
            retry("upload part", || async {
                holder
                    .upload_part(&request, part.bytes.clone())
                    .await
                    .map_err(|e| e.to_string())
            })
            .await
        }
    };
    let mut writer = StreamWriter::new(meta, sha256(data), config).unwrap();
    let mut e_tags = Vec::new();
    for piece in data.chunks(1 << 20) {
        writer.write(piece).unwrap();
        while let Some(part) = writer.next_part() {
            e_tags.push(send(part).await);
        }
    }
    let finished = writer.finish().unwrap();
    for part in finished.parts {
        e_tags.push(send(part).await);
    }
    assert_eq!(e_tags.len(), finished.part_count as usize);
    let attributes = ObjectAttributes::default();
    retry("complete upload", || async {
        client
            .complete_multipart_upload(
                &key,
                &upload_id,
                e_tags.clone(),
                finished.pack_len,
                &attributes,
            )
            .await
            .map_err(|e| e.to_string())
    })
    .await;
    (finished.entry, finished.pack_len)
}

async fn read_whole(holder: &PresignedClient, get: &PresignedRequest) -> Result<Bytes, String> {
    let output = holder
        .get_object(get, &GetObject::default())
        .await
        .map_err(|e| e.to_string())?;
    output.bytes().await.map_err(|e| e.to_string())
}

/// Bytes `start..end` of the object, failing on a short or long body.
async fn read_range(
    holder: &PresignedClient,
    get: &PresignedRequest,
    range: ByteRange,
) -> Result<(Bytes, u64), String> {
    let output = holder
        .get_object(
            get,
            &GetObject {
                range: Some(range),
                ..Default::default()
            },
        )
        .await
        .map_err(|e| e.to_string())?;
    let size = output.info.size;
    let want = output.range.end - output.range.start;
    let bytes = output.bytes().await.map_err(|e| e.to_string())?;
    if bytes.len() as u64 != want {
        return Err(format!("asked for {want} bytes, got {}", bytes.len()));
    }
    Ok((bytes, size))
}

/// Read the footer with one suffix read (two if the footer is long),
/// checking the pack is the one asked for.
async fn read_footer(holder: &PresignedClient, get: &PresignedRequest, id: PackId) -> Footer {
    retry("read footer", || async {
        let (tail, len) = read_range(holder, get, ByteRange::Suffix(TAIL_GUESS)).await?;
        let footer = match Footer::parse_tail(&tail, len) {
            Err(Error::TailTooShort { needed, .. }) => {
                let (tail, len) = read_range(holder, get, ByteRange::Suffix(needed)).await?;
                Footer::parse_tail(&tail, len)
            }
            other => other,
        }
        .map_err(|e| e.to_string())?;
        if footer.meta.id != id {
            return Err(format!("expected pack {id}, read {}", footer.meta.id));
        }
        Ok(footer)
    })
    .await
}

/// Read `wanted` entries of a pack by planned ranges, up to 16 GETs at a
/// time, each range retried until its entries check out.
async fn read_planned(
    holder: &PresignedClient,
    get: &PresignedRequest,
    footer: &Footer,
    wanted: &[usize],
    config: &PlanConfig,
) -> Vec<Bytes> {
    let entries: Vec<Entry> = wanted.iter().map(|&i| footer.entries[i]).collect();
    let spans: Vec<Span> = entries.iter().map(|e| Span::from(&e.location)).collect();
    let planned = plan(&spans, config).unwrap();
    let mut out = vec![Bytes::new(); wanted.len()];
    for &w in &planned.empty {
        let e = &entries[w];
        out[w] = read_entry_verified(Bytes::new(), &e.location, &e.digest).unwrap();
    }
    let fetches = planned.ranges.iter().map(|range| {
        let (entries, spans) = (&entries, &spans);
        async move {
            retry("read range", || async {
                let (fetched, _) =
                    read_range(holder, get, ByteRange::Bounded(range.start..range.end)).await?;
                let mut got = Vec::new();
                for &w in &range.entries {
                    let stored = range.slice(&fetched, spans[w]).map_err(|e| e.to_string())?;
                    let e = &entries[w];
                    let data = read_entry_verified(stored, &e.location, &e.digest)
                        .map_err(|e| e.to_string())?;
                    got.push((w, data));
                }
                Ok(got)
            })
            .await
        }
    });
    let mut results = futures::stream::iter(fetches).buffer_unordered(16);
    while let Some(got) = results.next().await {
        for (w, data) in got {
            out[w] = data;
        }
    }
    out
}

/// A deterministic choice of entries, with repeats, out of order.
fn some_of(count: usize, seed: u64) -> Vec<usize> {
    if count == 0 {
        return Vec::new();
    }
    let mut state = seed | 1;
    (0..count / 2 + 1)
        .map(|_| {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            (state >> 33) as usize % count
        })
        .collect()
}

/// The whole workflow: write packs both ways, then read them back every
/// way, checking every byte.
async fn offload_and_read_back(
    packs: usize,
    blobs_per_pack: usize,
    large: usize,
    attempts: Option<usize>,
) {
    let client = chaos3_client();
    let holder = holder(attempts);
    let config = PackConfig {
        target_len: 2 << 20,
        own_pack_min: 8 << 20,
        part_len: PART_LEN,
        ..Default::default()
    };
    let plan_config = PlanConfig {
        max_gap: 16 * 1024,
        max_range: 512 * 1024,
    };

    let mut written: Vec<(PackId, Vec<Vec<u8>>, Vec<Entry>)> = Vec::new();
    for p in 0..packs as u64 {
        let mut builder = PackBuilder::new(meta(p), config.clone()).unwrap();
        let mut blobs = Vec::new();
        let mut seed = p * 1000;
        while blobs.len() < blobs_per_pack {
            seed += 1;
            let len = match seed % 7 {
                0 => 0,
                1 => 300 * 1024,
                n => (seed as usize * 7919) % (n as usize * 9000),
            };
            let data = blob(KINDS[(seed % 5) as usize], seed, len);
            if !builder.has_room_for(data.len() as u64) {
                break;
            }
            builder.add(digest_by(seed, &data), &data).unwrap();
            blobs.push(data);
        }
        let pack = builder.finish();
        put_pack(&client, &holder, pack.meta.id, pack.bytes.clone()).await;
        written.push((pack.meta.id, blobs, pack.entries));
    }
    for l in 0..large as u64 {
        let meta = meta(100 + l);
        // Alternately raw (an incompressible head) and zstd (a compressible
        // head and an incompressible tail), both over two parts.
        let kind = [Kind::NoiseThenText, Kind::TextThenNoise][l as usize % 2];
        let data = blob(kind, l, 12 << 20);
        assert!(config.wants_own_pack(data.len() as u64));
        let (entry, pack_len) = put_streamed(&client, &holder, meta, &config, &data).await;
        assert!(pack_len > PART_LEN);
        written.push((meta.id, vec![data], vec![entry]));
    }

    for (n, (id, blobs, entries)) in written.iter().enumerate() {
        let get = client.presign_get_object(&key(*id), HOUR).unwrap();
        let footer = read_footer(&holder, &get, *id).await;
        assert_eq!(&footer.entries, entries);

        let all: Vec<usize> = (0..blobs.len()).collect();
        let got = read_planned(&holder, &get, &footer, &all, &plan_config).await;
        for (got, want) in got.iter().zip(blobs) {
            assert_eq!(&got[..], &want[..]);
        }
        let some = some_of(blobs.len(), n as u64);
        let got = read_planned(&holder, &get, &footer, &some, &PlanConfig::default()).await;
        for (got, &i) in got.iter().zip(&some) {
            assert_eq!(&got[..], &blobs[i][..]);
        }

        let whole = retry("read pack", || async {
            let bytes = read_whole(&holder, &get).await?;
            Pack::verify(bytes).map_err(|e| e.to_string())
        })
        .await;
        whole.verify_contents().unwrap();
        assert_eq!(whole.meta().id, *id);
        for (i, want) in blobs.iter().enumerate() {
            assert_eq!(&whole.read(i).unwrap()[..], &want[..]);
        }
    }
    let log = std::env::var("CHAOS3_LOG")
        .ok()
        .and_then(|path| std::fs::read_to_string(path).ok())
        .unwrap_or_default();
    let faults = log
        .lines()
        .filter(|l| l.contains("chaos") || l.contains("failpoint") || l.contains("fault"))
        .count();
    eprintln!(
        "{} packs; {} failed attempts retried, {} PUTs confirmed by reading back; \
         {faults} fault lines in the server log",
        written.len(),
        RETRIED.load(Ordering::Relaxed),
        CONFIRMED.load(Ordering::Relaxed),
    );
}

#[cfg(chaos3_scenario = "healthy")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn packs_round_trip_through_presigned_requests() {
    offload_and_read_back(3, 60, 2, None).await;
}

/// The server cuts GET bodies short. The holder makes one attempt and does
/// not resume, so the short bodies reach the readers, which must refuse
/// them and fetch again.
#[cfg(chaos3_scenario = "body_truncated")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn truncated_bodies_are_caught() {
    offload_and_read_back(2, 40, 2, Some(1)).await;
}

/// PUTs and the multipart completion fail after they take effect; the
/// retried writes find their objects and confirm they are the packs.
#[cfg(chaos3_scenario = "put_after_commit")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn writes_that_fail_after_commit_are_confirmed() {
    offload_and_read_back(3, 40, 2, None).await;
}

/// chaos3's adversarial profile across the whole workflow, with a holder
/// that makes one attempt per request, so that every fault on a presigned
/// request reaches the pack checks.
#[cfg(chaos3_scenario = "storage_v1")]
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn packs_survive_storage_chaos() {
    offload_and_read_back(4, 50, 2, Some(1)).await;
}
