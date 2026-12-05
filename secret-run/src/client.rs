//! The exchange with the vault helper's secret socket
//! (vault/src/secret_socket.rs): one request, the user's answer on the
//! panel's card, then the values, hex-encoded so they arrive with no JSON
//! escapes and are decoded straight into buffers that wipe themselves.

use crate::reference::Reference;
use crate::{grow, make_undumpable, NAME, PROTOCOL};
use serde::Deserialize;
use std::io::{Read, Write};
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

pub const RUNTIME_NAME: &str = "qs-bitwarden-cli";
pub const SOCKET_NAME: &str = "secret-inject.sock";
/// Longer than the helper waits for an answer (120 s, unlock and card
/// together): the whole wait, however many `waiting` lines come first.
const ANSWER_TIMEOUT: Duration = Duration::from_secs(150);
const IO_TIMEOUT: Duration = Duration::from_secs(10);
/// The largest reply read: 32 values as hex.
const MAX_REPLY: usize = 16 * 1024 * 1024;
const WAITING_FOR_APPROVAL: &str =
    "qs-bitwarden-run: waiting for approval in the qs-bitwarden panel";
const WAITING_FOR_UNLOCK: &str = "qs-bitwarden-run: the vault is locked: waiting for it to be unlocked in the qs-bitwarden panel (up to 2 min)";
/// The largest PIN or master password sent, as the helper accepts it.
pub const MAX_SECRET: usize = 1024;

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
            "{} does not exist: turn on secret injection in the qs-bitwarden panel and sign in",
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
        "the vault is not serving secrets: turn on secret injection in the qs-bitwarden panel and sign in".to_owned()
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
    /// What a `waiting` line waits for: "unlock" or "approval".
    #[serde(default, rename = "for")]
    waiting_for: Option<String>,
    /// The held request's id, for `approve <id>`.
    #[serde(default)]
    id: Option<u64>,
    /// `false` while the screen is locked: the panel cannot answer.
    #[serde(default)]
    desktop: Option<bool>,
    /// Whether `approve` from a terminal can answer.
    #[serde(default)]
    terminal: Option<bool>,
    /// After wrong PINs or passwords: how long until the next try.
    #[serde(default, rename = "retryInSec")]
    retry_in_sec: Option<u64>,
    /// Borrowed from the reply buffer: hex has no escapes, so nothing is
    /// copied out unwiped.
    #[serde(default, borrow)]
    values: Vec<&'a str>,
}

/// The helper's socket, checked: ours, served by us.
fn connect() -> Result<UnixStream, String> {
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
    Ok(stream)
}

/// Asks for `refs` (each once) and returns their values in the same order,
/// once the request is approved on the panel. `command` is the absolute path
/// of the program they are for (`Mode::Run` only); it is shown on the card.
pub fn resolve(
    mode: Mode,
    refs: &[Reference],
    command: Option<&Path>,
) -> Result<Vec<Zeroizing<Vec<u8>>>, String> {
    let stream = connect()?;
    let refs_json: Vec<serde_json::Value> = refs
        .iter()
        .map(|r| serde_json::json!({ "item": r.item, "field": r.field }))
        .collect();
    let command = command.map(|path| path.to_string_lossy().into_owned());
    let request = serde_json::json!({
        "v": PROTOCOL, "type": "resolve", "mode": mode.name(), "refs": refs_json, "command": command,
    });
    send(&stream, request.to_string().as_bytes())?;
    // An unlocked vault goes straight to the card and says nothing first.
    eprintln!("{WAITING_FOR_APPROVAL}");
    let mut said = WAITING_FOR_APPROVAL.to_owned();
    let answer = await_decision(&stream, |message| {
        if message != said {
            eprintln!("{message}");
            said = message;
        }
    })?;
    let answer = parse(&answer)?;
    if answer.kind != "approved" {
        return Err(refusal(&answer));
    }
    // From here the values may arrive: no ptrace, no /proc/<pid>/mem.
    make_undumpable()?;
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    send(
        &stream,
        format!("{{\"v\":{PROTOCOL},\"type\":\"ready\"}}").as_bytes(),
    )?;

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

/// The message for a `waiting` line; `None` for one this version does not
/// know, which is passed over. With the terminal path on, it names the
/// `approve` that answers it; with the screen locked, only that can.
fn waiting_message(reply: &Reply) -> Option<String> {
    let panel = match reply.waiting_for.as_deref()? {
        "unlock" => WAITING_FOR_UNLOCK,
        "approval" => WAITING_FOR_APPROVAL,
        _ => return None,
    };
    let (Some(true), Some(id)) = (reply.terminal, reply.id) else {
        return Some(panel.to_owned());
    };
    let approve = format!("have the user run `{NAME} approve {id}` in their own terminal");
    Some(if reply.desktop == Some(false) {
        format!(
            "{NAME}: the desktop cannot answer (screen locked): unlock the vault from a terminal \
             (`{NAME} unlock`, or `{NAME} unlock --stdin` with a relayed PIN) or {approve}"
        )
    } else {
        format!("{panel} or {approve}")
    })
}

/// The decision line (`approved`, `denied`, `error`), after any `waiting`
/// lines, each handed to `say` as its message. The whole wait shares one
/// deadline, so `waiting` lines cannot stretch it.
fn await_decision(
    stream: &UnixStream,
    mut say: impl FnMut(String),
) -> Result<Zeroizing<Vec<u8>>, String> {
    let deadline = Instant::now() + ANSWER_TIMEOUT;
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err("no answer from the vault in time".into());
        }
        let _ = stream.set_read_timeout(Some(left));
        let line = read_line(stream)?;
        let waiting = {
            let reply = parse(&line)?;
            (reply.kind == "waiting").then(|| waiting_message(&reply))
        };
        match waiting {
            None => return Ok(line),
            Some(Some(message)) => say(message),
            Some(None) => {}
        }
    }
}

/// How a PIN or master password typed for `unlock` or `approve` is meant.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Method {
    Pin,
    Password,
}

impl Method {
    pub fn name(self) -> &'static str {
        match self {
            Self::Pin => "pin",
            Self::Password => "password",
        }
    }
}

/// The helper's answer to `pending`: the vault's state, whether the terminal
/// path is on, and the requests it holds.
#[derive(Deserialize, Debug, Default)]
#[serde(rename_all = "camelCase")]
pub struct Pending {
    #[serde(default)]
    pub vault: String,
    #[serde(default)]
    pub terminal: bool,
    #[serde(default)]
    pub methods: Vec<String>,
    #[serde(default)]
    pub retry_in_sec: u64,
    #[serde(default)]
    pub requests: Vec<PendingRequest>,
}

#[derive(Deserialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct PendingRequest {
    pub id: u64,
    #[serde(default)]
    pub mode: String,
    #[serde(default)]
    pub process_path: Option<String>,
    #[serde(default)]
    pub command: Option<String>,
    #[serde(default)]
    pub items: Vec<PendingItem>,
    #[serde(default)]
    pub remaining_ms: u64,
}

#[derive(Deserialize, Debug)]
pub struct PendingItem {
    #[serde(default)]
    pub item: String,
    #[serde(default)]
    pub field: String,
    /// Why a terminal cannot approve it: a name several items share, which
    /// only a pick on the panel's card can answer.
    #[serde(default)]
    pub problem: String,
}

impl Pending {
    pub fn offers(&self, method: Method) -> bool {
        self.methods.iter().any(|m| m == method.name())
    }
}

/// A connection that has asked `pending`; the helper takes one follow-up on
/// it, `unlock` or `authorize`.
pub struct Session {
    stream: UnixStream,
}

/// Connects and asks `pending`. The helper looks at this process here, so
/// it is made undumpable only after this returns.
pub fn pending() -> Result<(Session, Pending), String> {
    let stream = connect()?;
    let pending = ask_pending(&stream)?;
    Ok((Session { stream }, pending))
}

fn ask_pending(stream: &UnixStream) -> Result<Pending, String> {
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    send(
        stream,
        format!("{{\"v\":{PROTOCOL},\"type\":\"pending\"}}").as_bytes(),
    )?;
    let line = read_line(stream)?;
    let reply = parse(&line)?;
    if reply.kind != "pending" {
        return Err(refusal(&reply));
    }
    serde_json::from_slice(&line).map_err(|_| "the vault's answer is malformed".to_owned())
}

impl Session {
    /// Unlocks the vault with `secret`.
    pub fn unlock(&self, method: Method, secret: &[u8]) -> Result<(), String> {
        let head = format!(
            "{{\"v\":{PROTOCOL},\"type\":\"unlock\",\"method\":\"{}\"",
            method.name()
        );
        submit(&self.stream, &head, secret, "unlocked")
    }

    /// Approves held request `id` once with `secret`, unlocking first if
    /// the vault is locked.
    pub fn authorize(&self, id: u64, method: Method, secret: &[u8]) -> Result<(), String> {
        let head = format!(
            "{{\"v\":{PROTOCOL},\"type\":\"authorize\",\"id\":{id},\"method\":\"{}\"",
            method.name()
        );
        submit(&self.stream, &head, secret, "authorized")
    }
}

/// Sends `head` plus `"secret":"<hex>"}` from one buffer that wipes itself
/// (sized up front, so it never reallocates), then waits for `expect`.
fn submit(stream: &UnixStream, head: &str, secret: &[u8], expect: &str) -> Result<(), String> {
    const TAIL: &[u8] = b",\"secret\":\"";
    let mut line = Zeroizing::new(Vec::with_capacity(
        head.len() + TAIL.len() + secret.len() * 2 + 2,
    ));
    line.extend_from_slice(head.as_bytes());
    line.extend_from_slice(TAIL);
    for byte in secret {
        line.push(HEX[usize::from(byte >> 4)]);
        line.push(HEX[usize::from(byte & 0x0f)]);
    }
    line.extend_from_slice(b"\"}");
    send(stream, &line)?;
    drop(line);
    // The helper waits on the panel's answer (up to 60 s) before replying.
    let _ = stream.set_read_timeout(Some(ANSWER_TIMEOUT));
    let reply = read_line(stream)?;
    let reply = parse(&reply)?;
    if reply.kind != expect {
        return Err(refusal(&reply));
    }
    Ok(())
}

const HEX: &[u8; 16] = b"0123456789abcdef";

fn send(mut stream: &UnixStream, line: &[u8]) -> Result<(), String> {
    stream
        .write_all(line)
        .and_then(|_| stream.write_all(b"\n"))
        .and_then(|_| stream.flush())
        .map_err(|why| format!("could not reach the vault: {why}"))
}

fn parse(line: &[u8]) -> Result<Reply<'_>, String> {
    let reply: Reply =
        serde_json::from_slice(line).map_err(|_| "the vault's answer is malformed".to_owned())?;
    if reply.v != PROTOCOL {
        return Err(
            "the vault helper speaks another protocol version: qs-bitwarden-run and the panel are from different releases (update both, then restart the shell)".into(),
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
    let refused = match reply.kind {
        "denied" => format!("denied: {reason}"),
        _ => reason,
    };
    match reply.retry_in_sec.filter(|secs| *secs > 0) {
        Some(secs) => format!("{refused}; try again in {secs} s"),
        None => refused,
    }
}

/// One line from the helper, into a buffer that wipes itself. It peeks first
/// and takes only up to the newline, so a line already sent behind it (the
/// decision after a `waiting` line) stays in the socket for the next read.
fn read_line(mut stream: &UnixStream) -> Result<Zeroizing<Vec<u8>>, String> {
    let mut line = Zeroizing::new(Vec::new());
    let mut chunk = Zeroizing::new([0u8; 4096]);
    loop {
        let peeked = rustix::net::recv(stream, &mut chunk[..], rustix::net::RecvFlags::PEEK);
        let n = match peeked.map(|(n, _)| n).map_err(std::io::Error::from) {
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
        let take = newline.map_or(n, |at| at + 1);
        stream
            .read_exact(&mut chunk[..take])
            .map_err(|why| format!("lost the vault: {why}"))?;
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
    fn waiting_line_names_the_panel() {
        let (mut helper, client) = UnixStream::pair().unwrap();
        helper
            .write_all(
                concat!(
                    r#"{"v":2,"type":"waiting","id":7,"for":"unlock","remainingMs":119000}"#,
                    "\n",
                    r#"{"v":2,"type":"waiting","id":7,"for":"terminal","remainingMs":90000}"#,
                    "\n",
                    r#"{"v":2,"type":"approved","id":7}"#,
                    "\n",
                )
                .as_bytes(),
            )
            .unwrap();
        let mut said = Vec::new();
        let line = await_decision(&client, |message| said.push(message)).unwrap();
        assert_eq!(said, [WAITING_FOR_UNLOCK]);
        assert_eq!(parse(&line).unwrap().kind, "approved");
    }

    #[test]
    fn locked_screen_waiting_line_names_approve() {
        let line = br#"{"v":2,"type":"waiting","id":7,"for":"approval","desktop":false,"terminal":true,"remainingMs":90000}"#;
        assert_eq!(
            waiting_message(&parse(line).unwrap()).unwrap(),
            "qs-bitwarden-run: the desktop cannot answer (screen locked): unlock the vault from a terminal (`qs-bitwarden-run unlock`, or `qs-bitwarden-run unlock --stdin` with a relayed PIN) or have the user run `qs-bitwarden-run approve 7` in their own terminal"
        );
    }

    #[test]
    fn unlock_sends_hex_and_reports_retry() {
        let (helper, client) = UnixStream::pair().unwrap();
        (&helper)
            .write_all(
                concat!(
                    r#"{"v":2,"type":"denied","reason":"incorrect PIN (2 of 5)","retryInSec":4}"#,
                    "\n"
                )
                .as_bytes(),
            )
            .unwrap();
        let session = Session { stream: client };
        let refused = session.unlock(Method::Pin, b"1234").unwrap_err();
        assert_eq!(refused, "denied: incorrect PIN (2 of 5); try again in 4 s");
        let sent = read_line(&helper).unwrap();
        assert_eq!(
            std::str::from_utf8(&sent).unwrap(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"31323334"}"#
        );
    }

    #[test]
    fn hex_decodes_exactly_and_refuses_anything_else() {
        assert_eq!(decode_hex("68756e74657232").unwrap().as_slice(), b"hunter2");
        assert_eq!(decode_hex("").unwrap().as_slice(), b"");
        for bad in ["6", "6G", "6A", "zz"] {
            assert!(decode_hex(bad).is_none(), "{bad}");
        }
    }
}
