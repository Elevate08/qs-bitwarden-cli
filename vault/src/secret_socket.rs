//! The secret socket: an opt-in Unix socket in the runtime directory on which
//! `qs-bitwarden-run` (secret-run/) asks for `bw://<item>/<field>` values.
//! See docs/secret-injection.md.
//!
//! Closed unless the panel opens it (`Request::SecretSocket`), and closed
//! again, with every waiting request and every grant dropped, when the panel
//! turns it off, locks, logs out or switches account, and when this helper
//! exits. The directory is 0700 and the socket 0600; the kernel's
//! `SO_PEERCRED` must name this user. Nothing else about the client is
//! verified: its executable path is shown on the card as the system reports
//! it, and scopes a grant.
//!
//! Every answer needs the user's approval on the panel's card, or a grant
//! the user gave the same request from the same program, unexpired and
//! taken on the vault as it is now. One exchange per connection:
//!
//! ```text
//! client: {"v":1,"type":"resolve","mode":"run","refs":[{"item":"..","field":".."}],"command":"/abs/path"}
//! helper: {"v":1,"type":"approved"}       or a final "denied"/"error" line
//! client: {"v":1,"type":"ready"}          (once it has made itself undumpable)
//! helper: {"v":1,"type":"resolved","values":["<hex>",..]}   or "error"
//! ```
//!
//! The values come only after "ready": a client undumpable before approval
//! would hide its executable from the capture the release is checked
//! against. Whether a reference names an existing item is told to the client
//! only after approval, too.

use crate::control::Decision;
use crate::peer::{visible_text, PeerContext};
use crate::store::{Found, RefField, Store};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, SyncSender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

pub const PROTOCOL: u8 = 1;
/// Shared with the SSH agent (agent/src/runtime.rs).
pub const RUNTIME_NAME: &str = "qs-bitwarden-cli";
pub const SOCKET_NAME: &str = "secret-inject.sock";
/// Requests waiting for an answer at once; more are refused unasked.
pub const MAX_PENDING: usize = 4;
/// Connections served at once, waiting or not.
const MAX_CLIENTS: usize = 8;
pub const MAX_REFS: usize = 32;
/// The longest item name or id a reference may give, in characters.
pub const MAX_ITEM: usize = 256;
const MAX_MESSAGE: u64 = 64 * 1024;
const MAX_COMMAND: usize = 4096;
/// How long a request waits for an answer before it is refused.
pub const REQUEST_LIFETIME: Duration = Duration::from_secs(120);
pub const MAX_WINDOW_SEC: u32 = 900;
/// Requests denied or left unanswered in a row before new ones are refused
/// unasked for `COOLDOWN`: a program cannot keep a card in the user's face.
const COOLDOWN_AFTER: u32 = 3;
const COOLDOWN: Duration = Duration::from_secs(60);
/// For reading a client's message and writing a reply.
const IO_TIMEOUT: Duration = Duration::from_secs(10);
/// How often a waiting request looks for its answer and its client.
const POLL: Duration = Duration::from_millis(250);

/// Lines for the panel. None carries a secret; `Zeroizing` only to match the
/// helper's writer.
pub type Events = Sender<Zeroizing<String>>;

#[derive(Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
enum ClientMessage {
    Resolve {
        v: u8,
        mode: Mode,
        refs: Vec<WireRef>,
        #[serde(default)]
        command: Option<String>,
    },
    Ready {
        v: u8,
    },
}

#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Mode {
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

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireRef {
    item: String,
    field: String,
}

struct Asked {
    mode: Mode,
    refs: Vec<(String, RefField)>,
    command: Option<String>,
}

/// A reference as the store answered it when the card was drawn.
struct Looked {
    /// The item's name, or what the client asked for when there is none.
    shown: String,
    field: RefField,
    id: Option<String>,
    reprompt: bool,
    problem: &'static str,
}

/// What a grant covers: this user, this program, this mode and command, and
/// exactly these items and fields.
#[derive(Clone, PartialEq, Eq)]
struct Scope {
    uid: u32,
    executable: PathBuf,
    mode: Mode,
    command: Option<String>,
    refs: Vec<(String, RefField)>,
}

struct Grant {
    id: u64,
    scope: Scope,
    revision: u64,
    expires: Instant,
    view: Value,
}

enum Refusal {
    Denied(String),
    Failed(String),
}

fn denied(reason: impl Into<String>) -> Refusal {
    Refusal::Denied(reason.into())
}

fn failed(reason: impl Into<String>) -> Refusal {
    Refusal::Failed(reason.into())
}

enum Admitted {
    Granted,
    Wait {
        id: u64,
        answer: Receiver<Decision>,
        grantable: Option<(Scope, Value)>,
    },
}

struct Listening {
    path: PathBuf,
    /// Device and inode of the socket bound, so only it is unlinked.
    identity: (u64, u64),
    listener: UnixListener,
    stop: Arc<AtomicBool>,
    thread: JoinHandle<()>,
}

#[derive(Default)]
struct State {
    open: Option<Listening>,
    /// Counts closes: a connection accepted before one gets nothing after it.
    session: u64,
    window_sec: u32,
    next_id: u64,
    pending: BTreeMap<u64, SyncSender<Decision>>,
    grants: Vec<Grant>,
    next_grant: u64,
    strikes: u32,
    cooldown_until: Option<Instant>,
}

struct Inner {
    store: Arc<Mutex<Store>>,
    /// Taken at shutdown, so a connection still finishing cannot keep the
    /// helper's writer open.
    events: Mutex<Option<Events>>,
    state: Mutex<State>,
    uid: u32,
    clients: Arc<AtomicUsize>,
}

pub struct Server {
    inner: Arc<Inner>,
}

impl Server {
    pub fn new(store: Arc<Mutex<Store>>, events: Events) -> Self {
        Self {
            inner: Arc::new(Inner {
                store,
                events: Mutex::new(Some(events)),
                state: Mutex::default(),
                uid: rustix::process::geteuid().as_raw(),
                clients: Arc::default(),
            }),
        }
    }

    /// Opens or closes the socket, and sets the grant window (grants already
    /// given are cut to it). Always answered with a `secretSocket` line.
    pub fn configure(&self, enabled: bool, window_sec: u32) {
        let inner = &self.inner;
        let mut state = inner.state.lock().unwrap();
        state.window_sec = window_sec.min(MAX_WINDOW_SEC);
        let limit = Instant::now() + Duration::from_secs(state.window_sec.into());
        let before = state.grants.len();
        if state.window_sec == 0 {
            state.grants.clear();
        }
        for grant in state.grants.iter_mut() {
            grant.expires = grant.expires.min(limit);
        }
        if enabled && state.open.is_none() {
            let session = state.session;
            let opened = runtime_directory()
                .ok_or("XDG_RUNTIME_DIR is not set")
                .and_then(|dir| Listening::open(&dir, Arc::clone(inner), session));
            match opened {
                Ok(listening) => {
                    let path = listening.path.to_string_lossy().into_owned();
                    state.open = Some(listening);
                    inner.emit(json!({ "type": "secretSocket", "enabled": true, "path": path }));
                }
                Err(why) => {
                    inner.emit(json!({ "type": "secretSocket", "enabled": false, "error": why }))
                }
            }
        } else if !enabled && state.open.is_some() {
            inner.close_locked(&mut state, "disabled");
        } else {
            let path = state
                .open
                .as_ref()
                .map(|listening| listening.path.to_string_lossy().into_owned());
            inner.emit(json!({ "type": "secretSocket", "enabled": path.is_some(), "path": path }));
        }
        if before > 0 {
            inner.emit_grants(&state);
        }
    }

    /// Closes the socket, if open: waiting requests are refused and grants
    /// dropped. `reason` goes to the panel ("forget", "exit").
    pub fn close(&self, reason: &str) {
        let mut state = self.inner.state.lock().unwrap();
        self.inner.close_locked(&mut state, reason);
    }

    /// As `close`, for the helper's exit: nothing is told to the panel after.
    pub fn shutdown(&self) {
        self.close("exit");
        self.inner.events.lock().unwrap().take();
    }

    pub fn decide(&self, id: u64, decision: Decision) {
        let answer = self.inner.state.lock().unwrap().pending.remove(&id);
        if let Some(answer) = answer {
            let _ = answer.try_send(decision);
        }
    }

    /// Drops one grant, or all of them.
    pub fn revoke(&self, grant: Option<u64>) {
        let mut state = self.inner.state.lock().unwrap();
        match grant {
            Some(id) => state.grants.retain(|held| held.id != id),
            None => state.grants.clear(),
        }
        self.inner.emit_grants(&state);
    }
}

/// `$XDG_RUNTIME_DIR/qs-bitwarden-cli`, when that is set to an absolute path.
pub fn runtime_directory() -> Option<PathBuf> {
    let root = PathBuf::from(std::env::var_os("XDG_RUNTIME_DIR")?);
    root.is_absolute().then(|| root.join(RUNTIME_NAME))
}

impl Inner {
    fn emit(&self, message: Value) {
        if let Some(events) = self.events.lock().unwrap().as_ref() {
            let _ = events.send(Zeroizing::new(message.to_string()));
        }
    }

    fn emit_grants(&self, state: &State) {
        let now = Instant::now();
        let grants: Vec<Value> = state
            .grants
            .iter()
            .filter(|grant| grant.expires > now)
            .map(|grant| {
                let mut view = grant.view.clone();
                view["id"] = json!(grant.id);
                view["expiresInSec"] = json!(grant.expires.duration_since(now).as_secs());
                view
            })
            .collect();
        self.emit(json!({ "type": "secretGrants", "grants": grants }));
    }

    fn close_locked(&self, state: &mut State, reason: &str) {
        let Some(listening) = state.open.take() else {
            return;
        };
        listening.stop.store(true, Ordering::Release);
        // Wakes the blocked accept(2) with an error; the loop sees `stop`.
        let _ = rustix::net::shutdown(&listening.listener, rustix::net::Shutdown::Both);
        let _ = listening.thread.join();
        if std::fs::symlink_metadata(&listening.path)
            .is_ok_and(|meta| (meta.dev(), meta.ino()) == listening.identity)
        {
            let _ = std::fs::remove_file(&listening.path);
        }
        state.session = state.session.wrapping_add(1);
        // Each waiting connection sees its answer channel close.
        state.pending.clear();
        let had_grants = !state.grants.is_empty();
        state.grants.clear();
        state.strikes = 0;
        state.cooldown_until = None;
        self.emit(json!({ "type": "secretSocket", "enabled": false, "reason": reason }));
        if had_grants {
            self.emit_grants(state);
        }
    }

    fn is_current(&self, session: u64) -> bool {
        let state = self.state.lock().unwrap();
        state.session == session && state.open.is_some()
    }

    fn look_up(&self, asked: &Asked) -> (Vec<Looked>, u64) {
        let store = self.store.lock().unwrap();
        let looked = asked
            .refs
            .iter()
            .map(|(item, field)| match store.find(item) {
                Found::One { id, name, reprompt } => Looked {
                    shown: name.to_owned(),
                    field: field.clone(),
                    id: Some(id.to_owned()),
                    reprompt,
                    problem: "",
                },
                Found::Missing => Looked {
                    shown: item.clone(),
                    field: field.clone(),
                    id: None,
                    reprompt: false,
                    problem: "no such item",
                },
                Found::Several => Looked {
                    shown: item.clone(),
                    field: field.clone(),
                    id: None,
                    reprompt: false,
                    problem: "more than one item has this name",
                },
            })
            .collect();
        (looked, store.revision())
    }

    fn admit(
        &self,
        peer: &PeerContext,
        asked: &Asked,
        looked: &[Looked],
        revision: u64,
        session: u64,
    ) -> Result<Admitted, Refusal> {
        let mut state = self.state.lock().unwrap();
        if state.session != session || state.open.is_none() {
            return Err(failed("secret injection is turned off in the panel"));
        }
        let now = Instant::now();
        if let Some(until) = state.cooldown_until {
            if now < until {
                return Err(denied(format!(
                    "too many requests in a row were denied or went unanswered; try again in {}s",
                    until.duration_since(now).as_secs() + 1
                )));
            }
            state.cooldown_until = None;
        }
        let items: Vec<Value> = looked
            .iter()
            .map(|looked| {
                json!({
                    "item": visible_text(&looked.shown),
                    "field": visible_text(&looked.field.name()),
                    "found": looked.id.is_some(),
                    "reprompt": looked.reprompt,
                    "problem": looked.problem,
                })
            })
            .collect();
        let process_path = visible_text(&peer.executable.to_string_lossy());
        let command = asked.command.as_deref().map(visible_text);
        let all_found = looked.iter().all(|looked| looked.id.is_some());
        let reprompt = looked.iter().any(|looked| looked.reprompt);
        let grantable = (all_found && !reprompt && state.window_sec > 0).then(|| {
            let mut refs: Vec<(String, RefField)> = looked
                .iter()
                .filter_map(|looked| Some((looked.id.clone()?, looked.field.clone())))
                .collect();
            refs.sort();
            refs.dedup();
            let scope = Scope {
                uid: peer.uid,
                executable: peer.executable.clone(),
                mode: asked.mode,
                command: asked.command.clone(),
                refs,
            };
            let view = json!({
                "processPath": process_path,
                "command": command,
                "mode": asked.mode.name(),
                "items": items,
            });
            (scope, view)
        });
        state.grants.retain(|grant| grant.expires > now);
        if let Some((scope, _)) = &grantable {
            if state
                .grants
                .iter()
                .any(|grant| grant.scope == *scope && grant.revision == revision)
            {
                return Ok(Admitted::Granted);
            }
        }
        if state.pending.len() >= MAX_PENDING {
            return Err(denied(
                "too many requests are already waiting for an answer",
            ));
        }
        state.next_id = state.next_id.wrapping_add(1);
        let id = state.next_id;
        let (answer_to, answer) = mpsc::sync_channel(1);
        state.pending.insert(id, answer_to);
        self.emit(json!({
            "type": "secretRequest",
            "id": id,
            "pid": peer.pid,
            "processPath": process_path,
            "command": command,
            "mode": asked.mode.name(),
            "items": items,
            "reprompt": reprompt,
            "grantOffered": grantable.is_some(),
            "windowSec": state.window_sec,
            "deadlineMs": REQUEST_LIFETIME.as_millis() as u64,
        }));
        Ok(Admitted::Wait {
            id,
            answer,
            grantable,
        })
    }

    /// Takes the request `id` off the card, unless it was answered meanwhile;
    /// whether it was still waiting.
    fn withdraw(&self, id: u64, reason: &str, strike: bool) -> bool {
        let mut state = self.state.lock().unwrap();
        if state.pending.remove(&id).is_none() {
            return false;
        }
        if strike {
            Self::strike(&mut state);
        }
        self.emit(json!({ "type": "secretRequestClosed", "id": id, "reason": reason }));
        true
    }

    fn strike(state: &mut State) {
        state.strikes += 1;
        if state.strikes >= COOLDOWN_AFTER {
            state.strikes = 0;
            state.cooldown_until = Some(Instant::now() + COOLDOWN);
        }
    }

    fn answered(
        &self,
        decision: Decision,
        session: u64,
        grantable: Option<(Scope, Value)>,
        revision: u64,
    ) {
        let mut state = self.state.lock().unwrap();
        if decision == Decision::Deny {
            Self::strike(&mut state);
            return;
        }
        state.strikes = 0;
        let Some((scope, view)) = grantable else {
            return;
        };
        if decision != Decision::AllowWindow || state.session != session || state.window_sec == 0 {
            return;
        }
        state.next_grant = state.next_grant.wrapping_add(1);
        let grant = Grant {
            id: state.next_grant,
            scope,
            revision,
            expires: Instant::now() + Duration::from_secs(state.window_sec.into()),
            view,
        };
        state.grants.push(grant);
        self.emit_grants(&state);
    }
}

impl Listening {
    fn open(dir: &Path, inner: Arc<Inner>, session: u64) -> Result<Self, &'static str> {
        ensure_directory(dir)?;
        let path = dir.join(SOCKET_NAME);
        clear_stale(&path)?;
        let listener =
            UnixListener::bind(&path).map_err(|_| "could not create the secret socket")?;
        let verified = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o600))
            .ok()
            .and_then(|_| std::fs::symlink_metadata(&path).ok())
            .filter(|meta| {
                meta.file_type().is_socket()
                    && meta.uid() == rustix::process::geteuid().as_raw()
                    && meta.mode() & 0o777 == 0o600
            });
        let Some(meta) = verified else {
            let _ = std::fs::remove_file(&path);
            return Err("the secret socket could not be made private");
        };
        let accept = listener
            .try_clone()
            .map_err(|_| "could not create the secret socket")?;
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let stop = Arc::clone(&stop);
            thread::spawn(move || accept_loop(accept, stop, inner, session))
        };
        Ok(Self {
            path,
            identity: (meta.dev(), meta.ino()),
            listener,
            stop,
            thread,
        })
    }
}

/// The runtime directory, created 0700 if missing; refused unless it is a
/// real directory of ours with exactly that mode.
fn ensure_directory(dir: &Path) -> Result<(), &'static str> {
    match std::fs::DirBuilder::new().mode(0o700).create(dir) {
        Ok(()) => std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))
            .map_err(|_| "could not create the runtime directory")?,
        Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(_) => return Err("could not create the runtime directory"),
    }
    let meta =
        std::fs::symlink_metadata(dir).map_err(|_| "could not check the runtime directory")?;
    if !meta.file_type().is_dir()
        || meta.uid() != rustix::process::geteuid().as_raw()
        || meta.mode() & 0o777 != 0o700
    {
        return Err("the runtime directory is not private");
    }
    Ok(())
}

/// A socket of ours left at `path` by a helper that did not clean up is
/// removed; one that still answers, or anything else there, is refused.
fn clear_stale(path: &Path) -> Result<(), &'static str> {
    let meta = match std::fs::symlink_metadata(path) {
        Ok(meta) => meta,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(()),
        Err(_) => return Err("could not check the secret socket's path"),
    };
    if !meta.file_type().is_socket() || meta.uid() != rustix::process::geteuid().as_raw() {
        return Err("something else is at the secret socket's path");
    }
    if UnixStream::connect(path).is_ok() {
        return Err("another vault helper is already serving secret requests");
    }
    std::fs::remove_file(path).map_err(|_| "could not remove a stale secret socket")
}

/// One of the `MAX_CLIENTS` places; given back when dropped.
struct Slot(Arc<AtomicUsize>);

impl Slot {
    fn claim(count: &Arc<AtomicUsize>) -> Option<Self> {
        let mut n = count.load(Ordering::Acquire);
        while n < MAX_CLIENTS {
            match count.compare_exchange_weak(n, n + 1, Ordering::AcqRel, Ordering::Acquire) {
                Ok(_) => return Some(Self(Arc::clone(count))),
                Err(current) => n = current,
            }
        }
        None
    }
}

impl Drop for Slot {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

fn accept_loop(listener: UnixListener, stop: Arc<AtomicBool>, inner: Arc<Inner>, session: u64) {
    loop {
        let accepted = listener.accept();
        if stop.load(Ordering::Acquire) {
            return;
        }
        match accepted {
            Ok((stream, _)) => {
                let Some(slot) = Slot::claim(&inner.clients) else {
                    continue;
                };
                let inner = Arc::clone(&inner);
                thread::spawn(move || {
                    let _slot = slot;
                    serve(&inner, stream, session);
                });
            }
            Err(_) => thread::sleep(Duration::from_millis(100)),
        }
    }
}

fn serve(inner: &Inner, stream: UnixStream, session: u64) {
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
    let line = match exchange(inner, &stream, session) {
        Ok(line) => line,
        Err(Refusal::Denied(reason)) => {
            Zeroizing::new(json!({ "v": PROTOCOL, "type": "denied", "reason": reason }).to_string())
        }
        Err(Refusal::Failed(reason)) => {
            Zeroizing::new(json!({ "v": PROTOCOL, "type": "error", "reason": reason }).to_string())
        }
    };
    let mut writer = &stream;
    let _ = writer
        .write_all(line.as_bytes())
        .and_then(|_| writer.write_all(b"\n"))
        .and_then(|_| writer.flush());
}

fn exchange(
    inner: &Inner,
    stream: &UnixStream,
    session: u64,
) -> Result<Zeroizing<String>, Refusal> {
    let unknown = || failed("could not identify the requesting program");
    let credentials = rustix::net::sockopt::socket_peercred(stream).map_err(|_| unknown())?;
    if credentials.uid.as_raw() != inner.uid {
        return Err(unknown());
    }
    let pid = u32::try_from(credentials.pid.as_raw_nonzero().get()).map_err(|_| unknown())?;
    let peer = PeerContext::capture(inner.uid, pid).map_err(|_| unknown())?;
    let mut reader = BufReader::new(stream);
    let asked = match read_message(&mut reader)? {
        ClientMessage::Resolve {
            v,
            mode,
            refs,
            command,
        } if v == PROTOCOL => validate(mode, refs, command)?,
        _ => return Err(failed("expected a resolve request")),
    };
    let (looked, revision) = inner.look_up(&asked);
    match inner.admit(&peer, &asked, &looked, revision, session)? {
        Admitted::Granted => {}
        Admitted::Wait {
            id,
            answer,
            grantable,
        } => {
            let decision = wait(inner, id, &answer, stream)?;
            inner.answered(decision, session, grantable, revision);
            if decision == Decision::Deny {
                return Err(denied("denied in the panel"));
            }
        }
    }
    // The client may have exec'd another program while it waited.
    if !peer.is_unchanged(PeerContext::capture(peer.uid, peer.pid)) {
        return Err(failed("the requesting program changed while it waited"));
    }
    let mut writer = stream;
    writer
        .write_all(format!("{{\"v\":{PROTOCOL},\"type\":\"approved\"}}\n").as_bytes())
        .and_then(|_| writer.flush())
        .map_err(|_| failed("the requesting program went away"))?;
    match read_message(&mut reader)? {
        ClientMessage::Ready { v } if v == PROTOCOL => {}
        _ => return Err(failed("expected ready")),
    }
    if !peer.is_unchanged_after_hardening() {
        return Err(failed("the requesting program changed while it waited"));
    }
    if !inner.is_current(session) {
        return Err(failed("secret injection is turned off in the panel"));
    }
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_secs())
        .unwrap_or(0);
    let store = inner.store.lock().unwrap();
    if store.revision() != revision {
        return Err(failed(
            "the vault changed while the request waited; run it again",
        ));
    }
    let mut values = Vec::with_capacity(looked.len());
    for looked in &looked {
        let named = || {
            format!(
                "bw://{}/{}",
                visible_text(&looked.shown),
                visible_text(&looked.field.name())
            )
        };
        let Some(id) = looked.id.as_deref() else {
            return Err(failed(format!("{}: {}", named(), looked.problem)));
        };
        let value = store
            .reference(id, &looked.field, now)
            .map_err(|why| failed(format!("{}: {why}", named())))?;
        values.push(value);
    }
    drop(store);
    Ok(resolved_line(&values))
}

fn validate(mode: Mode, refs: Vec<WireRef>, command: Option<String>) -> Result<Asked, Refusal> {
    if refs.is_empty() || refs.len() > MAX_REFS {
        return Err(failed(format!(
            "between 1 and {MAX_REFS} references at a time"
        )));
    }
    let mut checked = Vec::with_capacity(refs.len());
    for wire in refs {
        if wire.item.is_empty()
            || wire.item.chars().count() > MAX_ITEM
            || wire.item.chars().any(char::is_control)
        {
            return Err(failed("a reference names no usable item"));
        }
        let field = RefField::parse(&wire.field)
            .ok_or_else(|| failed("a reference names no usable field"))?;
        checked.push((wire.item, field));
    }
    match (mode, &command) {
        (Mode::Run, Some(path))
            if path.starts_with('/')
                && path.len() <= MAX_COMMAND
                && !path.chars().any(char::is_control) => {}
        (Mode::Read | Mode::Inject, None) => {}
        _ => return Err(failed("the command does not fit the mode")),
    }
    Ok(Asked {
        mode,
        refs: checked,
        command,
    })
}

fn read_message(reader: &mut BufReader<&UnixStream>) -> Result<ClientMessage, Refusal> {
    let mut line = Vec::new();
    reader
        .by_ref()
        .take(MAX_MESSAGE)
        .read_until(b'\n', &mut line)
        .map_err(|_| failed("no request arrived in time"))?;
    if line.last() != Some(&b'\n') {
        return Err(failed("the request was cut off or too long"));
    }
    serde_json::from_slice(&line).map_err(|_| failed("malformed request"))
}

/// Waits for the card's answer while the client is still there.
fn wait(
    inner: &Inner,
    id: u64,
    answer: &Receiver<Decision>,
    stream: &UnixStream,
) -> Result<Decision, Refusal> {
    let deadline = Instant::now() + REQUEST_LIFETIME;
    loop {
        match answer.recv_timeout(POLL) {
            Ok(decision) => return Ok(decision),
            Err(RecvTimeoutError::Disconnected) => {
                return Err(failed("secret injection is turned off in the panel"))
            }
            Err(RecvTimeoutError::Timeout) => {
                let expired = Instant::now() >= deadline;
                if !expired && !client_gone(stream) {
                    continue;
                }
                let reason = if expired { "timeout" } else { "cancelled" };
                if !inner.withdraw(id, reason, expired) {
                    // Answered as it was withdrawn.
                    return answer
                        .try_recv()
                        .map_err(|_| failed("secret injection is turned off in the panel"));
                }
                return Err(if expired {
                    denied("no answer in the panel in time")
                } else {
                    failed("cancelled")
                });
            }
        }
    }
}

/// The client hung up, or spoke out of turn while it should be waiting.
fn client_gone(stream: &UnixStream) -> bool {
    let mut byte = [0u8; 1];
    let flags = rustix::net::RecvFlags::PEEK | rustix::net::RecvFlags::DONTWAIT;
    match rustix::net::recv(stream, &mut byte[..], flags) {
        Ok(_) => true,
        Err(rustix::io::Errno::AGAIN | rustix::io::Errno::INTR) => false,
        Err(_) => true,
    }
}

/// `{"v":1,"type":"resolved","values":[..]}` with each value hex-encoded,
/// built in one buffer sized up front so no copy is left unwiped.
fn resolved_line(values: &[Zeroizing<String>]) -> Zeroizing<String> {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let head = format!("{{\"v\":{PROTOCOL},\"type\":\"resolved\",\"values\":[");
    let commas = values.len().saturating_sub(1);
    let size = head.len()
        + 2
        + commas
        + values
            .iter()
            .map(|value| value.len() * 2 + 2)
            .sum::<usize>();
    let mut line = Zeroizing::new(String::with_capacity(size));
    line.push_str(&head);
    for (n, value) in values.iter().enumerate() {
        if n > 0 {
            line.push(',');
        }
        line.push('"');
        for byte in value.bytes() {
            line.push(HEX[usize::from(byte >> 4)] as char);
            line.push(HEX[usize::from(byte & 0xf)] as char);
        }
        line.push('"');
    }
    line.push_str("]}");
    line
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn values_are_hex_encoded_in_one_buffer() {
        let line = resolved_line(&[
            Zeroizing::new("a\"\n".into()),
            Zeroizing::new(String::new()),
        ]);
        assert_eq!(
            line.as_str(),
            r#"{"v":1,"type":"resolved","values":["61220a",""]}"#
        );
        assert_eq!(line.len(), line.capacity());
    }

    #[test]
    fn requests_are_checked_before_anything_is_looked_up() {
        let wire = |item: &str, field: &str| WireRef {
            item: item.into(),
            field: field.into(),
        };
        assert!(validate(Mode::Read, vec![wire("Bank", "password")], None).is_ok());
        assert!(validate(
            Mode::Run,
            vec![wire("Bank", "password")],
            Some("/usr/bin/env".into())
        )
        .is_ok());
        for (mode, refs, command) in [
            (Mode::Read, vec![], None),
            (Mode::Read, vec![wire("", "password")], None),
            (Mode::Read, vec![wire("a\u{1b}[2J", "password")], None),
            (Mode::Read, vec![wire("Bank", "secret")], None),
            (Mode::Run, vec![wire("Bank", "password")], None),
            (
                Mode::Run,
                vec![wire("Bank", "password")],
                Some("psql".into()),
            ),
            (
                Mode::Inject,
                vec![wire("Bank", "password")],
                Some("/bin/sh".into()),
            ),
        ] {
            assert!(validate(mode, refs, command).is_err());
        }
        let many = (0..=MAX_REFS).map(|_| wire("Bank", "password")).collect();
        assert!(validate(Mode::Read, many, None).is_err());
    }
}
