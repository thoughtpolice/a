// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Whole blobs, from one machine's store to another's, over iroh.
//!
//! A reader joins a holder's endpoint on [`mesh::PEERS`] and opens a
//! stream for each blob it wants. It sends the blob's name:
//!
//! | Bytes | |
//! | --- | --- |
//! | 1 | digest function, as in REAPI |
//! | 32 | hash |
//! | 8 | size, big-endian |
//!
//! and the holder answers with one byte, 0 if the blob follows and 1 if it
//! does not have it. The blob is sent in pieces of a MiB, the last of what
//! is left, each after its length as sent, in 4 bytes, big-endian. A piece
//! sent in fewer bytes than it has is one zstd frame; one that would not
//! shrink is sent as it is. A stream that ends early is a failure of the
//! holder's. All of this is wire format, and changing it means a new ALPN.
//!
//! Pieces are compressed each on its own so that a stream holds no more
//! than one of them, however slowly it is read.
//!
//! [`serve`] answers readers from a [`Holder`], and [`Reader`] reads, over
//! one connection to each holder. What is read is checked against its
//! digest, so a holder can fail to deliver a blob, but not deliver
//! another.

use std::collections::HashMap;
use std::io::Write as _;
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use accept::Accept as _;
use anyhow::{Context as _, Result, bail};
use async_trait::async_trait;
use futures::TryStreamExt as _;
use iroh::endpoint::Connection;
use tokio::io::{AsyncReadExt as _, AsyncWriteExt as _};

use mesh::{Endpoint, EndpointAddr, EndpointId, JoinKey};
use reapi_cas::{Digest, DigestFn};
use storage::BlobStream;

/// The length of a request.
const REQUEST: usize = 1 + 32 + 8;

/// The answers.
const FOLLOWS: u8 = 0;
const MISSING: u8 = 1;

/// How long a holder waits for the request of a stream a reader opened.
const REQUEST_TIMEOUT: Duration = Duration::from_secs(15);

/// The longest a holder may be silent in the middle of a blob. One that is
/// gone is noticed by its connection, sooner; this is for one that hangs.
const SILENCE: Duration = Duration::from_secs(60);

/// The length of a piece of a blob. Wire format.
const PIECE: usize = 1 << 20;

/// On build outputs, a quarter of the bytes at over 500 MB/s, which more
/// than keeps up with a gigabit network.
const LEVEL: i32 = 3;

/// Whoever has the blobs that readers ask for.
#[async_trait]
pub trait Holder: Send + Sync + 'static {
    /// The blob's bytes, or `None` if it is not here.
    async fn open(&self, function: DigestFn, digest: &Digest) -> Result<Option<BlobStream>>;
}

/// Answer the readers on `streams` until the source ends.
pub async fn serve(mut streams: accept::Handover<mesh::Stream>, holder: Arc<dyn Holder>) {
    while let Ok(Some(stream)) = streams.accept().await {
        let holder = holder.clone();
        tokio::spawn(async move {
            let reader = stream.connection().remote_id();
            if let Err(e) = answer(stream, &*holder).await {
                // The reader has either gone or will say more.
                tracing::debug!(%reader, "giving a peer a blob failed: {e:#}");
            }
        });
    }
}

async fn answer(mut stream: mesh::Stream, holder: &dyn Holder) -> Result<()> {
    let mut request = [0; REQUEST];
    tokio::time::timeout(REQUEST_TIMEOUT, stream.read_exact(&mut request))
        .await
        .context("no request came")??;
    let (function, digest) = parse(&request)?;
    let Some(mut data) = holder.open(function, &digest).await? else {
        stream.write_all(&[MISSING]).await?;
        stream.shutdown().await?;
        return Ok(());
    };
    stream.write_all(&[FOLLOWS]).await?;
    let mut left = digest.size;
    let mut piece = Vec::new();
    while let Some(read) = data.try_next().await? {
        let mut read = &read[..];
        while !read.is_empty() {
            let want = left.min(PIECE as u64) as usize;
            if want == 0 {
                bail!("{digest} is longer than it should be");
            }
            let (now, later) = read.split_at(read.len().min(want - piece.len()));
            piece.extend_from_slice(now);
            read = later;
            if piece.len() == want {
                left -= want as u64;
                let sent = tokio::task::spawn_blocking(move || shrink(piece)).await??;
                stream.write_all(&(sent.len() as u32).to_be_bytes()).await?;
                stream.write_all(&sent).await?;
                piece = Vec::new();
            }
        }
    }
    if left > 0 {
        bail!("{digest} is shorter than it should be");
    }
    stream.shutdown().await?;
    Ok(())
}

/// A piece as it is sent.
fn shrink(piece: Vec<u8>) -> std::io::Result<Vec<u8>> {
    let packed = zstd::bulk::compress(&piece, LEVEL)?;
    Ok(if packed.len() < piece.len() {
        packed
    } else {
        piece
    })
}

/// The piece of `len` bytes that was sent as `sent`.
fn expand(sent: Vec<u8>, len: usize) -> Result<Vec<u8>> {
    if sent.len() == len {
        return Ok(sent);
    }
    // Which fails rather than give more than `len`.
    let piece = zstd::bulk::decompress(&sent, len).context("a damaged piece")?;
    if piece.len() != len {
        bail!("a piece of {} bytes, not {len}", piece.len());
    }
    Ok(piece)
}

fn request(function: DigestFn, digest: &Digest) -> Result<[u8; REQUEST]> {
    let mut request = [0; REQUEST];
    request[0] = u8::try_from(function.to_proto_i32())?;
    request[1..33].copy_from_slice(&digest.hash);
    request[33..].copy_from_slice(&digest.size.to_be_bytes());
    Ok(request)
}

fn parse(request: &[u8; REQUEST]) -> Result<(DigestFn, Digest)> {
    let function = DigestFn::from_proto_i32(i32::from(request[0]))
        .with_context(|| format!("no digest function is number {}", request[0]))?;
    let hash = request[1..33].try_into().expect("32 bytes");
    let size = u64::from_be_bytes(request[33..].try_into().expect("8 bytes"));
    Ok((function, Digest::new(hash, size)))
}

/// A connection to a holder, once there is one. Locked while it is made,
/// so that many reads at once make one.
type Slot = Arc<tokio::sync::Mutex<Option<Connection>>>;

/// Reads blobs from other machines.
pub struct Reader {
    endpoint: Endpoint,
    key: JoinKey,
    connections: Mutex<HashMap<EndpointId, Slot>>,
}

impl Reader {
    /// Read as `endpoint`, from holders that accept `key`.
    pub fn new(endpoint: Endpoint, key: JoinKey) -> Self {
        Self {
            endpoint,
            key,
            connections: Mutex::default(),
        }
    }

    async fn connection(&self, holder: &EndpointAddr) -> Result<Connection> {
        let slot = {
            let mut connections = self.connections.lock().unwrap_or_else(|e| e.into_inner());
            connections.entry(holder.id).or_default().clone()
        };
        let mut slot = slot.lock().await;
        if let Some(conn) = &*slot
            && conn.close_reason().is_none()
        {
            return Ok(conn.clone());
        }
        let conn = mesh::join(&self.endpoint, mesh::PEERS, holder.clone(), &self.key).await?;
        *slot = Some(conn.clone());
        Ok(conn)
    }

    /// Write the blob that `holder` has to a new file at `path`, checked.
    /// Returns whether the holder had it; if not, there is no file. After a
    /// failure there may be, for the caller to remove.
    pub async fn read(
        &self,
        holder: &EndpointAddr,
        function: DigestFn,
        digest: &Digest,
        path: &Path,
    ) -> Result<bool> {
        let read = async {
            let conn = self.connection(holder).await?;
            let (mut send, mut recv) = conn.open_bi().await?;
            send.write_all(&request(function, digest)?).await?;
            send.finish()?;
            let mut answer = [0];
            // It may have to get the blob from elsewhere first.
            recv.read_exact(&mut answer).await?;
            match answer[0] {
                MISSING => Ok(false),
                FOLLOWS => {
                    receive(&mut recv, function, digest, path).await?;
                    Ok(true)
                }
                other => bail!("an answer of {other}"),
            }
        };
        read.await
            .with_context(|| format!("reading {digest} from {}", holder.id.fmt_short()))
    }
}

async fn receive(
    from: &mut iroh::endpoint::RecvStream,
    function: DigestFn,
    digest: &Digest,
    path: &Path,
) -> Result<()> {
    let path = path.to_path_buf();
    let mut file = tokio::task::spawn_blocking(|| std::fs::File::create_new(path)).await??;
    let mut hasher = function.hasher();
    let mut left = digest.size;
    while left > 0 {
        let len = left.min(PIECE as u64) as usize;
        let mut sent = [0; 4];
        fill(from, &mut sent).await?;
        let sent = u32::from_be_bytes(sent) as usize;
        if sent > len {
            bail!("a piece of {len} bytes in {sent}");
        }
        let mut sent = vec![0; sent];
        fill(from, &mut sent).await?;
        (file, hasher) = tokio::task::spawn_blocking(move || {
            let piece = expand(sent, len)?;
            hasher.update(&piece);
            file.write_all(&piece)?;
            anyhow::Ok((file, hasher))
        })
        .await??;
        left -= len as u64;
    }
    let found = hasher.finish();
    if found != *digest {
        bail!("it sent {found}");
    }
    Ok(())
}

/// Read as many bytes as `buffer` holds, however slowly they come.
async fn fill(from: &mut iroh::endpoint::RecvStream, mut buffer: &mut [u8]) -> Result<()> {
    while !buffer.is_empty() {
        let read = tokio::time::timeout(SILENCE, from.read(buffer))
            .await
            .context("the holder went silent")??;
        let Some(n) = read else {
            bail!("the blob ended early");
        };
        buffer = &mut buffer[n..];
    }
    Ok(())
}

#[cfg(test)]
mod test_peer;
