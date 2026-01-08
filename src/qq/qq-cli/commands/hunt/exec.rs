// SPDX-FileCopyrightText: © 2024-2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Running the command a hunt tests each revision with, and stopping it.

use std::ffi::OsString;
use std::fs::File;
use std::io;
use std::path::{MAIN_SEPARATOR, Path, PathBuf};
use std::process::{Child, Command, ExitStatus, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::Duration;

use super::tui;

// -------------------------------------------------------------------------------------------------

/// Result of evaluating a single commit
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Evaluation {
    Pass,
    Fail,
    Skip,
    Abort,
    /// The user quit while the command ran, and it was stopped.
    Cancelled,
}

impl From<ExitStatus> for Evaluation {
    fn from(status: ExitStatus) -> Self {
        if status.success() {
            Self::Pass
        } else {
            match status.code() {
                Some(125) => Self::Skip,
                Some(127) => Self::Abort,
                _ => Self::Fail,
            }
        }
    }
}

/// The command a hunt runs on each revision.
pub(crate) struct TestCommand {
    program: PathBuf,
    args: Vec<String>,
    workspace_root: PathBuf,
}

impl TestCommand {
    pub fn new(command: &str, args: &[String], workspace_root: &Path) -> Self {
        // The command runs in the workspace root: the directory the process
        // started in may not be in the workspace at all (`-R`), and need not
        // exist in every revision if it is. A path to the command is taken
        // from the same place, by hand, because what a relative one means
        // next to `Command::current_dir` is up to the platform.
        let program = PathBuf::from(command);
        let program = if program.is_relative() && command.contains(MAIN_SEPARATOR) {
            workspace_root.join(program)
        } else {
            program
        };
        Self {
            program,
            args: args.to_vec(),
            workspace_root: workspace_root.to_owned(),
        }
    }

    /// Runs the command on whatever is checked out and waits for it.
    ///
    /// With `output`, the command writes there instead of to the terminal,
    /// and can be stopped: `quit` is asked now and then, with how long it
    /// may take to answer, whether to give up on the run.
    pub fn run(
        &self,
        env: &[(&str, OsString)],
        output: Option<File>,
        interrupt: &Interrupt,
        quit: &mut dyn FnMut(Duration) -> bool,
    ) -> io::Result<Evaluation> {
        let mut cmd = Command::new(&self.program);
        cmd.args(&self.args);
        cmd.current_dir(&self.workspace_root);
        for (name, value) in env {
            cmd.env(name, value);
        }

        // Nobody is there to answer a prompt, and under the TUI the keys are
        // the hunt's.
        cmd.stdin(Stdio::null());

        let Some(output) = output else {
            // Ctrl-C reaches the command and the hunt together, as members
            // of the terminal's foreground process group.
            return Ok(cmd.status()?.into());
        };

        cmd.stdout(output.try_clone()?);
        cmd.stderr(output);
        // The terminal is in raw mode and sends no signal for Ctrl-C. In a
        // group of its own, the command can be stopped together with
        // whatever it started.
        #[cfg(unix)]
        std::os::unix::process::CommandExt::process_group(&mut cmd, 0);

        let mut child = cmd.spawn()?;
        interrupt.command_group.store(child.id(), Ordering::SeqCst);
        let status = wait_or_stop(&mut child, quit);
        interrupt.command_group.store(0, Ordering::SeqCst);
        Ok(status?.map_or(Evaluation::Cancelled, Evaluation::from))
    }
}

// -------------------------------------------------------------------------------------------------

/// What has to happen when a signal ends the process in the middle of a
/// hunt, where nothing after the search gets to run.
pub(crate) struct Interrupt {
    /// Cleared once the hunt has cleaned up after itself.
    armed: AtomicBool,
    /// Whether the terminal is in the TUI's hands.
    tui: AtomicBool,
    /// Process group of the command while one runs in a group of its own;
    /// otherwise 0.
    command_group: AtomicU32,
    /// The command line that puts the working copy back.
    go_back: String,
}

impl Interrupt {
    pub fn new(go_back: String) -> Self {
        Self {
            armed: AtomicBool::new(true),
            tui: AtomicBool::new(false),
            command_group: AtomicU32::new(0),
            go_back,
        }
    }

    pub fn set_tui(&self, active: bool) {
        self.tui.store(active, Ordering::SeqCst);
    }

    /// The hunt got to the end by itself; a signal now has nothing to do.
    pub fn disarm(&self) {
        self.armed.store(false, Ordering::SeqCst);
    }

    /// Runs in the signal handler, and again when its guard is dropped.
    pub fn fire(&self) {
        if !self.armed.load(Ordering::SeqCst) {
            return;
        }
        signal_group(self.command_group.load(Ordering::SeqCst), Signal::Terminate);
        if self.tui.load(Ordering::SeqCst) {
            let _ = tui::leave();
        }
        // Moving the working copy is more than a signal handler can do.
        eprintln!(
            "Search interrupted. The working copy is at a revision under test. To go back, \
             run:\n  {}",
            self.go_back
        );
    }
}

enum Signal {
    Terminate,
    Kill,
}

/// Signals every process in `group`, the ID of a command started in a
/// process group of its own; 0 means there is none.
fn signal_group(group: u32, signal: Signal) {
    #[cfg(unix)]
    if let Ok(group @ 1..) = libc::pid_t::try_from(group) {
        let signal = match signal {
            Signal::Terminate => libc::SIGTERM,
            Signal::Kill => libc::SIGKILL,
        };
        // SAFETY: killpg() only takes integers. The group is that of a child
        // this process has not waited for yet, so the ID still names it.
        unsafe { libc::killpg(group, signal) };
    }
    #[cfg(not(unix))]
    let _ = (group, signal);
}

/// Waits for the command, asking `quit` in between whether to go on. If
/// not, stops the command and what it started, and returns `None`.
fn wait_or_stop(
    child: &mut Child,
    quit: &mut dyn FnMut(Duration) -> bool,
) -> io::Result<Option<ExitStatus>> {
    const LOOK: Duration = Duration::from_millis(50);

    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(Some(status));
        }
        if quit(LOOK) {
            break;
        }
    }

    // Ask first: a test may have a server or a container to take down.
    // Once the child has been collected its ID can go to another process,
    // so the group is not signalled again after that. Anything in it that
    // outlives the child by ignoring the request is left running.
    signal_group(child.id(), Signal::Terminate);
    #[cfg(unix)]
    {
        const GRACE: Duration = Duration::from_secs(3);
        let asked = std::time::Instant::now();
        while asked.elapsed() < GRACE {
            if child.try_wait()?.is_some() {
                return Ok(None);
            }
            std::thread::sleep(LOOK);
        }
        signal_group(child.id(), Signal::Kill);
    }
    #[cfg(not(unix))]
    child.kill()?;
    child.wait()?;
    Ok(None)
}
