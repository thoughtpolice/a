// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Running a command.
//!
//! The command runs with exactly the environment it names, in its own
//! process group (and cgroup, if it has one), with stdin empty and stdout
//! and stderr in files. When it exits, runs out of time or is cancelled,
//! whatever else is left in its group and cgroup is killed too. It sees
//! the machine as this process does, or, given an [`EmptyRoot`], nothing but
//! its inputs.

use std::future::Future;
use std::os::unix::process::ExitStatusExt as _;
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::{Context as _, Result, bail};

use crate::cgroup::Cgroup;
use crate::empty_root::EmptyRoot;
use crate::spawn::{Prepared, Running};

/// What to run.
#[derive(Debug)]
pub struct Spec<'a> {
    /// The program and its arguments. A program named with a `/` but not
    /// absolute is relative to the working directory; one without a `/`
    /// is looked up in the command's own `PATH`, in the empty root if it
    /// has one.
    pub arguments: &'a [String],
    pub environment: &'a [(String, String)],
    pub working_directory: &'a Path,
    pub stdout: &'a Path,
    pub stderr: &'a Path,
    pub timeout: Duration,
    /// A cgroup for the command and everything it starts.
    pub cgroup: Option<&'a Cgroup>,
    /// Run the command with a directory as its whole filesystem.
    pub empty_root: Option<&'a EmptyRoot>,
}

/// How a command ended.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Outcome {
    /// It exited, with this code; a signal `n` reads as `128 + n`, as a
    /// shell would say.
    Exited(i32),
    TimedOut,
    Cancelled,
}

/// The command could not be started at all.
#[derive(Debug, thiserror::Error)]
#[error("could not run {program:?}: {source}")]
pub struct SpawnError {
    pub program: PathBuf,
    pub source: std::io::Error,
}

/// Run `spec` until it exits, its timeout passes, or `cancelled` resolves.
pub async fn run(spec: &Spec<'_>, cancelled: impl Future<Output = ()>) -> Result<Outcome> {
    let Some((program, arguments)) = spec.arguments.split_first() else {
        bail!("the command has no arguments");
    };
    // In an empty root the working directory is the current one when the
    // command execs, under another name than this process's.
    let program = if program.contains('/') && spec.empty_root.is_none() {
        spec.working_directory.join(program)
    } else {
        PathBuf::from(program)
    };
    let stdout = std::fs::File::create_new(spec.stdout)
        .with_context(|| format!("creating {}", spec.stdout.display()))?;
    let stderr = std::fs::File::create_new(spec.stderr)
        .with_context(|| format!("creating {}", spec.stderr.display()))?;

    let could_not = |source| SpawnError {
        program: program.clone(),
        source,
    };
    let prepared = Prepared::new(
        &program,
        arguments,
        spec.environment,
        spec.working_directory,
        [stdout, stderr],
        spec.cgroup.map(Cgroup::procs).transpose()?,
        spec.empty_root.cloned(),
    )
    .map_err(could_not)?;
    // Starting blocks its thread until the command execs. If this is
    // dropped meanwhile, so is the command, which kills it.
    let process = tokio::task::spawn_blocking(move || prepared.start())
        .await
        .context("starting the command")?
        .map_err(could_not)?;
    let command = Running::new(process).context("watching the command")?;

    let outcome = tokio::select! {
        status = command.ended() => {
            let status = status.context("waiting for the command")?;
            match (status.code(), status.signal()) {
                (Some(code), _) => Outcome::Exited(code),
                (None, Some(signal)) => Outcome::Exited(128 + signal),
                (None, None) => bail!("the command ended with {status}, neither exiting nor signalled"),
            }
        }
        () = tokio::time::sleep(spec.timeout) => Outcome::TimedOut,
        () = cancelled => Outcome::Cancelled,
    };
    // Whatever the command left behind goes with it. The group is killed
    // before the command is reaped, so its ID cannot have been reused.
    command.kill_group();
    if let Some(cgroup) = spec.cgroup {
        cgroup.kill().await;
    }
    let _ = command.reap().await;
    Ok(outcome)
}

#[cfg(test)]
mod tests {
    use super::*;

    struct Scratch {
        dir: tempfile::TempDir,
    }

    impl Scratch {
        fn new() -> Self {
            let dir = tempfile::tempdir().unwrap();
            std::fs::create_dir(dir.path().join("root")).unwrap();
            Self { dir }
        }

        fn root(&self) -> PathBuf {
            self.dir.path().join("root")
        }

        async fn run(
            &self,
            argv: &[&str],
            timeout: Duration,
            cancelled: impl Future<Output = ()>,
        ) -> Result<Outcome> {
            let arguments: Vec<String> = argv.iter().map(|a| a.to_string()).collect();
            let environment = [("PATH".to_string(), "/usr/bin:/bin".to_string())];
            let (stdout, stderr) = (
                self.dir.path().join("stdout"),
                self.dir.path().join("stderr"),
            );
            let _ = std::fs::remove_file(&stdout);
            let _ = std::fs::remove_file(&stderr);
            run(
                &Spec {
                    arguments: &arguments,
                    environment: &environment,
                    working_directory: &self.root(),
                    stdout: &stdout,
                    stderr: &stderr,
                    timeout,
                    cgroup: None,
                    empty_root: None,
                },
                cancelled,
            )
            .await
        }

        fn stdout(&self) -> String {
            std::fs::read_to_string(self.dir.path().join("stdout")).unwrap()
        }

        fn stderr(&self) -> String {
            std::fs::read_to_string(self.dir.path().join("stderr")).unwrap()
        }
    }

    const LONG: Duration = Duration::from_secs(60);

    #[tokio::test]
    async fn captures_output_and_the_exit_code() {
        let scratch = Scratch::new();
        let outcome = scratch
            .run(
                &["sh", "-c", "echo out; echo err >&2; exit 3"],
                LONG,
                std::future::pending(),
            )
            .await
            .unwrap();
        assert_eq!(outcome, Outcome::Exited(3));
        assert_eq!(scratch.stdout(), "out\n");
        assert_eq!(scratch.stderr(), "err\n");
    }

    #[tokio::test]
    async fn the_environment_is_exactly_the_one_given() {
        let scratch = Scratch::new();
        scratch
            .run(&["env"], LONG, std::future::pending())
            .await
            .unwrap();
        assert_eq!(scratch.stdout(), "PATH=/usr/bin:/bin\n");
    }

    #[tokio::test]
    async fn programs_with_a_slash_are_relative_to_the_working_directory() {
        let scratch = Scratch::new();
        let tool = scratch.root().join("tools");
        std::fs::create_dir(&tool).unwrap();
        std::fs::write(tool.join("hello"), "#!/bin/sh\necho hello from $(pwd)\n").unwrap();
        std::fs::set_permissions(
            tool.join("hello"),
            std::os::unix::fs::PermissionsExt::from_mode(0o755),
        )
        .unwrap();
        let outcome = scratch
            .run(&["tools/hello"], LONG, std::future::pending())
            .await
            .unwrap();
        assert_eq!(outcome, Outcome::Exited(0));
        assert_eq!(
            scratch.stdout(),
            format!("hello from {}\n", scratch.root().display())
        );
    }

    /// Make an executable file of `text` at `path`, under the scratch root.
    fn tool(scratch: &Scratch, path: &str, text: &str, mode: u32) {
        let path = scratch.root().join(path);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        std::fs::write(&path, text).unwrap();
        std::fs::set_permissions(&path, std::os::unix::fs::PermissionsExt::from_mode(mode))
            .unwrap();
    }

    /// Run `argv` in the scratch root with `PATH` as given.
    async fn run_with_path(scratch: &Scratch, path: &str, argv: &[&str]) -> Result<Outcome> {
        let arguments: Vec<String> = argv.iter().map(|a| a.to_string()).collect();
        run(
            &Spec {
                arguments: &arguments,
                environment: &[("PATH".to_string(), path.to_string())],
                working_directory: &scratch.root(),
                stdout: &scratch.dir.path().join("stdout"),
                stderr: &scratch.dir.path().join("stderr"),
                timeout: LONG,
                cgroup: None,
                empty_root: None,
            },
            std::future::pending(),
        )
        .await
    }

    #[tokio::test]
    async fn the_path_is_searched_past_what_cannot_run() {
        let scratch = Scratch::new();
        tool(&scratch, "a/tool", "#!/bin/sh\necho a\n", 0o644);
        tool(&scratch, "b/tool", "#!/bin/sh\necho b $1\n", 0o755);
        let outcome = run_with_path(&scratch, "none:a:b", &["tool", "x"]).await;
        assert_eq!(outcome.unwrap(), Outcome::Exited(0));
        assert_eq!(scratch.stdout(), "b x\n");
    }

    #[tokio::test]
    async fn a_program_found_but_not_executable_is_denied() {
        let scratch = Scratch::new();
        tool(&scratch, "a/tool", "", 0o644);
        let err = run_with_path(&scratch, "a:none", &["tool"]).await;
        let err = err.unwrap_err().downcast::<SpawnError>().unwrap();
        assert_eq!(err.source.kind(), std::io::ErrorKind::PermissionDenied);
    }

    #[tokio::test]
    async fn a_script_without_an_interpreter_line_runs_in_the_shell() {
        let scratch = Scratch::new();
        tool(&scratch, "bin/tool", "echo plain $1\n", 0o755);
        for name in ["tool", "bin/tool"] {
            let _ = std::fs::remove_file(scratch.dir.path().join("stdout"));
            let _ = std::fs::remove_file(scratch.dir.path().join("stderr"));
            let outcome = run_with_path(&scratch, "bin", &[name, "x"]).await;
            assert_eq!(outcome.unwrap(), Outcome::Exited(0));
            assert_eq!(scratch.stdout(), "plain x\n");
        }
    }

    /// Rust programs ignore SIGPIPE, and tokio handles others: a command
    /// has them all as the system does, and none blocked.
    #[tokio::test]
    async fn signals_are_as_the_system_has_them() {
        let _handled = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::hangup());
        let scratch = Scratch::new();
        scratch
            .run(&["cat", "/proc/self/status"], LONG, std::future::pending())
            .await
            .unwrap();
        let status = scratch.stdout();
        for set in ["SigBlk", "SigIgn", "SigCgt"] {
            assert!(
                status.contains(&format!("{set}:\t0000000000000000\n")),
                "{set} is not empty: {status}"
            );
        }
    }

    #[tokio::test]
    async fn a_command_dropped_is_killed_and_reaped() {
        let scratch = Scratch::new();
        let script = "echo $$ > ../pid; exec sleep 100";
        let argv = ["sh", "-c", script];
        let running = scratch.run(&argv, LONG, std::future::pending());
        let dropped = tokio::time::timeout(Duration::from_millis(500), running).await;
        assert!(dropped.is_err());
        let pid = std::fs::read_to_string(scratch.dir.path().join("pid")).unwrap();
        let process = PathBuf::from(format!("/proc/{}", pid.trim()));
        for _ in 0..100 {
            if !process.exists() {
                return;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        panic!("{} is still there", process.display());
    }

    #[tokio::test]
    async fn a_missing_program_cannot_be_spawned() {
        let scratch = Scratch::new();
        let err = scratch
            .run(&["no-such-program-anywhere"], LONG, std::future::pending())
            .await
            .expect_err("nothing to run");
        assert!(err.downcast_ref::<SpawnError>().is_some(), "{err:#}");
    }

    #[tokio::test]
    async fn a_signal_reads_as_128_plus_its_number() {
        let scratch = Scratch::new();
        let outcome = scratch
            .run(&["sh", "-c", "kill -9 $$"], LONG, std::future::pending())
            .await
            .unwrap();
        assert_eq!(outcome, Outcome::Exited(128 + 9));
    }

    /// Whether the process `pid` is gone (or a zombie no one has reaped).
    fn gone(pid: i32) -> bool {
        match std::fs::read_to_string(format!("/proc/{pid}/stat")) {
            Err(_) => true,
            Ok(stat) => stat
                .rsplit(')')
                .next()
                .is_some_and(|rest| rest.trim_start().starts_with('Z')),
        }
    }

    #[tokio::test]
    async fn a_timeout_kills_the_whole_group() {
        let scratch = Scratch::new();
        let outcome = scratch
            .run(
                &["sh", "-c", "sleep 100 & echo $! > ../background; wait"],
                Duration::from_millis(500),
                std::future::pending(),
            )
            .await
            .unwrap();
        assert_eq!(outcome, Outcome::TimedOut);
        let pid: i32 = std::fs::read_to_string(scratch.dir.path().join("background"))
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        for _ in 0..100 {
            if gone(pid) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        panic!("the background process {pid} outlived its command");
    }

    #[tokio::test]
    async fn cancelling_stops_the_command() {
        let scratch = Scratch::new();
        let started = std::time::Instant::now();
        let outcome = scratch
            .run(
                &["sleep", "100"],
                LONG,
                tokio::time::sleep(Duration::from_millis(200)),
            )
            .await
            .unwrap();
        assert_eq!(outcome, Outcome::Cancelled);
        assert!(started.elapsed() < Duration::from_secs(10));
    }

    #[tokio::test]
    async fn processes_that_leave_the_group_die_with_the_cgroup() {
        let Some(cgroups) = crate::cgroup::Cgroups::new("hermetic-run-test") else {
            eprintln!("skipping: this process cannot make cgroups");
            return;
        };
        let scratch = Scratch::new();
        let cgroup = cgroups.create("escape").expect("a cgroup");
        let arguments: Vec<String> = [
            "sh",
            "-c",
            "setsid sleep 100 < /dev/null > /dev/null 2>&1 & echo $! > ../escaped",
        ]
        .iter()
        .map(|a| a.to_string())
        .collect();
        let environment = [("PATH".to_string(), "/usr/bin:/bin".to_string())];
        let outcome = run(
            &Spec {
                arguments: &arguments,
                environment: &environment,
                working_directory: &scratch.root(),
                stdout: &scratch.dir.path().join("stdout"),
                stderr: &scratch.dir.path().join("stderr"),
                timeout: LONG,
                cgroup: Some(&cgroup),
                empty_root: None,
            },
            std::future::pending(),
        )
        .await
        .unwrap();
        assert_eq!(outcome, Outcome::Exited(0));
        let pid: i32 = std::fs::read_to_string(scratch.dir.path().join("escaped"))
            .unwrap()
            .trim()
            .parse()
            .unwrap();
        for _ in 0..100 {
            if gone(pid) {
                return;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        // SAFETY: kill(2) touches no memory.
        unsafe { libc::kill(pid, libc::SIGKILL) };
        panic!("{pid} left its process group and outlived its command");
    }
}
