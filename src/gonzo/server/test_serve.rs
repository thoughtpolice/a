// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! The server end to end: real listeners, real HTTP/2 connections, a real
//! gRPC client. What the in-process service tests cannot see (how the
//! transport treats a request answered early, say) shows up here.

use std::net::SocketAddr;
use std::sync::Arc;

use bytes::Bytes;
use dial9::Dial9TokioHandle;
use futures::{StreamExt as _, TryStreamExt as _};
use prost::Message as _;
use protos::build::bazel::remote::execution::v2::{
    BatchUpdateBlobsRequest, Digest, GetCapabilitiesRequest, SpliceBlobRequest,
    batch_update_blobs_request, capabilities_client::CapabilitiesClient,
    content_addressable_storage_client::ContentAddressableStorageClient,
};
use protos::google::bytestream::{WriteRequest, byte_stream_client::ByteStreamClient};
use sha2::{Digest as _, Sha256};
use tonic::transport::{Channel, Endpoint};

use crate::store::{CacheStore, CacheStoreSettings, Store, StoreBackend};

/// A server on a free loopback port, stopped when this is dropped.
struct Server {
    addr: SocketAddr,
    store: Arc<dyn Store>,
    frontend: crate::reapi_grpc::Frontend,
    stop: Option<tokio::sync::oneshot::Sender<()>>,
    task: tokio::task::JoinHandle<()>,
}

impl Server {
    async fn start() -> Self {
        let store = CacheStore::open(StoreBackend::Memory, CacheStoreSettings::default())
            .await
            .expect("open store");
        Self::start_on(Arc::new(store)).await
    }

    async fn start_on(store: Arc<dyn Store>) -> Self {
        let _ = telemetry::init_metrics(&telemetry::OtelConfig::default());
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0")
            .await
            .expect("bind a free port");
        let addr = listener.local_addr().expect("local addr");
        let (stop, stopped) = tokio::sync::oneshot::channel::<()>();
        let frontend = crate::reapi_grpc::Frontend {
            store: store.clone(),
            scheduler: scheduler::Scheduler::new(scheduler::Config::default()),
            fetch_config: api::FetchConfig::default(),
            handle: Dial9TokioHandle::disabled(),
        };
        let task = tokio::spawn({
            let frontend = frontend.clone();
            async move {
                crate::reapi_grpc::start_reapi_grpc(
                    listener,
                    None,
                    async move {
                        let _ = stopped.await;
                    },
                    &frontend,
                    None,
                    Some(8192),
                    1024,
                    None,
                )
                .await
                .expect("serve");
            }
        });
        // Connections made before the server accepts wait in the listen
        // backlog, so it is ready once bound.
        Self {
            addr,
            store,
            frontend,
            stop: Some(stop),
            task,
        }
    }

    /// One HTTP/2 connection.
    async fn channel(&self) -> Channel {
        Endpoint::from_shared(format!("http://{}", self.addr))
            .expect("endpoint")
            .connect()
            .await
            .expect("connect")
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        if let Some(stop) = self.stop.take() {
            let _ = stop.send(());
        }
        self.task.abort();
    }
}

/// The most blobs in the largest batch the server advertises: with each
/// blob's digest beside it, a message over tonic's default limit of 4 MiB.
#[tokio::test(flavor = "multi_thread")]
async fn a_full_batch_of_small_blobs_is_stored() {
    const BLOBS: usize = 10_000;
    let server = Server::start().await;
    let channel = server.channel().await;
    let batch_bytes = CapabilitiesClient::new(channel.clone())
        .get_capabilities(GetCapabilitiesRequest::default())
        .await
        .expect("capabilities")
        .into_inner()
        .cache_capabilities
        .expect("cache capabilities")
        .max_batch_total_size_bytes as usize;

    let requests = (0..BLOBS)
        .map(|i| {
            let mut data = vec![0u8; batch_bytes / BLOBS];
            data[..8].copy_from_slice(&(i as u64).to_le_bytes());
            batch_update_blobs_request::Request {
                digest: Some(Digest {
                    hash: hex::encode(Sha256::digest(&data)),
                    size_bytes: data.len() as i64,
                }),
                data: data.into(),
                compressor: 0,
            }
        })
        .collect();
    let batch = BatchUpdateBlobsRequest {
        requests,
        ..Default::default()
    };
    assert!(batch.encoded_len() > 4 * 1024 * 1024);

    let stored = ContentAddressableStorageClient::new(channel)
        .batch_update_blobs(batch)
        .await
        .expect("a batch within the advertised limit")
        .into_inner()
        .responses;
    assert_eq!(stored.len(), BLOBS);
    assert!(
        stored
            .iter()
            .all(|r| r.status.as_ref().is_some_and(|s| s.code == 0))
    );
}

/// The longest splice the server takes is over 4 MiB too: it gets as far as
/// looking for the chunks, which are not there.
#[tokio::test(flavor = "multi_thread")]
async fn the_longest_splice_is_read() {
    let server = Server::start().await;
    let chunk = Digest {
        hash: hex::encode(Sha256::digest(b"chunk")),
        size_bytes: 5,
    };
    let splice = SpliceBlobRequest {
        blob_digest: Some(Digest {
            hash: hex::encode(Sha256::digest(b"blob")),
            size_bytes: 5 * storage::MAX_MANIFEST_CHUNK_COUNT as i64,
        }),
        chunk_digests: vec![chunk; storage::MAX_MANIFEST_CHUNK_COUNT],
        ..Default::default()
    };
    assert!(splice.encoded_len() > 4 * 1024 * 1024);

    let missing = ContentAddressableStorageClient::new(server.channel().await)
        .splice_blob(splice)
        .await
        .expect_err("no such chunks");
    assert_eq!(missing.code(), tonic::Code::NotFound, "{missing}");
}

/// The messages of a Write of `data`, `step` bytes each.
fn write_messages(data: &Bytes, step: usize) -> Vec<WriteRequest> {
    let hash = hex::encode(Sha256::digest(data));
    let name = format!("uploads/u/blobs/{hash}/{}", data.len());
    (0..data.len())
        .step_by(step)
        .map(|at| WriteRequest {
            resource_name: if at == 0 { name.clone() } else { String::new() },
            write_offset: at as i64,
            finish_write: at + step >= data.len(),
            data: data.slice(at..(at + step).min(data.len())),
        })
        .collect()
}

/// Writes of a stored blob are answered from their first message. The
/// rest of each upload is still on its way when the answer goes out; if the
/// server reset those streams, h2 would count the frames arriving for them
/// against a per-connection limit (1024 late frames) and then close the
/// connection with everything else on it. Thousands of early answers on one
/// connection must all succeed.
///
/// tonic's client sends a request to its end whatever the answer, and each
/// write here waits for that before the next starts. Left to start when the
/// answer arrives, they fill the connection's 256 streams with uploads, 8 GiB
/// at a time, and on a slow machine an upload then outlasts the ten seconds
/// the server reads it for. That reset is the server's to make, and can cost
/// another write its stream: h2 holds a stream's place until the reset is
/// written, the client gives it up as soon as its upload ends, and a stream
/// opened in between is refused.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn early_answers_do_not_cost_the_connection() {
    let server = Server::start().await;
    // Larger than a stream's flow-control window (8 MiB), so the client
    // cannot finish sending before the answer arrives.
    let data = Bytes::from(vec![0x5a; 32 << 20]);
    gonzo_testing::put(&*server.store, data.clone()).await;

    let client = ByteStreamClient::new(server.channel().await);
    let messages = write_messages(&data, 1 << 20);
    let committed: Vec<i64> = futures::stream::iter(0..3000)
        .map(|_| {
            let mut client = client.clone();
            let messages = messages.clone();
            async move {
                // Dropped with the request body, when the transport has
                // taken the last message or given the stream up.
                let (uploading, uploaded) = tokio::sync::oneshot::channel::<()>();
                let upload = futures::stream::iter(messages).inspect(move |_| {
                    let _ = &uploading;
                });
                let committed = client
                    .write(upload)
                    .await
                    .map(|r| r.into_inner().committed_size);
                let _ = uploaded.await;
                committed
            }
        })
        .buffer_unordered(32)
        .try_collect()
        .await
        .expect("every write answered");
    assert!(committed.iter().all(|&c| c == data.len() as i64));
}

/// A GetTreeResponse page read without decoding its Directories.
#[derive(Clone, PartialEq, prost::Message)]
struct RawTreePage {
    #[prost(bytes = "bytes", repeated, tag = "1")]
    directories: Vec<Bytes>,
}

/// GetTree over a real connection, which the server answers with stored
/// Directories as they are: a gRPC client decodes every Directory of the
/// tree, root first, and a field the server does not know (which decoding
/// and encoding the Directory again would drop) arrives intact.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn get_tree_answers_over_grpc() {
    use protos::build::bazel::remote::execution::v2::{
        Directory, DirectoryNode, FileNode, GetTreeRequest,
        content_addressable_storage_client::ContentAddressableStorageClient,
    };
    let server = Server::start().await;
    let leaf = Directory {
        files: vec![FileNode {
            name: "tool".into(),
            digest: Some(protos::build::bazel::remote::execution::v2::Digest {
                hash: hex::encode(Sha256::digest(b"tool")),
                size_bytes: 4,
            }),
            is_executable: true,
            node_properties: None,
        }],
        ..Default::default()
    };
    let root = Directory {
        directories: vec![DirectoryNode {
            name: "bin".into(),
            digest: Some(gonzo_testing::put(&*server.store, leaf.encode_to_vec()).await),
        }],
        ..Default::default()
    };
    // The root as some later REAPI might write it: with a field 99.
    let mut stored = root.encode_to_vec();
    prost::encoding::encode_key(99, prost::encoding::WireType::Varint, &mut stored);
    prost::encoding::encode_varint(7, &mut stored);
    let request = GetTreeRequest {
        root_digest: Some(gonzo_testing::put(&*server.store, stored.clone()).await),
        ..Default::default()
    };

    let mut client = ContentAddressableStorageClient::new(server.channel().await);
    let pages: Vec<_> = client
        .get_tree(request.clone())
        .await
        .expect("GetTree")
        .into_inner()
        .try_collect()
        .await
        .expect("every page");
    let directories: Vec<Directory> = pages.into_iter().flat_map(|p| p.directories).collect();
    assert_eq!(directories, [root, leaf]);

    let mut raw = tonic::client::Grpc::new(server.channel().await);
    raw.ready().await.expect("ready");
    let pages: Vec<RawTreePage> = raw
        .server_streaming(
            tonic::Request::new(request),
            tonic::codegen::http::uri::PathAndQuery::from_static(
                "/build.bazel.remote.execution.v2.ContentAddressableStorage/GetTree",
            ),
            tonic_prost::ProstCodec::<GetTreeRequest, RawTreePage>::default(),
        )
        .await
        .expect("GetTree")
        .into_inner()
        .try_collect()
        .await
        .expect("every page");
    assert_eq!(pages[0].directories[0], stored, "the root, byte for byte");
}

/// An action executed over a real connection runs on the daemon's own
/// worker, which reaches the daemon through an in-process pipe, and its
/// output comes back through the CAS.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn executes_actions_on_the_local_worker() {
    execute_on_the_local_worker(Server::start().await, None).await;
}

/// The same, with a store whose files the worker shares.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn executes_actions_beside_a_node() {
    let dir = tempfile::tempdir().expect("scratch");
    let mut options = node::Options::new(1 << 30);
    options.index.database.disk_reserve_bytes = Some(0);
    let node = node::Node::open(dir.path(), options).await.expect("open");
    let server = Server::start_on(node.clone()).await;
    execute_on_the_local_worker(server, Some(node.clone())).await;
    // The input and the output are the node's own files, and the worker
    // made no cache of its own.
    assert_eq!(node.files().usage().dirty_files, 2);
    node.close().await.expect("close");
}

async fn execute_on_the_local_worker(server: Server, node: Option<Arc<node::Node>>) {
    use protos::build::bazel::remote::execution::v2::{
        GetCapabilitiesRequest, capabilities_client::CapabilitiesClient,
    };

    let shares_files = node.is_some();
    let scratch = tempfile::tempdir().expect("scratch");
    let (handover_tx, handover) = accept::Handover::new();
    let (stop_serving, serving_stopped) = tokio::sync::oneshot::channel::<()>();
    let serving = tokio::spawn({
        let frontend = server.frontend.clone();
        async move {
            crate::reapi_grpc::serve_workers(handover, &frontend, async move {
                let _ = serving_stopped.await;
            })
            .await
            .expect("serve the worker");
        }
    });
    let (stop_worker, worker_stopped) = tokio::sync::oneshot::channel::<()>();
    let worker = crate::local_worker::spawn(
        crate::local_worker::Settings {
            slots: 2,
            dir: scratch.path().join("worker"),
            cache_bytes: u64::MAX,
            default_timeout: std::time::Duration::from_secs(60),
            max_timeout: std::time::Duration::from_secs(60),
            node,
        },
        handover_tx,
        async move {
            let _ = worker_stopped.await;
        },
    )
    .expect("start the local worker");

    let channel = server.channel().await;
    let caps = CapabilitiesClient::new(channel.clone())
        .get_capabilities(GetCapabilitiesRequest::default())
        .await
        .expect("capabilities")
        .into_inner();
    assert!(caps.execution_capabilities.expect("execution").exec_enabled);

    execute_an_action(&server, b'x').await;
    let own_cache = scratch.path().join("worker/files");
    assert_eq!(own_cache.exists(), !shares_files);

    let _ = stop_worker.send(());
    worker.await.expect("the worker stops");
    let _ = stop_serving.send(());
    serving.await.expect("serving stops");
}

/// Execute an action that doubles a file full of `byte`, and return what it
/// made.
async fn execute_an_action(server: &Server, byte: u8) -> Digest {
    use protos::build::bazel::remote::execution::v2::{
        Action, Command, Directory, FileNode, Platform, command::EnvironmentVariable,
    };

    let channel = server.channel().await;
    let input = Bytes::from(vec![byte; 10_000]);
    let root = Directory {
        files: vec![FileNode {
            name: "in.txt".into(),
            digest: Some(gonzo_testing::put(&*server.store, input.clone()).await),
            ..Default::default()
        }],
        ..Default::default()
    };
    let command = Command {
        arguments: vec![
            "sh".into(),
            "-c".into(),
            "cat in.txt in.txt > out.txt".into(),
        ],
        environment_variables: vec![EnvironmentVariable {
            name: "PATH".into(),
            value: "/usr/bin:/bin".into(),
        }],
        output_paths: vec!["out.txt".into()],
        ..Default::default()
    };
    let action = Action {
        command_digest: Some(gonzo_testing::put(&*server.store, command.encode_to_vec()).await),
        input_root_digest: Some(gonzo_testing::put(&*server.store, root.encode_to_vec()).await),
        platform: Some(Platform {
            properties: worker::host_properties(),
        }),
        ..Default::default()
    };
    let action_digest = gonzo_testing::put(&*server.store, action.encode_to_vec()).await;
    let mut stream = gonzo_testing::execute(&channel, &action_digest).await;
    let (_, response) = gonzo_testing::completion(&mut stream).await;
    let result = response.result.expect("a result");
    assert_eq!(result.exit_code, 0);
    let out = result.output_files[0].digest.clone().expect("a digest");
    assert_eq!(
        out.hash,
        hex::encode(Sha256::digest([input.clone(), input].concat()))
    );
    out
}

/// A machine that joins the store runs its actions and keeps what they
/// make, which clients read through the daemon; and as either of the two
/// stops, whatever only the machine had reaches the daemon.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn machines_that_join_run_actions_and_keep_their_outputs() {
    use clap::Parser as _;

    let leader_dir = tempfile::tempdir().expect("scratch");
    let machine_dir = tempfile::tempdir().expect("scratch");
    let mut options = node::Options::new(1 << 30);
    options.index.database.disk_reserve_bytes = Some(0);
    let node = node::Node::open(leader_dir.path(), options)
        .await
        .expect("open");
    let server = Server::start_on(node.clone()).await;
    let start = async || {
        let (stop, stopped) = tokio::sync::oneshot::channel::<()>();
        let listening = crate::remote_workers::start(
            &server.frontend,
            Some(node.clone()),
            Some(&leader_dir.path().join("mesh")),
            iroh_dial::Global::none(),
            None,
            None,
            async move {
                let _ = stopped.await;
            },
        )
        .await
        .expect("accept nodes");
        (stop, listening)
    };
    let join = |listening: &crate::remote_workers::Listening| {
        let ticket = mesh::JoinTicket {
            host: iroh_utils::dialable_addr(&listening.endpoint),
            key: listening.ticket.key.clone(),
        };
        let cli = crate::Cli::try_parse_from([
            "gonzo",
            "join",
            &ticket.to_string(),
            "--slots=2",
            "--pack-after-secs=86400",
        ]);
        let Some(crate::Command::Join(args)) = cli.expect("arguments").command else {
            panic!("not a join");
        };
        let (stop, stopping) = tokio::sync::watch::channel(false);
        let dir = machine_dir.path().to_path_buf();
        let machine = tokio::spawn(async move {
            let (_hurry, hurried) = tokio::sync::watch::channel(false);
            let preset = iroh_dial::Global::none();
            crate::join::run_in(&args, dir, 1, preset, stopping, hurried).await
        });
        (stop, machine)
    };
    let (stop_leading, listening) = start().await;
    let (stop, machine) = join(&listening);

    let made = execute_an_action(&server, b'x').await;
    // Not a file of the daemon's, which reads it from the machine.
    let store = reapi_digest(&made);
    assert_eq!(node.files().has(store.0, &store.1), None);
    let digests = [store.1.content(store.0)];
    assert_eq!(node.cas_blobs_fresh(&digests).await.expect("asked"), [true]);
    let read = node.cas_get_blob(&digests[0]).await.expect("read");
    assert_eq!(read.expect("there")[..], [b'x'; 20_000]);

    // The daemon goes away, and what it had from the machine with it.
    let _ = stop_leading.send(());
    listening.endpoint.closed().await;
    assert_eq!(
        node.cas_blobs_fresh(&digests).await.expect("asked"),
        [false]
    );
    // It is back, elsewhere. The machine only knows its old address, which
    // is a matter for address lookup; here it joins anew.
    stop.send_replace(true);
    machine.await.expect("no panic").expect("the machine stops");
    let (stop_leading, listening) = start().await;
    let (stop, machine) = join(&listening);
    let more = execute_an_action(&server, b'y').await;

    // Leaving, the machine hands over all it has.
    stop.send_replace(true);
    machine.await.expect("no panic").expect("the machine stops");
    for (digest, byte) in [(made, b'x'), (more, b'y')] {
        let (function, digest) = reapi_digest(&digest);
        let read = node.cas_get_blob(&digest.content(function)).await;
        assert_eq!(read.expect("read").expect("there")[..], [byte; 20_000]);
    }
    let _ = stop_leading.send(());
    listening.endpoint.closed().await;
    node.close().await.expect("close");
}

fn reapi_digest(digest: &Digest) -> (reapi_cas::DigestFn, reapi_cas::Digest) {
    let mut hash = [0; 32];
    hex::decode_to_slice(&digest.hash, &mut hash).expect("a hash");
    let digest = reapi_cas::Digest::new(hash, digest.size_bytes as u64);
    (reapi_cas::DigestFn::Sha256, digest)
}

/// A worker on another machine, joining over iroh with the daemon's
/// ticket, reaches what workers need; one with another key does not.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn workers_join_over_iroh_with_the_ticket() {
    use protos::build::bazel::remote::execution::v2::{
        GetCapabilitiesRequest, capabilities_client::CapabilitiesClient,
    };

    let server = Server::start().await;
    let scratch = tempfile::tempdir().expect("scratch");
    let (_stop, stopped) = tokio::sync::oneshot::channel::<()>();
    let listening = crate::remote_workers::start(
        &server.frontend,
        None,
        Some(&scratch.path().join("mesh")),
        iroh_dial::Global::none(),
        None,
        None,
        async move {
            let _ = stopped.await;
        },
    )
    .await
    .expect("accept workers");
    // The key is kept for the next start.
    assert!(scratch.path().join("mesh/join-key").exists());
    let ticket: mesh::JoinTicket = listening.ticket.to_string().parse().expect("a ticket");
    let daemon = iroh_utils::dialable_addr(&listening.endpoint);

    let worker = mesh::PROTOCOL
        .bind_member(
            mesh::SecretKey::generate(),
            iroh_dial::Global::none(),
            &mesh::Transport::default(),
        )
        .await
        .expect("bind");
    let conn = worker
        .connect(daemon.clone(), mesh::ALPN)
        .await
        .expect("connect");
    mesh::PROTOCOL
        .join(&conn, worker.id(), &ticket.key)
        .await
        .expect("join");
    let caps = CapabilitiesClient::new(mesh::channel(conn, &mesh::Transport::default()))
        .get_capabilities(GetCapabilitiesRequest::default())
        .await
        .expect("capabilities")
        .into_inner();
    assert!(caps.execution_capabilities.expect("execution").exec_enabled);

    let conn = worker.connect(daemon, mesh::ALPN).await.expect("connect");
    let refused = mesh::PROTOCOL
        .join(&conn, worker.id(), &mesh::JoinKey::generate())
        .await;
    assert!(
        matches!(refused, Err(mesh::JoinError::UnknownMember)),
        "{refused:?}"
    );
}
