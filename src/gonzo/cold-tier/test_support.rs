// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What the tests share: packs, pack IDs, and [`Env`], one configuration
//! of the cold tier (a backend, reached directly or through grants, with
//! or without faults) with the operations the suites run against it.

#![allow(dead_code)]

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use blob_pack::{
    CompressionPolicy, Digest, DigestFunction, PackBuilder, PackConfig, PackId, PackMeta,
    StreamWriter,
};
use bytes::Bytes;
use faultline::Injector;

use crate::*;

pub const HOUR: Duration = Duration::from_secs(3600);

/// How often an operation is tried in a faulty configuration before the
/// test gives up: generous, since storage-v1 fails a large share of
/// requests and some of them several times over.
const ATTEMPTS: usize = 60;

/// The smallest part the directory configurations accept, so multipart
/// tests there stay cheap.
pub const DIR_PART_LEN: u64 = 64 * 1024;

/// What tests call the node a directory tier's grants go through.
pub const NODE: &[u8] = b"node-1";

/// `len` incompressible bytes from the stream `seed`, cheap in any size.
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

/// `len` compressible bytes from `seed`.
pub fn text(seed: u64, len: usize) -> Vec<u8> {
    let words: [&[u8]; 6] = [b"cold ", b"tier ", b"pack ", b"grant ", b"shard ", b"\n"];
    let mut state = seed | 1;
    let mut out = Vec::with_capacity(len + 8);
    while out.len() < len {
        state = state
            .wrapping_mul(6364136223846793005)
            .wrapping_add(1442695040888963407);
        out.extend_from_slice(words[(state >> 61) as usize % words.len()]);
    }
    out.truncate(len);
    out
}

/// The pack ID numbered `n` in shard `shard`.
pub fn id_in(n: u64, shard: u8) -> PackId {
    let mut random = [0; 10];
    random[..8].copy_from_slice(&n.to_le_bytes());
    random[9] = shard;
    let id = PackId::new(1_700_000_000_000 + (n % 1_000_000), random).unwrap();
    assert_eq!(id.shard(), shard);
    id
}

/// The pack ID numbered `n`, in a shard that follows from `n`.
pub fn id(n: u64) -> PackId {
    id_in(n, (n.wrapping_mul(37) % 256) as u8)
}

fn small_config() -> PackConfig {
    PackConfig {
        target_len: 1 << 20,
        own_pack_min: 1 << 20,
        part_len: DIR_PART_LEN,
        compression: Some(CompressionPolicy {
            sample_len: 1024,
            ..Default::default()
        }),
        verify_digests: true,
    }
}

/// A real pack `id` holding `blobs` blobs of up to `max_len` bytes, all
/// from `seed`.
pub fn pack(id: PackId, seed: u64, blobs: usize, max_len: usize) -> Bytes {
    let meta = PackMeta::new(id, seed.wrapping_add(1_700_000_000_000));
    let mut builder = PackBuilder::new(meta, small_config()).unwrap();
    for i in 0..blobs as u64 {
        let s = seed.wrapping_mul(31).wrapping_add(i);
        let len = (s.wrapping_mul(2654435761) % (max_len as u64 + 1)) as usize;
        let data = if s % 3 == 0 {
            text(s, len)
        } else {
            noise(s, len)
        };
        let digest = Digest::of(DigestFunction::SHA256, &data).unwrap();
        builder.add(digest, &data).unwrap();
    }
    builder.finish().bytes
}

/// A single-blob pack `id` of about `len` bytes, cut into parts of
/// `part_len` as a streamed writer cuts them for a multipart upload.
pub fn streamed_pack(id: PackId, seed: u64, len: usize, part_len: u64) -> (Bytes, Vec<Bytes>) {
    let data = noise(seed, len);
    let config = PackConfig {
        part_len,
        ..small_config()
    };
    let digest = Digest::of(DigestFunction::SHA256, &data).unwrap();
    let meta = PackMeta::new(id, seed);
    let mut writer = StreamWriter::new(meta, digest, &config).unwrap();
    let mut parts = Vec::new();
    for piece in data.chunks(256 * 1024) {
        writer.write(piece).unwrap();
        while let Some(part) = writer.next_part() {
            parts.push(part.bytes);
        }
    }
    let finished = writer.finish().unwrap();
    parts.extend(finished.parts.into_iter().map(|part| part.bytes));
    let whole: Vec<u8> = parts.iter().flat_map(|p| p.iter().copied()).collect();
    assert_eq!(whole.len() as u64, finished.pack_len);
    (whole.into(), parts)
}

/// The claim a node would make for `pack`.
pub fn claim(pack: &[u8]) -> PackClaim {
    PackClaim::of_pack(pack).unwrap()
}

/// The backend under an [`Env`], for what only it can do.
pub enum Backend {
    Dir {
        tier: DirTier,
        base: PathBuf,
        faults: Injector<DirFault>,
    },
    S3 {
        tier: S3Tier,
    },
}

/// One configuration of the cold tier, and the operations a careful
/// caller runs on it.
///
/// In a faulty configuration every operation is retried until it gives a
/// definite answer, as the leader would, and a create that finds a pack
/// after an attempt of unknown outcome is settled by reading the pack
/// back. In a healthy one each operation runs once, and any retryable
/// failure fails the test.
pub struct Env {
    pub name: String,
    pub tier: Arc<dyn ColdTier>,
    /// Set when puts, reads and part uploads go through grants.
    pub holder: Option<Holder>,
    pub faulty: bool,
    /// The part size multipart tests use, the backend's smallest.
    pub part_len: u64,
    pub backend: Backend,
    /// Attempts that failed and were tried again.
    pub retries: AtomicUsize,
    /// Creates that found a pack and confirmed it was their own.
    pub reconciled: AtomicUsize,
    _temp: Option<tempfile::TempDir>,
}

impl Env {
    /// A directory tier in a new temporary directory, with grants through
    /// a loopback proxy if `grants`, and faults from `faults` if given.
    pub fn dir(name: &str, grants: bool, faults: Option<Injector<DirFault>>) -> Env {
        Self::dir_with(name, grants, faults, Publish::Rename)
    }

    pub fn dir_with(
        name: &str,
        grants: bool,
        faults: Option<Injector<DirFault>>,
        publish: Publish,
    ) -> Env {
        let temp = tempfile::Builder::new()
            .prefix("cold-tier-")
            .tempdir()
            .unwrap();
        let faulty = faults.is_some();
        let faults = faults.unwrap_or_default();
        let options = DirOptions {
            node: NODE.to_vec(),
            min_part_len: DIR_PART_LEN,
            publish,
            faults: faults.clone(),
            ..Default::default()
        };
        let tier = DirTier::open(temp.path(), Layout::new("store").unwrap(), options).unwrap();
        let holder =
            grants.then(|| Holder::new().with_proxy(Arc::new(Loopback::new([tier.clone()]))));
        Env {
            name: name.to_string(),
            tier: Arc::new(tier.clone()),
            holder,
            faulty,
            part_len: DIR_PART_LEN,
            backend: Backend::Dir {
                tier,
                base: temp.path().to_path_buf(),
                faults,
            },
            retries: AtomicUsize::new(0),
            reconciled: AtomicUsize::new(0),
            _temp: Some(temp),
        }
    }

    /// An S3 tier on the chaos3 server Buck started for this test, under
    /// a root of its own, with presigned grants if `grants`.
    pub fn s3(name: &str, grants: bool, faulty: bool) -> Env {
        let var = |name: &str| {
            std::env::var(name).unwrap_or_else(|_| {
                panic!("{name} is unset: run this through `buck2 test`, which starts chaos3")
            })
        };
        let client = s3_client::ClientBuilder::from_env()
            .with_endpoint(var("CHAOS3_ENDPOINT"))
            .with_bucket(var("CHAOS3_BUCKET"))
            .with_allow_http(true)
            .with_timeout(Some(Duration::from_secs(30)))
            .build()
            .expect("chaos3 client configuration is valid");
        let layout = Layout::new(&format!("{}/{name}", std::process::id())).unwrap();
        let tier = S3Tier::new(client, layout);
        let holder = grants.then(|| {
            let presigned = s3_client::ClientBuilder::new()
                .with_timeout(Some(Duration::from_secs(30)))
                .build_presigned()
                .unwrap();
            Holder::new().with_presigned(presigned)
        });
        Env {
            name: name.to_string(),
            tier: Arc::new(tier.clone()),
            holder,
            faulty,
            part_len: MIN_PART_LEN,
            backend: Backend::S3 { tier },
            retries: AtomicUsize::new(0),
            reconciled: AtomicUsize::new(0),
            _temp: None,
        }
    }

    pub fn layout(&self) -> &Layout {
        self.tier.layout()
    }

    /// Run `op` until it gives an answer that is not retryable, returning
    /// it and whether any attempt's outcome was unknown. Healthy
    /// configurations run it once.
    pub async fn definite<T, F, Fut>(&self, what: &str, mut op: F) -> (Result<T>, bool)
    where
        F: FnMut() -> Fut,
        Fut: std::future::Future<Output = Result<T>>,
    {
        let mut unknown = false;
        for attempt in 0..ATTEMPTS {
            match op().await {
                Err(e) if self.faulty && e.kind().is_retryable() => {
                    unknown |= e.kind() == ErrorKind::OutcomeUnknown;
                    self.retries.fetch_add(1, Ordering::Relaxed);
                    let backoff = 10 * (attempt as u64 + 1).min(10);
                    tokio::time::sleep(Duration::from_millis(backoff)).await;
                }
                result => return (result, unknown),
            }
        }
        panic!("{}: {what} kept failing", self.name);
    }

    /// One put of `bytes` as `id`, as this configuration's writers make
    /// it: straight to the tier, or through a create grant.
    pub async fn put_once(&self, id: PackId, bytes: Bytes) -> Result<()> {
        match &self.holder {
            None => self.tier.put(id, bytes).await,
            Some(holder) => {
                let grant = self.tier.grant(id, Access::Create, HOUR)?;
                holder.put(&grant, bytes).await
            }
        }
    }

    /// Put `bytes` as `id`, until definite. A pack found in the way after
    /// an attempt of unknown outcome, or by a holder (whose replays are
    /// hidden from it), is this put's own if it holds exactly `bytes`.
    pub async fn put(&self, id: PackId, bytes: Bytes) -> Result<()> {
        let (result, unknown) = self
            .definite("put", || self.put_once(id, bytes.clone()))
            .await;
        match result {
            Err(e)
                if e.kind() == ErrorKind::AlreadyExists
                    && self.faulty
                    && (unknown || self.holder.is_some()) =>
            {
                if self.read_whole(id).await? == bytes {
                    self.reconciled.fetch_add(1, Ordering::Relaxed);
                    Ok(())
                } else {
                    Err(e)
                }
            }
            result => result,
        }
    }

    /// One read, straight from the tier or through a read grant.
    pub async fn read_once(&self, id: PackId, range: ByteRange) -> Result<RangeRead> {
        match &self.holder {
            None => self.tier.read(id, range).await,
            Some(holder) => {
                let grant = self.tier.grant(id, Access::Read, HOUR)?;
                holder.read(&grant, range).await
            }
        }
    }

    pub async fn read(&self, id: PackId, range: ByteRange) -> Result<RangeRead> {
        self.definite("read", || self.read_once(id, range.clone()))
            .await
            .0
    }

    pub async fn read_whole(&self, id: PackId) -> Result<Bytes> {
        Ok(self.read(id, ByteRange::Offset(0)).await?.bytes)
    }

    pub async fn stat(&self, id: PackId) -> Result<Option<PackStat>> {
        self.definite("stat", || self.tier.stat(id)).await.0
    }

    pub async fn list_shard(&self, shard: u8) -> Result<Listing> {
        self.definite("list", || self.tier.list_shard(shard))
            .await
            .0
    }

    /// Every shard's listing, each retried until definite, as a sweep
    /// that must not stop at one failed listing would do.
    pub async fn list_all(&self) -> Result<Listing> {
        if !self.faulty {
            return list_all(self.tier.as_ref(), 16).await;
        }
        let mut all = Listing::default();
        for shard in 0..=255u8 {
            let listing = self.list_shard(shard).await?;
            all.packs.extend(listing.packs);
            all.other.extend(listing.other);
        }
        Ok(all)
    }

    pub async fn delete(&self, id: PackId) -> Result<()> {
        self.definite("delete", || self.tier.delete(id)).await.0
    }

    pub async fn check(&self, id: PackId, claim: &PackClaim) -> Result<blob_pack::Footer> {
        self.definite("check", || check_pack(self.tier.as_ref(), id, claim))
            .await
            .0
    }

    pub async fn create_upload(&self, id: PackId) -> Result<Upload> {
        self.definite("create upload", || self.tier.create_upload(id))
            .await
            .0
    }

    /// One part upload, straight to the tier or through a part grant.
    pub async fn upload_part_once(
        &self,
        upload: &Upload,
        number: u32,
        body: Bytes,
    ) -> Result<PartTag> {
        match &self.holder {
            None => self.tier.upload_part(upload, number, body).await,
            Some(holder) => {
                let access = Access::UploadPart {
                    upload_id: upload.upload_id.clone(),
                    part: number,
                };
                let grant = self.tier.grant(upload.pack, access, HOUR)?;
                holder.upload_part(&grant, body).await
            }
        }
    }

    pub async fn upload_part(&self, upload: &Upload, number: u32, body: Bytes) -> Result<PartTag> {
        self.definite("upload part", || {
            self.upload_part_once(upload, number, body.clone())
        })
        .await
        .0
    }

    /// Complete `upload`, until definite. A pack found in the way after
    /// an attempt of unknown outcome is this completion's if it holds
    /// exactly `expected`.
    pub async fn complete(
        &self,
        upload: &Upload,
        parts: &[PartTag],
        expected: &Bytes,
    ) -> Result<()> {
        let len = expected.len() as u64;
        let (result, unknown) = self
            .definite("complete", || self.tier.complete_upload(upload, parts, len))
            .await;
        match result {
            Err(e)
                if self.faulty
                    && unknown
                    && matches!(e.kind(), ErrorKind::AlreadyExists | ErrorKind::NotFound) =>
            {
                if self.read_whole(upload.pack).await.ok().as_ref() == Some(expected) {
                    self.reconciled.fetch_add(1, Ordering::Relaxed);
                    Ok(())
                } else {
                    Err(e)
                }
            }
            result => result,
        }
    }

    pub async fn abort(&self, upload: &Upload) -> Result<()> {
        self.definite("abort", || self.tier.abort_upload(upload))
            .await
            .0
    }

    /// Upload `parts` of `pack` and complete them as pack `id`.
    pub async fn multipart(&self, id: PackId, pack: &Bytes, parts: &[Bytes]) -> Result<()> {
        let upload = self.create_upload(id).await?;
        let mut tags = Vec::new();
        for (i, part) in parts.iter().enumerate() {
            tags.push(
                self.upload_part(&upload, i as u32 + 1, part.clone())
                    .await?,
            );
        }
        let result = self.complete(&upload, &tags, pack).await;
        if result.is_err() {
            self.abort(&upload).await?;
        }
        result
    }

    /// Store `bytes` at `key` behind the tier's back, as something other
    /// than this crate might.
    pub async fn plant(&self, key: &str, bytes: &[u8]) {
        match &self.backend {
            Backend::Dir { base, .. } => {
                let path = base.join(key);
                std::fs::create_dir_all(path.parent().unwrap()).unwrap();
                std::fs::write(path, bytes).unwrap();
            }
            Backend::S3 { tier } => {
                let body = Bytes::copy_from_slice(bytes);
                let (result, _) = self
                    .definite("plant", || async {
                        tier.client()
                            .put_object(key, body.clone(), &Default::default())
                            .await
                            .map(|_| ())
                            .map_err(|e| Error::new(ErrorKind::Unavailable, e.to_string()))
                    })
                    .await;
                result.unwrap();
            }
        }
    }

    /// Report what the faults cost, so a run shows what it rode out.
    pub fn report(&self) {
        eprintln!(
            "{}: {} failed attempts retried, {} creates confirmed by reading back",
            self.name,
            self.retries.load(Ordering::Relaxed),
            self.reconciled.load(Ordering::Relaxed)
        );
    }
}

/// Assert that `result` failed with `kind`.
#[track_caller]
pub fn assert_kind<T: std::fmt::Debug>(result: Result<T>, kind: ErrorKind) {
    match result {
        Err(e) => assert_eq!(e.kind(), kind, "{e}"),
        Ok(value) => panic!("expected {kind}, got {value:?}"),
    }
}
