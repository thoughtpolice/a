// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Starting a command without copying this process.
//!
//! `fork(2)` copies the page tables of the whole process, which takes tens
//! of milliseconds in one using several gigabytes, and forks of one process
//! take turns. The standard library avoids it with `posix_spawn(3)`, but
//! that can neither join a cgroup nor enter an [`EmptyRoot`] on the way.
//! So this does what `posix_spawn` does itself: the child borrows this
//! process's memory (`CLONE_VM`), on a stack of its own, and the thread that
//! started it stops until the child execs or exits (`CLONE_VFORK`).
//!
//! What the child does until then is done to this process's memory. It
//! makes system calls and nothing else: it neither allocates nor takes a
//! lock, and runs none of this process's signal handlers. Its descriptors,
//! working directory, signal dispositions and namespaces are its own.

use std::ffi::{CString, c_char, c_int, c_void};
use std::fs::File;
use std::io;
use std::os::fd::{AsRawFd as _, FromRawFd as _, OwnedFd};
use std::os::unix::ffi::OsStrExt as _;
use std::os::unix::process::ExitStatusExt as _;
use std::path::Path;
use std::process::ExitStatus;
use std::ptr::{null, null_mut};
use std::sync::atomic::{AtomicI32, Ordering};

use tokio::io::Interest;
use tokio::io::unix::AsyncFd;

use crate::cgroup;
use crate::empty_root::EmptyRoot;

/// Where programs are looked for when the environment has no `PATH`, as
/// `execvp(3)` has it.
const DEFAULT_PATH: &str = "/bin:/usr/bin";

/// The child's stack, less a guard page. Its calls are shallow.
const STACK: usize = 256 * 1024;

/// A command, ready to start.
pub(crate) struct Prepared {
    /// Where the program may be, in the order to try.
    programs: Vec<CString>,
    arguments: Vec<CString>,
    environment: Vec<CString>,
    working_directory: CString,
    stdin: File,
    stdout: File,
    stderr: File,
    /// The `cgroup.procs` of the cgroup to join.
    cgroup: Option<OwnedFd>,
    empty_root: Option<EmptyRoot>,
}

fn cstring(bytes: &[u8]) -> io::Result<CString> {
    CString::new(bytes).map_err(|e| io::Error::new(io::ErrorKind::InvalidInput, e))
}

impl Prepared {
    /// Prepare to run `program`: a path if it has a `/`, and otherwise a name
    /// to look up in the `PATH` of `environment`.
    pub(crate) fn new(
        program: &Path,
        arguments: &[String],
        environment: &[(String, String)],
        working_directory: &Path,
        [stdout, stderr]: [File; 2],
        cgroup: Option<OwnedFd>,
        empty_root: Option<EmptyRoot>,
    ) -> io::Result<Self> {
        let name = program.as_os_str().as_bytes();
        let programs = if name.contains(&b'/') {
            vec![cstring(name)?]
        } else if name.is_empty() {
            return Err(io::ErrorKind::NotFound.into());
        } else {
            // Were a name given twice, getenv(3) would find the first.
            let path = environment
                .iter()
                .find(|(name, _)| name == "PATH")
                .map_or(DEFAULT_PATH, |(_, path)| path);
            path.split(':')
                // An empty entry is the working directory.
                .map(|dir| cstring(Path::new(dir).join(program).as_os_str().as_bytes()))
                .collect::<io::Result<_>>()?
        };
        let argv0 = std::iter::once(cstring(name));
        let arguments = argv0
            .chain(arguments.iter().map(|a| cstring(a.as_bytes())))
            .collect::<io::Result<_>>()?;
        let environment = environment
            .iter()
            .map(|(name, value)| cstring(format!("{name}={value}").as_bytes()))
            .collect::<io::Result<_>>()?;
        Ok(Self {
            programs,
            arguments,
            environment,
            working_directory: cstring(working_directory.as_os_str().as_bytes())?,
            stdin: File::open("/dev/null")?,
            stdout,
            stderr,
            cgroup,
            empty_root,
        })
    }

    /// Start the command, in a process group of its own, and wait for it to
    /// exec. Everything that goes wrong up to then is this call's error.
    pub(crate) fn start(self) -> io::Result<Process> {
        let pointers = |strings: &[CString]| -> Vec<*const c_char> {
            let ends = std::iter::once(null());
            strings.iter().map(|s| s.as_ptr()).chain(ends).collect()
        };
        let argv = pointers(&self.arguments);
        // A script that names no interpreter is run by the shell, as
        // execvp(3) does: sh, the script, and the script's arguments.
        let mut script_argv = argv.clone();
        script_argv.insert(0, c"/bin/sh".as_ptr());
        let mut child = Child {
            command: &self,
            argv,
            script_argv,
            envp: pointers(&self.environment),
            error: AtomicI32::new(0),
        };
        let stack = Stack::new()?;

        let mut pidfd: c_int = -1;
        // SAFETY: the signal sets are initialised by the calls that fill
        // them. `child` and `stack` outlive the child's use of them, which
        // ends when it execs or exits, before clone(2) returns here
        // (CLONE_VFORK). No signal is delivered to the child while it would
        // run a handler of this process in this process's memory: all are
        // blocked until it has put the handlers away.
        let pid = unsafe {
            let mut all: libc::sigset_t = std::mem::zeroed();
            let mut old: libc::sigset_t = std::mem::zeroed();
            libc::sigfillset(&mut all);
            libc::pthread_sigmask(libc::SIG_SETMASK, &all, &mut old);
            let pid = libc::clone(
                run_child,
                stack.top(),
                libc::CLONE_VM | libc::CLONE_VFORK | libc::CLONE_PIDFD | libc::SIGCHLD,
                (&raw mut child).cast(),
                &raw mut pidfd,
            );
            let error = io::Error::last_os_error();
            libc::pthread_sigmask(libc::SIG_SETMASK, &old, null_mut());
            if pid < 0 {
                return Err(error);
            }
            pid
        };
        let process = Process {
            pid,
            // SAFETY: clone(2) made the descriptor for this process.
            pidfd: unsafe { OwnedFd::from_raw_fd(pidfd) },
            reaped: false,
        };
        match child.error.load(Ordering::Acquire) {
            0 => Ok(process),
            // Dropping the process reaps it.
            error => Err(io::Error::from_raw_os_error(error)),
        }
    }
}

/// What the child reads, all made before it starts.
struct Child<'a> {
    command: &'a Prepared,
    argv: Vec<*const c_char>,
    /// `argv` after the shell's own name; the script's path goes second.
    script_argv: Vec<*const c_char>,
    envp: Vec<*const c_char>,
    /// The `errno` that kept the child from executing the program.
    error: AtomicI32,
}

extern "C" fn run_child(child: *mut c_void) -> c_int {
    // SAFETY: `start` passes its `Child`, and is stopped meanwhile, so
    // nothing else uses it.
    let child = unsafe { &mut *child.cast::<Child<'_>>() };
    let error = child.exec().raw_os_error().unwrap_or(libc::EINVAL);
    child.error.store(error, Ordering::Release);
    // SAFETY: _exit(2) ends the child alone, and runs nothing of this
    // process's.
    unsafe { libc::_exit(127) }
}

impl Child<'_> {
    /// Execute the program; returns only if that fails.
    fn exec(&mut self) -> io::Error {
        if let Err(e) = self.set_up() {
            return e;
        }
        let mut denied = false;
        for program in &self.command.programs {
            // SAFETY: the program is a string and the arrays end in null,
            // as do their strings.
            let mut error = unsafe {
                libc::execve(program.as_ptr(), self.argv.as_ptr(), self.envp.as_ptr());
                errno()
            };
            if error == libc::ENOEXEC {
                self.script_argv[1] = program.as_ptr();
                // SAFETY: as above.
                error = unsafe {
                    let sh = c"/bin/sh".as_ptr();
                    libc::execve(sh, self.script_argv.as_ptr(), self.envp.as_ptr());
                    errno()
                };
            }
            match error {
                // Another directory may have one that can be run.
                libc::EACCES => denied = true,
                libc::ENOENT | libc::ENOTDIR | libc::ESTALE | libc::ENODEV | libc::ETIMEDOUT => {}
                error => return io::Error::from_raw_os_error(error),
            }
        }
        io::Error::from_raw_os_error(if denied { libc::EACCES } else { libc::ENOENT })
    }

    fn set_up(&self) -> io::Result<()> {
        let command = self.command;
        // SAFETY: system calls on descriptors and strings that the command
        // holds. The dispositions and mask they change are the child's.
        unsafe {
            // The copies have no close-on-exec flag. The standard library
            // sees that the originals are not among the first three.
            for (fd, to) in [
                (&command.stdin, 0),
                (&command.stdout, 1),
                (&command.stderr, 2),
            ] {
                check(libc::dup2(fd.as_raw_fd(), to))?;
            }
            check(libc::chdir(command.working_directory.as_ptr()))?;
            check(libc::setpgid(0, 0))?;
            if let Some(cgroup) = &command.cgroup {
                cgroup::join(cgroup.as_raw_fd())?;
            }

            // Handlers go, and so does Rust's ignoring of SIGPIPE; what
            // else this process ignores its commands do too.
            for signal in 1..=libc::SIGRTMAX() {
                let mut action: libc::sigaction = std::mem::zeroed();
                // libc keeps a few signals to itself, and refuses.
                if libc::sigaction(signal, null(), &mut action) != 0 {
                    continue;
                }
                let handled = ![libc::SIG_DFL, libc::SIG_IGN].contains(&action.sa_sigaction);
                if handled || signal == libc::SIGPIPE {
                    let mut default: libc::sigaction = std::mem::zeroed();
                    default.sa_sigaction = libc::SIG_DFL;
                    libc::sigaction(signal, &default, null_mut());
                }
            }
            let mut none: libc::sigset_t = std::mem::zeroed();
            libc::sigemptyset(&mut none);
            check(libc::sigprocmask(libc::SIG_SETMASK, &none, null_mut()))?;
        }
        // After joining the cgroup, which takes this process's view of
        // /sys/fs/cgroup.
        match &command.empty_root {
            Some(root) => root.enter(),
            None => Ok(()),
        }
    }
}

fn check(result: c_int) -> io::Result<()> {
    if result < 0 {
        Err(io::Error::last_os_error())
    } else {
        Ok(())
    }
}

fn errno() -> c_int {
    io::Error::last_os_error().raw_os_error().unwrap_or(0)
}

/// A stack for the child, with a page below it that nothing may touch.
struct Stack {
    base: *mut c_void,
    size: usize,
}

impl Stack {
    fn new() -> io::Result<Self> {
        // SAFETY: a new mapping, and the protection of its own first page.
        unsafe {
            let guard = libc::sysconf(libc::_SC_PAGESIZE) as usize;
            let size = guard + STACK;
            let base = libc::mmap(
                null_mut(),
                size,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANONYMOUS | libc::MAP_STACK,
                -1,
                0,
            );
            if base == libc::MAP_FAILED {
                return Err(io::Error::last_os_error());
            }
            let stack = Self { base, size };
            check(libc::mprotect(base, guard, libc::PROT_NONE))?;
            Ok(stack)
        }
    }

    /// Its highest address, from which it grows down.
    fn top(&self) -> *mut c_void {
        self.base.wrapping_byte_add(self.size)
    }
}

impl Drop for Stack {
    fn drop(&mut self) {
        // SAFETY: the mapping is this value's, and its user is gone.
        unsafe { libc::munmap(self.base, self.size) };
    }
}

/// A command that started. Dropped, it is killed with its process group,
/// and reaped.
pub(crate) struct Process {
    pid: libc::pid_t,
    pidfd: OwnedFd,
    reaped: bool,
}

impl Process {
    /// Kill the command's process group. Until the command is reaped its
    /// ID, and so the group's, cannot be reused.
    fn kill_group(&self) {
        // SAFETY: kill(2) with a negative pid signals the group; it touches
        // no memory.
        unsafe { libc::kill(-self.pid, libc::SIGKILL) };
    }

    /// How the command ended, if it has. It stays a zombie with
    /// `WNOWAIT` in `flags`, and is reaped without.
    fn wait(&self, flags: c_int) -> io::Result<Option<ExitStatus>> {
        // SAFETY: waitid(2) fills the zeroed structure it is given, whose
        // fields for a child are then read.
        unsafe {
            let mut info: libc::siginfo_t = std::mem::zeroed();
            let pidfd = self.pidfd.as_raw_fd() as libc::id_t;
            check(libc::waitid(
                libc::P_PIDFD,
                pidfd,
                &mut info,
                libc::WEXITED | flags,
            ))?;
            if info.si_pid() == 0 {
                return Ok(None);
            }
            // As wait(2) encodes them.
            let status = info.si_status();
            Ok(Some(ExitStatus::from_raw(match info.si_code {
                libc::CLD_EXITED => (status & 0xff) << 8,
                libc::CLD_DUMPED => status | 0x80,
                _ => status,
            })))
        }
    }
}

impl Drop for Process {
    fn drop(&mut self) {
        if self.reaped {
            return;
        }
        self.kill_group();
        if !matches!(self.wait(libc::WNOHANG), Ok(None)) {
            return;
        }
        // Dying takes a moment, or longer if it is stuck in the kernel.
        let pid = self.pid;
        let reaper = std::thread::Builder::new().name("reaper".to_string());
        let _ = reaper.spawn(move || {
            // SAFETY: the child is not reaped, so the ID is still its own.
            unsafe { libc::waitpid(pid, null_mut(), 0) };
        });
    }
}

impl std::os::fd::AsRawFd for Process {
    fn as_raw_fd(&self) -> std::os::fd::RawFd {
        self.pidfd.as_raw_fd()
    }
}

/// A [`Process`] to wait for in a task.
pub(crate) struct Running(AsyncFd<Process>);

impl Running {
    pub(crate) fn new(process: Process) -> io::Result<Self> {
        // The descriptor is readable once the process has exited.
        // SAFETY: the process owns its descriptor, always the same one, and
        // is not moved out of the `AsyncFd`.
        let running = unsafe { AsyncFd::register_with_interest(process, Interest::READABLE) }?;
        Ok(Self(running))
    }

    pub(crate) fn kill_group(&self) {
        self.0.get_ref().kill_group();
    }

    /// Wait for the command to end, leaving it to be reaped.
    pub(crate) async fn ended(&self) -> io::Result<ExitStatus> {
        loop {
            let mut ready = self.0.readable().await?;
            if let Some(status) = self.0.get_ref().wait(libc::WNOHANG | libc::WNOWAIT)? {
                return Ok(status);
            }
            ready.clear_ready();
        }
    }

    /// Reap the command, once it has ended.
    pub(crate) async fn reap(mut self) -> io::Result<()> {
        self.ended().await?;
        let process = self.0.get_mut();
        process.wait(0)?;
        process.reaped = true;
        Ok(())
    }
}
