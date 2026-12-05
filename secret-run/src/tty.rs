//! Reading a PIN or master password for `unlock` and `approve`: typed at
//! /dev/tty with echo off, or (a PIN only) piped on stdin. Either way it goes
//! straight into a buffer that wipes itself.

use crate::client::MAX_SECRET;
use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::os::fd::{AsRawFd, RawFd};
use std::os::unix::fs::OpenOptionsExt;
use zeroize::Zeroizing;

const CANCELLED: &str = "cancelled";

/// Asks on /dev/tty (not stdin or stderr, which may be piped) with `label`
/// as the prompt, echo off. Ctrl-C cancels.
pub fn prompt(label: &str) -> Result<Zeroizing<Vec<u8>>, String> {
    let tty = OpenOptions::new()
        .read(true)
        .write(true)
        .custom_flags(libc::O_NOCTTY)
        .open("/dev/tty")
        .map_err(|_| "no terminal to ask on: run this in your own terminal".to_owned())?;
    let typed = {
        let _quiet = Quiet::new(tty.as_raw_fd())?;
        (&tty)
            .write_all(label.as_bytes())
            .map_err(|why| format!("could not write to the terminal: {why}"))?;
        read_typed(&tty)
    };
    let _ = (&tty).write_all(b"\n");
    typed
}

/// The terminal with echo, signals and line editing off while it is held,
/// put back as it was when dropped. Without ISIG, Ctrl-C arrives as 0x03
/// (so no handler is needed, and the terminal is never left without echo);
/// without ICANON it arrives at once, not after Enter. SIGTERM, SIGHUP and
/// SIGQUIT are held back while it is held, so one sent from outside lands
/// only after the terminal is put back.
struct Quiet {
    fd: RawFd,
    saved: libc::termios,
    mask: libc::sigset_t,
}

impl Quiet {
    fn new(fd: RawFd) -> Result<Self, String> {
        let mut saved = std::mem::MaybeUninit::<libc::termios>::uninit();
        // SAFETY: tcgetattr fills the termios it is given, or fails.
        if unsafe { libc::tcgetattr(fd, saved.as_mut_ptr()) } != 0 {
            return Err("could not turn the terminal's echo off".into());
        }
        // SAFETY: tcgetattr succeeded, so it is filled.
        let saved = unsafe { saved.assume_init() };
        let mask = block_fatal_signals();
        let mut quiet = saved;
        quiet.c_lflag &= !(libc::ECHO | libc::ISIG | libc::ICANON | libc::IEXTEN);
        quiet.c_cc[libc::VMIN] = 1;
        quiet.c_cc[libc::VTIME] = 0;
        // TCSAFLUSH: anything typed ahead (with echo on) is dropped.
        // SAFETY: a valid termios for an open terminal.
        if unsafe { libc::tcsetattr(fd, libc::TCSAFLUSH, &quiet) } != 0 {
            restore_signals(&mask);
            return Err("could not turn the terminal's echo off".into());
        }
        Ok(Self { fd, saved, mask })
    }
}

impl Drop for Quiet {
    fn drop(&mut self) {
        // SAFETY: the termios read in `new`, for the same open terminal.
        unsafe { libc::tcsetattr(self.fd, libc::TCSANOW, &self.saved) };
        restore_signals(&self.mask);
    }
}

/// Blocks SIGTERM, SIGHUP and SIGQUIT; returns the mask to put back.
fn block_fatal_signals() -> libc::sigset_t {
    // SAFETY: sigset_t is plain data; sigemptyset/sigaddset initialise it and
    // sigprocmask only reads `set` and writes `old`.
    unsafe {
        let mut set = std::mem::zeroed::<libc::sigset_t>();
        let mut old = std::mem::zeroed::<libc::sigset_t>();
        libc::sigemptyset(&mut set);
        for signal in [libc::SIGTERM, libc::SIGHUP, libc::SIGQUIT] {
            libc::sigaddset(&mut set, signal);
        }
        libc::sigprocmask(libc::SIG_BLOCK, &set, &mut old);
        old
    }
}

fn restore_signals(mask: &libc::sigset_t) {
    // SAFETY: a mask returned by sigprocmask.
    unsafe { libc::sigprocmask(libc::SIG_SETMASK, mask, std::ptr::null_mut()) };
}

/// Bytes up to Enter, with backspace and Ctrl-U handled here (line editing
/// is off). Ctrl-C, or Ctrl-D on an empty line, cancels.
fn read_typed(mut from: &File) -> Result<Zeroizing<Vec<u8>>, String> {
    let mut typed = Zeroizing::new(Vec::with_capacity(MAX_SECRET));
    let mut byte = Zeroizing::new([0u8; 1]);
    loop {
        match from.read(&mut byte[..]) {
            Ok(0) => return Err(CANCELLED.into()),
            Ok(_) => {}
            Err(why) if why.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(why) => return Err(format!("could not read the terminal: {why}")),
        }
        match byte[0] {
            0x03 => return Err(CANCELLED.into()),
            0x04 if typed.is_empty() => return Err(CANCELLED.into()),
            b'\r' | b'\n' | 0x04 => return Ok(typed),
            0x7f | 0x08 => {
                if let Some(last) = typed.last_mut() {
                    *last = 0;
                }
                typed.pop();
            }
            0x15 => {
                typed.iter_mut().for_each(|b| *b = 0);
                typed.clear();
            }
            other => {
                if typed.len() == MAX_SECRET {
                    return Err(format!("longer than {MAX_SECRET} bytes"));
                }
                typed.push(other);
            }
        }
    }
}

/// A PIN piped on stdin (fd 0 read directly, not through std's unwiped
/// buffer): at most `MAX_SECRET` bytes, one trailing newline dropped.
pub fn read_piped(mut from: impl Read) -> Result<Zeroizing<Vec<u8>>, String> {
    // Room for the longest PIN, its newline, and one byte more to tell a
    // longer one.
    let mut buffer = Zeroizing::new([0u8; MAX_SECRET + 2]);
    let mut len = 0;
    while len < buffer.len() {
        match from.read(&mut buffer[len..]) {
            Ok(0) => break,
            Ok(n) => len += n,
            Err(why) if why.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(why) => return Err(format!("could not read stdin: {why}")),
        }
    }
    let end = if buffer[..len].ends_with(b"\n") {
        len - 1
    } else {
        len
    };
    if end > MAX_SECRET {
        return Err(format!("stdin holds more than {MAX_SECRET} bytes"));
    }
    if end == 0 {
        return Err("stdin is empty".into());
    }
    let mut secret = Zeroizing::new(Vec::with_capacity(end));
    secret.extend_from_slice(&buffer[..end]);
    Ok(secret)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn stdin_secret_strips_one_newline_and_refuses_oversize() {
        assert_eq!(read_piped(&b"1234\n"[..]).unwrap().as_slice(), b"1234");
        assert_eq!(read_piped(&b"1234\n\n"[..]).unwrap().as_slice(), b"1234\n");
        assert_eq!(read_piped(&b"1234"[..]).unwrap().as_slice(), b"1234");
        let longest = [b'7'; MAX_SECRET];
        assert_eq!(
            read_piped(&[&longest[..], b"\n"].concat()[..])
                .unwrap()
                .len(),
            MAX_SECRET
        );
        assert!(read_piped(&[&longest[..], b"7"].concat()[..]).is_err());
        assert!(read_piped(&[b'7'; MAX_SECRET + 5][..]).is_err());
        assert!(read_piped(&b"\n"[..]).is_err());
    }
}
