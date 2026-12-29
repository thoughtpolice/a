// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The index and the packs, on the leader's machine.

use std::collections::HashMap;
use std::sync::{Arc, Mutex, RwLock};

use anyhow::{Context as _, Result};
use async_trait::async_trait;
use bytes::Bytes;
use futures::{StreamExt as _, TryStreamExt as _};
use tokio::sync::mpsc;
use tokio_stream::wrappers::ReceiverStream;
use tonic::transport::Channel;

use blob_pack::{Entry, PackId, TRAILER_LEN};
use cold_tier::PackClaim;
use gonzo_protos::node::v1 as proto;
use gonzo_protos::node::v1::leader_client::LeaderClient;
use gonzo_protos::node::v1::store_pack_request::{Begin, End, Step};
use index::{Blob, NewBlob, NodeId};
use mesh::EndpointAddr;
use storage::StoreError;

use crate::catalog::{Catalog, PackUpload};
use crate::wire::{self, BATCH, PIECE, failed};

/// Requests one call has under way.
const REQUESTS: usize = 4;

/// A connection to the leader, which says what this needs.
pub(crate) struct Link {
    pub client: LeaderClient<Channel>,
    pub reader: peer::Reader,
    pub leader: EndpointAddr,
    pub leader_id: NodeId,
    /// The other nodes that were there when last heard of.
    nodes: Mutex<HashMap<NodeId, EndpointAddr>>,
}

impl Link {
    pub fn new(
        client: LeaderClient<Channel>,
        reader: peer::Reader,
        leader: EndpointAddr,
        leader_id: NodeId,
    ) -> Self {
        Link {
            client,
            reader,
            leader,
            leader_id,
            nodes: Mutex::default(),
        }
    }

    pub fn address(&self, node: &NodeId) -> Option<EndpointAddr> {
        let nodes = self.nodes.lock().unwrap_or_else(|e| e.into_inner());
        nodes.get(node).cloned()
    }

    async fn locate(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<Option<Blob>>> {
        let request = proto::LocateRequest {
            blobs: wire::blobs(blobs),
        };
        let response = self.client.clone().locate(request).await;
        let response = response.map_err(failed)?.into_inner();
        if response.places.len() != blobs.len() {
            return Err(StoreError::Internal(
                "the leader left out some blobs".into(),
            ));
        }
        let places = response.places.into_iter().map(wire::placed);
        let places: Vec<Option<Blob>> = places.collect::<Result<_, _>>().map_err(failed)?;

        let mut there = HashMap::new();
        for node in response.nodes {
            let id = wire::node(&node.node).map_err(failed)?;
            if let Ok(address) = node.address.parse::<iroh_dial::Target>() {
                there.insert(id, EndpointAddr::from(address));
            }
        }
        let mut nodes = self.nodes.lock().unwrap_or_else(|e| e.into_inner());
        for place in places.iter().flatten() {
            if let Blob::Pending(node) = place {
                match there.get(node) {
                    Some(address) => drop(nodes.insert(*node, address.clone())),
                    None => drop(nodes.remove(node)),
                }
            }
        }
        Ok(places)
    }
}

/// The leader, while this node is connected to it.
pub(crate) struct Remote {
    pub id: NodeId,
    link: RwLock<Option<Arc<Link>>>,
}

impl Remote {
    pub fn new(id: NodeId) -> Self {
        Remote {
            id,
            link: RwLock::default(),
        }
    }

    pub fn connect(&self, link: Option<Arc<Link>>) {
        *self.link.write().unwrap_or_else(|e| e.into_inner()) = link;
    }

    pub fn link(&self) -> storage::Result<Arc<Link>> {
        let link = self.link.read().unwrap_or_else(|e| e.into_inner());
        link.clone()
            .ok_or_else(|| StoreError::Unavailable("not connected to the leader".into()))
    }
}

#[async_trait]
impl Catalog for Arc<Remote> {
    fn ready(&self) -> storage::Result<()> {
        self.link().map(drop)
    }

    fn connected(&self) -> bool {
        self.link().is_ok()
    }

    fn is_live(&self, node: &NodeId) -> bool {
        self.link()
            .is_ok_and(|link| link.leader_id == *node || link.address(node).is_some())
    }

    async fn locate(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<Option<Blob>>> {
        let link = self.link()?;
        let batches: Vec<Vec<_>> = blobs.chunks(BATCH).map(<[_]>::to_vec).collect();
        let found: Vec<Vec<Option<Blob>>> = futures::stream::iter(batches)
            .map(|batch| {
                let link = link.clone();
                async move { link.locate(&batch).await }
            })
            .buffered(REQUESTS)
            .try_collect()
            .await?;
        Ok(found.into_iter().flatten().collect())
    }

    async fn register(&self, blobs: Vec<NewBlob>) -> storage::Result<()> {
        let link = self.link()?;
        let mut blobs = blobs.into_iter().map(wire::new_blob).peekable();
        while blobs.peek().is_some() {
            let request = proto::RegisterRequest {
                node: wire::node_id(&self.id),
                blobs: blobs.by_ref().take(BATCH).collect(),
            };
            let registered = link.client.clone().register(request).await;
            registered.map_err(failed)?;
        }
        Ok(())
    }

    async fn disown(&self, blobs: Vec<blob_pack::Digest>) -> storage::Result<()> {
        let link = self.link()?;
        for batch in blobs.chunks(BATCH) {
            let request = proto::DisownRequest {
                node: wire::node_id(&self.id),
                blobs: wire::blobs(batch),
            };
            link.client.clone().disown(request).await.map_err(failed)?;
        }
        Ok(())
    }

    async fn pending(&self) -> storage::Result<Vec<blob_pack::Digest>> {
        let request = proto::ListPendingRequest {
            node: wire::node_id(&self.id),
        };
        let mut client = self.link()?.client.clone();
        let mut batches = client
            .list_pending(request)
            .await
            .map_err(failed)?
            .into_inner();
        let mut pending = Vec::new();
        while let Some(batch) = batches.message().await.map_err(failed)? {
            pending.extend(wire::digests(&batch.blobs).map_err(failed)?);
        }
        Ok(pending)
    }

    async fn settled(&self, blobs: &[blob_pack::Digest]) -> storage::Result<Vec<bool>> {
        let link = self.link()?;
        let mut settled = Vec::with_capacity(blobs.len());
        for batch in blobs.chunks(BATCH) {
            let request = proto::SettledRequest {
                blobs: wire::blobs(batch),
            };
            let response = link.client.clone().settled(request).await;
            settled.extend(response.map_err(failed)?.into_inner().settled);
        }
        Ok(settled)
    }

    async fn allocate_pack(&self) -> storage::Result<PackId> {
        let request = proto::AllocatePackRequest {
            node: wire::node_id(&self.id),
        };
        let response = self.link()?.client.clone().allocate_pack(request).await;
        wire::pack(&response.map_err(failed)?.into_inner().pack).map_err(failed)
    }

    async fn store_pack(&self, pack: PackId, bytes: Bytes, entries: Vec<Entry>) -> Result<()> {
        let mut upload = self.begin_pack(pack).await?;
        let len = bytes.len() as u64;
        upload.part(bytes).await?;
        upload.finish(len, entries).await
    }

    async fn begin_pack(&self, pack: PackId) -> Result<Box<dyn PackUpload>> {
        let mut client = self.link()?.client.clone();
        let (steps, sent) = mpsc::channel(4);
        let call = tokio::spawn(async move {
            client
                .store_pack(ReceiverStream::new(sent))
                .await
                .map(drop)
                .map_err(|e| failed(e).into())
        });
        let mut upload = RemoteUpload {
            steps: Some(steps),
            call: Some(call),
            tail: Vec::new(),
        };
        let pack = wire::pack_id(pack);
        upload.send(Step::Begin(Begin { pack })).await?;
        Ok(Box::new(upload))
    }
}

struct RemoteUpload {
    /// Dropped to end the call, before its end was sent if it is to fail.
    steps: Option<mpsc::Sender<proto::StorePackRequest>>,
    call: Option<tokio::task::JoinHandle<Result<()>>>,
    /// The last bytes sent, as many as the pack's trailer has.
    tail: Vec<u8>,
}

impl RemoteUpload {
    async fn send(&mut self, step: Step) -> Result<()> {
        let request = proto::StorePackRequest { step: Some(step) };
        let steps = self.steps.as_ref().context("the pack is finished")?;
        if steps.send(request).await.is_err() {
            // The leader has answered early, which it does to refuse.
            self.answer().await?;
            anyhow::bail!("the leader stopped taking the pack");
        }
        Ok(())
    }

    async fn answer(&mut self) -> Result<()> {
        self.steps = None;
        self.call.take().context("the pack is finished")?.await?
    }
}

#[async_trait]
impl PackUpload for RemoteUpload {
    async fn part(&mut self, mut bytes: Bytes) -> Result<()> {
        let trailer = TRAILER_LEN as usize;
        self.tail
            .extend_from_slice(&bytes[bytes.len().saturating_sub(trailer)..]);
        let extra = self.tail.len().saturating_sub(trailer);
        self.tail.drain(..extra);
        while !bytes.is_empty() {
            let piece = bytes.split_to(bytes.len().min(PIECE));
            self.send(Step::Data(piece)).await?;
        }
        Ok(())
    }

    async fn finish(&mut self, len: u64, _: Vec<Entry>) -> Result<()> {
        let claim = PackClaim::of_tail(&self.tail, len)?;
        self.send(Step::End(End {
            len: claim.len,
            footer_len: claim.footer_len,
            footer_crc32c: claim.footer_crc32c,
        }))
        .await?;
        self.answer().await
    }

    async fn abandon(&mut self) {
        self.steps = None;
    }
}
