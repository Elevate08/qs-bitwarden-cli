//! The exchange with the vault helper's secret socket
//! (vault/src/secret_socket.rs): one request, the user's answer on the
//! panel's card, then the values, hex-encoded so they arrive with no JSON
//! escapes and are decoded straight into buffers that wipe themselves.

use crate::reference::Reference;
use crate::{grow, make_undumpable, PROTOCOL};
use serde::Deserialize;
use std::io::{Read, Write};
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;
use zeroize::Zeroizing;

pub const RUNTIME_NAME: &str = "qs-bitwarden-cli";
pub const SOCKET_NAME: &str = "secret-inject.sock";
/// Longer than the helper waits for an answer (120 s).
const ANSWER_TIMEOUT: Duration = Duration::from_secs(150);
const IO_TIMEOUT: Duration = Duration::from_secs(10);
/// The largest reply read: 32 values as hex.
const MAX_REPLY: usize = 16 * 1024 * 1024;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    Run,
    Read,
    Inject,
}

impl Mode {
    fn name(self) -> &'static str {
        match self {
            Self::Run => "run",
            Self::Read => "read",
            Self::Inject => "inject",
        }
    }
}

/// `$XDG_RUNTIME_DIR/qs-bitwarden-cli/secret-inject.sock`.
pub fn socket_path() -> Result<PathBuf, String> {
    let root = std::env::var_os("XDG_RUNTIME_DIR")
        .map(PathBuf::from)
        .filter(|root| root.is_absolute())
        .ok_or("XDG_RUNTIME_DIR is not set to an absolute path")?;
    Ok(root.join(RUNTIME_NAME).join(SOCKET_NAME))
}

fn uid() -> u32 {
    rustix::process::geteuid().as_raw()
}

/// The socket's directory: a real directory (not a link), ours, mode 0700.
pub fn check_directory(dir: &Path) -> Result<(), String> {
    let meta = std::fs::symlink_metadata(dir).map_err(|_| {
        format!(
            "{} does not exist: turn on secret injection in the qs-bitwarden panel and unlock the vault",
            dir.display()
        )
    })?;
    if !meta.file_type().is_dir() || meta.uid() != uid() || meta.mode() & 0o777 != 0o700 {
        return Err(format!(
            "{} is not a private directory of yours (0700); refusing to use it",
            dir.display()
        ));
    }
    Ok(())
}

/// The socket: a real socket (not a link), ours, mode 0600.
pub fn check_socket(path: &Path) -> Result<(), String> {
    let meta = std::fs::symlink_metadata(path).map_err(|_| {
        "the vault is not serving secrets: turn on secret injection in the qs-bitwarden panel and unlock the vault".to_owned()
    })?;
    if !meta.file_type().is_socket() || meta.uid() != uid() || meta.mode() & 0o777 != 0o600 {
        return Err(format!(
            "{} is not a private socket of yours (0600); refusing to use it",
            path.display()
        ));
    }
    Ok(())
}

#[derive(Deserialize)]
struct Reply<'a> {
    v: u8,
    #[serde(rename = "type")]
    kind: &'a str,
    #[serde(default)]
    reason: Option<String>,
    /// Borrowed from the reply buffer: hex has no escapes, so nothing is
    /// copied out unwiped.
    #[serde(default, borrow)]
    values: Vec<&'a str>,
}

/// Asks for `refs` (each once) and returns their values in the same order,
/// once the request is approved on the panel. `command` is the absolute path
/// of the program they are for (`Mode::Run` only); it is shown on the card.
pub fn resolve(
    mode: Mode,
    refs: &[Reference],
    command: Option<&Path>,
) -> Result<Vec<Zeroizing<Vec<u8>>>, String> {
    let path = socket_path()?;
    check_directory(path.parent().unwrap_or(&path))?;
    check_socket(&path)?;
    let stream =
        UnixStream::connect(&path).map_err(|why| format!("could not reach the vault: {why}"))?;
    let server = rustix::net::sockopt::socket_peercred(&stream)
        .map_err(|_| "could not check who serves the socket".to_owned())?;
    if server.uid.as_raw() != uid() {
        return Err("the socket is served by another user; refusing to use it".into());
    }
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_read_timeout(Some(ANSWER_TIMEOUT));

    let refs_json: Vec<serde_json::Value> = refs
        .iter()
        .map(|r| serde_json::json!({ "item": r.item, "field": r.field }))
        .collect();
    let command = command.map(|path| path.to_string_lossy().into_owned());
    let request = serde_json::json!({
        "v": PROTOCOL, "type": "resolve", "mode": mode.name(), "refs": refs_json, "command": command,
    });
    send(&stream, &request.to_string())?;
    eprintln!("qs-bitwarden-run: waiting for approval in the qs-bitwarden panel...");

    let answer = read_line(&stream)?;
    let answer = parse(&answer)?;
    if answer.kind != "approved" {
        return Err(refusal(&answer));
    }
    // From here the values may arrive: no ptrace, no /proc/<pid>/mem.
    make_undumpable()?;
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    send(&stream, &format!("{{\"v\":{PROTOCOL},\"type\":\"ready\"}}"))?;

    let line = read_line(&stream)?;
    let resolved = parse(&line)?;
    if resolved.kind != "resolved" {
        return Err(refusal(&resolved));
    }
    if resolved.values.len() != refs.len() {
        return Err("the vault answered with the wrong number of values".into());
    }
    resolved
        .values
        .iter()
        .map(|hex| decode_hex(hex).ok_or_else(|| "the vault's answer is malformed".to_owned()))
        .collect()
}

fn send(mut stream: &UnixStream, line: &str) -> Result<(), String> {
    stream
        .write_all(line.as_bytes())
        .and_then(|_| stream.write_all(b"\n"))
        .and_then(|_| stream.flush())
        .map_err(|why| format!("could not reach the vault: {why}"))
}

fn parse(line: &[u8]) -> Result<Reply<'_>, String> {
    let reply: Reply =
        serde_json::from_slice(line).map_err(|_| "the vault's answer is malformed".to_owned())?;
    if reply.v != PROTOCOL {
        return Err(
            "the vault helper speaks another protocol version; update qs-bitwarden-run".into(),
        );
    }
    Ok(reply)
}

fn refusal(reply: &Reply) -> String {
    let reason = reply
        .reason
        .as_deref()
        .unwrap_or("no reason given")
        .escape_debug()
        .to_string();
    match reply.kind {
        "denied" => format!("denied: {reason}"),
        _ => reason,
    }
}

/// One line from the helper, into a buffer that wipes itself. The helper
/// writes nothing past it before this side answers, so nothing is lost.
fn read_line(mut stream: &UnixStream) -> Result<Zeroizing<Vec<u8>>, String> {
    let mut line = Zeroizing::new(Vec::new());
    let mut chunk = Zeroizing::new([0u8; 4096]);
    loop {
        let n = match stream.read(&mut chunk[..]) {
            Ok(n) => n,
            Err(why) if why.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(why)
                if matches!(
                    why.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                return Err("no answer from the vault in time".into())
            }
            Err(why) => return Err(format!("lost the vault: {why}")),
        };
        if n == 0 {
            return Err("the vault closed the connection without an answer".into());
        }
        let newline = chunk[..n].iter().position(|b| *b == b'\n');
        grow(&mut line, &chunk[..newline.unwrap_or(n)]);
        if line.len() > MAX_REPLY {
            return Err("the vault's answer is too long".into());
        }
        if newline.is_some() {
            return Ok(line);
        }
    }
}

pub fn decode_hex(hex: &str) -> Option<Zeroizing<Vec<u8>>> {
    let bytes = hex.as_bytes();
    if bytes.len() % 2 != 0 {
        return None;
    }
    let digit = |b: u8| match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        _ => None,
    };
    let mut out = Zeroizing::new(Vec::with_capacity(bytes.len() / 2));
    for pair in bytes.chunks_exact(2) {
        out.push((digit(pair[0])? << 4) | digit(pair[1])?);
    }
    Some(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hex_decodes_exactly_and_refuses_anything_else() {
        assert_eq!(decode_hex("68756e74657232").unwrap().as_slice(), b"hunter2");
        assert_eq!(decode_hex("").unwrap().as_slice(), b"");
        for bad in ["6", "6G", "6A", "zz"] {
            assert!(decode_hex(bad).is_none(), "{bad}");
        }
    }
}
