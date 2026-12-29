// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The leader's side of `gonzo.node.v1`: a [`Node`]'s index and packs, for
//! the nodes that join it.

use std::collections::HashMap;
use std::path::Path;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

use anyhow::{Context as _, Result};
use async_trait::async_trait;
use bytes::{Bytes, BytesMut};
use futures::{Stream, StreamExt as _};
use tonic::{Request, Response, Status, Streaming};

use blob_pack::PackId;
use cold_tier::{ColdTier as _, PART_LEN, PackClaim, PartTag, check_pack};
use gonzo_protos::node::v1 as proto;
use gonzo_protos::node::v1::leader_server::{Leader, LeaderServer};
use gonzo_protos::node::v1::store_pack_request::{End, Step};
use index::{Blob, NodeId, PackState};
use mesh::{EndpointAddr, JoinKey};
use reapi_cas::{Digest, DigestFn};

use crate::store::index_error;
use crate::wire::{self, status};
use crate::{Node, Peers};

/// The nodes that are there, and how to read from them.
struct Roster {
    reader: peer::Reader,
    /// By attendance, since a node may be back before its last one is known
    /// to have ended.
    present: Mutex<HashMap<NodeId, Vec<(u64, EndpointAddr)>>>,
}

impl Roster {
    fn present(&self) -> std::sync::MutexGuard<'_, HashMap<NodeId, Vec<(u64, EndpointAddr)>>> {
        self.present.lock().unwrap_or_else(|e| e.into_inner())
    }

    fn address(&self, node: &NodeId) -> Option<EndpointAddr> {
        let present = self.present();
        Some(present.get(node)?.last()?.1.clone())
    }
}

#[async_trait]
impl Peers for Roster {
    fn is_live(&self, node: &NodeId) -> bool {
        self.present().contains_key(node)
    }

    async fn read(
        &self,
        node: &NodeId,
        function: DigestFn,
        digest: &Digest,
        path: &Path,
    ) -> Result<bool> {
        let address = self.address(node).context("the node has left")?;
        self.reader.read(&address, function, digest, path).await
    }
}

/// A node being there, until this is dropped.
struct Attendance {
    roster: Arc<Roster>,
    node: NodeId,
    name: String,
    number: u64,
}

impl Drop for Attendance {
    fn drop(&mut self) {
        let mut present = self.roster.present();
        if let Some(attendances) = present.get_mut(&self.node) {
            attendances.retain(|(number, _)| *number != self.number);
            if attendances.is_empty() {
                present.remove(&self.node);
                tracing::info!(node = %self.name, "a node left");
            }
        }
    }
}

/// See the module documentation.
#[derive(Clone)]
pub struct LeaderService {
    node: Arc<Node>,
    roster: Arc<Roster>,
    endpoint: mesh::Endpoint,
    peer_key: JoinKey,
    attendances: Arc<std::sync::atomic::AtomicU64>,
    dismissed: tokio::sync::watch::Sender<bool>,
}

impl LeaderService {
    /// Lead with `node`'s store, which reads from nodes that join from now
    /// on. `peer_key` lets nodes read from one another, and from `endpoint`,
    /// which should serve `node` on [`mesh::PEERS`] too.
    pub fn new(node: Arc<Node>, endpoint: mesh::Endpoint, peer_key: JoinKey) -> Self {
        let roster = Arc::new(Roster {
            reader: peer::Reader::new(endpoint.clone(), peer_key.clone()),
            present: Mutex::default(),
        });
        node.set_peers(roster.clone());
        Self {
            node,
            roster,
            endpoint,
            peer_key,
            attendances: Arc::default(),
            dismissed: tokio::sync::watch::Sender::new(false),
        }
    }

    /// Send every node away, as the leader is stopping.
    pub fn dismiss(&self) {
        self.dismissed.send_replace(true);
    }

    pub fn server(self) -> LeaderServer<Self> {
        LeaderServer::new(self)
    }

    /// Store the pack that `steps` carry, and return what is claimed of it.
    async fn receive(
        &self,
        pack: PackId,
        steps: &mut Streaming<proto::StorePackRequest>,
    ) -> Result<PackClaim, Status> {
        let cold = &self.node.local.cold;
        let cold_error = |e| status(crate::store::cold_error(e));
        let mut upload = None;
        let mut buffer = BytesMut::new();
        let mut tags: Vec<PartTag> = Vec::new();
        let received = async {
            let end = loop {
                match steps.message().await?.and_then(|m| m.step) {
                    Some(Step::Data(data)) => buffer.extend_from_slice(&data),
                    Some(Step::End(end)) => break end,
                    Some(Step::Begin(_)) => {
                        return Err(Status::invalid_argument("a pack begins once"));
                    }
                    None => return Err(Status::cancelled("the pack was not finished")),
                }
                // A pack of small blobs is about two parts long, and is
                // stored at once.
                if upload.is_none() && buffer.len() as u64 > 3 * PART_LEN {
                    upload = Some(cold.create_upload(pack).await.map_err(cold_error)?);
                }
                if let Some(upload) = &upload {
                    while buffer.len() as u64 >= PART_LEN {
                        let part = buffer.split_to(PART_LEN as usize).freeze();
                        let number = tags.len() as u32 + 1;
                        let tag = cold.upload_part(upload, number, part).await;
                        tags.push(tag.map_err(cold_error)?);
                    }
                }
            };
            let rest = std::mem::take(&mut buffer).freeze();
            match &upload {
                None => cold.put(pack, rest).await.map_err(cold_error)?,
                Some(upload) => {
                    if !rest.is_empty() {
                        let number = tags.len() as u32 + 1;
                        let tag = cold.upload_part(upload, number, rest).await;
                        tags.push(tag.map_err(cold_error)?);
                    }
                    let done = cold.complete_upload(upload, &tags, end.len).await;
                    done.map_err(cold_error)?;
                }
            }
            let End {
                len,
                footer_len,
                footer_crc32c,
            } = end;
            Ok(PackClaim {
                len,
                footer_len,
                footer_crc32c,
            })
        }
        .await;
        if received.is_err()
            && let Some(upload) = &upload
            && let Err(e) = cold.abort_upload(upload).await
        {
            tracing::warn!(%pack, "abandoning a pack failed: {e}");
        }
        received
    }
}

type Answers<T> = Pin<Box<dyn Stream<Item = Result<T, Status>> + Send>>;

#[tonic::async_trait]
impl Leader for LeaderService {
    async fn join(
        &self,
        request: Request<proto::JoinRequest>,
    ) -> Result<Response<proto::JoinResponse>, Status> {
        let request = request.into_inner();
        let node = wire::node(&request.node)?;
        tracing::debug!(%node, version = %request.version, "a node is joining");
        Ok(Response::new(proto::JoinResponse {
            store: self.node.local.index.store_id().to_string(),
            leader: wire::node_id(&self.node.id()),
            address: iroh_dial::Target::from(self.endpoint.addr()).to_string(),
            peer_key: Bytes::copy_from_slice(&self.peer_key.to_bytes()),
            version: option_env!("depot_VERSION").unwrap_or("dev").to_string(),
        }))
    }

    type AttendStream = Answers<proto::AttendResponse>;

    async fn attend(
        &self,
        request: Request<proto::AttendRequest>,
    ) -> Result<Response<Self::AttendStream>, Status> {
        let request = request.into_inner();
        let node = wire::node(&request.node)?;
        let address: iroh_dial::Target = request
            .address
            .parse()
            .map_err(|e| Status::invalid_argument(format!("the node's address: {e}")))?;
        // Else others would dial one node and ask for another's blobs.
        if address.id().as_bytes() != &node.0 || node == self.node.id() {
            return Err(Status::invalid_argument(
                "the address is not of the node that joins",
            ));
        }
        let index = &self.node.local.index;
        let seen = index.see_node(node, request.name.clone()).await;
        seen.map_err(|e| status(index_error(e)))?;

        let number = self
            .attendances
            .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let mut present = self.roster.present();
        present
            .entry(node)
            .or_default()
            .push((number, address.into()));
        drop(present);
        tracing::info!(node = %request.name, "a node joined");
        let attendance = Attendance {
            roster: self.roster.clone(),
            node,
            name: request.name,
            number,
        };
        let mut dismissed = self.dismissed.subscribe();
        let end = async move {
            let _ = dismissed.wait_for(|dismissed| *dismissed).await;
        };
        // Dropped with the call, however it ends.
        let answers = futures::stream::iter([Ok(proto::AttendResponse {})])
            .chain(futures::stream::pending())
            .take_until(Box::pin(end))
            .inspect(move |_| {
                let _ = &attendance;
            });
        Ok(Response::new(Box::pin(answers)))
    }

    async fn locate(
        &self,
        request: Request<proto::LocateRequest>,
    ) -> Result<Response<proto::LocateResponse>, Status> {
        let digests = wire::digests(&request.into_inner().blobs)?;
        let found = self.node.local.index.locate(&digests).await;
        let found = found.map_err(|e| status(index_error(e)))?;
        let mut nodes: HashMap<NodeId, String> = HashMap::new();
        for blob in &found {
            if let Some(Blob::Pending(node)) = blob
                && !nodes.contains_key(node)
                && let Some(address) = self.roster.address(node)
            {
                nodes.insert(*node, iroh_dial::Target::from(address).to_string());
            }
        }
        Ok(Response::new(proto::LocateResponse {
            places: found.into_iter().map(wire::place).collect(),
            nodes: nodes
                .into_iter()
                .map(|(node, address)| proto::Node {
                    node: wire::node_id(&node),
                    address,
                })
                .collect(),
        }))
    }

    async fn register(
        &self,
        request: Request<proto::RegisterRequest>,
    ) -> Result<Response<proto::RegisterResponse>, Status> {
        let request = request.into_inner();
        let node = wire::node(&request.node)?;
        let blobs = request.blobs.into_iter().map(wire::registered);
        let blobs = blobs.collect::<Result<_, _>>()?;
        let registered = self.node.local.index.register(node, blobs, None).await;
        registered.map_err(|e| status(index_error(e)))?;
        Ok(Response::new(proto::RegisterResponse {}))
    }

    async fn disown(
        &self,
        request: Request<proto::DisownRequest>,
    ) -> Result<Response<proto::DisownResponse>, Status> {
        let request = request.into_inner();
        let node = wire::node(&request.node)?;
        let digests = wire::digests(&request.blobs)?;
        let disowned = self.node.local.index.disown(node, digests).await;
        disowned.map_err(|e| status(index_error(e)))?;
        Ok(Response::new(proto::DisownResponse {}))
    }

    type ListPendingStream = Answers<proto::ListPendingResponse>;

    async fn list_pending(
        &self,
        request: Request<proto::ListPendingRequest>,
    ) -> Result<Response<Self::ListPendingStream>, Status> {
        let node = wire::node(&request.into_inner().node)?;
        let pending = self.node.local.index.pending_on(&node).await;
        let pending = pending.map_err(|e| status(index_error(e)))?;
        let batches: Vec<_> = pending
            .chunks(wire::BATCH)
            .map(|batch| {
                Ok(proto::ListPendingResponse {
                    blobs: wire::blobs(batch),
                })
            })
            .collect();
        Ok(Response::new(Box::pin(futures::stream::iter(batches))))
    }

    async fn settled(
        &self,
        request: Request<proto::SettledRequest>,
    ) -> Result<Response<proto::SettledResponse>, Status> {
        let digests = wire::digests(&request.into_inner().blobs)?;
        let settled = self.node.local.index.settled(&digests).await;
        let settled = settled.map_err(|e| status(index_error(e)))?;
        Ok(Response::new(proto::SettledResponse { settled }))
    }

    async fn allocate_pack(
        &self,
        request: Request<proto::AllocatePackRequest>,
    ) -> Result<Response<proto::AllocatePackResponse>, Status> {
        let node = wire::node(&request.into_inner().node)?;
        let pack = self.node.local.index.allocate_pack(node).await;
        let pack = pack.map_err(|e| status(index_error(e)))?;
        Ok(Response::new(proto::AllocatePackResponse {
            pack: wire::pack_id(pack),
        }))
    }

    async fn store_pack(
        &self,
        request: Request<Streaming<proto::StorePackRequest>>,
    ) -> Result<Response<proto::StorePackResponse>, Status> {
        let mut steps = request.into_inner();
        let Some(Step::Begin(begin)) = steps.message().await?.and_then(|m| m.step) else {
            return Err(Status::invalid_argument("a pack starts with Begin"));
        };
        let pack = wire::pack(&begin.pack)?;
        let local = &self.node.local;
        let state = local.index.pack(pack).await;
        match state.map_err(|e| status(index_error(e)))? {
            Some(PackState::Allocated { .. }) => {}
            _ => return Err(Status::failed_precondition("the pack is not allocated")),
        }
        let claim = self.receive(pack, &mut steps).await?;
        // What is recorded is what is stored, not what was said to be.
        let footer = check_pack(&*local.cold, pack, &claim)
            .await
            .map_err(|e| Status::data_loss(format!("the pack did not arrive whole: {e}")))?;
        let known = |digest: &blob_pack::Digest| {
            DigestFn::from_proto_i32(i32::from(digest.function.code())).is_some()
        };
        if !footer.entries.iter().all(|entry| known(&entry.digest)) {
            return Err(Status::invalid_argument("an unknown digest function"));
        }
        let blobs = footer.entries.len();
        let committed = local.index.commit_pack(pack, claim.len, footer.entries);
        committed.await.map_err(|e| status(index_error(e)))?;
        tracing::info!(%pack, blobs, pack_bytes = claim.len, "a node stored a pack");
        Ok(Response::new(proto::StorePackResponse {}))
    }
}
