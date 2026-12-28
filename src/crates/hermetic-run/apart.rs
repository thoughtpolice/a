// SPDX-FileCopyrightText: © 2026 Austin Seipp
// SPDX-License-Identifier: Apache-2.0

//! Writing files that commands will execute, apart from the commands
//! being started.
//!
//! A child holds a copy of every descriptor its parent's thread had, until
//! it execs. Executing a file still open for writing fails with `ETXTBSY`
//! ("text file busy"), and not only this process's exec: one in another
//! command, such as a compiler driver's of its compiler proper, fails the
//! command. So a child must not get a descriptor open for writing an
//! input.
//!
//! A child copies the descriptor table of the thread that starts it, and on
//! Linux a thread may have a table of its own. Files opened by a thread
//! that does are in no child but its own, so inputs may be written while
//! commands start, without either waiting for the other.

use std::io;

/// Run `write` on a thread with a descriptor table of its own, which no
/// command started elsewhere in this process gets a copy of.
///
/// The thread has only the standard streams open: `write` must open what it
/// uses, and must not use or return a descriptor that crosses between
/// threads, as the number means another file, or none, on the other side.
/// That goes for waking a task too, which may write to the runtime's
/// `eventfd`.
pub async fn write_apart<T: Send + 'static>(
    write: impl FnOnce() -> T + Send + 'static,
) -> io::Result<T> {
    // The thread that waits for the writing one has this process's
    // descriptors, so it can wake this task.
    let joined = tokio::task::spawn_blocking(|| {
        std::thread::Builder::new()
            .name("write-apart".to_string())
            .spawn(move || own_descriptors().map(|()| write()))?
            .join()
            .unwrap_or_else(|_| Err(io::Error::other("writing inputs panicked")))
    });
    joined.await.map_err(io::Error::other)?
}

/// Give the calling thread a descriptor table of its own, holding the
/// standard streams and nothing else.
fn own_descriptors() -> io::Result<()> {
    // Copying the whole table and then closing would keep other threads'
    // files and sockets open meanwhile; this copies only what is kept.
    //
    // SAFETY: the thread is new and owns no descriptors, and the calls of
    // other threads keep their own table.
    let closed = unsafe {
        libc::syscall(
            libc::SYS_close_range,
            3 as libc::c_uint,
            libc::c_uint::MAX,
            libc::CLOSE_RANGE_UNSHARE,
        )
    };
    if closed == 0 {
        Ok(())
    } else {
        Err(io::Error::last_os_error())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::fd::AsRawFd as _;

    #[tokio::test]
    async fn the_thread_has_a_table_of_its_own() {
        let dir = tempfile::tempdir().unwrap();
        let ours = std::fs::File::create(dir.path().join("ours")).unwrap();
        let fd = ours.as_raw_fd();
        // SAFETY: F_GETFD only asks about the descriptor.
        let open = move || unsafe { libc::fcntl(fd, libc::F_GETFD) } >= 0;
        assert!(!write_apart(open).await.unwrap());
        assert!(open(), "it is still open here");
    }

    #[tokio::test]
    async fn a_panic_is_an_error() {
        let result = write_apart(|| panic!("on purpose")).await;
        assert!(result.is_err());
    }
}
