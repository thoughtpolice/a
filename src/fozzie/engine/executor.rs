// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

use crate::cli::{ExecutorMode, TargetOptions};
use crate::interrupt;
use crate::protocol::{
    CAP_INLINE_8BIT_COUNTERS, DONE_COMPARISONS_TRUNCATED, DONE_FEATURES_TRUNCATED,
    DONE_HARNESS_NONZERO, DONE_OK, DoneFrame, HelloFrame, RunFrame, StopFrame,
};
use crate::shm::{CmpObservation, SharedMemory};
use anyhow::{Context, Error, Result, bail, ensure};
use serde::{Deserialize, Serialize};
use std::collections::VecDeque;
use std::ffi::{OsStr, OsString};
use std::fs;
use std::io::{ErrorKind, Read, Write};
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
use std::os::unix::net::{UnixListener, UnixStream};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStderr, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};
use tempfile::TempDir;

const SHUTDOWN_GRACE: Duration = Duration::from_millis(100);
/// How long a target that has begun a sanitizer report past its deadline may
/// take to finish dying. Symbolizing the report can take seconds, notably
/// with `atos` on macOS.
const SANITIZER_REPORT_GRACE: Duration = Duration::from_secs(10);
const STDERR_CAPACITY: usize = 1024 * 1024;
const MAX_COUNTER_COUNT: u64 = u64::MAX >> 3;
/// ASan checks worth their cost that its defaults leave out. Use after
/// return finds pointers to dead stack frames; filling allocations makes
/// reads of uninitialized heap memory stand out.
const ASAN_REQUIRED_OPTIONS: &str =
    "abort_on_error=1:disable_coredump=1:symbolize=1:allow_addr2line=1:allow_user_poisoning=1";
const UBSAN_REQUIRED_OPTIONS: &str = "abort_on_error=1:halt_on_error=1:print_stacktrace=1";
const LEAK_CHECK_GRACE: Duration = Duration::from_secs(5);

#[derive(Clone, Debug)]
pub struct ExecutorConfig {
    pub target: PathBuf,
    pub target_args: Vec<std::ffi::OsString>,
    /// Whether targets stay alive between inputs, spawn per input, or switch
    /// to fresh processes when instability is observed.
    pub executor: ExecutorMode,
    /// Named files the target is told about, by absolute path.
    pub resources: Vec<(String, PathBuf)>,
    pub max_input: usize,
    pub timeout: Duration,
    pub feature_capacity: usize,
    pub cmp_capacity: usize,
    /// Instrumentation profile of the target, `none` or `address`.
    pub sanitizer: String,
    pub cwd: Option<PathBuf>,
    pub startup_timeout: Duration,
    pub max_rss_mb: u64,
    pub max_rss_bytes: u64,
    pub malloc_fill_bytes: u64,
    pub leak_check: bool,
}

impl ExecutorConfig {
    pub fn from_options(options: &TargetOptions) -> Result<Self> {
        ensure!(options.max_input > 0, "--max-input must be nonzero");
        ensure!(options.timeout_ms > 0, "--timeout-ms must be nonzero");
        ensure!(
            options.startup_timeout_ms > 0,
            "--startup-timeout-ms must be nonzero"
        );
        ensure!(
            options.feature_capacity > 0,
            "--feature-capacity must be nonzero"
        );
        let max_rss_bytes = options
            .max_rss_mb
            .checked_mul(1024 * 1024)
            .context("--max-rss-mb is too large")?;
        let malloc_fill_bytes = options
            .malloc_fill_mb
            .checked_mul(1024 * 1024)
            .context("--malloc-fill-mb is too large")?;
        ensure!(
            !options.leak_check || options.sanitizer == "address",
            "--leak-check requires --sanitizer address"
        );
        ensure!(
            !options.leak_check || options.executor != ExecutorMode::Persistent,
            "--leak-check requires a fresh or auto executor"
        );
        let target = fs::canonicalize(&options.target)
            .with_context(|| format!("resolving target {}", options.target.display()))?;
        let cwd = options
            .cwd
            .as_ref()
            .map(|cwd| {
                fs::canonicalize(cwd)
                    .with_context(|| format!("resolving working directory {}", cwd.display()))
            })
            .transpose()?;
        let resources = options
            .resources
            .iter()
            .map(|(name, path)| {
                fs::canonicalize(path)
                    .map(|path| (name.clone(), path))
                    .with_context(|| format!("resolving resource {name} at {}", path.display()))
            })
            .collect::<Result<Vec<_>>>()?;
        Ok(Self {
            target,
            target_args: options.target_args.clone(),
            executor: options.executor,
            resources,
            max_input: options.max_input,
            timeout: Duration::from_millis(options.timeout_ms),
            feature_capacity: options.feature_capacity,
            cmp_capacity: options.cmp_capacity,
            sanitizer: options.sanitizer.clone(),
            cwd,
            startup_timeout: Duration::from_millis(options.startup_timeout_ms),
            max_rss_mb: options.max_rss_mb,
            max_rss_bytes,
            malloc_fill_bytes,
            leak_check: options.leak_check,
        })
    }
}

#[derive(Clone, Debug)]
pub struct Observation {
    pub features: Vec<u64>,
    /// Empty when the executor was told not to collect comparisons.
    pub comparisons: Vec<CmpObservation>,
    pub features_truncated: bool,
    /// The target ran out of comparison capacity while the executor was
    /// collecting comparisons. Truncation of feedback nobody reads is not
    /// reported.
    pub comparisons_truncated: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FindingKind {
    Crash,
    Hang,
    MemoryLimit,
    NonzeroHarness,
    Exit,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize)]
pub struct FindingFingerprint {
    pub kind: FindingKind,
    pub code: Option<i32>,
    pub sanitizer: Option<String>,
    #[serde(default)]
    pub stack: Option<String>,
}

#[derive(Clone, Debug)]
pub struct Finding {
    pub kind: FindingKind,
    pub fingerprint: FindingFingerprint,
    pub detail: String,
    pub stderr: Vec<u8>,
}

impl Finding {
    fn new(kind: FindingKind, code: Option<i32>, detail: String, stderr: Vec<u8>) -> Self {
        let fingerprint = FindingFingerprint {
            kind,
            code,
            sanitizer: sanitizer_signature(&stderr),
            stack: stack_signature(&stderr),
        };
        Self {
            kind,
            fingerprint,
            detail,
            stderr,
        }
    }
}

#[derive(Debug)]
pub enum Execution {
    Ok(Observation),
    Finding(Finding),
}

pub struct PersistentExecutor {
    config: ExecutorConfig,
    worker_root: PathBuf,
    session: Option<Session>,
    next_run_id: u64,
    collect_comparisons: bool,
    fresh: bool,
}

impl PersistentExecutor {
    pub fn new(config: ExecutorConfig, worker_root: PathBuf) -> Result<Self> {
        fs::create_dir_all(&worker_root)
            .with_context(|| format!("creating worker directory {}", worker_root.display()))?;
        let fresh = config.executor == ExecutorMode::Fresh || config.leak_check;
        Ok(Self {
            config,
            worker_root,
            session: None,
            next_run_id: 1,
            collect_comparisons: true,
            fresh,
        })
    }

    /// Switches an `auto` executor to one fresh process per input. Explicit
    /// persistent mode is left alone.
    pub fn enable_fresh_fallback(&mut self) {
        if self.config.executor == ExecutorMode::Auto {
            self.fresh = true;
        }
    }

    /// Whether this executor is currently using a fresh process per input.
    pub fn is_fresh(&self) -> bool {
        self.fresh
    }

    /// Chooses whether later runs decode the target's comparison region.
    /// The target records comparisons either way; decoding tens of thousands
    /// of entries per run is the engine's dominant cost for targets that
    /// compare a lot, and it buys nothing once the dictionary is full.
    pub fn set_collect_comparisons(&mut self, collect: bool) {
        self.collect_comparisons = collect;
    }

    pub fn restart(&mut self) {
        self.session.take();
    }

    /// The counter count the live target declared in its Hello frame, or
    /// `None` between sessions. It is a property of the binary, so any
    /// session's value stands for the campaign.
    pub fn counter_count(&self) -> Option<u64> {
        self.session.as_ref().map(|session| session.counter_count)
    }

    pub fn run(&mut self, input: &[u8]) -> Result<Execution> {
        interrupt::check()?;
        ensure!(
            input.len() <= self.config.max_input,
            "input has {} bytes, above executor limit {}",
            input.len(),
            self.config.max_input
        );
        if self.fresh {
            self.session.take();
        }
        if self.session.is_none() {
            self.session = Some(Session::spawn(&self.config, &self.worker_root)?);
        }

        let run_id = self.next_run_id;
        self.next_run_id = self.next_run_id.wrapping_add(1).max(1);
        let session = self.session.as_mut().expect("session initialized above");
        session
            .stderr
            .clear()
            .context("resetting target stderr between runs")?;
        session
            .shm
            .write_input(input)
            .context("publishing target input")?;

        let deadline = Instant::now()
            .checked_add(self.config.timeout)
            .context("target timeout exceeds the monotonic clock range")?;
        let run = RunFrame {
            run_id,
            input_size: input.len() as u64,
        }
        .encode();
        let exchange = session.exchange(&run, deadline);
        if let Err(error) = interrupt::check() {
            self.restart();
            return Err(error.into());
        }
        let done = match exchange {
            Ok(ExchangeOutcome::Done(done)) => done,
            Ok(ExchangeOutcome::Exited(status)) => return self.failed_exit(status),
            Ok(ExchangeOutcome::TimedOut) => {
                return self.failed_run(true, anyhow::anyhow!("target deadline expired"));
            }
            Err(error) => return self.failed_run(false, Error::new(error)),
        };
        ensure!(
            done.run_id == run_id,
            "target replied to run {} with run {}",
            run_id,
            done.run_id
        );
        ensure!(
            done.status == DONE_OK || done.status == DONE_HARNESS_NONZERO,
            "target returned unknown Done status {}",
            done.status
        );
        ensure!(
            done.done_flags & !(DONE_FEATURES_TRUNCATED | DONE_COMPARISONS_TRUNCATED) == 0,
            "target returned unknown Done flags {:#x}",
            done.done_flags
        );
        ensure!(
            (done.status == DONE_OK && done.harness_return == 0)
                || (done.status == DONE_HARNESS_NONZERO && done.harness_return != 0),
            "target returned inconsistent status {} and harness result {}",
            done.status,
            done.harness_return
        );
        ensure!(
            done.feature_count <= session.shm.feature_capacity(),
            "target overflowed feature region"
        );
        ensure!(
            done.cmp_count <= session.shm.cmp_capacity(),
            "target overflowed comparison region"
        );

        if done.status == DONE_HARNESS_NONZERO {
            // The target has sent Done, but the stderr reader may still have
            // bytes in flight. End the failed session and drain its pipe before
            // taking the diagnostic snapshot used by artifacts and replay.
            let mut session = self.session.take().expect("completed run has a session");
            let (_, stderr) = session.terminate();
            return Ok(Execution::Finding(Finding::new(
                FindingKind::NonzeroHarness,
                Some(done.harness_return),
                format!("LLVMFuzzerTestOneInput returned {}", done.harness_return),
                stderr,
            )));
        }

        if self.config.max_rss_mb != 0
            && let Some(rss) = session.rss_bytes()
            && rss > self.config.max_rss_bytes
        {
            let limit = self.config.max_rss_mb;
            let mut session = self.session.take().expect("limited run has a session");
            let (_, stderr) = session.terminate();
            return Ok(Execution::Finding(Finding::new(
                FindingKind::MemoryLimit,
                Some(limit.min(i32::MAX as u64) as i32),
                format!("target RSS {rss} bytes exceeded {limit} MiB"),
                stderr,
            )));
        }

        let features = session.shm.read_features(done.feature_count)?;
        validate_feature_ids(&features, session.counter_count)?;
        let comparisons = if self.collect_comparisons {
            session.shm.read_cmp(done.cmp_count)?
        } else {
            Vec::new()
        };
        let rss_after = session.rss_bytes();
        if self.config.leak_check {
            let session = self.session.take().expect("leak-checked run has a session");
            let (status, stderr) = session.shutdown_clean(LEAK_CHECK_GRACE);
            match status {
                Some(status) if status.success() && sanitizer_signature(&stderr).is_none() => {}
                Some(status) => return Ok(classify_exit(status, stderr)),
                None => bail!("target did not exit cleanly during leak checking"),
            }
        } else if self.config.max_rss_mb != 0
            && !self.fresh
            && rss_after.is_some_and(|rss| rss > self.config.max_rss_bytes / 4 * 3)
        {
            self.session.take();
        }
        Ok(Execution::Ok(Observation {
            features,
            comparisons,
            features_truncated: done.done_flags & DONE_FEATURES_TRUNCATED != 0,
            comparisons_truncated: self.collect_comparisons
                && done.done_flags & DONE_COMPARISONS_TRUNCATED != 0,
        }))
    }

    fn failed_run(&mut self, timed_out: bool, error: Error) -> Result<Execution> {
        let mut session = self.session.take().expect("failed run has a session");
        if timed_out {
            if let Some(status) = session.direct_status()? {
                let stderr = session.finish_after_exit();
                return Ok(classify_exit(status, stderr));
            }
            // A target already inside a sanitizer report is crashing, not
            // hung; let it finish so the finding keeps its real signal and a
            // complete report.
            if sanitizer_signature(&session.read_stderr()).is_some() {
                match session.wait_for_exit(SANITIZER_REPORT_GRACE)? {
                    DisconnectOutcome::Exited(status) => {
                        return Ok(classify_exit(status, session.read_stderr()));
                    }
                    DisconnectOutcome::Forced(status) if terminated_on_its_own(status) => {
                        return Ok(classify_exit(status, session.read_stderr()));
                    }
                    DisconnectOutcome::Forced(_) => {}
                }
                return Ok(Execution::Finding(Finding::new(
                    FindingKind::Hang,
                    None,
                    format!(
                        "target exceeded {} ms and did not finish its sanitizer report within {} s",
                        self.config.timeout.as_millis(),
                        SANITIZER_REPORT_GRACE.as_secs()
                    ),
                    session.read_stderr(),
                )));
            }
            let (status, stderr) = session.terminate();
            // A target already dying of its own accord when the deadline
            // passed is not hung; the kill merely hurried it along. macOS in
            // particular can hold a crashing process for a while before it
            // becomes reapable while its crash reporter is notified.
            if let Some(status) = status.filter(|status| terminated_on_its_own(*status)) {
                return Ok(classify_exit(status, stderr));
            }
            return Ok(Execution::Finding(Finding::new(
                FindingKind::Hang,
                None,
                format!("target exceeded {} ms", self.config.timeout.as_millis()),
                stderr,
            )));
        }

        let outcome = session.wait_for_exit(SHUTDOWN_GRACE);
        let stderr = session.read_stderr();
        match outcome {
            Ok(DisconnectOutcome::Exited(status)) => Ok(classify_exit(status, stderr)),
            Ok(DisconnectOutcome::Forced(status)) if terminated_on_its_own(status) => {
                Ok(classify_exit(status, stderr))
            }
            Ok(DisconnectOutcome::Forced(status)) => bail!(
                "target disconnected but remained alive for {} ms; Fozzie killed it ({status}): {error:#}",
                SHUTDOWN_GRACE.as_millis()
            ),
            Err(wait_error) => Err(wait_error).context(format!("target disconnected: {error:#}")),
        }
    }

    fn failed_exit(&mut self, status: ExitStatus) -> Result<Execution> {
        let mut session = self.session.take().expect("exited run has a session");
        let stderr = session.finish_after_exit();
        Ok(classify_exit(status, stderr))
    }
}

fn validate_feature_ids(features: &[u64], counter_count: u64) -> Result<()> {
    ensure!(
        counter_count != 0 && counter_count <= MAX_COUNTER_COUNT,
        "invalid declared counter count {counter_count}"
    );
    ensure!(
        features.iter().all(|feature| feature >> 3 < counter_count),
        "target returned a feature outside its declared counter range"
    );
    Ok(())
}

fn classify_exit(status: ExitStatus, stderr: Vec<u8>) -> Execution {
    if let Some(signal) = status.signal() {
        Execution::Finding(Finding::new(
            FindingKind::Crash,
            Some(signal),
            format!("target terminated by signal {signal}"),
            stderr,
        ))
    } else {
        Execution::Finding(Finding::new(
            FindingKind::Exit,
            status.code(),
            format!("target exited with {status}"),
            stderr,
        ))
    }
}

fn sanitizer_signature(stderr: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(stderr);
    for (name, marker) in [
        ("address", "SUMMARY: AddressSanitizer: "),
        ("memory", "SUMMARY: MemorySanitizer: "),
        ("thread", "SUMMARY: ThreadSanitizer: "),
        (
            "undefined-behavior",
            "SUMMARY: UndefinedBehaviorSanitizer: ",
        ),
        ("leak", "SUMMARY: LeakSanitizer: "),
    ] {
        if let Some(summary) = text.lines().find_map(|line| line.strip_prefix(marker)) {
            return Some(format!("{name}:{}", stable_sanitizer_summary(summary)));
        }
    }
    for (name, marker) in [
        ("address", "ERROR: AddressSanitizer: "),
        ("memory", "WARNING: MemorySanitizer: "),
        ("thread", "WARNING: ThreadSanitizer: "),
        ("leak", "ERROR: LeakSanitizer: "),
    ] {
        if let Some(rest) = text.split_once(marker).map(|(_, rest)| rest) {
            let class = rest.split_whitespace().next().unwrap_or("unknown");
            return Some(format!("{name}:{class}"));
        }
    }
    text.contains("runtime error:")
        .then(|| "undefined-behavior:runtime-error".to_owned())
}

/// Deadly-signal summaries include process addresses (`pc`, `bp`, `sp`) that
/// change on every run. Keep only the stable bug class for those; source
/// locations in ordinary summaries remain part of the identity.
fn stable_sanitizer_summary(summary: &str) -> &str {
    let summary = summary.trim();
    if summary.contains(" on unknown address") || summary.contains("(pc ") {
        summary.split_whitespace().next().unwrap_or("unknown")
    } else {
        summary
    }
}

/// A panic location is stable across hosts, while unsanitized C crashes get
/// module-relative frame offsets from the runtime signal handler.
fn stack_signature(stderr: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(stderr);
    for line in text.lines() {
        if let Some((_, rest)) = line.split_once("panicked at ") {
            let mut location = rest.trim();
            if location.starts_with('\'')
                && let Some((_, after)) = location.rsplit_once(", ")
            {
                location = after;
            }
            let location = location.trim_end_matches(':');
            if !location.is_empty() {
                return Some(format!("panic:{location}"));
            }
        }
    }
    let mut frames = Vec::new();
    for line in text.lines() {
        if let Some(tail) = line.strip_prefix("fozzie: stack ") {
            let frame = tail.split_once(' ').map_or(tail, |(_, frame)| frame).trim();
            if !frame.is_empty() {
                frames.push(frame.to_owned());
                if frames.len() == 8 {
                    break;
                }
            }
        }
    }
    (!frames.is_empty()).then(|| frames.join("|"))
}

/// Joins sanitizer options so the user's override the defaults and the
/// options the engine relies on override both.
fn runtime_options(defaults: &str, existing: Option<&OsStr>, required: &str) -> OsString {
    let mut options = OsString::new();
    for part in [
        OsStr::new(defaults),
        existing.unwrap_or_default(),
        OsStr::new(required),
    ] {
        if part.is_empty() {
            continue;
        }
        if !options.is_empty() {
            options.push(":");
        }
        options.push(part);
    }
    options
}

struct ChildGuard {
    child: Option<Child>,
}

impl ChildGuard {
    fn new(child: Child) -> Self {
        Self { child: Some(child) }
    }

    fn get_mut(&mut self) -> &mut Child {
        self.child.as_mut().expect("armed child guard")
    }

    fn disarm(mut self) -> Child {
        self.child.take().expect("armed child guard")
    }
}

impl Drop for ChildGuard {
    fn drop(&mut self) {
        if let Some(child) = &mut self.child {
            kill_process_group(child);
        }
    }
}

#[derive(Default)]
struct StderrBuffer {
    bytes: VecDeque<u8>,
    truncated: bool,
}

impl StderrBuffer {
    fn append(&mut self, bytes: &[u8]) {
        if bytes.len() >= STDERR_CAPACITY {
            self.bytes.clear();
            self.bytes
                .extend(bytes[bytes.len() - STDERR_CAPACITY..].iter().copied());
            self.truncated = true;
            return;
        }
        let overflow = self
            .bytes
            .len()
            .saturating_add(bytes.len())
            .saturating_sub(STDERR_CAPACITY);
        if overflow != 0 {
            self.bytes.drain(..overflow);
            self.truncated = true;
        }
        self.bytes.extend(bytes.iter().copied());
    }

    fn clear(&mut self) {
        self.bytes.clear();
        self.truncated = false;
    }

    fn snapshot(&self) -> Vec<u8> {
        let mut result = Vec::with_capacity(self.bytes.len() + 64);
        if self.truncated {
            result.extend_from_slice(b"[fozzie: target stderr truncated to newest 1 MiB]\n");
        }
        result.extend(self.bytes.iter().copied());
        result
    }
}

struct StderrCapture {
    state: Arc<Mutex<StderrState>>,
    stop: Arc<AtomicBool>,
    reader: Option<JoinHandle<()>>,
}

struct StderrState {
    pipe: ChildStderr,
    buffer: StderrBuffer,
}

impl Drop for StderrCapture {
    fn drop(&mut self) {
        self.finish();
    }
}

impl StderrCapture {
    fn spawn(stderr: ChildStderr) -> Result<Self> {
        let descriptor = stderr.as_raw_fd();
        // SAFETY: fcntl only changes the status flags for this owned pipe.
        let flags = unsafe { libc::fcntl(descriptor, libc::F_GETFL) };
        let nonblocking = flags | libc::O_NONBLOCK;
        if flags < 0 || unsafe { libc::fcntl(descriptor, libc::F_SETFL, nonblocking) } < 0 {
            return Err(std::io::Error::last_os_error())
                .context("making target stderr nonblocking");
        }
        let state = Arc::new(Mutex::new(StderrState {
            pipe: stderr,
            buffer: StderrBuffer::default(),
        }));
        let reader_state = Arc::clone(&state);
        let stop = Arc::new(AtomicBool::new(false));
        let reader_stop = Arc::clone(&stop);
        let reader = thread::spawn(move || {
            let mut chunk = [0_u8; 8192];
            let mut drained_after_stop = 0_usize;
            loop {
                // Reading and appending share the reset lock, so a chunk
                // cannot be read before reset and appended after it.
                let result = {
                    let mut state = reader_state.lock().unwrap();
                    let result = state.pipe.read(&mut chunk);
                    if let Ok(amount) = result {
                        state.buffer.append(&chunk[..amount]);
                    }
                    result
                };
                match result {
                    Ok(0) => break,
                    Ok(amount) => {
                        if reader_stop.load(Ordering::Acquire) {
                            drained_after_stop = drained_after_stop.saturating_add(amount);
                            if drained_after_stop >= STDERR_CAPACITY {
                                break;
                            }
                        }
                    }
                    Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                    Err(error) if error.kind() == ErrorKind::WouldBlock => {
                        if reader_stop.load(Ordering::Acquire) {
                            break;
                        }
                        thread::sleep(Duration::from_millis(1));
                    }
                    Err(_) => break,
                }
            }
        });
        Ok(Self {
            state,
            stop,
            reader: Some(reader),
        })
    }

    fn clear(&self) -> std::io::Result<()> {
        let mut state = self.state.lock().unwrap();
        let mut chunk = [0_u8; 8192];
        let mut drained = 0;
        // Done precedes this call, and the next Run has not been sent. Drain
        // all writes from the completed harness call before resetting its
        // buffer. Bound the work if the harness keeps writing after return.
        loop {
            match state.pipe.read(&mut chunk) {
                Ok(0) => break,
                Ok(amount) => {
                    drained += amount;
                    if drained >= STDERR_CAPACITY {
                        return Err(std::io::Error::other(
                            "target stderr did not quiesce between runs",
                        ));
                    }
                }
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                Err(error) => return Err(error),
            }
        }
        state.buffer.clear();
        Ok(())
    }

    fn snapshot(&self) -> Vec<u8> {
        let mut state = self.state.lock().unwrap();
        let mut chunk = [0_u8; 8192];
        let mut drained = 0_usize;
        loop {
            match state.pipe.read(&mut chunk) {
                Ok(0) => break,
                Ok(amount) => {
                    state.buffer.append(&chunk[..amount]);
                    drained = drained.saturating_add(amount);
                    if drained >= STDERR_CAPACITY {
                        break;
                    }
                }
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) if error.kind() == ErrorKind::WouldBlock => break,
                Err(_) => break,
            }
        }
        state.buffer.snapshot()
    }

    fn finish(&mut self) {
        self.stop.store(true, Ordering::Release);
        if let Some(reader) = self.reader.take() {
            let _ = reader.join();
        }
    }
}

struct Session {
    _directory: TempDir,
    _socket_directory: TempDir,
    shm: SharedMemory,
    socket: UnixStream,
    child: Option<Child>,
    child_handle: OwnedFd,
    stderr: StderrCapture,
    counter_count: u64,
}

enum ExchangeOutcome {
    Done(DoneFrame),
    Exited(ExitStatus),
    TimedOut,
}

enum TransferOutcome {
    Complete,
    Exited(ExitStatus),
    TimedOut,
}

enum ReadyOutcome {
    Ready,
    Exited(ExitStatus),
    TimedOut,
}

impl Session {
    fn spawn(config: &ExecutorConfig, worker_root: &Path) -> Result<Self> {
        let directory = tempfile::Builder::new()
            .prefix("target-")
            .tempdir_in(worker_root)
            .context("creating target session directory")?;
        let shm_path = directory.path().join("shared-memory");
        // Unix socket pathnames are limited to about a hundred bytes
        // independently of filesystem paths. Keep this private directory
        // short even when the campaign directory or TMPDIR is deeply nested.
        let socket_directory = tempfile::Builder::new()
            .prefix("fozzie-socket-")
            .tempdir_in("/tmp")
            .context("creating target control socket directory")?;
        let socket_path = socket_directory.path().join("control.sock");
        let feature_capacity = u32::try_from(config.feature_capacity)
            .context("feature capacity exceeds protocol limit")?;
        let cmp_capacity = u32::try_from(config.cmp_capacity)
            .context("comparison capacity exceeds protocol limit")?;
        let shm = SharedMemory::create(&shm_path, config.max_input, feature_capacity, cmp_capacity)
            .context("creating target shared memory")?;

        let listener = UnixListener::bind(&socket_path)
            .with_context(|| format!("binding {}", socket_path.display()))?;
        listener.set_nonblocking(true)?;

        let mut command = Command::new(&config.target);
        if let Some(cwd) = &config.cwd {
            command.current_dir(cwd);
        }
        let asan_options = std::env::var_os("ASAN_OPTIONS");
        let ubsan_options = std::env::var_os("UBSAN_OPTIONS");
        let asan_default = format!(
            "detect_stack_use_after_return=1:detect_leaks={}:max_malloc_fill_size={}",
            usize::from(config.leak_check),
            config.malloc_fill_bytes
        );
        let mut asan_required = String::from(ASAN_REQUIRED_OPTIONS);
        if config.leak_check {
            asan_required.push_str(":detect_leaks=1");
        }
        if config.max_rss_mb != 0 {
            asan_required.push_str(&format!(":hard_rss_limit_mb={}", config.max_rss_mb));
        }
        command
            .args(config.resources.iter().map(|(name, path)| {
                let mut argument = std::ffi::OsString::from(format!("--fozzie-resource={name}="));
                argument.push(path);
                argument
            }))
            .args(&config.target_args)
            .env("FOZZIE_SHM_PATH", &shm_path)
            .env("FOZZIE_SOCKET_PATH", &socket_path)
            .env("RUST_BACKTRACE", "1")
            .env(
                "FOZZIE_STACK_TRACES",
                if config.sanitizer == "none" { "1" } else { "0" },
            )
            .env(
                "ASAN_OPTIONS",
                runtime_options(&asan_default, asan_options.as_deref(), &asan_required),
            )
            .env(
                "UBSAN_OPTIONS",
                runtime_options("", ubsan_options.as_deref(), UBSAN_REQUIRED_OPTIONS),
            )
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::piped())
            .process_group(0);
        if cfg!(target_os = "macos") && config.sanitizer == "address" {
            // Darwin's nano malloc zone cannot reserve its range next to the
            // ASan shadow and complains on stderr; LLVM's own ASan tests turn
            // it off the same way.
            command.env("MallocNanoZone", "0");
        }
        request_parent_death_signal(&mut command);
        if config.sanitizer != "address" && config.max_rss_bytes != 0 {
            request_memory_rlimit(&mut command, config.max_rss_bytes);
        }
        let child = command
            .spawn()
            .with_context(|| format!("starting target {}", config.target.display()))?;
        let mut child = ChildGuard::new(child);
        let child_handle =
            open_process_handle(child.get_mut()).context("opening target process handle")?;
        let child_stderr = child
            .get_mut()
            .stderr
            .take()
            .context("target stderr pipe was not created")?;
        let mut stderr = StderrCapture::spawn(child_stderr)?;

        let deadline = Instant::now()
            .checked_add(config.startup_timeout)
            .context("startup timeout exceeds the monotonic clock range")?;
        let socket = loop {
            interrupt::check()?;
            match listener.accept() {
                Ok((socket, _)) => break socket,
                Err(error) if error.kind() == ErrorKind::WouldBlock => {
                    if let Some(status) = child
                        .get_mut()
                        .try_wait()
                        .context("checking target startup")?
                    {
                        kill_process_group(child.get_mut());
                        stderr.finish();
                        let output = stderr.snapshot();
                        bail!(
                            "target exited during startup with {status}: {}",
                            String::from_utf8_lossy(&output)
                        );
                    }
                    if Instant::now() >= deadline {
                        kill_process_group(child.get_mut());
                        stderr.finish();
                        bail!(
                            "target did not connect within {} ms",
                            config.startup_timeout.as_millis()
                        );
                    }
                    thread::sleep(Duration::from_millis(2));
                }
                Err(error) => return Err(error).context("accepting target control connection"),
            }
        };
        let mut session = Self {
            _directory: directory,
            _socket_directory: socket_directory,
            shm,
            socket,
            child: Some(child.disarm()),
            child_handle,
            stderr,
            counter_count: 0,
        };
        session.socket.set_nonblocking(true)?;
        let mut hello_bytes = [0_u8; crate::protocol::HELLO_FRAME_SIZE];
        let hello = match session.read_exact_until(&mut hello_bytes, deadline)? {
            TransferOutcome::Complete => HelloFrame::decode(&hello_bytes)?,
            TransferOutcome::Exited(status) => {
                let output = session.finish_after_exit();
                bail!(
                    "target exited during startup with {status}: {}",
                    String::from_utf8_lossy(&output)
                );
            }
            TransferOutcome::TimedOut => {
                bail!(
                    "target did not send Hello within {} ms",
                    config.startup_timeout.as_millis()
                );
            }
        };
        ensure!(
            hello.capabilities & CAP_INLINE_8BIT_COUNTERS != 0,
            "target runtime has no counter support"
        );
        ensure!(
            hello.counter_count > 0,
            "target has no SanitizerCoverage counters; check the Buck fuzz transition"
        );
        ensure!(
            hello.counter_count <= MAX_COUNTER_COUNT,
            "target counter count exceeds the feature ID encoding"
        );
        session.counter_count = hello.counter_count;

        Ok(session)
    }

    fn exchange(&mut self, run: &[u8], deadline: Instant) -> std::io::Result<ExchangeOutcome> {
        match self.write_all_until(run, deadline)? {
            TransferOutcome::Complete => {}
            TransferOutcome::Exited(status) => return Ok(ExchangeOutcome::Exited(status)),
            TransferOutcome::TimedOut => return Ok(ExchangeOutcome::TimedOut),
        }
        let mut done = [0_u8; crate::protocol::DONE_FRAME_SIZE];
        match self.read_exact_until(&mut done, deadline)? {
            TransferOutcome::Complete => Ok(ExchangeOutcome::Done(DoneFrame::decode(&done)?)),
            TransferOutcome::Exited(status) => Ok(ExchangeOutcome::Exited(status)),
            TransferOutcome::TimedOut => Ok(ExchangeOutcome::TimedOut),
        }
    }

    fn write_all_until(
        &mut self,
        bytes: &[u8],
        deadline: Instant,
    ) -> std::io::Result<TransferOutcome> {
        let mut written = 0;
        while written < bytes.len() {
            interrupt::check()?;
            if Instant::now() >= deadline {
                return Ok(TransferOutcome::TimedOut);
            }
            match self.socket.write(&bytes[written..]) {
                Ok(0) => {
                    return Err(std::io::Error::new(
                        ErrorKind::WriteZero,
                        "target control socket accepted zero bytes",
                    ));
                }
                Ok(amount) => written += amount,
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) if error.kind() == ErrorKind::WouldBlock => {}
                Err(error) => return Err(error),
            }
            if written == bytes.len() {
                return Ok(if Instant::now() < deadline {
                    TransferOutcome::Complete
                } else {
                    TransferOutcome::TimedOut
                });
            }
            match self.wait_for_socket(libc::POLLOUT, deadline)? {
                ReadyOutcome::Ready => {}
                ReadyOutcome::Exited(status) => return Ok(TransferOutcome::Exited(status)),
                ReadyOutcome::TimedOut => return Ok(TransferOutcome::TimedOut),
            }
        }
        Ok(TransferOutcome::Complete)
    }

    fn read_exact_until(
        &mut self,
        bytes: &mut [u8],
        deadline: Instant,
    ) -> std::io::Result<TransferOutcome> {
        let mut read = 0;
        while read < bytes.len() {
            interrupt::check()?;
            if Instant::now() >= deadline {
                return Ok(TransferOutcome::TimedOut);
            }
            match self.socket.read(&mut bytes[read..]) {
                Ok(0) => {
                    return Err(std::io::Error::new(
                        ErrorKind::UnexpectedEof,
                        "target control socket closed mid-frame",
                    ));
                }
                Ok(amount) => read += amount,
                Err(error) if error.kind() == ErrorKind::Interrupted => continue,
                Err(error) if error.kind() == ErrorKind::WouldBlock => {}
                Err(error) => return Err(error),
            }
            if read == bytes.len() {
                // A natural target failure is more actionable than a protocol
                // response or timeout. Apply that precedence on both the
                // immediately-readable and poll-assisted paths.
                if let Some(status) = self.direct_status()? {
                    return Ok(TransferOutcome::Exited(status));
                }
                return Ok(if Instant::now() < deadline {
                    TransferOutcome::Complete
                } else {
                    TransferOutcome::TimedOut
                });
            }
            match self.wait_for_socket(libc::POLLIN, deadline)? {
                ReadyOutcome::Ready => {}
                ReadyOutcome::Exited(status) => return Ok(TransferOutcome::Exited(status)),
                ReadyOutcome::TimedOut => return Ok(TransferOutcome::TimedOut),
            }
        }
        Ok(TransferOutcome::Complete)
    }

    fn wait_for_socket(
        &mut self,
        events: libc::c_short,
        deadline: Instant,
    ) -> std::io::Result<ReadyOutcome> {
        loop {
            interrupt::check()?;
            let Some(timeout_ms) = poll_timeout_ms(deadline) else {
                return Ok(ReadyOutcome::TimedOut);
            };
            let mut descriptors = [
                libc::pollfd {
                    fd: self.socket.as_raw_fd(),
                    events,
                    revents: 0,
                },
                libc::pollfd {
                    fd: self.child_handle.as_raw_fd(),
                    events: libc::POLLIN,
                    revents: 0,
                },
            ];
            // SAFETY: descriptors points to two initialized libc::pollfd
            // records for the duration of the call.
            let ready = unsafe {
                libc::poll(
                    descriptors.as_mut_ptr(),
                    descriptors.len() as libc::nfds_t,
                    // A signal can be delivered to another controller
                    // thread, so periodically observe its cancellation flag.
                    timeout_ms.min(25),
                )
            };
            if ready < 0 {
                let error = std::io::Error::last_os_error();
                if error.kind() == ErrorKind::Interrupted {
                    continue;
                }
                return Err(error);
            }
            if descriptors[1].revents != 0 {
                if descriptors[1].revents & libc::POLLNVAL != 0 {
                    return Err(std::io::Error::new(
                        ErrorKind::InvalidInput,
                        "target process handle became invalid",
                    ));
                }
                if let Some(status) = self.direct_status()? {
                    return Ok(ReadyOutcome::Exited(status));
                }
            }
            if Instant::now() >= deadline {
                return Ok(ReadyOutcome::TimedOut);
            }
            if ready == 0 {
                // A very long deadline can exceed poll's i32 millisecond
                // range. Recompute instead of treating that capped wait as
                // the actual deadline.
                continue;
            }
            if descriptors[0].revents & libc::POLLNVAL != 0 {
                return Err(std::io::Error::new(
                    ErrorKind::InvalidInput,
                    "target control socket became invalid",
                ));
            }
            if descriptors[0].revents & (events | libc::POLLERR | libc::POLLHUP) != 0 {
                return Ok(ReadyOutcome::Ready);
            }
        }
    }

    fn direct_status(&mut self) -> std::io::Result<Option<ExitStatus>> {
        self.child
            .as_mut()
            .expect("live session has child")
            .try_wait()
    }

    fn rss_bytes(&self) -> Option<u64> {
        let pid = self.child.as_ref()?.id();
        #[cfg(target_os = "linux")]
        {
            let status = fs::read_to_string(format!("/proc/{pid}/status")).ok()?;
            for line in status.lines() {
                if let Some(rest) = line.strip_prefix("VmRSS:") {
                    let kib = rest.split_whitespace().next()?.parse::<u64>().ok()?;
                    return kib.checked_mul(1024);
                }
            }
            None
        }
        #[cfg(target_os = "macos")]
        {
            let output = Command::new("ps")
                .args(["-o", "rss=", "-p", &pid.to_string()])
                .output()
                .ok()?;
            let kib = String::from_utf8(output.stdout)
                .ok()?
                .trim()
                .parse::<u64>()
                .ok()?;
            kib.checked_mul(1024)
        }
        #[cfg(not(any(target_os = "linux", target_os = "macos")))]
        {
            let _ = pid;
            None
        }
    }

    /// Sends Stop and waits for the runtime to exit normally, so sanitizer
    /// exit checks such as LeakSanitizer can report before terminating it.
    fn shutdown_clean(mut self, grace: Duration) -> (Option<ExitStatus>, Vec<u8>) {
        let _ = StopFrame::default().write_to(&mut self.socket);
        let deadline = Instant::now() + grace;
        let status = if let Some(child) = self.child.as_mut() {
            loop {
                match child.try_wait() {
                    Ok(Some(status)) => break Some(status),
                    Ok(None) if Instant::now() < deadline => {
                        thread::sleep(Duration::from_millis(1));
                    }
                    _ => break None,
                }
            }
        } else {
            None
        };
        if let Some(child) = self.child.as_mut() {
            kill_process_group(child);
        }
        self.child.take();
        self.stderr.finish();
        (status, self.read_stderr())
    }

    fn read_stderr(&self) -> Vec<u8> {
        self.stderr.snapshot()
    }

    /// Kills the target and returns the status its reap produced, if any,
    /// with the stderr snapshot.
    fn terminate(&mut self) -> (Option<ExitStatus>, Vec<u8>) {
        let status = self
            .child
            .take()
            .and_then(|mut child| kill_process_group(&mut child));
        self.stderr.finish();
        (status, self.read_stderr())
    }

    fn finish_after_exit(&mut self) -> Vec<u8> {
        if let Some(child) = &mut self.child {
            // The direct child's status was retained by try_wait. Kill any
            // descendants that inherited the socket or stderr pipe.
            kill_process_group(child);
        }
        self.child.take();
        self.stderr.finish();
        self.read_stderr()
    }

    /// Waits up to `grace` for the target to exit, then kills it.
    fn wait_for_exit(&mut self, grace: Duration) -> std::io::Result<DisconnectOutcome> {
        let deadline = Instant::now() + grace;
        let child = self.child.as_mut().expect("live session has child");
        loop {
            if let Some(status) = child.try_wait()? {
                kill_process_group(child);
                self.child.take();
                self.stderr.finish();
                return Ok(DisconnectOutcome::Exited(status));
            }
            if Instant::now() >= deadline {
                kill_process_group(child);
                let status = child.wait()?;
                self.child.take();
                self.stderr.finish();
                return Ok(DisconnectOutcome::Forced(status));
            }
            thread::sleep(Duration::from_millis(1));
        }
    }
}

enum DisconnectOutcome {
    Exited(ExitStatus),
    Forced(ExitStatus),
}

impl Drop for Session {
    fn drop(&mut self) {
        if let Some(child) = self.child.as_mut() {
            let _ = StopFrame::default().write_to(&mut self.socket);
            let deadline = Instant::now() + SHUTDOWN_GRACE;
            loop {
                match child.try_wait() {
                    Ok(Some(_)) => break,
                    Ok(None) if Instant::now() < deadline => {
                        thread::sleep(Duration::from_millis(1));
                    }
                    _ => break,
                }
            }
            // Always clean residual descendants, including when the direct
            // runtime exited normally after acknowledging Stop.
            kill_process_group(child);
            self.child.take();
        }
        self.stderr.finish();
    }
}

fn poll_timeout_ms(deadline: Instant) -> Option<i32> {
    let now = Instant::now();
    if now >= deadline {
        return None;
    }
    let remaining = deadline - now;
    let mut milliseconds = remaining.as_millis();
    if remaining.subsec_nanos() % 1_000_000 != 0 {
        milliseconds = milliseconds.saturating_add(1);
    }
    Some(milliseconds.min(i32::MAX as u128) as i32)
}

fn child_pid(child: &Child) -> std::io::Result<libc::pid_t> {
    libc::pid_t::try_from(child.id())
        .map_err(|_| std::io::Error::new(ErrorKind::InvalidInput, "target PID does not fit pid_t"))
}

/// Opens a descriptor that polls readable once the direct child has exited.
#[cfg(target_os = "linux")]
fn open_process_handle(child: &Child) -> std::io::Result<OwnedFd> {
    let pid = child_pid(child)?;
    // SAFETY: pidfd_open takes scalar arguments and returns a new descriptor;
    // libc supplies the architecture-specific syscall number.
    let result = unsafe { libc::syscall(libc::SYS_pidfd_open, pid, libc::c_uint::from(0_u8)) };
    if result < 0 {
        return Err(std::io::Error::last_os_error());
    }
    let descriptor = i32::try_from(result)
        .map_err(|_| std::io::Error::other("target pidfd does not fit RawFd"))?;
    // SAFETY: pidfd_open returned a fresh, owned descriptor above.
    Ok(unsafe { OwnedFd::from_raw_fd(descriptor) })
}

/// Opens a descriptor that polls readable once the direct child has exited.
///
/// A kqueue holding a process filter stands in for the pidfd: Darwin
/// implements poll(2) over kqueue and lets one kqueue watch another, and the
/// exit event is never drained, so the descriptor stays readable afterwards
/// just as a pidfd does.
#[cfg(target_os = "macos")]
fn open_process_handle(child: &Child) -> std::io::Result<OwnedFd> {
    let pid = child_pid(child)?;
    // SAFETY: kqueue takes no arguments and returns a new descriptor.
    let queue = unsafe { libc::kqueue() };
    if queue < 0 {
        return Err(std::io::Error::last_os_error());
    }
    // SAFETY: kqueue returned a fresh, owned descriptor above.
    let handle = unsafe { OwnedFd::from_raw_fd(queue) };
    // SAFETY: fcntl only sets the descriptor flag of this owned descriptor.
    if unsafe { libc::fcntl(handle.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) } < 0 {
        return Err(std::io::Error::last_os_error());
    }
    let exit = kevent_change(pid as libc::uintptr_t, libc::EVFILT_PROC, libc::NOTE_EXIT);
    match register_kevent(&handle, &exit) {
        Ok(()) => Ok(handle),
        // The child has already exited, and the kernel attaches no filter to
        // a process it considers gone. Queue an already-triggered user event
        // instead so the handle reads ready at once, as a pidfd of an exited
        // process does.
        Err(error) if error.raw_os_error() == Some(libc::ESRCH) => {
            let exited = kevent_change(0, libc::EVFILT_USER, libc::NOTE_TRIGGER);
            register_kevent(&handle, &exited)?;
            Ok(handle)
        }
        Err(error) => Err(error),
    }
}

#[cfg(target_os = "macos")]
fn kevent_change(ident: libc::uintptr_t, filter: i16, fflags: u32) -> libc::kevent {
    libc::kevent {
        ident,
        filter,
        flags: libc::EV_ADD,
        fflags,
        data: 0,
        udata: std::ptr::null_mut(),
    }
}

#[cfg(target_os = "macos")]
fn register_kevent(queue: &OwnedFd, change: &libc::kevent) -> std::io::Result<()> {
    // SAFETY: change points to one initialized kevent record for the duration
    // of the call, and no event list is supplied to be written.
    let result = unsafe {
        libc::kevent(
            queue.as_raw_fd(),
            change,
            1,
            std::ptr::null_mut(),
            0,
            std::ptr::null(),
        )
    };
    if result < 0 {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

/// Asks the kernel to kill the target should the controller die first.
#[cfg(target_os = "linux")]
fn request_parent_death_signal(command: &mut Command) {
    let expected_parent = std::process::id() as libc::pid_t;
    // SAFETY: prctl/getppid/_exit are async-signal-safe on Linux and this
    // closure neither allocates nor touches shared synchronization state
    // after fork.
    unsafe {
        command.pre_exec(move || {
            if libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGKILL) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            // PR_SET_PDEATHSIG is not retroactive: the controller may have
            // exited between fork and prctl, in which case no signal will
            // ever arrive. Check its identity after installing the watch.
            if libc::getppid() != expected_parent {
                libc::_exit(1);
            }
            Ok(())
        });
    }
}

/// Darwin has no such request; the target runtime watches its parent from a
/// thread instead.
#[cfg(not(target_os = "linux"))]
fn request_parent_death_signal(_command: &mut Command) {}

/// For coverage-only targets, cap virtual address space so a runaway
/// allocation fails inside the target instead of exhausting the host. ASan
/// profiles use `hard_rss_limit_mb`; their shadow reservation makes
/// RLIMIT_AS unsuitable.
fn request_memory_rlimit(command: &mut Command, bytes: u64) {
    let limit = libc::rlimit {
        rlim_cur: bytes as libc::rlim_t,
        rlim_max: bytes as libc::rlim_t,
    };
    // SAFETY: setrlimit uses scalar pointers to a stack value and the closure
    // runs after fork before exec.
    unsafe {
        command.pre_exec(move || {
            if libc::setrlimit(libc::RLIMIT_AS, &limit) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(())
        });
    }
}

/// Kills the target's process group and reaps the direct child, returning
/// its status when the reap succeeds.
fn kill_process_group(child: &mut Child) -> Option<ExitStatus> {
    // SAFETY: the child was placed in a fresh process group whose ID is its
    // PID. A negative PID targets that group and cannot include the controller.
    unsafe {
        libc::kill(-(child.id() as libc::pid_t), libc::SIGKILL);
    }
    let _ = child.kill();
    child.wait().ok()
}

/// Whether a status reaped after Fozzie sent SIGKILL records the target's own
/// termination rather than that kill.
fn terminated_on_its_own(status: ExitStatus) -> bool {
    status.signal() != Some(libc::SIGKILL)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stderr_buffer_keeps_a_bounded_tail_and_can_reset() {
        let mut buffer = StderrBuffer::default();
        buffer.append(&vec![b'a'; STDERR_CAPACITY - 2]);
        buffer.append(b"bcdef");
        let snapshot = buffer.snapshot();
        assert!(snapshot.starts_with(b"[fozzie: target stderr truncated"));
        assert!(snapshot.ends_with(b"aabcdef"));
        assert!(snapshot.len() <= STDERR_CAPACITY + 64);

        buffer.clear();
        buffer.append(b"current run");
        assert_eq!(buffer.snapshot(), b"current run");
    }

    #[test]
    fn fingerprints_preserve_exit_and_sanitizer_identity() {
        let address = Finding::new(
            FindingKind::Crash,
            Some(6),
            "abort".to_owned(),
            b"noise\nSUMMARY: AddressSanitizer: heap-buffer-overflow parser.cc:7 in parse\n"
                .to_vec(),
        );
        let another_signal = Finding::new(
            FindingKind::Crash,
            Some(11),
            "segmentation fault".to_owned(),
            Vec::new(),
        );
        let another_site = Finding::new(
            FindingKind::Crash,
            Some(6),
            "abort".to_owned(),
            b"SUMMARY: AddressSanitizer: heap-buffer-overflow parser.cc:8 in parse\n".to_vec(),
        );

        assert_eq!(
            address.fingerprint.sanitizer.as_deref(),
            Some("address:heap-buffer-overflow parser.cc:7 in parse")
        );
        assert_ne!(address.fingerprint, another_signal.fingerprint);
        assert_ne!(address.fingerprint, another_site.fingerprint);
    }

    #[test]
    fn deadly_signal_fingerprints_ignore_process_addresses() {
        let first = Finding::new(
            FindingKind::Crash,
            Some(11),
            "segmentation fault".to_owned(),
            b"SUMMARY: AddressSanitizer: SEGV on unknown address 0x0 (pc 0x1111 bp 0x2222 sp 0x3333 T0)\n"
                .to_vec(),
        );
        let second = Finding::new(
            FindingKind::Crash,
            Some(11),
            "segmentation fault".to_owned(),
            b"SUMMARY: AddressSanitizer: SEGV on unknown address 0x0 (pc 0x4444 bp 0x5555 sp 0x6666 T0)\n"
                .to_vec(),
        );
        assert_eq!(first.fingerprint, second.fingerprint);
        assert_eq!(first.fingerprint.sanitizer.as_deref(), Some("address:SEGV"));
    }

    #[test]
    fn recognizes_leak_sanitizer_reports() {
        let finding = Finding::new(
            FindingKind::Crash,
            Some(6),
            "aborted".to_owned(),
            b"ERROR: LeakSanitizer: detected memory leaks\n".to_vec(),
        );
        assert_eq!(
            finding.fingerprint.sanitizer.as_deref(),
            Some("leak:detected")
        );
    }

    #[test]
    fn stack_identity_prefers_panic_locations_and_normalizes_frames() {
        let first = Finding::new(
            FindingKind::Crash,
            Some(6),
            "aborted".to_owned(),
            b"thread 'main' panicked at src/lib.rs:10:5:\nboom\n".to_vec(),
        );
        let second = Finding::new(
            FindingKind::Crash,
            Some(6),
            "aborted".to_owned(),
            b"thread 'main' panicked at src/lib.rs:20:5:\nother\n".to_vec(),
        );
        assert_eq!(
            first.fingerprint.stack.as_deref(),
            Some("panic:src/lib.rs:10:5")
        );
        assert_ne!(first.fingerprint, second.fingerprint);

        let crash = Finding::new(
            FindingKind::Crash,
            Some(11),
            "segmentation fault".to_owned(),
            b"fozzie: crash signal 11\nfozzie: stack 0 parser-fuzz+0x1234\nfozzie: stack 1 libc.so.6+0x5678\n".to_vec(),
        );
        assert_eq!(
            crash.fingerprint.stack.as_deref(),
            Some("parser-fuzz+0x1234|libc.so.6+0x5678")
        );
    }

    #[test]
    fn orders_sanitizer_options_defaults_then_user_then_required() {
        assert_eq!(
            runtime_options(
                "",
                Some(OsStr::new("verbosity=1:abort_on_error=0")),
                "abort_on_error=1"
            ),
            OsString::from("verbosity=1:abort_on_error=0:abort_on_error=1")
        );
        assert_eq!(
            runtime_options("", None, "symbolize=1:allow_addr2line=1"),
            OsString::from("symbolize=1:allow_addr2line=1")
        );
        assert_eq!(
            runtime_options(
                "detect_stack_use_after_return=1",
                Some(OsStr::new("detect_stack_use_after_return=0")),
                "abort_on_error=1"
            ),
            OsString::from(
                "detect_stack_use_after_return=1:detect_stack_use_after_return=0:abort_on_error=1"
            )
        );
        assert!(
            runtime_options(
                "detect_stack_use_after_return=1:detect_leaks=0:max_malloc_fill_size=1073741824",
                Some(OsStr::new("allow_user_poisoning=0")),
                ASAN_REQUIRED_OPTIONS
            )
            .to_string_lossy()
            .ends_with(":allow_user_poisoning=1")
        );
    }

    #[test]
    fn rejects_features_outside_the_declared_counter_range() {
        assert!(validate_feature_ids(&[(2 << 3) | 7], 3).is_ok());
        assert!(validate_feature_ids(&[3 << 3], 3).is_err());
        assert!(validate_feature_ids(&[0], 0).is_err());
    }

    #[test]
    fn only_a_kill_status_is_attributed_to_fozzie() {
        assert!(!terminated_on_its_own(ExitStatus::from_raw(libc::SIGKILL)));
        assert!(terminated_on_its_own(ExitStatus::from_raw(libc::SIGABRT)));
        assert!(terminated_on_its_own(ExitStatus::from_raw(70 << 8)));
    }
}
