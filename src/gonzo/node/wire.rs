// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! What `gonzo.node.v1` calls what the index and packs do.

use bytes::Bytes;
use tonic::Status;

use blob_pack::{Digest, DigestFunction, Location, PackId};
use gonzo_protos::node::v1::{self as proto, place};
use index::{Blob, Held, NewBlob, NodeId};
use storage::StoreError;

/// Blobs in one message: with those kept in the index themselves, half of
/// the 4 MiB a message may be.
pub(crate) const BATCH: usize = 512;

/// Bytes of a pack in one message.
pub(crate) const PIECE: usize = 1 << 20;

fn invalid(what: &str) -> Status {
    Status::invalid_argument(format!("malformed {what}"))
}

pub(crate) fn blob(digest: &Digest) -> proto::Blob {
    proto::Blob {
        function: digest.function.code().into(),
        hash: Bytes::copy_from_slice(&digest.hash),
        size: digest.size,
    }
}

pub(crate) fn blobs(digests: &[Digest]) -> Vec<proto::Blob> {
    digests.iter().map(blob).collect()
}

pub(crate) fn digest(blob: &proto::Blob) -> Result<Digest, Status> {
    let function = i32::try_from(blob.function)
        .ok()
        // Only those whose blobs gonzo can also hash.
        .filter(|f| reapi_cas::DigestFn::from_proto_i32(*f).is_some())
        .and_then(DigestFunction::from_reapi);
    let hash = <[u8; 32]>::try_from(&blob.hash[..]);
    match (function, hash) {
        (Some(function), Ok(hash)) => Ok(Digest::new(function, hash, blob.size)),
        _ => Err(invalid("blob")),
    }
}

pub(crate) fn digests(blobs: &[proto::Blob]) -> Result<Vec<Digest>, Status> {
    blobs.iter().map(digest).collect()
}

pub(crate) fn node(id: &[u8]) -> Result<NodeId, Status> {
    id.try_into().map(NodeId).map_err(|_| invalid("node ID"))
}

pub(crate) fn node_id(node: &NodeId) -> Bytes {
    Bytes::copy_from_slice(&node.0)
}

pub(crate) fn pack(id: &[u8]) -> Result<PackId, Status> {
    let id = id.try_into().map_err(|_| invalid("pack ID"))?;
    Ok(PackId::from_bytes(id))
}

pub(crate) fn pack_id(pack: PackId) -> Bytes {
    Bytes::copy_from_slice(pack.as_bytes())
}

pub(crate) fn place(blob: Option<Blob>) -> proto::Place {
    let place = blob.map(|blob| match blob {
        Blob::Inline(data) => place::Place::Inline(data),
        Blob::Pending(node) => place::Place::Pending(node_id(&node)),
        Blob::Cold { pack, location } => place::Place::Cold(proto::Cold {
            pack: pack_id(pack),
            location: Bytes::copy_from_slice(&location.to_bytes()),
        }),
    });
    proto::Place { place }
}

pub(crate) fn placed(place: proto::Place) -> Result<Option<Blob>, Status> {
    Ok(match place.place {
        None => None,
        Some(place::Place::Inline(data)) => Some(Blob::Inline(data)),
        Some(place::Place::Pending(id)) => Some(Blob::Pending(node(&id)?)),
        Some(place::Place::Cold(cold)) => {
            let location = cold.location[..].try_into().ok();
            let location = location.and_then(|bytes| Location::from_bytes(bytes).ok());
            Some(Blob::Cold {
                pack: pack(&cold.pack)?,
                location: location.ok_or_else(|| invalid("location"))?,
            })
        }
    })
}

pub(crate) fn new_blob(new: NewBlob) -> proto::NewBlob {
    proto::NewBlob {
        blob: Some(blob(&new.digest)),
        inline: match new.held {
            Held::Inline(data) => Some(data),
            Held::OnNode => None,
        },
    }
}

pub(crate) fn registered(new: proto::NewBlob) -> Result<NewBlob, Status> {
    Ok(NewBlob {
        digest: digest(&new.blob.ok_or_else(|| invalid("blob"))?)?,
        held: new.inline.map_or(Held::OnNode, Held::Inline),
    })
}

/// How a failure of the leader's store is reported to a node.
pub(crate) fn status(e: StoreError) -> Status {
    match e {
        StoreError::Unavailable(_) | StoreError::DiskFull { .. } => {
            Status::unavailable(e.to_string())
        }
        e => Status::internal(e.to_string()),
    }
}

/// How a node takes a failure to ask the leader.
pub(crate) fn failed(status: Status) -> StoreError {
    StoreError::Unavailable(format!("the leader: {}", status.message()))
}
