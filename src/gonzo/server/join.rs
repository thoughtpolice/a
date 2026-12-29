// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! `gonzo join`: this machine as one of a daemon's nodes.
//!
//! It runs actions for the daemon, as `gonzo-worker` does, but keeps their
//! outputs, and the inputs it has fetched, on its own disk: the daemon only
//! hears of them, and other machines read them from here. What has been
//! here for a while is packed and sent to the daemon, which keeps it for
//! good.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use anyhow::{Context as _, Result};
use protos::build::bazel::remote::execution::v2::platform::Property;
use tokio::sync::watch;

/// How long leaving waits for files that only this machine has to reach
/// the daemon.
const OFFLOAD: Duration = Duration::from_secs(60);

/// How long to wait for a relay before joining without its address.
const RELAY_WAIT: Duration = Duration::from_secs(3);

#[derive(clap::Args, Debug)]
pub struct JoinArgs {
    /// The daemon to join: its join code (`gonzo code` on its machine) or
    /// its ticket (`gonzo ticket`). It must be serving a `node:` store.
    #[arg(env = "GONZO_JOIN", value_name = "CODE|TICKET")]
    daemon: mesh::Invitation,

    /// Where to keep this machine's files, its identity, and the actions it
    /// runs: on a filesystem with reflinks (btrfs, XFS) if there is one.
    /// Defaults to `gonzo/node` under $XDG_CACHE_HOME (or ~/.cache).
    #[arg(long, env = "GONZO_NODE_DIR")]
    dir: Option<PathBuf>,

    /// How many actions to run at once (default: one per CPU this process
    /// may use).
    #[arg(long, env = "GONZO_LOCAL_WORKER_SLOTS")]
    slots: Option<usize>,

    /// Most GiB of whole files to keep. A quarter of it may be waiting to
    /// be sent to the daemon.
    #[arg(long, default_value_t = 100, env = "GONZO_HOT_GIB", value_parser = clap::value_parser!(u64).range(1..))]
    hot_gib: u64,

    /// How many seconds a file is kept only here before it is packed and
    /// sent to the daemon. Until then it is lost to everybody else while
    /// this machine is away.
    #[arg(long, default_value_t = 60, env = "GONZO_PACK_AFTER_SECS")]
    pack_after_secs: u64,

    /// A platform property to offer besides this machine's own, as
    /// NAME=VALUE; may be given more than once. Images are offered with
    /// --image instead.
    #[arg(long = "property", value_parser = property)]
    properties: Vec<Property>,

    /// A container image this machine is as good as: actions asking for
    /// `container-image=IMAGE` run here on the host as it is. May be given
    /// more than once.
    #[arg(long = "image", value_name = "IMAGE")]
    images: Vec<String>,

    /// How this machine appears in the daemon's logs and in results
    /// (default: the host name).
    #[arg(long)]
    name: Option<String>,

    /// The timeout, in seconds, of an action that sets none.
    #[arg(long, default_value_t = 3600, env = "GONZO_ACTION_TIMEOUT")]
    action_timeout: u64,

    /// The longest timeout, in seconds, an action may set.
    #[arg(long, default_value_t = 4 * 3600, env = "GONZO_MAX_ACTION_TIMEOUT")]
    max_action_timeout: u64,
}

fn property(text: &str) -> Result<Property, String> {
    let (name, value) = text
        .split_once('=')
        .ok_or_else(|| format!("{text:?} is not NAME=VALUE"))?;
    // Offered without a way to run it, the image would take actions only
    // to fail them.
    if name == "container-image" {
        return Err(format!("offer an image with --image {value}"));
    }
    Ok(Property {
        name: name.to_string(),
        value: value.to_string(),
    })
}

/// Join the daemon, and again whenever it is lost, until SIGINT or SIGTERM.
pub async fn run(args: &JoinArgs, cpus: usize) -> Result<()> {
    let dir = match &args.dir {
        Some(dir) => dir.clone(),
        None => crate::cache_home()?.join("gonzo").join("node"),
    };
    let (stop, stopping) = watch::channel(false);
    // A second signal is not waited for.
    let (hurry, hurried) = watch::channel(false);
    let mut sigterm = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate())
        .context("failed to install a SIGTERM handler")?;
    tokio::spawn(async move {
        for tell in [stop, hurry] {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = sigterm.recv() => {}
            }
            tell.send_replace(true);
            // Kept, or those waiting would take this for the signal.
            std::mem::forget(tell);
        }
    });
    run_in(
        args,
        dir,
        cpus,
        iroh_dial::Global::default(),
        stopping,
        hurried,
    )
    .await
}

/// As [`run`], keeping everything in `dir`, and finding others as `preset`
/// says.
pub(crate) async fn run_in(
    args: &JoinArgs,
    dir: PathBuf,
    cpus: usize,
    preset: iroh_dial::Global,
    stopping: watch::Receiver<bool>,
    hurried: watch::Receiver<bool>,
) -> Result<()> {
    // Held until everything here is closed.
    let claim = crate::daemon::StoreClaim::take(&dir)?;
    let identity = mesh::load_or_create_identity(&dir.join("mesh/identity"))
        .with_context(|| format!("failed to read or make {}/mesh/identity", dir.display()))?;
    let transport = mesh::node_transport();
    let endpoint = mesh::bind_hosts(&[mesh::PEERS], identity, preset, &transport)
        .await
        .context("failed to bind an iroh endpoint")?;
    let name = args
        .name
        .clone()
        .or_else(worker::host_name)
        .unwrap_or_else(|| endpoint.id().fmt_short().to_string());

    let mut options = node::MemberOptions::new(name.clone(), args.hot_gib << 30);
    options.cool = Duration::from_secs(args.pack_after_secs);
    let member = node::Member::open(&dir, endpoint.id(), options)
        .await
        .with_context(|| format!("failed to open the files in {}", dir.display()))?;
    let hosts = vec![(mesh::PEERS, member.peer_keys())];
    let streams = mesh::serve_hosts(endpoint.clone(), hosts).remove(0);
    tokio::spawn(peer::serve(streams, member.clone()));

    let mut properties = worker::host_properties();
    properties.extend(args.properties.iter().cloned());
    let mut images = worker::host_images();
    images.extend(args.images.iter().map(worker::Image::host));
    let slots = args.slots.unwrap_or(cpus);
    let config = worker::Config {
        name: name.clone(),
        properties,
        images,
        slots,
        dir: dir.join("worker"),
        // The member's files are its cache.
        cache_bytes: 0,
        default_timeout: Duration::from_secs(args.action_timeout),
        max_timeout: Duration::from_secs(args.max_action_timeout),
    };
    let worker = worker::Worker::beside(config, member.files().clone(), member.clone())?;
    let worker = Arc::new(worker);

    // Others are told where to dial this machine as it joins.
    let _ = tokio::time::timeout(RELAY_WAIT, endpoint.online()).await;
    let daemon = mesh::Daemon::new(args.daemon.clone(), &endpoint, None).await?;
    tracing::info!(
        node = %endpoint.id(),
        name,
        %daemon,
        slots,
        dir = %dir.display(),
        version = option_env!("depot_VERSION").unwrap_or("dev"),
        "gonzo joining"
    );

    let joined = daemon
        .stay_joined(&endpoint, mesh::NODES, stopping.clone(), async |conn| {
            let channel = mesh::channel(conn, &transport);
            let mut attending = member.attend(channel.clone(), &endpoint).await?;
            let left = async {
                tokio::select! {
                    () = raised(stopping.clone()) => {}
                    ended = attending.ended() => {
                        if let Err(e) = ended {
                            tracing::debug!("no longer attending: {e:#}");
                        }
                    }
                }
            };
            worker.serve(channel, left).await?;
            if *stopping.borrow() {
                offload(&member, hurried.clone()).await;
            }
            // Read from until here.
            drop(attending);
            Ok(())
        })
        .await;
    tracing::info!("gonzo stopping");
    endpoint.close().await;
    member.close().await.context("failed to close the files")?;
    drop(claim);
    joined
}

/// Send the daemon what only this machine has, before it leaves.
async fn offload(member: &node::Member, hurried: watch::Receiver<bool>) {
    let files = member.files().usage().dirty_files;
    if files == 0 {
        return;
    }
    tracing::info!(
        files,
        "sending the daemon what only this machine has; interrupt again to skip it"
    );
    let kept = "they are kept, and can be read again once this machine rejoins";
    tokio::select! {
        sent = tokio::time::timeout(OFFLOAD, member.offload()) => match sent {
            Ok(Ok(())) => {}
            Ok(Err(e)) => tracing::warn!("sending files failed; {kept}: {e:#}"),
            Err(_) => tracing::warn!("not all files were sent in {}s; {kept}", OFFLOAD.as_secs()),
        },
        () = raised(hurried) => tracing::warn!("not all files were sent; {kept}"),
    }
}

/// Resolves once `flag` is true.
async fn raised(mut flag: watch::Receiver<bool>) {
    if flag.wait_for(|flag| *flag).await.is_err() {
        std::future::pending().await
    }
}
