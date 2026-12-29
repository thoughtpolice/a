// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Workers on other machines, joining over iroh, and nodes, if the store is
//! one they can share.
//!
//! The daemon's endpoint, the join key its tickets carry, and its join
//! code are kept in `mesh/` in a local store's directory, so that tickets
//! and the code keep working across restarts. Removing `mesh/join-key`
//! revokes every ticket made so far, and removing `mesh/join-code` makes
//! up a new code. `mesh/peer-key` is what nodes read each other's files
//! with, which they are given as they join. A store elsewhere gets a new
//! identity, key and code each time.

use std::path::Path;
use std::sync::Arc;

use anyhow::{Context as _, Result};

use crate::reapi_grpc::{self, Frontend};

/// How long the daemon waits for its relay before making its ticket.
const RELAY_WAIT: std::time::Duration = std::time::Duration::from_secs(3);

/// The daemon's endpoint, and a ticket for joining it.
pub struct Listening {
    pub endpoint: mesh::Endpoint,
    pub ticket: mesh::JoinTicket,
    /// The code workers join with, if they may.
    pub code: Option<mesh::JoinCode>,
    /// Announces the daemon under its code, if it has one, while kept.
    _announcer: Option<mesh::Announcer>,
}

/// Accept workers, and nodes if the store is `node`, that join with the key
/// in `dir` (or a new one, without a directory), or with `code`, found and
/// reached as `preset` says, until `stopped` resolves. A daemon with a code
/// announces itself under it on the DHT (`dht`, or the public one).
pub async fn start(
    frontend: &Frontend,
    node: Option<Arc<node::Node>>,
    dir: Option<&Path>,
    preset: iroh_dial::Global,
    code: Option<mesh::JoinCode>,
    dht: Option<mesh::Dht>,
    stopped: impl Future<Output = ()> + Send + 'static,
) -> Result<Listening> {
    let (identity, key) = match dir {
        Some(dir) => (
            mesh::load_or_create_identity(&dir.join("identity"))
                .with_context(|| format!("failed to read or make {}/identity", dir.display()))?,
            mesh::JoinKey::load_or_create(&dir.join("join-key"))
                .with_context(|| format!("failed to read or make {}/join-key", dir.display()))?,
        ),
        None => (mesh::SecretKey::generate(), mesh::JoinKey::generate()),
    };
    let protocols: &[_] = match node {
        Some(_) => &[mesh::PROTOCOL, mesh::NODES, mesh::PEERS],
        None => &[mesh::PROTOCOL],
    };
    let transport = mesh::Transport::default();
    let endpoint = mesh::bind_hosts(protocols, identity, preset, &transport)
        .await
        .context("failed to bind the iroh endpoint for workers")?;
    // A ticket carrying the daemon's relay reaches it even where address
    // lookup does not; without one in a moment, workers look it up by ID.
    let _ = tokio::time::timeout(RELAY_WAIT, endpoint.online()).await;
    let ticket = mesh::JoinTicket {
        host: endpoint.addr(),
        key: key.clone(),
    };

    let mut keys = vec![key];
    let announcer = match &code {
        Some(code) => {
            // Slow on purpose; see mesh::JoinCode.
            let cluster = {
                let code = code.clone();
                tokio::task::spawn_blocking(move || code.cluster(&mesh::PROTOCOL)).await?
            };
            keys.push(cluster.key());
            let rendezvous = mesh::Cluster::rendezvous(&endpoint, dht)
                .context("failed to join the DHT to announce the daemon")?;
            if node.is_some() {
                tracing::info!("other machines join with: gonzo join {code}");
            } else {
                tracing::info!("workers on other machines join with: gonzo-worker --join {code}");
            }
            Some(cluster.announce(&rendezvous))
        }
        None => None,
    };
    // Nobody adds to them, but each host watches its keys.
    let (_, keys) = tokio::sync::watch::channel(keys);
    let mut hosts = vec![(mesh::PROTOCOL, keys.clone())];
    let leading = match node {
        Some(node) => {
            let peer_key = match dir {
                Some(dir) => {
                    mesh::JoinKey::load_or_create(&dir.join("peer-key")).with_context(|| {
                        format!("failed to read or make {}/peer-key", dir.display())
                    })?
                }
                None => mesh::JoinKey::generate(),
            };
            let (_, peer_keys) = tokio::sync::watch::channel(vec![peer_key.clone()]);
            hosts.extend([(mesh::NODES, keys), (mesh::PEERS, peer_keys)]);
            let leader = node::LeaderService::new(node.clone(), endpoint.clone(), peer_key);
            Some((node, leader))
        }
        None => None,
    };
    let mut streams = mesh::serve_hosts(endpoint.clone(), hosts).into_iter();
    let mut next = || streams.next().expect("streams for each protocol");
    let workers = next();
    let nodes = leading.map(|(node, leader)| {
        let nodes = next();
        tokio::spawn(peer::serve(next(), node));
        (nodes, leader)
    });
    let frontend = frontend.clone();
    let closing = endpoint.clone();
    tokio::spawn(async move {
        let (stop, stopping) = tokio::sync::watch::channel(false);
        let raised = |mut stopping: tokio::sync::watch::Receiver<bool>| async move {
            let _ = stopping.wait_for(|stopping| *stopping).await;
        };
        let workers = reapi_grpc::serve_workers(workers, &frontend, raised(stopping.clone()));
        let nodes = async {
            let Some((nodes, leader)) = nodes else {
                return Ok(());
            };
            let stopped = {
                let leader = leader.clone();
                async move {
                    raised(stopping).await;
                    leader.dismiss();
                }
            };
            reapi_grpc::serve_nodes(nodes, &frontend, leader, stopped).await
        };
        let stopped = async {
            stopped.await;
            stop.send_replace(true);
        };
        let (workers, nodes, ()) = tokio::join!(workers, nodes, stopped);
        if let Err(e) = workers.and(nodes) {
            tracing::error!("serving other machines failed: {e}");
        }
        closing.close().await;
    });
    tracing::info!(endpoint = %endpoint.id(), "accepting other machines over iroh");
    Ok(Listening {
        endpoint,
        ticket,
        code,
        _announcer: announcer,
    })
}
