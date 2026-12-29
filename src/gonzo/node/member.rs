// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A machine that joined another's store: files of its own, and the
//! leader's index.
//!
//! It is what a [`Node`](crate::Node) is without an index and packs. The
//! outputs of its worker stay on its disk, where the leader and the other
//! members read them from, until they cool and it sends them to the leader
//! in packs. The inputs it lacks come from whichever machine has them.

use std::collections::HashMap;
use std::io::{Read as _, Write as _};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context as _, Result};
use async_trait::async_trait;
use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};
use tonic::transport::Channel;

use gonzo_protos::node::v1 as proto;
use gonzo_protos::node::v1::leader_client::LeaderClient;
use index::{Blob, NodeId};
use mesh::JoinKey;
use reapi_cas::{Digest, DigestFn};
use reapi_exec::Blobs;
use reflink_cache::FileCache;
use storage::BlobStream;

use crate::hot::{Hot, Opened, Policy};
use crate::remote::{Link, Remote};
use crate::store::io_error;
use crate::take::Source;
use crate::{blocking, key, wire};

/// Reads one request has under way.
const READS: usize = 32;

/// How to open a [`Member`].
#[derive(Clone)]
pub struct MemberOptions {
    /// What the leader calls this node.
    pub name: String,
    /// Most bytes of files to keep, as for a node.
    pub hot_bytes: u64,
    /// How long a file is only here before it is packed. Shorter than on
    /// the leader, since what is only here is lost to everybody else while
    /// this machine is off.
    pub cool: Duration,
}

impl MemberOptions {
    pub fn new(name: String, hot_bytes: u64) -> Self {
        MemberOptions {
            name,
            hot_bytes,
            cool: Duration::from_secs(60),
        }
    }
}

/// See the module documentation.
pub struct Member {
    hot: Arc<Hot>,
    remote: Arc<Remote>,
    name: String,
    /// The key others read from this machine with, once a leader said.
    peer_key: tokio::sync::watch::Sender<Vec<JoinKey>>,
}

/// Being connected to a leader, until this is dropped.
pub struct Attending {
    remote: Arc<Remote>,
    answers: tonic::Streaming<proto::AttendResponse>,
}

impl Attending {
    /// Resolves once the leader no longer counts this node as there.
    pub async fn ended(&mut self) -> Result<()> {
        while self.answers.message().await?.is_some() {}
        Ok(())
    }
}

impl Drop for Attending {
    fn drop(&mut self) {
        self.remote.connect(None);
    }
}

impl Member {
    /// Open the member's files in `dir`, which nothing else may have open.
    /// `id` is its iroh endpoint's.
    pub async fn open(
        dir: &Path,
        id: mesh::EndpointId,
        options: MemberOptions,
    ) -> Result<Arc<Self>> {
        if dir.join("index").exists() {
            anyhow::bail!(
                "{} is a store that leads; a node that joins another needs its own directory",
                dir.display()
            );
        }
        let id = NodeId(*id.as_bytes());
        let policy = Policy {
            hot_bytes: options.hot_bytes,
            cool: options.cool,
            packs: blob_pack::PackConfig {
                verify_digests: false,
                ..Default::default()
            },
            // Packing shares the network with the inputs of actions.
            packs_at_once: 1,
        };
        let opened = {
            let (dir, hot_bytes) = (dir.to_path_buf(), options.hot_bytes);
            blocking(move || Opened::new(&dir, hot_bytes)).await?
        };
        let remote = Arc::new(Remote::new(id));
        let hot = Hot::new(id, opened, policy, Box::new(remote.clone()));
        hot.start_packing().await;
        Ok(Arc::new(Member {
            hot,
            remote,
            name: options.name,
            peer_key: tokio::sync::watch::Sender::new(Vec::new()),
        }))
    }

    /// The hot store, for a worker on this machine to share.
    pub fn files(&self) -> &Arc<FileCache> {
        &self.hot.files
    }

    /// The key that others read from this machine with, as it changes: what
    /// to serve this on [`mesh::PEERS`] with.
    pub fn peer_keys(&self) -> tokio::sync::watch::Receiver<Vec<JoinKey>> {
        self.peer_key.subscribe()
    }

    /// Become one of the leader's nodes, over `channel`, a connection that
    /// `endpoint` made to it.
    pub async fn attend(&self, channel: Channel, endpoint: &mesh::Endpoint) -> Result<Attending> {
        let node = wire::node_id(&self.hot.id);
        let mut client = LeaderClient::new(channel);
        let request = proto::JoinRequest {
            node: node.clone(),
            version: option_env!("depot_VERSION").unwrap_or("dev").to_string(),
        };
        let joined = client.join(request).await.context("joining the leader")?;
        let joined = joined.into_inner();
        let key = joined.peer_key[..].try_into().context("the peer key")?;
        let key = JoinKey::from_bytes(key);
        self.peer_key.send_replace(vec![key.clone()]);
        let leader: iroh_dial::Target = joined.address.parse()?;
        let link = Link::new(
            client.clone(),
            peer::Reader::new(endpoint.clone(), key),
            leader.into(),
            wire::node(&joined.leader)?,
        );
        self.remote.connect(Some(Arc::new(link)));
        // Disconnects if what follows fails.
        let connected = Disconnect(Some(self.remote.clone()));

        // First, so that nobody comes for what is not here.
        self.hot
            .reconcile(&joined.store)
            .await
            .context("comparing files with the leader")?;
        let request = proto::AttendRequest {
            node,
            name: self.name.clone(),
            address: iroh_dial::Target::from(endpoint.addr()).to_string(),
        };
        let mut answers = client.attend(request).await?.into_inner();
        answers
            .message()
            .await?
            .context("the leader ended the session at once")?;
        Ok(Attending {
            remote: connected.keep(),
            answers,
        })
    }

    /// Send the leader every file that only this machine has.
    pub async fn offload(&self) -> Result<()> {
        self.hot.pack_all().await
    }

    /// Finish what is under way. Files that were not packed are registered
    /// again when the member next joins.
    pub async fn close(&self) -> storage::Result<()> {
        self.hot.close().await
    }

    /// Write one blob, found at `blob`, to a new file at `path`. Returns
    /// whether it was there to write.
    async fn read_to(
        &self,
        link: &Link,
        function: DigestFn,
        digest: Digest,
        blob: Option<Blob>,
        path: PathBuf,
    ) -> Result<bool> {
        let node = match blob {
            _ if digest.size == 0 => {
                tokio::fs::write(&path, b"").await?;
                return Ok(true);
            }
            None => return Ok(false),
            Some(Blob::Inline(data)) => {
                blocking(move || {
                    let mut file = std::fs::File::create_new(&path)?;
                    Ok(file.write_all(&data)?)
                })
                .await?;
                return Ok(true);
            }
            Some(Blob::Pending(node)) if node == self.hot.id => {
                let Some(mut from) = self.open_hot(function, &digest)? else {
                    tracing::error!(%digest, "a blob's only copy is gone");
                    let name = key(function, &digest);
                    self.hot.catalog.disown(vec![name]).await?;
                    return Ok(false);
                };
                blocking(move || {
                    let mut to = std::fs::File::create_new(&path)?;
                    std::io::copy(&mut from, &mut to)?;
                    Ok(())
                })
                .await?;
                return Ok(true);
            }
            Some(Blob::Pending(node)) => Some(node),
            Some(Blob::Cold { .. }) => None,
        };
        if let Some(address) = node.and_then(|node| link.address(&node)) {
            match link.reader.read(&address, function, &digest, &path).await {
                Ok(true) => return Ok(true),
                // Packed and evicted since, or gone.
                Ok(false) => {}
                Err(e) => {
                    tracing::warn!("asking the leader instead: {e:#}");
                    let _ = tokio::fs::remove_file(&path).await;
                }
            }
        }
        // Which has every pack, and may reach a node that this one cannot.
        let leader = &link.leader;
        link.reader.read(leader, function, &digest, &path).await
    }

    fn open_hot(
        &self,
        function: DigestFn,
        digest: &Digest,
    ) -> storage::Result<Option<std::fs::File>> {
        self.hot.open(function, digest).map_err(io_error)
    }

    /// The blob, if it is in a file here.
    async fn read_hot(&self, function: DigestFn, digest: &Digest) -> Result<Option<Bytes>> {
        if digest.size == 0 {
            return Ok(Some(Bytes::new()));
        }
        let Some(mut file) = self.open_hot(function, digest)? else {
            return Ok(None);
        };
        let size = usize::try_from(digest.size)?;
        blocking(move || {
            let mut data = Vec::with_capacity(size);
            file.read_to_end(&mut data)?;
            Ok(Some(data.into()))
        })
        .await
    }
}

/// Disconnects when dropped, unless kept.
struct Disconnect(Option<Arc<Remote>>);

impl Disconnect {
    fn keep(mut self) -> Arc<Remote> {
        self.0.take().expect("kept once")
    }
}

impl Drop for Disconnect {
    fn drop(&mut self) {
        if let Some(remote) = &self.0 {
            remote.connect(None);
        }
    }
}

#[async_trait]
impl Blobs for Member {
    async fn read_blobs(
        &self,
        function: DigestFn,
        digests: &[Digest],
    ) -> Result<HashMap<Digest, Bytes>> {
        let mut blobs = HashMap::with_capacity(digests.len());
        let mut elsewhere = Vec::new();
        for digest in digests {
            match self.read_hot(function, digest).await? {
                Some(data) => drop(blobs.insert(*digest, data)),
                None => elsewhere.push(*digest),
            }
        }
        if elsewhere.is_empty() {
            return Ok(blobs);
        }
        let names: Vec<_> = elsewhere.iter().map(|d| key(function, d)).collect();
        let found = self.hot.catalog.locate(&names).await?;
        let mut files = Vec::new();
        for (digest, blob) in elsewhere.into_iter().zip(found) {
            match blob {
                Some(Blob::Inline(data)) => drop(blobs.insert(digest, data)),
                _ => files.push(digest),
            }
        }
        // Kept from eviction until they are read.
        let _pinned = self.hot.files.fetch(self, function, &files).await?;
        for digest in files {
            let data = self.read_hot(function, &digest).await?;
            blobs.insert(digest, data.context("a file that was just fetched")?);
        }
        Ok(blobs)
    }

    async fn read_to_files(&self, function: DigestFn, blobs: Vec<(Digest, PathBuf)>) -> Result<()> {
        let link = self.remote.link()?;
        let names: Vec<_> = blobs.iter().map(|(d, _)| key(function, d)).collect();
        let found = self.hot.catalog.locate(&names).await?;
        let missing: Vec<Digest> = futures::stream::iter(blobs.into_iter().zip(found))
            .map(|((digest, path), blob)| {
                let link = &link;
                async move {
                    let there = self.read_to(link, function, digest, blob, path).await?;
                    anyhow::Ok((!there).then_some(digest))
                }
            })
            .buffer_unordered(READS)
            .try_filter_map(|missing| async move { Ok(missing) })
            .try_collect()
            .await?;
        if missing.is_empty() {
            Ok(())
        } else {
            Err(reapi_client::Error::Missing(missing).into())
        }
    }

    async fn find_missing(&self, function: DigestFn, digests: &[Digest]) -> Result<Vec<Digest>> {
        self.hot.find_missing(function, digests).await
    }

    async fn write_blobs(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, reapi_exec::Blob)>,
    ) -> Result<()> {
        let blobs = blobs.into_iter().map(|(d, blob)| (d, Source::from(blob)));
        self.hot.take(function, blobs.collect()).await?;
        Ok(())
    }
}

impl reflink_cache::Fetch for Member {
    async fn fetch_to_files(
        &self,
        function: DigestFn,
        blobs: Vec<(Digest, PathBuf)>,
    ) -> Result<()> {
        self.read_to_files(function, blobs).await
    }
}

#[async_trait]
impl peer::Holder for Member {
    /// Only what is on this machine: whoever asks for more is mistaken.
    async fn open(&self, function: DigestFn, digest: &Digest) -> Result<Option<BlobStream>> {
        let file = self.open_hot(function, digest)?;
        Ok(file.map(|file| crate::read::stream(crate::read::Found::File(file), digest.size, 0)))
    }
}
