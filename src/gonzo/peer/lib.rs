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
//! does not have it, and then the blob. A stream that ends early is a
//! failure of the holder's. All of this is wire format, and changing it
//! means a new ALPN.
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

/// How much of a blob is read before it is written out.
const BUFFER: usize = 1 << 20;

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
    while let Some(piece) = data.try_next().await? {
        stream.write_all(&piece).await?;
    }
    stream.shutdown().await?;
    Ok(())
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
    let mut left = digest.size;
    let mut state = None;
    let mut buffer = Vec::new();
    loop {
        let want = left.min(BUFFER as u64) as usize;
        buffer.resize(want, 0);
        let mut filled = 0;
        while filled < want {
            let read = tokio::time::timeout(SILENCE, from.read(&mut buffer[filled..]))
                .await
                .context("the holder went silent")??;
            match read {
                Some(n) => filled += n,
                None => bail!("the blob ended {} bytes early", left - filled as u64),
            }
        }
        left -= want as u64;
        let path = path.clone();
        (state, buffer) = tokio::task::spawn_blocking(move || {
            let (mut file, mut hasher) = match state {
                Some(state) => state,
                None => (std::fs::File::create_new(&path)?, function.hasher()),
            };
            hasher.update(&buffer);
            file.write_all(&buffer)?;
            std::io::Result::Ok((Some((file, hasher)), buffer))
        })
        .await??;
        if left == 0 {
            break;
        }
    }
    let (_, hasher) = state.expect("made on the first turn");
    let found = hasher.finish();
    if found != *digest {
        bail!("it sent {found}");
    }
    Ok(())
}

#[cfg(test)]
mod test_peer;
