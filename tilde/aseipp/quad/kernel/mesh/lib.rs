// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Editors and their clients over iroh: [`iroh_mesh`], with an editor as
//! its host and clients as its members, speaking [`PROTOCOL`].
//!
//! The editor's protocol (core/protocol.sls) runs over any byte stream, so
//! the network ends at a socket pair (a loopback one on Windows, where
//! the kernel waits on sockets alone): each QUIC stream a client opens is
//! pumped to and from one end, and the editor's event loop serves the
//! other end's descriptor as it serves a Unix socket's. A client does the
//! same the other way round. The endpoints run on a Tokio runtime of their
//! own; descriptors reach Scheme through a [`Mailbox`].
//!
//! An editor is found by its six-word join code, which it announces
//! itself under on the mainline DHT, or by a ticket, which names its
//! endpoint and addresses. Both carry what a client proves it knows to be
//! admitted; both are credentials, and both are made up afresh each time
//! the editor starts listening, with a fresh identity, and kept nowhere:
//! once it stops, they are worth nothing. Clients take a fresh identity
//! each time too.

use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, OnceLock};
use std::time::Duration;

use accept::Accept as _;
use chez::{Mailbox, Sender};
use futures::StreamExt as _;
use iroh::endpoint::{ConnectError, ConnectingError, Connection, ConnectionError};
use iroh_mesh::{
    Announcer, Cluster, Endpoint, EndpointAddr, JoinCode, JoinKey, JoinTicket, Protocol, SecretKey,
    Transport,
};

/// What editors and their clients speak. Every field is wire format:
/// changing one strands every ticket and join code in use.
pub const PROTOCOL: Protocol = Protocol {
    alpn: b"quad/editor/1",
    name: "quad",
    host: "editor",
    member: "client",
};

/// How editors and their clients use QUIC: an end that goes away without
/// a word (killed, or off the network) is gone once it has said nothing
/// for a few seconds, as a terminal client must learn soon that its editor
/// is gone; each end says something every second, which costs little.
fn transport() -> Transport {
    Transport {
        keep_alive: Duration::from_secs(1),
        idle_timeout: Duration::from_secs(5),
        ..Transport::default()
    }
}

/// How long a client looks on the DHT for an editor by its code.
const LOOK_FOR: Duration = Duration::from_secs(10);

/// How many handshakes a client starts with an editor before giving up on
/// it. A handshake has only the idle timeout to finish in, which a busy
/// machine can outlast; an editor that has gone costs a few seconds more to
/// give up on.
const HANDSHAKES: u32 = 3;

/// How long an editor waits for its relay before making its ticket.
const RELAY_WAIT: Duration = Duration::from_secs(3);

pub fn runtime() -> &'static tokio::runtime::Runtime {
    static RUNTIME: OnceLock<tokio::runtime::Runtime> = OnceLock::new();
    RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .thread_name("quad-mesh")
            .enable_all()
            .build()
            .expect("a Tokio runtime for iroh")
    })
}

/// Relays and every address lookup, or (`local`) none: then only the
/// addresses a ticket carries reach an endpoint, as in tests.
fn preset(local: bool) -> iroh_dial::Global {
    if local {
        iroh_dial::Global::none()
    } else {
        iroh_dial::Global::default()
    }
}

/// The connections that the descriptors Scheme has for streams belong
/// to: for what else goes over them (voice's datagrams, voice/).
static LINKS: LazyLock<Mutex<HashMap<i32, Connection>>> = LazyLock::new(Mutex::default);

/// Every endpoint this process has made and not yet closed, for closing at
/// exit ([`quad_mesh_settle`]).
static ENDPOINTS: Mutex<Vec<Endpoint>> = Mutex::new(Vec::new());

fn keep(endpoint: &Endpoint) {
    ENDPOINTS.lock().unwrap().push(endpoint.clone());
}

/// Closes `endpoint`, in the background, as it is let go of.
fn close(endpoint: Endpoint) {
    ENDPOINTS
        .lock()
        .unwrap()
        .retain(|e| e.id() != endpoint.id());
    runtime().spawn(async move { endpoint.close().await });
}

/// The streams being pumped ([`bridge`]), until they end.
static BRIDGES: Mutex<Vec<tokio::task::JoinHandle<()>>> = Mutex::new(Vec::new());

/// How long an exiting process waits for its streams' peers to have heard
/// the last of them, and then for its endpoints to close.
const SETTLE: Duration = Duration::from_millis(500);

/// Ends this process's streams and endpoints as it exits (kernel.c calls
/// this, once Scheme is done): each stream ends after what Scheme wrote to
/// it (a goodbye), which its peer reads before it learns the stream ended;
/// then each endpoint closes, telling every peer the connection is gone at
/// once, rather than leaving them to notice it has gone quiet. Both are
/// waited for a little, no longer.
#[unsafe(no_mangle)]
pub extern "C" fn quad_mesh_settle() {
    let fds: Vec<i32> = LINKS.lock().unwrap().keys().copied().collect();
    let bridges = std::mem::take(&mut *BRIDGES.lock().unwrap());
    let endpoints = std::mem::take(&mut *ENDPOINTS.lock().unwrap());
    if bridges.is_empty() && endpoints.is_empty() {
        return;
    }
    for fd in fds {
        shutdown_write(fd);
    }
    runtime().block_on(async move {
        let _ = tokio::time::timeout(SETTLE, futures::future::join_all(bridges)).await;
        let closing = endpoints.iter().map(|e| e.close());
        let _ = tokio::time::timeout(SETTLE, futures::future::join_all(closing)).await;
    });
}

/// The connection whose stream Scheme has as `fd`, while it is open.
pub fn link(fd: i32) -> Option<Connection> {
    let conn = LINKS.lock().unwrap().get(&fd).cloned()?;
    conn.close_reason().is_none().then_some(conn)
}

/// Pump `stream` to and from one end of a new socket pair, until either
/// side ends; the other end, which stands for `conn` (see [`link`]) until
/// then.
fn bridge<S>(stream: S, conn: Connection) -> std::io::Result<Descriptor>
where
    S: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send + 'static,
{
    let (ours, theirs) = Descriptor::pair()?;
    let fd = theirs.raw();
    LINKS.lock().unwrap().insert(fd, conn.clone());
    let mut stream = stream;
    let pump = runtime().spawn(async move {
        if let Ok(mut ours) = into_tokio(ours) {
            let _ = tokio::io::copy_bidirectional(&mut ours, &mut stream).await;
        }
        // Scheme may have closed the descriptor, and its number gone to
        // something else, with a connection of its own.
        let mut links = LINKS.lock().unwrap();
        if links
            .get(&fd)
            .is_some_and(|c| c.stable_id() == conn.stable_id())
        {
            links.remove(&fd);
        }
    });
    let mut bridges = BRIDGES.lock().unwrap();
    bridges.retain(|b| !b.is_finished());
    bridges.push(pump);
    Ok(theirs)
}

/// Scheme's end of a stream's socket pair: on Unix a Unix socket's
/// descriptor; on Windows a loopback TCP socket, its `SOCKET` the
/// descriptor (chez::socket), as the kernel waits on sockets alone there.
/// Blocking, as Scheme polls, then reads or writes. Closed when dropped,
/// until Scheme owns it ([`Descriptor::into_raw`]).
#[cfg(unix)]
struct Descriptor(std::os::unix::net::UnixStream);
#[cfg(windows)]
struct Descriptor(std::net::TcpStream);

/// The Rust end of a stream's socket pair.
#[cfg(unix)]
type Ours = std::os::unix::net::UnixStream;
#[cfg(windows)]
type Ours = std::net::TcpStream;

impl Descriptor {
    /// A connected pair: the end the runtime pumps, and Scheme's.
    fn pair() -> std::io::Result<(Ours, Descriptor)> {
        #[cfg(unix)]
        let (ours, theirs) = std::os::unix::net::UnixStream::pair()?;
        #[cfg(windows)]
        let (ours, theirs) = chez::socket::pair()?;
        ours.set_nonblocking(true)?;
        Ok((ours, Descriptor(theirs)))
    }

    fn raw(&self) -> i32 {
        #[cfg(unix)]
        {
            use std::os::fd::AsRawFd as _;
            self.0.as_raw_fd()
        }
        #[cfg(windows)]
        {
            chez::socket::descriptor(&self.0)
        }
    }

    /// The descriptor, which whoever takes it closes.
    fn into_raw(self) -> i32 {
        #[cfg(unix)]
        {
            use std::os::fd::IntoRawFd as _;
            self.0.into_raw_fd()
        }
        #[cfg(windows)]
        {
            use std::os::windows::io::IntoRawSocket as _;
            self.0.into_raw_socket() as u32 as i32
        }
    }
}

/// The Rust end, for the runtime: on it, where Tokio registers it.
fn into_tokio(
    ours: Ours,
) -> std::io::Result<impl tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send> {
    #[cfg(unix)]
    return tokio::net::UnixStream::from_std(ours);
    #[cfg(windows)]
    return tokio::net::TcpStream::from_std(ours);
}

/// Ends the stream Scheme has as `fd` after what was written to it: its
/// peer reads end of file.
fn shutdown_write(fd: i32) {
    #[cfg(unix)]
    {
        // SAFETY: shutting down a descriptor touches no memory; Scheme,
        // whose these are, is done.
        unsafe { libc::shutdown(fd, libc::SHUT_WR) };
    }
    #[cfg(windows)]
    {
        use std::os::windows::io::FromRawSocket as _;
        // SAFETY: Scheme's socket, borrowed for the call and never closed
        // here (ManuallyDrop): Scheme, whose it is, is done.
        let s = std::mem::ManuallyDrop::new(unsafe {
            std::net::TcpStream::from_raw_socket(chez::socket::raw_socket(fd))
        });
        let _ = s.shutdown(std::net::Shutdown::Write);
    }
}

/// Closes the descriptor `fd`, which is ours alone.
fn close_descriptor(fd: i32) {
    #[cfg(unix)]
    {
        // SAFETY: the caller's to give up, never handed on.
        unsafe { libc::close(fd) };
    }
    #[cfg(windows)]
    {
        use std::os::windows::io::FromRawSocket as _;
        // SAFETY: as for Unix's; dropping the stream closes the socket.
        drop(unsafe { std::net::TcpStream::from_raw_socket(chez::socket::raw_socket(fd)) });
    }
}

// ---------------------------------------------------------------------------
// Editors

/// What an editor's endpoint has made known so far.
#[derive(Default)]
pub struct HostInfo {
    pub id: Option<String>,
    pub ticket: Option<String>,
    pub code: Option<String>,
    pub error: Option<String>,
}

/// An editor accepting clients over iroh, until dropped.
pub struct Host {
    /// Each client stream's descriptor; -1 when the info changes.
    pub streams: Mailbox<i32>,
    pub info: Arc<Mutex<HostInfo>>,
    endpoint: Arc<Mutex<Option<Endpoint>>>,
    _announcer: Arc<Mutex<Option<Announcer>>>,
}

impl Drop for Host {
    fn drop(&mut self) {
        if let Some(endpoint) = self.endpoint.lock().unwrap().take() {
            close(endpoint);
        }
    }
}

/// Accept clients that know a new join key, the ticket's, or (with
/// `code?`) the key of a new join code, which the editor also announces
/// itself under. The editor's ticket and code arrive in its info as they
/// are ready; so does what failed.
pub fn host(code: bool, local: bool) -> std::io::Result<Host> {
    let (tx, streams) = Mailbox::new()?;
    let info = Arc::new(Mutex::new(HostInfo::default()));
    let endpoint_slot = Arc::new(Mutex::new(None));
    let announcer_slot = Arc::new(Mutex::new(None));
    let identity = SecretKey::generate();
    let key = JoinKey::generate();
    let code = code.then(JoinCode::generate);
    {
        let (info, endpoint_slot, announcer_slot) =
            (info.clone(), endpoint_slot.clone(), announcer_slot.clone());
        runtime().spawn(async move {
            let endpoint = match PROTOCOL
                .bind_host(identity, preset(local), &transport())
                .await
            {
                Ok(endpoint) => endpoint,
                Err(e) => {
                    return failed(&info, &tx, format!("the iroh endpoint would not bind: {e}"));
                }
            };
            keep(&endpoint);
            *endpoint_slot.lock().unwrap() = Some(endpoint.clone());
            if !local {
                // A ticket carrying the editor's relay reaches it even where
                // address lookup does not.
                let _ = tokio::time::timeout(RELAY_WAIT, endpoint.online()).await;
            }
            {
                let mut i = info.lock().unwrap();
                i.id = Some(endpoint.id().to_string());
                i.ticket = Some(
                    JoinTicket {
                        host: endpoint.addr(),
                        key: key.clone(),
                    }
                    .to_string(),
                );
            }
            let _ = tx.send(-1);
            let mut keys = vec![key];
            if let Some(code) = code {
                // Slow on purpose: see iroh_mesh::JoinCode.
                let text = code.to_string();
                match tokio::task::spawn_blocking(move || code.cluster(&PROTOCOL)).await {
                    Ok(cluster) => {
                        keys.push(cluster.key());
                        // Without the DHT (local), nobody can find the
                        // editor by its code, so it is not offered.
                        if !local {
                            match Cluster::rendezvous(&endpoint, None) {
                                Ok(rendezvous) => {
                                    // The code is offered once the DHT has
                                    // the editor under it: a client that
                                    // tries it then finds the editor.
                                    if let Err(e) = cluster.announce_once(&rendezvous).await {
                                        failed(
                                            &info,
                                            &tx,
                                            format!("announcing the editor on the DHT: {e}"),
                                        );
                                    } else {
                                        info.lock().unwrap().code = Some(text);
                                        let _ = tx.send(-1);
                                    }
                                    *announcer_slot.lock().unwrap() =
                                        Some(cluster.announce(&rendezvous));
                                }
                                Err(e) => failed(
                                    &info,
                                    &tx,
                                    format!("could not join the DHT to announce the editor: {e}"),
                                ),
                            }
                        }
                    }
                    Err(e) => failed(&info, &tx, format!("the join code: {e}")),
                }
            }
            serve(PROTOCOL.serve(endpoint, keys), tx).await;
        });
    }
    Ok(Host {
        streams,
        info,
        endpoint: endpoint_slot,
        _announcer: announcer_slot,
    })
}

fn failed(info: &Mutex<HostInfo>, tx: &Sender<i32>, what: String) {
    info.lock().unwrap().error = Some(what);
    let _ = tx.send(-1);
}

/// Hand each admitted client's streams to Scheme, as descriptors.
async fn serve(mut streams: accept::Handover<iroh_mesh::Stream>, tx: Sender<i32>) {
    while let Ok(Some(stream)) = streams.accept().await {
        // A stream that cannot be bridged (out of descriptors) is dropped,
        // which the client sees as a closed connection.
        let conn = stream.connection().clone();
        if let Ok(fd) = bridge(stream, conn) {
            if tx.send(fd.raw()).is_err() {
                // The editor stopped listening; the descriptor closes.
                return;
            }
            // Scheme owns it now.
            let _ = fd.into_raw();
        }
    }
}

// ---------------------------------------------------------------------------
// Clients

/// A client's connection to an editor, open until dropped.
pub struct Session {
    pub fd: i32,
    pub editor: String,
    endpoint: Option<Endpoint>,
}

impl Drop for Session {
    fn drop(&mut self) {
        if let Some(endpoint) = self.endpoint.take() {
            close(endpoint);
        }
    }
}

/// What `target` names: a join code, a ticket, or neither.
pub fn target_kind(target: &str) -> Option<&'static str> {
    if target.parse::<JoinTicket>().is_ok() {
        Some("ticket")
    } else if target.parse::<JoinCode>().is_ok() {
        Some("code")
    } else {
        None
    }
}

/// Connect to the editor `target` names, a join code or a ticket, waiting
/// until connected (see [`connect_async`]).
pub fn connect(target: &str, local: bool) -> Result<Session, String> {
    runtime().block_on(connect_async(target.to_string(), local))
}

/// A connection being made in the background ([`connect_start`]), for an
/// editor that must go on meanwhile: a join code takes seconds to look up.
pub struct Pending {
    /// Readable once it is made, or failed.
    pub ready: Mailbox<i32>,
    result: Arc<Mutex<Outcome>>,
}

/// How a connection being made has gone: `given_up` once nobody waits for
/// it, when it is closed as soon as it is made.
#[derive(Default)]
struct Outcome {
    made: Option<Result<Session, String>>,
    given_up: bool,
}

/// Closes a connection nobody took: its stream's descriptor, which
/// Scheme would otherwise have closed, and then (dropped) its endpoint.
fn abandon(made: Option<Result<Session, String>>) {
    if let Some(Ok(session)) = made {
        // The descriptor is the session's alone, never handed on.
        close_descriptor(session.fd);
    }
}

impl Pending {
    /// The connection, or why there is none, once it is done.
    pub fn take(&self) -> Option<Result<Session, String>> {
        self.ready.take();
        self.result.lock().unwrap().made.take()
    }
}

impl Drop for Pending {
    fn drop(&mut self) {
        let mut outcome = self.result.lock().unwrap();
        outcome.given_up = true;
        abandon(outcome.made.take());
    }
}

/// Starts connecting to the editor `target` names, on the runtime. A
/// connection that is done after the [`Pending`] is dropped is closed.
pub fn connect_start(target: &str, local: bool) -> std::io::Result<Pending> {
    let (tx, ready) = Mailbox::new()?;
    let result = Arc::new(Mutex::new(Outcome::default()));
    let (slot, target) = (result.clone(), target.to_string());
    runtime().spawn(async move {
        let made = connect_async(target, local).await;
        let mut outcome = slot.lock().unwrap();
        if outcome.given_up {
            abandon(Some(made));
        } else {
            outcome.made = Some(made);
            let _ = tx.send(0);
        }
    });
    Ok(Pending { ready, result })
}

/// Connect to the editor `target` names, a join code or a ticket: a
/// stream to it, as a descriptor.
async fn connect_async(target: String, local: bool) -> Result<Session, String> {
    let identity = SecretKey::generate();
    let endpoint = PROTOCOL
        .bind_member(identity, preset(local), &transport())
        .await
        .map_err(|e| format!("the iroh endpoint would not bind: {e}"))?;
    keep(&endpoint);
    match reach(&endpoint, &target).await {
        Ok((fd, editor)) => Ok(Session {
            fd,
            editor,
            endpoint: Some(endpoint),
        }),
        Err(e) => {
            close(endpoint);
            Err(e)
        }
    }
}

/// A stream to the editor `target` names, through `endpoint`: its
/// descriptor, and the editor's id. Under a code, each editor is tried as
/// soon as the DHT mentions it, rather than once the whole lookup is done.
async fn reach(endpoint: &Endpoint, target: &str) -> Result<(i32, String), String> {
    let attempt = |addr: EndpointAddr, key: JoinKey| {
        let endpoint = endpoint.clone();
        async move {
            let conn = dial(&endpoint, addr).await.map_err(|e| e.to_string())?;
            PROTOCOL
                .join(&conn, endpoint.id(), &key)
                .await
                .map_err(|e| e.to_string())?;
            let (send, recv) = conn.open_bi().await.map_err(|e| e.to_string())?;
            let fd = bridge(tokio::io::join(recv, send), conn.clone())
                .map_err(|e| e.to_string())?
                .into_raw();
            Ok::<_, String>((fd, conn.remote_id().to_string()))
        }
    };
    let mut why = String::new();
    if let Ok(ticket) = target.parse::<JoinTicket>() {
        match attempt(ticket.host, ticket.key).await {
            Ok(found) => return Ok(found),
            Err(e) => why = e,
        }
    } else if let Ok(code) = target.parse::<JoinCode>() {
        // The DHT node finds its way around while Argon2 runs.
        let rendezvous = Cluster::rendezvous(endpoint, None)
            .map_err(|e| format!("could not join the DHT: {e}"))?;
        let cluster = tokio::task::spawn_blocking(move || code.cluster(&PROTOCOL))
            .await
            .map_err(|e| e.to_string())?;
        // An editor that has only just started may not be on the DHT
        // yet: look again, for a while.
        let deadline = tokio::time::Instant::now() + LOOK_FOR;
        let mut tried = std::collections::HashSet::new();
        loop {
            let mut hosts = cluster
                .host_stream(&rendezvous)
                .await
                .map_err(|e| format!("looking for the editor on the DHT: {e}"))?;
            while let Some(id) = hosts.next().await {
                if !tried.insert(id) {
                    continue;
                }
                match attempt(EndpointAddr::new(id), cluster.key()).await {
                    Ok(found) => return Ok(found),
                    Err(e) => why = e,
                }
            }
            if tokio::time::Instant::now() >= deadline {
                break;
            }
            tokio::time::sleep(Duration::from_secs(1)).await;
        }
        if tried.is_empty() {
            return Err(format!("no editor is announced under {}", cluster.hint()));
        }
    } else {
        return Err(format!("{target:?} is neither a join code nor a ticket"));
    }
    Err(format!("could not reach the editor: {why}"))
}

/// A connection to `addr`, dialed afresh when a handshake runs out of time,
/// up to [`HANDSHAKES`] times.
async fn dial(endpoint: &Endpoint, addr: EndpointAddr) -> Result<Connection, iroh_dial::DialError> {
    let mut tries = 1;
    loop {
        match iroh_dial::dial(endpoint, addr.clone().into(), PROTOCOL.alpn).await {
            Err(e) if tries < HANDSHAKES && handshake_timed_out(&e) => tries += 1,
            made => return made,
        }
    }
}

/// Whether `e` says that a handshake ran out of time: the idle timeout
/// passed with no word from the other end.
fn handshake_timed_out(e: &iroh_dial::DialError) -> bool {
    matches!(
        e,
        iroh_dial::DialError::Connect(ConnectError::Connecting {
            source: ConnectingError::ConnectionError {
                source: ConnectionError::TimedOut,
                ..
            },
            ..
        })
    )
}
