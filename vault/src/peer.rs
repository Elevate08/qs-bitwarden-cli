//! Who is asking on the secret socket: the kernel's word for the user, and
//! `/proc` context for the rest. The same rules as the SSH agent's
//! (agent/src/peer.rs): the UID is the admission boundary; PID, start time
//! and executable path are prompt context and grant scope, not identity.

use std::path::{Path, PathBuf};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum PeerError {
    Unavailable,
    Malformed,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PeerContext {
    pub uid: u32,
    pub pid: u32,
    pub start_time_ticks: u64,
    pub executable: PathBuf,
}

impl PeerContext {
    pub fn new(
        uid: u32,
        pid: u32,
        start_time_ticks: u64,
        executable: impl AsRef<Path>,
    ) -> Option<Self> {
        let executable = executable.as_ref();
        if pid == 0 || start_time_ticks == 0 || !executable.is_absolute() {
            return None;
        }
        Some(Self {
            uid,
            pid,
            start_time_ticks,
            executable: executable.to_owned(),
        })
    }

    /// Whether `current`, a fresh capture for the same connection, is still
    /// the process admitted at accept. A client can `exec` another program
    /// after connecting, which keeps its PID and start time but changes the
    /// executable, so everything is compared and a failed capture counts as a
    /// change.
    pub fn is_unchanged(&self, current: Result<Self, PeerError>) -> bool {
        current.is_ok_and(|current| current == *self)
    }

    /// As `is_unchanged`, once the client has made itself undumpable to take
    /// the values (`PR_SET_DUMPABLE` 0): `/proc/<pid>/exe` is then closed to
    /// other processes, this one included, while `stat` still reads. The
    /// same start time and an executable that is either closed that way or
    /// still the same path is the same process. An `exec` reopens it (a new
    /// program starts dumpable), so one is still noticed.
    pub fn is_unchanged_after_hardening(&self) -> bool {
        if start_time(self.pid).ok() != Some(self.start_time_ticks) {
            return false;
        }
        match std::fs::read_link(format!("/proc/{}/exe", self.pid)) {
            Ok(executable) => executable == self.executable,
            Err(error) => error.kind() == std::io::ErrorKind::PermissionDenied,
        }
    }

    /// Context for a PID supplied by `SO_PEERCRED`.
    pub fn capture(uid: u32, pid: u32) -> Result<Self, PeerError> {
        if pid == 0 {
            return Err(PeerError::Malformed);
        }
        let start_time_ticks = start_time(pid)?;
        let executable =
            std::fs::read_link(format!("/proc/{pid}/exe")).map_err(|_| PeerError::Unavailable)?;
        Self::new(uid, pid, start_time_ticks, executable).ok_or(PeerError::Malformed)
    }
}

fn start_time(pid: u32) -> Result<u64, PeerError> {
    let stat =
        std::fs::read_to_string(format!("/proc/{pid}/stat")).map_err(|_| PeerError::Unavailable)?;
    let close = stat.rfind(')').ok_or(PeerError::Malformed)?;
    // The remainder begins at field 3; starttime is field 22.
    stat[close + 1..]
        .split_whitespace()
        .nth(19)
        .ok_or(PeerError::Malformed)?
        .parse()
        .map_err(|_| PeerError::Malformed)
}

/// Characters that would hide or reorder what the card shows: controls,
/// zero-width marks and bidirectional overrides.
fn is_invisible(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}'
        )
}

/// `text` with every invisible character written out as `\uXXXX`, so a path
/// or a name cannot pass for another on the approval card.
pub fn visible_text(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if is_invisible(c) {
            out.push_str(&format!("\\u{:04x}", c as u32));
        } else {
            out.push(c);
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;
    use std::process::{Command, Stdio};
    use std::time::{Duration, Instant};

    fn peer(pid: u32, start: u64, exe: &str) -> PeerContext {
        PeerContext::new(1000, pid, start, exe).unwrap()
    }

    #[test]
    fn unchanged_requires_every_field_to_match_and_fails_closed() {
        let admitted = peer(42, 100, "/usr/bin/qs-bitwarden-run");
        assert!(admitted.is_unchanged(Ok(peer(42, 100, "/usr/bin/qs-bitwarden-run"))));
        assert!(!admitted.is_unchanged(Ok(peer(42, 100, "/tmp/other"))));
        assert!(!admitted.is_unchanged(Ok(peer(42, 101, "/usr/bin/qs-bitwarden-run"))));
        assert!(!admitted.is_unchanged(Err(PeerError::Unavailable)));
    }

    #[test]
    fn invisible_characters_are_written_out() {
        assert_eq!(
            visible_text("/tmp/\u{202e}nur\u{0007}"),
            "/tmp/\\u202enur\\u0007"
        );
        assert_eq!(visible_text("/usr/bin/psql"), "/usr/bin/psql");
    }

    #[test]
    fn a_process_that_turns_undumpable_is_still_itself_and_an_exec_is_noticed() {
        let uid = rustix::process::getuid().as_raw();
        let mut child = Command::new("/bin/sh")
            .args(["-c", "read line; exec sleep 30"])
            .stdin(Stdio::piped())
            .spawn()
            .unwrap();
        let pid = child.id();
        let shell = std::fs::canonicalize("/bin/sh").unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        let before = loop {
            if let Ok(now) = PeerContext::capture(uid, pid) {
                if now.executable == shell {
                    break now;
                }
            }
            assert!(Instant::now() < deadline, "child never became the shell");
            std::thread::sleep(Duration::from_millis(10));
        };
        assert!(before.is_unchanged_after_hardening());
        child.stdin.as_mut().unwrap().write_all(b"go\n").unwrap();
        let deadline = Instant::now() + Duration::from_secs(10);
        while PeerContext::capture(uid, pid).is_ok_and(|now| now.executable == shell) {
            assert!(Instant::now() < deadline, "child never exec'd");
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(!before.is_unchanged_after_hardening());
        child.kill().unwrap();
        child.wait().unwrap();
        assert!(!before.is_unchanged_after_hardening());
    }
}
