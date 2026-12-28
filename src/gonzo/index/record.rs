// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Keys and values as they are stored. All of this is on-disk format:
//! integers in keys are big-endian, so that they sort, and little-endian in
//! values, and every value starts with a byte saying which form it has.

use std::fmt;

use blob_pack::{Digest, DigestFunction, LOCATION_LEN, Location, PackId};
use bytes::{BufMut as _, Bytes, BytesMut};

/// The largest blob kept in its own record.
pub const INLINE_MAX: usize = 4096;

/// The layout this version reads and writes.
pub(crate) const LAYOUT: u32 = 1;

pub(crate) const BLOB: u8 = b'b';
pub(crate) const ACTION: u8 = b'a';
pub(crate) const PACK: u8 = b'p';
pub(crate) const PENDING: u8 = b'q';
pub(crate) const NODE: u8 = b'n';
pub(crate) const NOTE: u8 = b'x';
pub(crate) const META: u8 = b'm';

/// Every first byte of a key.
pub(crate) const KINDS: [u8; 7] = [BLOB, ACTION, PACK, PENDING, NODE, NOTE, META];

/// A node's identity: its public key.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct NodeId(pub [u8; 32]);

impl fmt::Display for NodeId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.iter().try_for_each(|b| write!(f, "{b:02x}"))
    }
}

impl fmt::Debug for NodeId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "NodeId({self})")
    }
}

/// The identity of one store, made up when it is created: a file a node
/// holds as a copy of a cold blob is a copy of one in this store alone.
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
pub struct StoreId(pub [u8; 16]);

impl fmt::Display for StoreId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        self.0.iter().try_for_each(|b| write!(f, "{b:02x}"))
    }
}

impl fmt::Debug for StoreId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "StoreId({self})")
    }
}

/// Where a blob is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Blob {
    /// Here.
    Inline(Bytes),
    /// On this node, and not known to be anywhere else.
    Pending(NodeId),
    /// In the cold tier.
    Cold { pack: PackId, location: Location },
}

/// How far a pack has got.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PackState {
    /// A node may be writing it. Times are in ms since the epoch.
    Allocated { node: NodeId, at: i64 },
    /// It is in the cold tier, and records may point into it.
    Committed { bytes: u64, entries: u32 },
    /// Nothing points into it any more.
    Retired { at: i64 },
}

fn digest_key(kind: u8, digest: &Digest) -> Bytes {
    let mut key = BytesMut::with_capacity(34);
    key.put_u8(kind);
    key.put_u8(digest.function.code());
    key.put_slice(&digest.hash);
    key.freeze()
}

pub(crate) fn blob_key(digest: &Digest) -> Bytes {
    digest_key(BLOB, digest)
}

pub(crate) fn action_key(digest: &Digest) -> Bytes {
    digest_key(ACTION, digest)
}

pub(crate) fn note_key(name: &[u8]) -> Bytes {
    [&[NOTE], name].concat().into()
}

pub(crate) fn pack_key(pack: PackId) -> Bytes {
    let mut key = BytesMut::with_capacity(17);
    key.put_u8(PACK);
    key.put_slice(pack.as_bytes());
    key.freeze()
}

pub(crate) fn parse_pack_key(key: &[u8]) -> Option<PackId> {
    let id = key.strip_prefix(&[PACK])?;
    Some(PackId::from_bytes(id.try_into().ok()?))
}

/// What the keys of every blob pending on `node` start with.
pub(crate) fn pending_prefix(node: &NodeId) -> Bytes {
    let mut key = BytesMut::with_capacity(33);
    key.put_u8(PENDING);
    key.put_slice(&node.0);
    key.freeze()
}

pub(crate) fn pending_key(node: &NodeId, digest: &Digest) -> Bytes {
    let mut key = BytesMut::with_capacity(66);
    key.put_u8(PENDING);
    key.put_slice(&node.0);
    key.put_u8(digest.function.code());
    key.put_slice(&digest.hash);
    key.freeze()
}

pub(crate) fn encode_pending(digest: &Digest) -> Bytes {
    Bytes::copy_from_slice(&digest.size.to_le_bytes())
}

pub(crate) fn parse_pending(key: &[u8], value: &[u8]) -> Option<Digest> {
    let digest = key.strip_prefix(&[PENDING])?.get(32..)?;
    let (function, hash) = digest.split_first()?;
    Some(Digest::new(
        DigestFunction::from_code(*function).ok()?,
        hash.try_into().ok()?,
        u64::from_le_bytes(value.try_into().ok()?),
    ))
}

pub(crate) fn node_key(node: &NodeId) -> Bytes {
    let mut key = BytesMut::with_capacity(33);
    key.put_u8(NODE);
    key.put_slice(&node.0);
    key.freeze()
}

pub(crate) fn parse_node_key(key: &[u8]) -> Option<NodeId> {
    Some(NodeId(key.strip_prefix(&[NODE])?.try_into().ok()?))
}

pub(crate) fn format_key() -> Bytes {
    Bytes::from_static(b"mformat")
}

/// Reads a value from the front. Each step is `None` past the end.
struct Reader(Bytes);

impl Reader {
    fn take(&mut self, n: usize) -> Option<Bytes> {
        (self.0.len() >= n).then(|| self.0.split_to(n))
    }

    fn array<const N: usize>(&mut self) -> Option<[u8; N]> {
        self.take(N)?.as_ref().try_into().ok()
    }

    fn u8(&mut self) -> Option<u8> {
        self.array::<1>().map(|b| b[0])
    }

    fn u32(&mut self) -> Option<u32> {
        self.array().map(u32::from_le_bytes)
    }

    fn u64(&mut self) -> Option<u64> {
        self.array().map(u64::from_le_bytes)
    }

    fn i64(&mut self) -> Option<i64> {
        self.array().map(i64::from_le_bytes)
    }

    /// `value`, if nothing is left over.
    fn end<T>(self, value: T) -> Option<T> {
        self.0.is_empty().then_some(value)
    }
}

/// A blob's record: its size, and where it is.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct BlobRecord {
    pub size: u64,
    pub blob: Blob,
}

impl BlobRecord {
    pub fn encode(&self) -> Bytes {
        let mut out = BytesMut::with_capacity(64);
        let tag = match self.blob {
            Blob::Inline(_) => 1,
            Blob::Pending(_) => 2,
            Blob::Cold { .. } => 3,
        };
        out.put_u8(tag);
        out.put_u64_le(self.size);
        match &self.blob {
            Blob::Inline(data) => out.put_slice(data),
            Blob::Pending(node) => out.put_slice(&node.0),
            Blob::Cold { pack, location } => {
                out.put_slice(pack.as_bytes());
                out.put_slice(&location.to_bytes());
            }
        }
        out.freeze()
    }

    pub fn decode(value: &Bytes) -> Option<Self> {
        let mut r = Reader(value.clone());
        let (tag, size) = (r.u8()?, r.u64()?);
        let blob = match tag {
            1 => {
                let data = r.take(usize::try_from(size).ok()?)?;
                Blob::Inline(data)
            }
            2 => Blob::Pending(NodeId(r.array()?)),
            3 => Blob::Cold {
                pack: PackId::from_bytes(r.array()?),
                location: Location::from_bytes(&r.array::<LOCATION_LEN>()?).ok()?,
            },
            _ => return None,
        };
        r.end(BlobRecord { size, blob })
    }
}

/// What an action produced.
#[derive(Clone, Debug, PartialEq, Eq)]
pub(crate) struct ActionRecord {
    /// The node that ran it, and when, in ms since the epoch.
    pub node: NodeId,
    pub at: i64,
    /// Every blob a client told of this result may ask for, those inside
    /// output trees too, so that checking for them reads no tree.
    pub needs: Vec<Digest>,
    /// The encoded `ActionResult`, which means nothing here.
    pub result: Bytes,
}

impl ActionRecord {
    pub fn encode(&self) -> Bytes {
        let mut out = BytesMut::with_capacity(45 + 41 * self.needs.len() + self.result.len());
        out.put_u8(1);
        out.put_slice(&self.node.0);
        out.put_i64_le(self.at);
        out.put_u32_le(u32::try_from(self.needs.len()).expect("checked when registered"));
        for digest in &self.needs {
            out.put_u8(digest.function.code());
            out.put_slice(&digest.hash);
            out.put_u64_le(digest.size);
        }
        out.put_slice(&self.result);
        out.freeze()
    }

    pub fn decode(value: &Bytes) -> Option<Self> {
        let mut r = Reader(value.clone());
        if r.u8()? != 1 {
            return None;
        }
        let (node, at, count) = (NodeId(r.array()?), r.i64()?, r.u32()?);
        // The count is not to be trusted with an allocation.
        let needs = (0..count)
            .map(|_| {
                let function = DigestFunction::from_code(r.u8()?).ok()?;
                Some(Digest::new(function, r.array()?, r.u64()?))
            })
            .collect::<Option<Vec<_>>>()?;
        Some(ActionRecord {
            node,
            at,
            needs,
            result: r.0,
        })
    }
}

impl PackState {
    pub(crate) fn encode(&self) -> Bytes {
        let mut out = BytesMut::with_capacity(41);
        match self {
            PackState::Allocated { node, at } => {
                out.put_u8(1);
                out.put_slice(&node.0);
                out.put_i64_le(*at);
            }
            PackState::Committed { bytes, entries } => {
                out.put_u8(2);
                out.put_u64_le(*bytes);
                out.put_u32_le(*entries);
            }
            PackState::Retired { at } => {
                out.put_u8(3);
                out.put_i64_le(*at);
            }
        }
        out.freeze()
    }

    pub(crate) fn decode(value: &Bytes) -> Option<Self> {
        let mut r = Reader(value.clone());
        let state = match r.u8()? {
            1 => PackState::Allocated {
                node: NodeId(r.array()?),
                at: r.i64()?,
            },
            2 => PackState::Committed {
                bytes: r.u64()?,
                entries: r.u32()?,
            },
            3 => PackState::Retired { at: r.i64()? },
            _ => return None,
        };
        r.end(state)
    }
}

pub(crate) fn encode_node(name: &str, seen: i64) -> Bytes {
    let mut out = BytesMut::with_capacity(9 + name.len());
    out.put_u8(1);
    out.put_i64_le(seen);
    out.put_slice(name.as_bytes());
    out.freeze()
}

pub(crate) fn decode_node(value: &Bytes) -> Option<(String, i64)> {
    let mut r = Reader(value.clone());
    if r.u8()? != 1 {
        return None;
    }
    let seen = r.i64()?;
    Some((String::from_utf8(r.0.to_vec()).ok()?, seen))
}

pub(crate) fn encode_format(id: &StoreId) -> Bytes {
    let mut out = BytesMut::with_capacity(20);
    out.put_u32_le(LAYOUT);
    out.put_slice(&id.0);
    out.freeze()
}

/// The store's ID, or what is wrong with the record.
pub(crate) fn decode_format(value: &Bytes) -> Result<StoreId, String> {
    let mut r = Reader(value.clone());
    match r.u32() {
        Some(LAYOUT) => {}
        Some(other) => return Err(format!("layout {other}, not {LAYOUT}")),
        None => return Err("a format record cut short".into()),
    }
    r.array()
        .map(StoreId)
        .ok_or_else(|| "a format record without a store ID".into())
}
