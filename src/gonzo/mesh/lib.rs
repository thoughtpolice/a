// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! How gonzo daemons and their workers reach each other: [`iroh_mesh`],
//! with the daemon as its host and workers as its members, speaking
//! [`PROTOCOL`], and gRPC over the streams workers open ([`channel`]). See
//! `src/gonzo/notes/execution.md`.

mod find;
mod grpc;

pub use find::{Daemon, Invitation, join};
pub use grpc::channel;
pub use iroh_mesh::*;

/// What workers and daemons speak. Every field is wire format: changing
/// one strands every worker, ticket and join code in use.
pub const PROTOCOL: Protocol = Protocol {
    alpn: b"gonzo/worker/1",
    name: "gonzo",
    host: "daemon",
    member: "worker",
};

/// What nodes, which have stores of their own, and the leader of their
/// store speak: gRPC, as with workers. Named as [`PROTOCOL`] is, so that
/// one join code serves both; what each end calls itself keeps their proofs
/// apart.
///
/// Nodes also read each other's blobs, so a new version of [`PEERS`] makes
/// this a new one too: a machine left behind is then refused when it joins,
/// and not when an action needs its files.
pub const NODES: Protocol = Protocol {
    alpn: b"gonzo/node/2",
    name: "gonzo",
    host: "leader",
    member: "node",
};

/// What machines read each other's blobs over (see the `peer` crate). The
/// key is one the leader gives its nodes.
pub const PEERS: Protocol = Protocol {
    alpn: b"gonzo/peer/2",
    name: "gonzo",
    host: "holder",
    member: "reader",
};

/// How a node's endpoint uses QUIC. Others are sent to a node for blobs until
/// its connection to the leader is known to be lost, so that takes less time
/// than for a worker.
pub fn node_transport() -> Transport {
    Transport {
        keep_alive: std::time::Duration::from_secs(4),
        idle_timeout: std::time::Duration::from_secs(15),
        ..Transport::default()
    }
}

/// The ALPN workers dial daemons on.
pub const ALPN: &[u8] = PROTOCOL.alpn;

#[cfg(test)]
mod tests;
