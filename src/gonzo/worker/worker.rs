// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! A worker's session with the scheduler, and each action it runs.

use std::collections::HashMap;
use std::future::Future;
use std::path::{Component, Path, PathBuf};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime};

use anyhow::{Context as _, Result, bail};
use tokio::sync::{Semaphore, mpsc, oneshot};
use tokio_stream::wrappers::ReceiverStream;
use tonic::transport::Channel;

use gonzo_protos::worker::v1::{
    Assign, Finished, Hello, SchedulerMessage, WorkerMessage, scheduler_client::SchedulerClient,
    scheduler_message, worker_message,
};
use protos::build::bazel::remote::execution::v2::{
    Action, ActionResult, Command, ExecuteResponse, ExecutedActionMetadata, platform::Property,
};
use protos::google::rpc::{Code, Status};

use hermetic_run::{self as runner, Cgroups, EmptyRoot, Outcome, SpawnError};

use reapi_cas::{Digest, DigestFn};
use reapi_exec::{Blobs, Cas, Inputs, outputs};
use reflink_cache::FileCache;

/// How a worker presents itself and runs actions.
#[derive(Clone, Debug)]
pub struct Config {
    /// How it appears in logs and in each result's metadata.
    pub name: String,
    /// What it offers besides its images: [`host_properties`], say.
    pub properties: Vec<Property>,
    /// The images it runs actions in, each offered as a `container-image`;
    /// see [`host_images`].
    pub images: Vec<Image>,
    /// How many actions it runs at once.
    pub slots: usize,
    /// Where it keeps its file cache (`files/`) and lays out actions
    /// (`builds/`).
    pub dir: PathBuf,
    /// Most bytes of input files to keep in the file cache.
    pub cache_bytes: u64,
    /// The timeout of an action that sets none.
    pub default_timeout: Duration,
    /// The longest timeout an action may set.
    pub max_timeout: Duration,
}

impl Config {
    /// Everything the worker offers: its properties, and a
    /// `container-image` for each of its images.
    pub fn offered(&self) -> Vec<Property> {
        let images = self.images.iter().map(|image| Property {
            name: "container-image".to_string(),
            value: image.name.clone(),
        });
        self.properties.iter().cloned().chain(images).collect()
    }
}

/// An image a worker runs actions in, as their platforms' `container-image`
/// names it.
#[derive(Clone, Debug)]
pub struct Image {
    pub name: String,
    /// Whether actions run in an empty root, with nothing of the host (see
    /// [`sandbox`](crate::sandbox)), rather than on the host as it is.
    pub empty_root: bool,
    /// Variables each action gets unless its command sets them.
    pub environment: Vec<(String, String)>,
}

impl Image {
    /// Actions run on this machine as it is, starting from the worker's own
    /// `PATH`, so that a command named without a path (Buck's system
    /// toolchains name `rustc`, say) is found where the worker would find
    /// it, as it is when Buck runs the action locally. An action that
    /// should not depend on the machine's tools sets its own `PATH`.
    ///
    /// That is what `container-image=host` promises; a worker that itself
    /// runs inside an image may run actions this way under that image's
    /// name too.
    pub fn host(name: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            empty_root: false,
            environment: std::env::var("PATH")
                .map(|path| vec![("PATH".to_string(), path)])
                .unwrap_or_default(),
        }
    }

    /// Actions run in an empty root, holding their inputs and nothing of
    /// the host, its `PATH` included.
    pub fn empty() -> Self {
        Self {
            name: EMPTY_IMAGE.to_string(),
            empty_root: true,
            environment: Vec::new(),
        }
    }
}

/// The `container-image` value that asks for an empty root (see
/// [`hermetic_run::EmptyRoot`]).
pub const EMPTY_IMAGE: &str = "empty";

/// The images a worker on this machine runs actions in: `host`, and
/// `empty` where it can make empty roots.
pub fn host_images() -> Vec<Image> {
    let mut images = vec![Image::host("host")];
    if hermetic_run::empty_root::supported() {
        images.push(Image::empty());
    }
    images
}

/// How many actions' directories are removed at once. On btrfs, 32 at once
/// remove fewer than half as many files a second as 4 do.
pub(crate) const REMOVALS: usize = 4;

/// This machine's host name, if the kernel says.
pub fn host_name() -> Option<String> {
    std::fs::read_to_string("/proc/sys/kernel/hostname")
        .ok()
        .map(|name| name.trim().to_string())
}

/// The properties of this machine as Buck names them (see
/// `buck/platforms/defs.bzl`): `OSFamily` as Bazel spells it, and `Arch` as
/// Go and OCI do. Its `container-image`s come from its [`host_images`].
pub fn host_properties() -> Vec<Property> {
    let os = match std::env::consts::OS {
        "linux" => "Linux",
        "macos" => "Darwin",
        "windows" => "Windows",
        other => other,
    };
    let arch = match std::env::consts::ARCH {
        "x86_64" => "amd64",
        "aarch64" => "arm64",
        other => other,
    };
    [("OSFamily", os), ("Arch", arch)]
        .into_iter()
        .map(|(name, value)| Property {
            name: name.to_string(),
            value: value.to_string(),
        })
        .collect()
}

/// See the module documentation.
pub struct Worker {
    config: Config,
    inputs: Inputs,
    /// Where blobs are, if not in the scheduler's CAS.
    blobs: Option<Arc<dyn Blobs>>,
    builds: PathBuf,
    next_build: AtomicU64,
    /// One for each directory of a finished action that may be waiting to be
    /// removed, as many as there are slots.
    leftovers: Arc<Semaphore>,
    /// One for each of [`REMOVALS`].
    pub(crate) removals: Arc<Semaphore>,
    /// Where actions' cgroups go, if the worker can make them.
    cgroups: Option<Cgroups>,
    /// Held for the worker's life, so two workers never share a directory.
    _lock: std::fs::File,
}

impl Worker {
    /// A worker as `config` says. Claims `config.dir`, clearing out
    /// anything an earlier worker left mid-action.
    pub fn new(config: Config) -> Result<Self> {
        Self::open(config, None)
    }

    /// A worker on the same machine as the store its blobs are in: it lays
    /// out inputs from the store's own `files` rather than from a cache of
    /// its own, and gives `blobs` its outputs. `config.dir` should be on
    /// the filesystem `files` is, so that neither copies.
    pub fn beside(config: Config, files: Arc<FileCache>, blobs: Arc<dyn Blobs>) -> Result<Self> {
        Self::open(config, Some((files, blobs)))
    }

    fn open(config: Config, store: Option<(Arc<FileCache>, Arc<dyn Blobs>)>) -> Result<Self> {
        std::fs::create_dir_all(&config.dir)
            .with_context(|| format!("creating {}", config.dir.display()))?;
        let lock = std::fs::File::options()
            .create(true)
            .truncate(false)
            .write(true)
            .open(config.dir.join("worker.lock"))?;
        match lock.try_lock() {
            Ok(()) => {}
            Err(std::fs::TryLockError::WouldBlock) => {
                bail!("another worker is using {}", config.dir.display())
            }
            Err(std::fs::TryLockError::Error(e)) => return Err(e.into()),
        }
        let builds = config.dir.join("builds");
        if builds.exists() {
            remove_tree(&builds).with_context(|| format!("clearing {}", builds.display()))?;
        }
        std::fs::create_dir_all(&builds)?;
        let (files, blobs) = match store {
            Some((files, blobs)) => (files, Some(blobs)),
            None => {
                let files = FileCache::open(&config.dir.join("files"), config.cache_bytes)?;
                (Arc::new(files), None)
            }
        };
        let cgroups = Cgroups::new("gonzo-actions");
        match &cgroups {
            Some(cgroups) => tracing::info!(
                cgroups = %cgroups.dir().display(),
                "actions run in cgroups of their own"
            ),
            None => {
                tracing::info!("actions run in process groups; this process cannot make cgroups")
            }
        }
        Ok(Self {
            inputs: Inputs::new(files),
            blobs,
            builds,
            next_build: AtomicU64::new(0),
            leftovers: Arc::new(Semaphore::new(config.slots.max(1))),
            removals: Arc::new(Semaphore::new(REMOVALS)),
            cgroups,
            config,
            _lock: lock,
        })
    }

    /// Take actions from the scheduler at the other end of `channel` until
    /// the session ends or `shutdown` resolves. Actions still running then
    /// are stopped. A worker may serve one session after another, keeping
    /// its caches.
    pub async fn serve(
        self: &Arc<Self>,
        channel: Channel,
        shutdown: impl Future<Output = ()>,
    ) -> Result<()> {
        let cas = match &self.blobs {
            Some(blobs) => blobs.clone(),
            None => Arc::new(Cas::new(channel.clone())),
        };
        let (to_scheduler, rx) = mpsc::channel(64);
        to_scheduler
            .send(message(worker_message::Message::Hello(Hello {
                name: self.config.name.clone(),
                properties: self.config.offered(),
                slots: self.config.slots as u32,
                version: option_env!("depot_VERSION").unwrap_or("dev").to_string(),
            })))
            .await?;
        let mut from_scheduler = SchedulerClient::new(channel)
            .session(ReceiverStream::new(rx))
            .await
            .context("starting a session with the scheduler")?
            .into_inner();
        tracing::info!(worker = %self.config.name, slots = self.config.slots, "serving the scheduler");

        // Dropping an action's sender cancels it.
        let mut running: HashMap<String, oneshot::Sender<()>> = HashMap::new();
        let mut tasks = tokio::task::JoinSet::new();
        tokio::pin!(shutdown);
        let ended = loop {
            tokio::select! {
                message = from_scheduler.message() => match message {
                    Ok(Some(SchedulerMessage { message: Some(scheduler_message::Message::Assign(assign)) })) => {
                        let (cancel, cancelled) = oneshot::channel();
                        running.insert(assign.operation.clone(), cancel);
                        let (worker, cas) = (self.clone(), cas.clone());
                        tasks.spawn(async move {
                            let operation = assign.operation.clone();
                            let response = worker.execute(&*cas, assign, async { let _ = cancelled.await; }).await;
                            (operation, response)
                        });
                    }
                    Ok(Some(SchedulerMessage { message: Some(scheduler_message::Message::Cancel(cancel)) })) => {
                        running.remove(&cancel.operation);
                    }
                    Ok(Some(_)) => {}
                    Ok(None) => break Ok(()),
                    Err(status) => break Err(anyhow::Error::from(status).context("the session with the scheduler failed")),
                },
                Some(joined) = tasks.join_next() => {
                    let (operation, response) = match joined {
                        Ok(done) => done,
                        Err(e) => {
                            tracing::error!("an action's task failed: {e}");
                            continue;
                        }
                    };
                    running.remove(&operation);
                    let finished = worker_message::Message::Finished(Finished {
                        operation,
                        response: Some(response),
                    });
                    if to_scheduler.send(message(finished)).await.is_err() {
                        break Ok(());
                    }
                }
                () = &mut shutdown => break Ok(()),
            }
        };
        drop(running);
        while tasks.join_next().await.is_some() {}
        // Until nothing is left to remove.
        let _ = self.leftovers.acquire_many(self.config.slots as u32).await;
        ended
    }

    /// Run one action, and say how it went.
    async fn execute(
        &self,
        cas: &dyn Blobs,
        assign: Assign,
        cancelled: impl Future<Output = ()>,
    ) -> ExecuteResponse {
        let number = self.next_build.fetch_add(1, Ordering::Relaxed).to_string();
        let build = self.builds.join(&number);
        let response = match self
            .try_execute(cas, &assign, &build, &number, cancelled)
            .await
        {
            Ok(response) => response,
            Err(e) => {
                let code = if reapi_exec::missing(&e).is_some() {
                    Code::FailedPrecondition
                } else if e.downcast_ref::<SpawnError>().is_some() {
                    Code::InvalidArgument
                } else {
                    Code::Internal
                };
                tracing::debug!(operation = %assign.operation, "action failed: {e:#}");
                ExecuteResponse {
                    status: Some(status(code, format!("{e:#}"))),
                    ..Default::default()
                }
            }
        };
        self.remove_later(build).await;
        response
    }

    /// Have an action's directory removed, without waiting for it: it can
    /// have thousands of files, and others wait for the action's result and
    /// its slot. Waits only if too many are left already.
    async fn remove_later(&self, build: PathBuf) {
        let left = self.leftovers.clone().acquire_owned().await;
        let removals = self.removals.clone();
        tokio::spawn(async move {
            let _left = left;
            let _turn = removals.acquire_owned().await;
            let _ = tokio::task::spawn_blocking(move || remove_tree(&build)).await;
        });
    }

    async fn try_execute(
        &self,
        cas: &dyn Blobs,
        assign: &Assign,
        build: &Path,
        number: &str,
        cancelled: impl Future<Output = ()>,
    ) -> Result<ExecuteResponse> {
        let mut metadata = ExecutedActionMetadata {
            worker: self.config.name.clone(),
            queued_timestamp: assign.queued,
            worker_start_timestamp: Some(now()),
            ..Default::default()
        };
        let function = DigestFn::of_request(assign.digest_function)
            .with_context(|| format!("unsupported digest function {}", assign.digest_function))?;
        let action = assign
            .action
            .as_ref()
            .context("the assignment has no action")?;
        let command = assign
            .command
            .as_ref()
            .context("the assignment has no command")?;
        let input_root = action
            .input_root_digest
            .as_ref()
            .context("the action has no input root")?;
        let input_root = Digest::from_proto(input_root).context("the action's input root")?;

        let root = build.join("root");
        std::fs::create_dir_all(&root)?;
        metadata.input_fetch_start_timestamp = Some(now());
        self.inputs
            .materialize(cas, function, &input_root, &root)
            .await?;
        metadata.input_fetch_completed_timestamp = Some(now());

        let working_directory = Path::new(&command.working_directory);
        if !working_directory
            .components()
            .all(|c| matches!(c, Component::Normal(_)))
        {
            bail!(
                "working directory {:?} is not inside the input root",
                command.working_directory
            );
        }
        let working_directory = root.join(working_directory);
        std::fs::create_dir_all(&working_directory)?;
        outputs::prepare(command, &working_directory)?;

        let timeout = action
            .timeout
            .and_then(|t| Duration::try_from(t).ok())
            .filter(|t| !t.is_zero())
            .unwrap_or(self.config.default_timeout)
            .min(self.config.max_timeout);
        let wanted = container_image(action, command);
        let image = self
            .config
            .images
            .iter()
            .find(|image| image.name == wanted)
            .with_context(|| {
                format!("this worker cannot run actions in container-image={wanted}")
            })?;
        let empty_root = image
            .empty_root
            .then(|| EmptyRoot::new(&root, Path::new(&command.working_directory)))
            .transpose()
            .context("preparing the action's empty root")?;
        let mut environment: Vec<(String, String)> = image
            .environment
            .iter()
            .filter(|(name, _)| {
                !command
                    .environment_variables
                    .iter()
                    .any(|v| v.name == *name)
            })
            .cloned()
            .collect();
        environment.extend(
            command
                .environment_variables
                .iter()
                .map(|v| (v.name.clone(), v.value.clone())),
        );
        let (stdout, stderr) = (build.join("stdout"), build.join("stderr"));
        let cgroup = match &self.cgroups {
            Some(cgroups) => Some(
                cgroups
                    .create(number)
                    .context("making the action's cgroup")?,
            ),
            None => None,
        };
        metadata.execution_start_timestamp = Some(now());
        let outcome = runner::run(
            &runner::Spec {
                arguments: &command.arguments,
                environment: &environment,
                working_directory: &working_directory,
                stdout: &stdout,
                stderr: &stderr,
                timeout,
                cgroup: cgroup.as_ref(),
                empty_root: empty_root.as_ref(),
            },
            cancelled,
        )
        .await?;
        drop(cgroup);
        metadata.execution_completed_timestamp = Some(now());

        let (exit_code, status) = match outcome {
            Outcome::Exited(code) => (code, Status::default()),
            Outcome::TimedOut => (
                128 + libc::SIGKILL,
                status(
                    Code::DeadlineExceeded,
                    format!("the action ran past its timeout of {}s", timeout.as_secs()),
                ),
            ),
            Outcome::Cancelled => {
                return Ok(ExecuteResponse {
                    status: Some(status(Code::Cancelled, "the action was cancelled")),
                    ..Default::default()
                });
            }
        };

        metadata.output_upload_start_timestamp = Some(now());
        // A timed-out action's outputs are not worth anything; its output
        // streams say what it was doing.
        let expected = if outcome == Outcome::TimedOut {
            Vec::new()
        } else {
            outputs::expected(command)?
        };
        let (produced, [stdout_digest, stderr_digest]) = outputs::upload(
            cas,
            function,
            expected,
            &working_directory,
            [stdout, stderr],
        )
        .await?;
        metadata.output_upload_completed_timestamp = Some(now());
        metadata.worker_completed_timestamp = Some(now());

        Ok(ExecuteResponse {
            result: Some(ActionResult {
                output_files: produced.files,
                output_directories: produced.directories,
                output_symlinks: produced.symlinks,
                exit_code,
                stdout_digest: Some(stdout_digest.to_proto()),
                stderr_digest: Some(stderr_digest.to_proto()),
                execution_metadata: Some(metadata),
                ..Default::default()
            }),
            status: Some(status),
            ..Default::default()
        })
    }
}

/// The image the action asks to run in: the value of its platform's
/// `container-image`, or `host` if it names none.
fn container_image<'a>(action: &'a Action, command: &'a Command) -> &'a str {
    // Command.platform is deprecated in favour of Action.platform, but
    // older clients only set the one.
    #[allow(deprecated)]
    let platform = action.platform.as_ref().or(command.platform.as_ref());
    platform
        .and_then(|p| p.properties.iter().find(|p| p.name == "container-image"))
        .map_or("host", |p| p.value.as_str())
}

fn message(message: worker_message::Message) -> WorkerMessage {
    WorkerMessage {
        message: Some(message),
    }
}

fn status(code: Code, message: impl Into<String>) -> Status {
    Status {
        code: code as i32,
        message: message.into(),
        details: Vec::new(),
    }
}

fn now() -> prost_types::Timestamp {
    SystemTime::now().into()
}

/// Remove `path` and everything under it, even directories an action made
/// read-only.
fn remove_tree(path: &Path) -> std::io::Result<()> {
    match std::fs::remove_dir_all(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(_) => {
            make_writable(path);
            std::fs::remove_dir_all(path)
        }
    }
}

fn make_writable(path: &Path) {
    use std::os::unix::fs::PermissionsExt as _;
    let Ok(metadata) = std::fs::symlink_metadata(path) else {
        return;
    };
    if metadata.is_dir() {
        let _ = std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755));
        if let Ok(entries) = std::fs::read_dir(path) {
            for entry in entries.flatten() {
                make_writable(&entry.path());
            }
        }
    }
}
