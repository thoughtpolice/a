// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Finding a daemon and staying joined to it, for a worker or a node.

use std::fmt;
use std::str::FromStr;
use std::time::{Duration, Instant};

use anyhow::{Context as _, Result};
use iroh::endpoint::{Connection, ConnectionError, TransportErrorCode};
use tokio::sync::watch;

use iroh_mesh::{
    Cluster, Dht, Endpoint, EndpointAddr, JoinCode, JoinError, JoinKey, JoinTicket, Protocol,
    Rendezvous,
};

/// The longest wait between attempts to reach the daemon.
const MAX_BACKOFF: Duration = Duration::from_secs(60);

/// What names a daemon to join, and lets one join it: the code `gonzo code`
/// prints, or the ticket `gonzo ticket` does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Invitation {
    Code(JoinCode),
    Ticket(JoinTicket),
}

impl FromStr for Invitation {
    type Err = String;

    fn from_str(text: &str) -> Result<Self, String> {
        // A ticket starts with `endpoint`, which no code does.
        if text.trim_start().starts_with("endpoint") {
            return text.parse().map(Self::Ticket).map_err(|e| format!("{e}"));
        }
        text.parse().map(Self::Code).map_err(|e| format!("{e}"))
    }
}

/// The daemon to join: the one a ticket names, or any of a cluster's.
pub enum Daemon {
    Ticket(JoinTicket),
    Cluster {
        cluster: Cluster,
        rendezvous: Box<Rendezvous>,
    },
}

impl Daemon {
    /// The daemon `invitation` is to, looked for from `endpoint` on `dht`,
    /// or the public one.
    pub async fn new(
        invitation: Invitation,
        endpoint: &Endpoint,
        dht: Option<Dht>,
    ) -> Result<Self> {
        Ok(match invitation {
            Invitation::Ticket(ticket) => Self::Ticket(ticket),
            Invitation::Code(code) => Self::Cluster {
                rendezvous: Cluster::rendezvous(endpoint, dht)
                    .map(Box::new)
                    .context("failed to join the DHT to find the cluster's daemons")?,
                // Slow on purpose; see JoinCode.
                cluster: tokio::task::spawn_blocking(move || code.cluster(&crate::PROTOCOL))
                    .await?,
            },
        })
    }

    /// Where to dial, and the key to join with, in the order to try them.
    async fn candidates(&self) -> Result<Vec<(EndpointAddr, JoinKey)>> {
        Ok(match self {
            Self::Ticket(ticket) => vec![(ticket.host.clone(), ticket.key.clone())],
            Self::Cluster {
                cluster,
                rendezvous,
            } => cluster
                .hosts(rendezvous)
                .await?
                .into_iter()
                .map(|id| (EndpointAddr::new(id), cluster.key()))
                .collect(),
        })
    }

    /// Join the daemon from `endpoint`, speaking `protocol`, and run
    /// `session` on the connection; and again whenever that ends, until
    /// `stopping` turns true. A session should end soon after that.
    pub async fn stay_joined<Session>(
        &self,
        endpoint: &Endpoint,
        protocol: Protocol,
        mut stopping: watch::Receiver<bool>,
        mut session: impl FnMut(Connection) -> Session,
    ) -> Result<()>
    where
        Session: Future<Output = Result<()>>,
    {
        let mut backoff = Duration::from_secs(1);
        loop {
            let candidates = tokio::select! {
                candidates = self.candidates() => candidates,
                _ = stopping.wait_for(|stopping| *stopping) => return Ok(()),
            };
            let candidates = candidates.unwrap_or_else(|e| {
                tracing::warn!("failed to look for daemons: {e:#}");
                Vec::new()
            });
            if candidates.is_empty() {
                tracing::warn!("no daemon has announced itself under {self} yet");
            }
            for (target, key) in candidates {
                let started = Instant::now();
                let joined = tokio::select! {
                    joined = join(endpoint, protocol, target, &key) => joined,
                    _ = stopping.wait_for(|stopping| *stopping) => return Ok(()),
                };
                let conn = match joined {
                    Ok(conn) => conn,
                    Err(e) => match (e.downcast_ref::<JoinError>(), self) {
                        // A ticket that does not work will not start
                        // working.
                        (
                            Some(JoinError::UnknownMember | JoinError::UnknownHost),
                            Self::Ticket(_),
                        ) => {
                            return Err(e.context(format!(
                                "the daemon and this {} do not share the ticket's key",
                                protocol.member
                            )));
                        }
                        // In a cluster, anyone who knows the code can
                        // announce themselves; try the next.
                        _ => {
                            tracing::warn!("{e:#}");
                            continue;
                        }
                    },
                };
                tracing::info!(daemon = %conn.remote_id(), "joined the daemon");
                let ended = session(conn.clone()).await;
                // What gRPC reports of a lost connection does not say why
                // it was lost.
                let reason = conn.close_reason();
                conn.close(0u32.into(), b"done");
                if *stopping.borrow() {
                    return Ok(());
                }
                let reason = reason.map_or_else(
                    || "the connection was still open".to_string(),
                    |reason| reason.to_string(),
                );
                match ended {
                    Ok(()) => tracing::warn!("lost the daemon: {reason}"),
                    Err(e) => tracing::warn!("lost the daemon: {reason}: {e:#}"),
                }
                // Reaching it worked, so it is worth trying soon, unless it
                // keeps being lost at once.
                if started.elapsed() > MAX_BACKOFF {
                    backoff = Duration::from_secs(1);
                }
                break;
            }
            tracing::info!("trying again in {}s", backoff.as_secs());
            let stop = stopping.wait_for(|stopping| *stopping);
            if tokio::time::timeout(backoff, stop).await.is_ok() {
                return Ok(());
            }
            backoff = (backoff * 2).min(MAX_BACKOFF);
        }
    }
}

impl fmt::Display for Daemon {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Ticket(ticket) => write!(f, "{}", ticket.host.id),
            Self::Cluster { cluster, .. } => write!(f, "code {}", cluster.hint()),
        }
    }
}

/// A connection to the host at `target`, which `endpoint` has joined.
pub async fn join(
    endpoint: &Endpoint,
    protocol: Protocol,
    target: EndpointAddr,
    key: &JoinKey,
) -> Result<Connection> {
    let conn = match iroh_dial::dial(endpoint, target.into(), protocol.alpn).await {
        Ok(conn) => conn,
        Err(e) if speaks_something_else(&e) => {
            let needs = if protocol == crate::NODES {
                "; machines can join only a `gonzo serve --store node:PATH` at least as new as they are"
            } else {
                ""
            };
            let alpn = String::from_utf8_lossy(protocol.alpn);
            anyhow::bail!("the daemon there does not speak {alpn}{needs}");
        }
        Err(e) => {
            let host = protocol.host;
            return Err(anyhow::Error::from(e).context(format!("failed to reach the {host}")));
        }
    };
    protocol.join(&conn, endpoint.id(), key).await?;
    Ok(conn)
}

/// Whether dialing failed because the other end is there, but does not
/// accept the protocol.
fn speaks_something_else(e: &(dyn std::error::Error + 'static)) -> bool {
    /// TLS's `no_application_protocol`.
    const NO_PROTOCOL: u8 = 120;

    std::iter::successors(Some(e), |e| e.source()).any(|e| {
        matches!(
            e.downcast_ref::<ConnectionError>(),
            Some(ConnectionError::ConnectionClosed(close))
                if close.error_code == TransportErrorCode::crypto(NO_PROTOCOL)
        )
    })
}
