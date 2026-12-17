//! A request to stop the process quits the way the Quit menu item does. Such requests are
//! SIGTERM (sent at logout and shutdown), SIGHUP (the terminal closed) and Ctrl+C. The open
//! windows are remembered, and the next start doesn't report an unclean exit. A second
//! signal of the same kind stops the process at once, in case quitting hangs.
//!
//! A signal handler may do almost nothing, so it writes one byte to a pipe. A thread reading
//! the pipe asks the app to exit. Handlers, unlike a blocked signal mask, are not inherited by
//! child processes (WebKit's), which keep the default behaviour.

use std::fs::File;
use std::io::Read;
use std::os::fd::{FromRawFd, RawFd};
use std::sync::atomic::{AtomicI32, Ordering};

use tauri::{AppHandle, Runtime};

static WRITE_END: AtomicI32 = AtomicI32::new(-1);

extern "C" fn on_signal(_: libc::c_int) {
    let fd = WRITE_END.load(Ordering::Relaxed);
    if fd >= 0 {
        let byte = 1u8;
        // SAFETY: write(2) is async-signal-safe, and the pipe stays open for the process's life.
        unsafe { libc::write(fd, (&raw const byte).cast(), 1) };
    }
}

pub fn quit_on_signals<R: Runtime>(app: &AppHandle<R>) {
    let mut fds: [RawFd; 2] = [-1; 2];
    // SAFETY: fds has room for the two descriptors pipe(2) writes.
    if unsafe { libc::pipe(fds.as_mut_ptr()) } != 0 {
        eprintln!("monterrey: can't watch for quit signals: {}", std::io::Error::last_os_error());
        return;
    }
    for fd in fds {
        // SAFETY: fd is one of the descriptors just opened. Children don't need them.
        unsafe { libc::fcntl(fd, libc::F_SETFD, libc::FD_CLOEXEC) };
    }
    WRITE_END.store(fds[1], Ordering::Relaxed);
    // SAFETY: the read end is ours alone from here.
    let mut reader = unsafe { File::from_raw_fd(fds[0]) };

    for signal in [libc::SIGTERM, libc::SIGHUP, libc::SIGINT] {
        // SAFETY: a zeroed sigaction is valid, and on_signal only does async-signal-safe work.
        unsafe {
            let mut action: libc::sigaction = std::mem::zeroed();
            action.sa_sigaction = on_signal as *const () as libc::sighandler_t;
            action.sa_flags = libc::SA_RESETHAND | libc::SA_RESTART;
            libc::sigemptyset(&raw mut action.sa_mask);
            libc::sigaction(signal, &raw const action, std::ptr::null_mut());
        }
    }

    let app = app.clone();
    let watcher = std::thread::Builder::new().name("quit-signal".into()).spawn(move || {
        let mut byte = [0u8; 1];
        if reader.read_exact(&mut byte).is_ok() {
            app.exit(0);
        }
    });
    if let Err(error) = watcher {
        eprintln!("monterrey: can't watch for quit signals: {error}");
    }
}
