//! The secret socket: an opt-in Unix socket in the runtime directory on which
//! `qs-bitwarden-run` (secret-run/) asks for `bw://<item>/<field>` values.
//! See docs/secret-injection.md.
//!
//! Closed unless the panel opens it (`Request::SecretSocket`), and closed
//! again, with every waiting request and every grant dropped, when the panel
//! turns it off (signed out, setting off, account switch) and when this
//! helper exits. The directory is 0700 and the socket 0600; the kernel's
//! `SO_PEERCRED` must name this user. Nothing else about the client is
//! verified: its executable path is shown on the card as the system reports
//! it, and scopes a grant.
//!
//! A lock (`Request::Forget`) leaves the socket open: the cards and grants,
//! which were for that vault, are dropped, and requests that arrive while
//! the vault is locked are held instead of refused. One unlock prompt stands
//! for all of them (`secretUnlockRequest`, its id the first held request's);
//! each joins it. When the panel reports the vault unlocked and listed, each
//! held request is looked up as if it had just arrived and shown on the card
//! under its own id. One `REQUEST_LIFETIME` from arrival covers the unlock
//! and the card. A dismissed or expired prompt refuses every request it held,
//! counts one strike, and refuses locked requests unasked for 30 s, then
//! 2 min, then 5 min (`RAISE_COOLDOWNS`), until the next unlock. A lock keeps
//! the strikes and both cooldowns.
//!
//! Every answer needs the user's approval on the panel's card, or a grant
//! the user gave the same request from the same program, unexpired and
//! taken on the vault as it is now.
//!
//! A reference by a name several items share (up to `MAX_CANDIDATES`) goes
//! to the card with their ids (`candidates`, for the panel only), and the
//! person at the card picks one (`secretDecision`'s `picks`, by reference
//! index); a pick must be one of those offered. The requester never picks.
//! Approved without a pick (from a terminal, or by the panel's "unlock is
//! enough"), such a reference is refused with what to use instead. A grant
//! remembers its picks by name and field, and answers only while each
//! picked item is still among those the name finds. One exchange per
//! connection:
//!
//! ```text
//! client: {"v":2,"type":"resolve","mode":"run","refs":[{"item":"..","field":".."}],"command":"/abs/path"}
//! helper: {"v":2,"type":"waiting","id":7,"for":"unlock","remainingMs":n}     (held: vault locked)
//! helper: {"v":2,"type":"waiting","id":7,"for":"approval","remainingMs":n}   (held, now on the card)
//! helper: {"v":2,"type":"approved"}       or a final "denied"/"error" line
//! client: {"v":2,"type":"ready"}          (once it has made itself undumpable)
//! helper: {"v":2,"type":"resolved","values":["<hex>",..]}   or "error"
//! ```
//!
//! The `waiting` lines come only for a request held for an unlock, or while
//! a terminal may answer; otherwise a request on an unlocked vault goes
//! straight to its answer. Each says whether the desktop (false once the
//! panel reports the screen locked) and a terminal can answer, and comes
//! again when that changes. A version 1 client is answered in version 1,
//! and held without `waiting` lines.
//!
//! While the panel allows it (`terminal` in `Request::SecretSocket`), a
//! terminal may unlock, or approve one waiting request once, with the PIN or
//! master password:
//!
//! ```text
//! client: {"v":2,"type":"pending"}
//! helper: {"v":2,"type":"pending","vault":"locked","terminal":true,"methods":["pin","password"],
//!          "retryInSec":0,"requests":[{"id":7,"mode":..,"processPath":..,"command":..,
//!          "items":[{"item":..,"field":..,"problem":..}],"remainingMs":n}]}
//! client: {"v":2,"type":"unlock","method":"pin","secret":"<hex>"}
//!     or  {"v":2,"type":"authorize","id":7,"method":"pin","secret":"<hex>"}
//! helper: {"v":2,"type":"unlocked"} / {"v":2,"type":"authorized"}, or "denied" (with
//!         "retryInSec" after a wrong one) / "error"
//! ```
//!
//! The helper checks nothing itself: it holds the secret under a name never
//! used before (`term<n>`) for the panel, which unlocks or verifies with it
//! as it does with its own, answers within `TERMINAL_ANSWER`, and the name
//! is forgotten either way. One attempt at a time; wrong ones double a wait
//! (`TerminalGuard`) that a lock does not reset. An approved request that is
//! still held skips its card once the vault is unlocked.
//!
//! The values come only after "ready": a client undumpable before approval
//! would hide its executable from the capture the release is checked
//! against. Whether a reference names an existing item is told to the client
//! only after approval, too; except that `pending` (`problem`) and a refused
//! `authorize` say when a name is shared by several items, which a terminal
//! cannot pick among.

use crate::control::{Decision, TerminalCaps, TerminalOutcome};
use crate::peer::{visible_text, PeerContext};
use crate::store::{Found, RefField, Store};
use serde::Deserialize;
use serde_json::{json, Value};
use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::os::unix::fs::{DirBuilderExt, FileTypeExt, MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender, SyncSender};
use std::sync::{Arc, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};
use zeroize::Zeroizing;

pub const PROTOCOL: u8 = 2;
/// The oldest client still answered, in its own version.
const OLDEST_PROTOCOL: u8 = 1;
/// Shared with the SSH agent (agent/src/runtime.rs).
pub const RUNTIME_NAME: &str = "qs-bitwarden-cli";
pub const SOCKET_NAME: &str = "secret-inject.sock";
/// Requests waiting for an answer at once; more are refused unasked.
pub const MAX_PENDING: usize = 4;
/// Connections served at once, waiting or not.
const MAX_CLIENTS: usize = 8;
/// Of those, `pending` connections, which may wait minutes for typing and
/// the panel: few enough that requests always find a place.
const MAX_TERMINALS: usize = 2;
pub const MAX_REFS: usize = 32;
/// The longest item name or id a reference may give, in characters.
pub const MAX_ITEM: usize = 256;
/// The most items sharing a name that a card offers to pick from; a name
/// more share is refused (use the id).
pub const MAX_CANDIDATES: usize = 20;
const MAX_MESSAGE: u64 = 64 * 1024;
const MAX_COMMAND: usize = 4096;
/// How long a request waits for an answer before it is refused.
pub const REQUEST_LIFETIME: Duration = Duration::from_secs(120);
pub const MAX_WINDOW_SEC: u32 = 900;
/// Requests denied or left unanswered in a row before new ones are refused
/// unasked for `COOLDOWN`: a program cannot keep a card in the user's face.
const COOLDOWN_AFTER: u32 = 3;
const COOLDOWN: Duration = Duration::from_secs(60);
/// How long requests on a locked vault are refused unasked after its unlock
/// prompt was dismissed or left to expire: by such prompts since the last
/// unlock, the last one repeating.
const RAISE_COOLDOWNS: [Duration; 3] = [
    Duration::from_secs(30),
    Duration::from_secs(120),
    Duration::from_secs(300),
];
/// The longest PIN or master password a terminal may send, in bytes.
pub const MAX_SECRET: usize = 1024;
/// The longest `unlock` or `authorize` line: the secret as hex, and room.
const MAX_FOLLOW_UP: usize = MAX_SECRET * 2 + 512;
/// How long the panel has to take a terminal's PIN or password.
const TERMINAL_ANSWER: Duration = Duration::from_secs(60);
/// The longest wait after wrong PINs or passwords from terminals.
const TERMINAL_MAX_BACKOFF: Duration = Duration::from_secs(300);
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
    /// What waits, and what a terminal may use; one `unlock` or `authorize`
    /// may follow on the same connection.
    Pending {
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
    problem: String,
    /// For a name several items share (up to `MAX_CANDIDATES`): their ids,
    /// one of which the person at the card picks. Never sent to the client.
    candidates: Vec<String>,
}

/// Why a reference has no item.
const NO_SUCH_ITEM: &str = "no such item";

/// A name several items share, which only a pick on the card can answer:
/// what the client and a terminal are told.
fn ambiguous(name: &str) -> String {
    format!(
        "more than one item is named {}: use the item id (Ctrl+K \u{2192} Copy bw:// reference in the panel)",
        visible_text(name)
    )
}

/// The card's picks among items that share a name, by reference index.
pub type Picks = BTreeMap<usize, String>;

/// Who a grant is for: this user, this program, this mode and command.
#[derive(Clone, PartialEq, Eq)]
struct Requester {
    uid: u32,
    executable: PathBuf,
    mode: Mode,
    command: Option<String>,
}

/// A window grant: the requester, exactly these items and fields, and for a
/// name several items share, the item that was picked for it.
struct Grant {
    id: u64,
    requester: Requester,
    refs: Vec<(String, RefField)>,
    /// By (name as asked, field): the item picked on the card.
    picks: BTreeMap<(String, RefField), String>,
    revision: u64,
    expires: Instant,
    view: Value,
}

/// The items and fields a grant for `ids` (one per reference, as picked)
/// covers, sorted, and the picks it remembers; none if a reference has no
/// item, or one name and field was given two different items.
#[allow(clippy::type_complexity)]
fn grant_refs(
    looked: &[Looked],
    ids: &[Option<String>],
) -> Option<(
    Vec<(String, RefField)>,
    BTreeMap<(String, RefField), String>,
)> {
    let mut refs = Vec::with_capacity(looked.len());
    let mut picks = BTreeMap::new();
    for (looked, id) in looked.iter().zip(ids) {
        let id = id.clone()?;
        if !looked.candidates.is_empty() {
            let key = (looked.shown.clone(), looked.field.clone());
            if picks.insert(key, id.clone()).is_some_and(|was| was != id) {
                return None;
            }
        }
        refs.push((id, looked.field.clone()));
    }
    refs.sort();
    refs.dedup();
    Some((refs, picks))
}

/// The item each reference gives with the card's `picks`: its own, or the
/// picked one of those the card offered. A pick for anything else is
/// refused; an ambiguous reference left unpicked has none.
fn picked(looked: &[Looked], picks: &Picks) -> Result<Vec<Option<String>>, Refusal> {
    if picks.iter().any(|(at, id)| {
        looked
            .get(*at)
            .is_none_or(|looked| !looked.candidates.contains(id))
    }) {
        return Err(failed(
            "a pick on the card is not one of the items it offered",
        ));
    }
    Ok(looked
        .iter()
        .enumerate()
        .map(|(at, looked)| looked.id.clone().or_else(|| picks.get(&at).cloned()))
        .collect())
}

enum Refusal {
    Denied(String),
    Failed(String),
    /// Denied, with the seconds until another try is taken.
    Retry(String, u64),
}

fn denied(reason: impl Into<String>) -> Refusal {
    Refusal::Denied(reason.into())
}

fn failed(reason: impl Into<String>) -> Refusal {
    Refusal::Failed(reason.into())
}

enum Admitted {
    /// A grant answers, with the item for each reference.
    Granted(Vec<Option<String>>),
    /// Approved once from a terminal while it was held: no card.
    Approved,
    Wait {
        id: u64,
        answer: Receiver<Answer>,
        grantable: Option<(Requester, Value)>,
    },
}

/// Where a request that has just arrived goes.
enum Arrival {
    /// To the card, as it always did.
    Unlocked(u64),
    /// Held until the vault is unlocked.
    Held { id: u64, wake: Receiver<Wake> },
}

/// What a held request is told.
enum Wake {
    /// The vault is unlocked and listed, in this session: look it up and go
    /// to the card.
    Unlocked(u64),
    /// Its unlock prompt was dismissed or expired, or the screen is locked.
    Refused(&'static str),
    /// The screen is locked: only a terminal can answer now.
    Unavailable,
}

/// What a request on the card is told.
enum Answer {
    Decision(Decision, Picks),
    Refused(&'static str),
    /// The screen is locked: only a terminal can answer now.
    Unavailable,
    /// Approved once from a terminal.
    TerminalApproved,
}

enum Stage {
    Held(Sender<Wake>),
    Card(Sender<Answer>),
}

/// A request waiting for the panel or a terminal. A held request keeps its
/// entry, and so its id and its place under `MAX_PENDING`, when it goes to
/// the card.
struct Entry {
    stage: Stage,
    deadline: Instant,
    /// What `pending` and `secretTerminalApproved` show: mode, processPath,
    /// command and items.
    view: Value,
    /// False once the panel said the screen is locked: only a terminal can
    /// answer.
    desktop: bool,
    /// Held on the unlock prompt. One held after a dismissed prompt, while
    /// a terminal may answer, is not: the desktop answers it only by an
    /// unlock the user starts.
    prompt: bool,
    /// Approved once from a terminal while held: it skips the card.
    approved: bool,
    /// On the card with a name several items share: why a terminal cannot
    /// approve it (only a pick on the card can).
    ambiguous: Option<String>,
}

impl Entry {
    fn is_held(&self) -> bool {
        matches!(self.stage, Stage::Held(_))
    }

    fn on_prompt(&self) -> bool {
        self.is_held() && self.prompt
    }
}

/// The vault as the panel reports it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Vault {
    /// Unlocked and listed: a lookup finds its items.
    #[default]
    Unlocked,
    Locked,
}

impl Vault {
    /// The panel's word: none is "unlocked", as an older panel meant; any
    /// other word holds requests rather than draw cards on an empty store.
    pub fn from_wire(word: Option<&str>) -> Self {
        match word {
            None | Some("unlocked") => Self::Unlocked,
            Some(_) => Self::Locked,
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Unlocked => "unlocked",
            Self::Locked => "locked",
        }
    }
}

/// The unlock prompt the held requests share.
struct Standing {
    /// The first held request's id, which keeps it when it goes to the card.
    id: u64,
    /// The first held request's: no prompt outlasts what it was raised for.
    deadline: Instant,
    /// What the prompt shows: the first held request.
    view: Value,
}

/// At most one unlock prompt at a time, and fewer after each one dismissed.
#[derive(Default)]
struct Raise {
    standing: Option<Standing>,
    /// Prompts dismissed or expired since the last unlock.
    dismissals: u32,
    cooldown_until: Option<Instant>,
}

impl Raise {
    /// The prompt was dismissed or expired: the next is refused for longer.
    fn refused(&mut self, now: Instant) {
        self.standing = None;
        let step = (self.dismissals as usize).min(RAISE_COOLDOWNS.len() - 1);
        self.dismissals = self.dismissals.saturating_add(1);
        self.cooldown_until = Some(now + RAISE_COOLDOWNS[step]);
    }

    fn unlocked(&mut self) {
        *self = Self::default();
    }

    /// How long locked requests are still refused unasked.
    fn cooling(&mut self, now: Instant) -> Option<Duration> {
        cooling(&mut self.cooldown_until, now)
    }
}

/// The time left until `until`, which is cleared once passed.
fn cooling(until: &mut Option<Instant>, now: Instant) -> Option<Duration> {
    match *until {
        Some(at) if now < at => Some(at.duration_since(now)),
        _ => {
            *until = None;
            None
        }
    }
}

/// Whole seconds, rounded up.
fn ceil_secs(left: Duration) -> u64 {
    left.as_secs() + u64::from(left.subsec_nanos() > 0)
}

/// How a terminal's secret is meant.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
enum Method {
    Pin,
    Password,
}

impl Method {
    fn name(self) -> &'static str {
        match self {
            Self::Pin => "pin",
            Self::Password => "password",
        }
    }
}

/// The message a `pending` connection may follow up with.
/// No `Debug`: it holds the secret.
struct FollowUp {
    /// `None` for `unlock`; the request to approve for `authorize`.
    request: Option<u64>,
    method: Method,
    secret: Zeroizing<String>,
}

/// A follow-up as sent: the hex is borrowed from the line, which wipes
/// itself, and decoded straight into a buffer that does too.
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct WireFollowUp<'a> {
    v: u8,
    #[serde(rename = "type")]
    kind: &'a str,
    #[serde(default)]
    id: Option<u64>,
    method: Method,
    #[serde(borrow)]
    secret: &'a str,
}

/// Checks a follow-up line: version, kind, and a secret of 1 to
/// `MAX_SECRET` bytes as lowercase hex, in UTF-8.
fn parse_follow_up(line: &[u8]) -> Result<FollowUp, Refusal> {
    let wire: WireFollowUp =
        serde_json::from_slice(line).map_err(|_| failed("expected unlock or authorize"))?;
    let request = match (wire.v, wire.kind, wire.id) {
        (PROTOCOL, "unlock", None) => None,
        (PROTOCOL, "authorize", Some(id)) => Some(id),
        _ => return Err(failed("expected unlock or authorize")),
    };
    let hex = wire.secret.as_bytes();
    if hex.is_empty() || hex.len() % 2 != 0 || hex.len() > MAX_SECRET * 2 {
        return Err(failed("the PIN or password is empty or too long"));
    }
    let digit = |b: u8| match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        _ => None,
    };
    let mut bytes = Zeroizing::new(Vec::with_capacity(hex.len() / 2));
    for pair in hex.chunks_exact(2) {
        match (digit(pair[0]), digit(pair[1])) {
            (Some(high), Some(low)) => bytes.push((high << 4) | low),
            _ => return Err(failed("the PIN or password is not hex")),
        }
    }
    let text =
        std::str::from_utf8(&bytes).map_err(|_| failed("the PIN or password is not UTF-8"))?;
    let mut secret = Zeroizing::new(String::with_capacity(text.len()));
    secret.push_str(text);
    Ok(FollowUp {
        request,
        method: wire.method,
        secret,
    })
}

/// Guesses from terminals: one at a time, and a wait that doubles after
/// each wrong one (1 s, 2 s, 4 s, .. up to 5 min). Kept across locks; reset
/// by a right one.
#[derive(Default)]
struct TerminalGuard {
    in_flight: bool,
    failures: u32,
    retry_at: Option<Instant>,
}

impl TerminalGuard {
    fn backoff(failures: u32) -> Duration {
        let doubled = 1u64 << failures.saturating_sub(1).min(16);
        Duration::from_secs(doubled).min(TERMINAL_MAX_BACKOFF)
    }

    fn begin(&mut self, now: Instant) -> Result<(), Refusal> {
        if self.in_flight {
            return Err(denied("another unlock from a terminal is under way"));
        }
        if let Some(left) = cooling(&mut self.retry_at, now) {
            return Err(Refusal::Retry(
                "too many wrong attempts".into(),
                ceil_secs(left),
            ));
        }
        self.in_flight = true;
        Ok(())
    }

    /// `answered`: the panel gave `outcome`, rather than none in time. A
    /// check the panel answered as failed is not counted as a wrong guess,
    /// but the next waits as long as after the last one (at least 1 s), so
    /// failures cannot be used to guess faster.
    fn end(&mut self, outcome: TerminalOutcome, answered: bool, now: Instant) {
        self.in_flight = false;
        match outcome {
            TerminalOutcome::Ok => {
                self.failures = 0;
                self.retry_at = None;
            }
            TerminalOutcome::Wrong => {
                self.failures = self.failures.saturating_add(1);
                self.retry_at = Some(now + Self::backoff(self.failures));
            }
            TerminalOutcome::Failed | TerminalOutcome::ScreenLocked if answered => {
                let floor = now + Self::backoff(self.failures.max(1));
                self.retry_at = Some(self.retry_at.map_or(floor, |at| at.max(floor)));
            }
            TerminalOutcome::Failed | TerminalOutcome::ScreenLocked => {}
        }
    }

    fn retry_in(&self, now: Instant) -> u64 {
        self.retry_at
            .map_or(0, |at| ceil_secs(at.saturating_duration_since(now)))
    }
}

/// The panel's answer to one terminal secret.
struct TerminalResult {
    outcome: TerminalOutcome,
    attempts: Option<u32>,
    max: Option<u32>,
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
    /// Counts closes and locks: a request that arrived before one gets
    /// nothing after it (a held one is told the session it wakes in).
    session: u64,
    window_sec: u32,
    next_id: u64,
    pending: BTreeMap<u64, Entry>,
    grants: Vec<Grant>,
    next_grant: u64,
    strikes: u32,
    cooldown_until: Option<Instant>,
    vault: Vault,
    raise: Raise,
    /// Set while unlocking and approving from a terminal is on.
    terminal: Option<TerminalCaps>,
    guard: TerminalGuard,
    /// Never reset: each terminal secret is held under a name not used before.
    next_auth: u64,
    auths: BTreeMap<u64, SyncSender<TerminalResult>>,
}

impl State {
    /// A lock: cards and grants, which were for that vault, are dropped and
    /// their threads see their channel close. Held requests and their prompt
    /// were for no vault: a lock while already locked keeps them. The
    /// socket, the strikes, both cooldowns and the terminal guard stay. The
    /// ids the panel was shown, and whether there were grants.
    fn lock(&mut self) -> (Vec<u64>, bool) {
        let was_locked = self.vault == Vault::Locked;
        let mut shown: Vec<u64> = self
            .pending
            .iter()
            .filter(|(_, entry)| !entry.is_held())
            .map(|(id, _)| *id)
            .collect();
        if !was_locked {
            shown.extend(self.raise.standing.take().map(|standing| standing.id));
        }
        self.session = self.session.wrapping_add(1);
        self.pending
            .retain(|_, entry| was_locked && entry.is_held());
        // A terminal's approval was for the unlock it came with.
        for entry in self.pending.values_mut() {
            entry.approved = false;
        }
        self.vault = Vault::Locked;
        let had_grants = !self.grants.is_empty();
        self.grants.clear();
        (shown, had_grants)
    }

    /// The requests on the unlock prompt are refused with `reason`.
    fn refuse_prompt(&mut self, reason: &'static str) {
        self.pending.retain(|_, entry| {
            if !entry.on_prompt() {
                return true;
            }
            if let Stage::Held(wake) = &entry.stage {
                let _ = wake.send(Wake::Refused(reason));
            }
            false
        });
        self.raise.standing = None;
    }

    /// The prompt was dismissed or expired: what it held is refused, one
    /// strike for them all, and the next prompt waits longer.
    fn refuse_held(&mut self, reason: &'static str, now: Instant) {
        self.refuse_prompt(reason);
        Inner::strike(self);
        self.raise.refused(now);
    }

    /// The requests on the unlock prompt.
    fn held(&self) -> usize {
        self.pending
            .values()
            .filter(|entry| entry.on_prompt())
            .count()
    }

    /// Why a request that arrived earlier gets nothing now.
    fn stale(&self) -> &'static str {
        if self.open.is_some() {
            "the vault locked"
        } else {
            "secret injection is turned off in the panel"
        }
    }

    fn strike_cooldown(&mut self, now: Instant) -> Result<(), Refusal> {
        match cooling(&mut self.cooldown_until, now) {
            Some(left) => Err(denied(format!(
                "too many requests in a row were denied or went unanswered; try again in {}s",
                left.as_secs() + 1
            ))),
            None => Ok(()),
        }
    }

    /// Whether the desktop and a terminal can answer request `id`.
    fn surfaces(&self, id: u64) -> (bool, bool) {
        let desktop = self.pending.get(&id).is_none_or(|entry| entry.desktop);
        (desktop, self.terminal.is_some())
    }
}

struct Inner {
    store: Arc<Mutex<Store>>,
    /// Taken at shutdown, so a connection still finishing cannot keep the
    /// helper's writer open.
    events: Mutex<Option<Events>>,
    state: Mutex<State>,
    uid: u32,
    clients: Arc<AtomicUsize>,
    /// `pending` connections, which wait long: at most `MAX_TERMINALS`.
    terminals: Arc<AtomicUsize>,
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
                terminals: Arc::default(),
            }),
        }
    }

    /// Opens or closes the socket, sets the grant window (grants already
    /// given are cut to it), takes the vault's state (held requests go to
    /// the card once it is unlocked) and whether a terminal may unlock and
    /// approve. Always answered with a `secretSocket` line.
    pub fn configure(
        &self,
        enabled: bool,
        window_sec: u32,
        vault: Vault,
        terminal: Option<TerminalCaps>,
    ) {
        let inner = &self.inner;
        let mut state = inner.state.lock().unwrap();
        state.window_sec = window_sec.min(MAX_WINDOW_SEC);
        state.terminal = terminal;
        let limit = Instant::now() + Duration::from_secs(state.window_sec.into());
        let mut had_grants = !state.grants.is_empty();
        if state.window_sec == 0 {
            state.grants.clear();
        }
        for grant in state.grants.iter_mut() {
            grant.expires = grant.expires.min(limit);
        }
        if enabled && state.open.is_none() {
            state.vault = vault;
            let opened = runtime_directory()
                .ok_or("XDG_RUNTIME_DIR is not set")
                .and_then(|dir| Listening::open(&dir, Arc::clone(inner)));
            match opened {
                Ok(listening) => {
                    let path = listening.path.to_string_lossy().into_owned();
                    state.open = Some(listening);
                    inner.emit(json!({
                        "type": "secretSocket", "enabled": true, "path": path, "vault": vault.name(),
                    }));
                }
                Err(why) => {
                    inner.emit(json!({ "type": "secretSocket", "enabled": false, "error": why }))
                }
            }
        } else if !enabled && state.open.is_some() {
            inner.close_locked(&mut state, "disabled");
            state.vault = vault;
        } else {
            match (state.open.is_some(), state.vault, vault) {
                (true, Vault::Locked, Vault::Unlocked) => inner.wake_locked(&mut state),
                (true, Vault::Unlocked, Vault::Locked) => {
                    had_grants |= inner.lock_locked(&mut state);
                }
                _ => state.vault = vault,
            }
            let path = state
                .open
                .as_ref()
                .map(|listening| listening.path.to_string_lossy().into_owned());
            inner.emit(json!({
                "type": "secretSocket", "enabled": path.is_some(), "path": path,
                "vault": state.vault.name(),
            }));
        }
        if had_grants {
            inner.emit_grants(&state);
        }
    }

    /// Closes the socket, if open: waiting requests are refused and grants
    /// dropped. `reason` goes to the panel ("exit").
    pub fn close(&self, reason: &str) {
        let mut state = self.inner.state.lock().unwrap();
        self.inner.close_locked(&mut state, reason);
    }

    /// The vault locked: cards and grants are dropped, the socket stays open
    /// to hold requests until the next unlock. Told to the panel only while
    /// open, as a close was.
    pub fn lock(&self) {
        let inner = &self.inner;
        let mut state = inner.state.lock().unwrap();
        let Some(path) = state
            .open
            .as_ref()
            .map(|listening| listening.path.to_string_lossy().into_owned())
        else {
            state.vault = Vault::Locked;
            return;
        };
        let had_grants = inner.lock_locked(&mut state);
        inner.emit(json!({
            "type": "secretSocket", "enabled": true, "path": path, "vault": "locked",
            "reason": "forget",
        }));
        if had_grants {
            inner.emit_grants(&state);
        }
    }

    /// As `close`, for the helper's exit: nothing is told to the panel after.
    pub fn shutdown(&self) {
        self.close("exit");
        self.inner.events.lock().unwrap().take();
    }

    /// The card's answer to request `id`, with the items picked for names
    /// several items share (by reference index, as the panel sends them);
    /// or, for the standing unlock prompt, its dismissal (anything but a
    /// denial of a prompt is ignored).
    pub fn decide(&self, id: u64, decision: Decision, picks: BTreeMap<String, String>) {
        let mut state = self.inner.state.lock().unwrap();
        if let Some(Entry {
            stage: Stage::Card(answer),
            ..
        }) = state.pending.get(&id)
        {
            let picks: Option<Picks> = (picks.len() <= MAX_REFS)
                .then(|| {
                    picks
                        .into_iter()
                        .map(|(at, item)| {
                            let at = at.parse::<usize>().ok().filter(|at| *at < MAX_REFS)?;
                            (item.chars().count() <= MAX_ITEM).then_some((at, item))
                        })
                        .collect()
                })
                .flatten();
            let _ = answer.send(match picks {
                Some(picks) => Answer::Decision(decision, picks),
                None => Answer::Refused("the picks on the card were malformed"),
            });
            state.pending.remove(&id);
        } else if decision == Decision::Deny
            && state
                .raise
                .standing
                .as_ref()
                .is_some_and(|standing| standing.id == id)
        {
            state.refuse_held("the unlock was dismissed", Instant::now());
        }
    }

    /// The desktop cannot answer request (or prompt) `id`, the screen being
    /// locked: with the terminal path on it waits for a terminal, otherwise
    /// it is refused (one strike).
    pub fn unavailable(&self, id: u64) {
        const SCREEN_LOCKED: &str = "the screen is locked";
        let mut state = self.inner.state.lock().unwrap();
        let terminal = state.terminal.is_some();
        if let Some(entry) = state.pending.get_mut(&id).filter(|entry| !entry.is_held()) {
            let Stage::Card(answer) = &entry.stage else {
                return;
            };
            if terminal {
                entry.desktop = false;
                let _ = answer.send(Answer::Unavailable);
            } else {
                let _ = answer.send(Answer::Refused(SCREEN_LOCKED));
                state.pending.remove(&id);
                Inner::strike(&mut state);
            }
        } else if state
            .raise
            .standing
            .as_ref()
            .is_some_and(|standing| standing.id == id)
        {
            if terminal {
                for entry in state.pending.values_mut().filter(|entry| entry.on_prompt()) {
                    entry.desktop = false;
                    entry.prompt = false;
                    if let Stage::Held(wake) = &entry.stage {
                        let _ = wake.send(Wake::Unavailable);
                    }
                }
                state.raise.standing = None;
            } else {
                state.refuse_prompt(SCREEN_LOCKED);
                Inner::strike(&mut state);
            }
        }
    }

    /// The panel's answer to the terminal secret `auth`.
    pub fn terminal_result(
        &self,
        auth: u64,
        outcome: TerminalOutcome,
        attempts: Option<u32>,
        max: Option<u32>,
    ) {
        let answer = self.inner.state.lock().unwrap().auths.remove(&auth);
        if let Some(answer) = answer {
            let _ = answer.try_send(TerminalResult {
                outcome,
                attempts,
                max,
            });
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
        state.auths.clear();
        let had_grants = !state.grants.is_empty();
        state.grants.clear();
        state.strikes = 0;
        state.cooldown_until = None;
        state.raise = Raise::default();
        self.emit(json!({ "type": "secretSocket", "enabled": false, "reason": reason }));
        if had_grants {
            self.emit_grants(state);
        }
    }

    /// `State::lock`, with each card and the unlock prompt taken off the
    /// panel; whether there were grants.
    fn lock_locked(&self, state: &mut State) -> bool {
        let (shown, had_grants) = state.lock();
        for id in shown {
            self.emit(json!({ "type": "secretRequestClosed", "id": id, "reason": "locked" }));
        }
        had_grants
    }

    /// Locked to unlocked: every held request is woken to go to the card,
    /// under the same session. The prompts dismissed so far are forgiven.
    fn wake_locked(&self, state: &mut State) {
        state.vault = Vault::Unlocked;
        state.raise.unlocked();
        for entry in state.pending.values() {
            if let Stage::Held(wake) = &entry.stage {
                let _ = wake.send(Wake::Unlocked(state.session));
            }
        }
    }

    fn is_current(&self, session: u64) -> bool {
        let state = self.state.lock().unwrap();
        state.session == session && state.open.is_some()
    }

    fn stale_reason(&self) -> &'static str {
        self.state.lock().unwrap().stale()
    }

    fn terminal_on(&self) -> bool {
        self.state.lock().unwrap().terminal.is_some()
    }

    /// Sends a new request to the card, or holds it while the vault is
    /// locked: it joins the standing unlock prompt, or raises one. After a
    /// dismissed prompt it is refused, or held for a terminal alone.
    fn arrive(
        &self,
        peer: &PeerContext,
        asked: &Asked,
        stop: &AtomicBool,
        deadline: Instant,
    ) -> Result<Arrival, Refusal> {
        let mut state = self.state.lock().unwrap();
        // Accepted on a socket closed since.
        if stop.load(Ordering::Acquire) || state.open.is_none() {
            return Err(failed("secret injection is turned off in the panel"));
        }
        if state.vault == Vault::Unlocked {
            return Ok(Arrival::Unlocked(state.session));
        }
        let now = Instant::now();
        state.strike_cooldown(now)?;
        self.expire_due(&mut state, now);
        let prompt = match state.raise.cooling(now) {
            Some(_) if state.terminal.is_some() => false,
            Some(left) => {
                return Err(denied(format!(
                    "the vault is locked and its unlock was just dismissed; try again in {}s",
                    left.as_secs() + 1
                )))
            }
            None => true,
        };
        if state.pending.len() >= MAX_PENDING {
            return Err(denied(
                "too many requests are already waiting for an answer",
            ));
        }
        state.next_id = state.next_id.wrapping_add(1);
        let id = state.next_id;
        let (wake_to, wake) = mpsc::channel();
        let refs: Vec<Value> = asked
            .refs
            .iter()
            .map(|(item, field)| {
                json!({ "item": visible_text(item), "field": visible_text(&field.name()) })
            })
            .collect();
        let view = json!({
            "processPath": visible_text(&peer.executable.to_string_lossy()),
            "mode": asked.mode.name(),
            "command": asked.command.as_deref().map(visible_text),
            "items": refs,
        });
        if prompt && state.raise.standing.is_none() {
            state.raise.standing = Some(Standing {
                id,
                deadline,
                view: view.clone(),
            });
        }
        state.pending.insert(
            id,
            Entry {
                stage: Stage::Held(wake_to),
                deadline,
                view,
                desktop: true,
                prompt,
                approved: false,
                ambiguous: None,
            },
        );
        self.emit_raise(&state);
        Ok(Arrival::Held { id, wake })
    }

    /// The standing unlock prompt, with the requests it holds now.
    fn emit_raise(&self, state: &State) {
        let Some(standing) = &state.raise.standing else {
            return;
        };
        let mut event = standing.view.clone();
        if let Some(view) = event.as_object_mut() {
            let refs = view.remove("items").unwrap_or_default();
            view.insert("refs".into(), refs);
        }
        event["type"] = json!("secretUnlockRequest");
        event["id"] = json!(standing.id);
        event["deadlineMs"] = json!(remaining_ms(standing.deadline));
        event["held"] = json!(state.held());
        self.emit(event);
    }

    /// A standing prompt past its deadline refuses what it holds.
    fn expire_due(&self, state: &mut State, now: Instant) {
        let Some(standing) = &state.raise.standing else {
            return;
        };
        if now < standing.deadline {
            return;
        }
        let id = standing.id;
        state.refuse_held("the vault was not unlocked in time", now);
        self.emit(json!({ "type": "secretRequestClosed", "id": id, "reason": "timeout" }));
    }

    /// Takes the held request `id` off, its client gone or its time up
    /// (`strike`); whether it was still held. The last one to leave the
    /// prompt takes the prompt with it.
    fn unhold(&self, id: u64, strike: bool) -> bool {
        let mut state = self.state.lock().unwrap();
        if !state.pending.get(&id).is_some_and(Entry::is_held) {
            return false;
        }
        state.pending.remove(&id);
        if strike {
            Self::strike(&mut state);
        }
        if state.held() > 0 {
            self.emit_raise(&state);
        } else if let Some(standing) = state.raise.standing.take() {
            self.emit(json!({
                "type": "secretRequestClosed", "id": standing.id, "reason": "cancelled",
            }));
        }
        true
    }

    /// The `pending` answer: the vault's state, what a terminal may use, and
    /// (with the terminal path on) the requests waiting, as the helper sees
    /// them.
    fn pending_line(&self) -> String {
        let state = self.state.lock().unwrap();
        let now = Instant::now();
        let methods: Vec<&str> = match state.terminal {
            Some(caps) if caps.pin => vec!["pin", "password"],
            Some(_) => vec!["password"],
            None => vec![],
        };
        let requests: Vec<Value> = match state.terminal {
            None => vec![],
            Some(_) => state
                .pending
                .iter()
                .map(|(id, entry)| {
                    let items: Vec<Value> = entry.view["items"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .map(|item| {
                            let mut shown = json!({ "item": item["item"], "field": item["field"] });
                            // A name several items share: a terminal cannot
                            // pick, so it is told why it cannot approve.
                            // Whether an item exists is not told.
                            match item["problem"].as_str() {
                                Some(problem) if !problem.is_empty() && problem != NO_SUCH_ITEM => {
                                    shown["problem"] = json!(problem);
                                }
                                _ => {}
                            }
                            shown
                        })
                        .collect();
                    json!({
                        "id": id,
                        "mode": entry.view["mode"],
                        "processPath": entry.view["processPath"],
                        "command": entry.view["command"],
                        "items": items,
                        "remainingMs": remaining_ms(entry.deadline),
                    })
                })
                .collect(),
        };
        json!({
            "v": PROTOCOL,
            "type": "pending",
            "vault": state.vault.name(),
            "terminal": state.terminal.is_some(),
            "methods": methods,
            "retryInSec": state.guard.retry_in(now),
            "requests": requests,
        })
        .to_string()
    }

    /// A PIN or password from a terminal: held under a new name for the
    /// panel, which unlocks (or, unlocked, verifies) with it and answers.
    /// For `authorize`, a right one approves `request` once. The reply's
    /// type.
    /// `stop` is the flag of the socket the connection came on: a close
    /// since refuses it, even if the socket was opened again.
    fn terminal_auth(&self, follow: FollowUp, stop: &AtomicBool) -> Result<&'static str, Refusal> {
        let FollowUp {
            request,
            method,
            secret,
        } = follow;
        let reply = if request.is_some() {
            "authorized"
        } else {
            "unlocked"
        };
        let (auth, name, result) = {
            let mut state = self.state.lock().unwrap();
            if stop.load(Ordering::Acquire) || state.open.is_none() {
                return Err(failed("secret injection is turned off in the panel"));
            }
            let Some(caps) = state.terminal else {
                return Err(failed(
                    "unlocking from a terminal is turned off in the panel",
                ));
            };
            if method == Method::Pin && !caps.pin {
                return Err(denied(
                    "PIN unlock is not set up; unlock with your master password",
                ));
            }
            match request.map(|id| state.pending.get(&id)) {
                None if state.vault == Vault::Unlocked => return Ok(reply),
                Some(None) => return Err(failed("no request with that id is waiting")),
                Some(Some(Entry {
                    ambiguous: Some(why),
                    ..
                })) => return Err(failed(why.clone())),
                _ => {}
            }
            state.guard.begin(Instant::now())?;
            state.next_auth = state.next_auth.wrapping_add(1);
            let auth = state.next_auth;
            let (result_to, result) = mpsc::sync_channel(1);
            state.auths.insert(auth, result_to);
            (auth, format!("term{auth}"), result)
        };
        let kept = self.store.lock().unwrap().set_secret(name.clone(), secret);
        if kept {
            self.emit(json!({
                "type": "secretTerminalAuth", "auth": auth, "request": request,
                "method": method.name(), "name": name,
            }));
        }
        let result = if kept {
            result.recv_timeout(TERMINAL_ANSWER).ok()
        } else {
            None
        };
        self.store.lock().unwrap().forget_secret(&name);
        let mut state = self.state.lock().unwrap();
        state.auths.remove(&auth);
        let now = Instant::now();
        let outcome = result
            .as_ref()
            .map_or(TerminalOutcome::Failed, |result| result.outcome);
        state.guard.end(outcome, result.is_some(), now);
        match outcome {
            TerminalOutcome::Ok => {
                if let Some(id) = request {
                    self.approve_from_terminal(&mut state, id)?;
                }
                Ok(reply)
            }
            TerminalOutcome::Wrong => {
                let (attempts, max) = result
                    .map(|result| (result.attempts, result.max))
                    .unwrap_or_default();
                let reason = match (method, attempts, max) {
                    (Method::Pin, Some(attempts), Some(max)) => {
                        format!("incorrect PIN ({attempts} of {max})")
                    }
                    (Method::Pin, ..) => "incorrect PIN".into(),
                    (Method::Password, ..) => "incorrect master password".into(),
                };
                Err(Refusal::Retry(reason, state.guard.retry_in(now)))
            }
            TerminalOutcome::ScreenLocked => Err(denied(
                "the screen is locked: run your command; it will ask you to approve with your PIN",
            )),
            TerminalOutcome::Failed if result.is_none() => {
                Err(failed("the panel did not answer in time"))
            }
            TerminalOutcome::Failed => Err(failed("the panel could not check it")),
        }
    }

    /// Request `id`, approved once from a terminal: a card is answered now,
    /// a held request skips its card when it is looked up.
    fn approve_from_terminal(&self, state: &mut State, id: u64) -> Result<(), Refusal> {
        let Some(entry) = state.pending.get_mut(&id) else {
            return Err(failed("the request is no longer waiting"));
        };
        match &entry.stage {
            Stage::Held(_) => entry.approved = true,
            Stage::Card(answer) => {
                let _ = answer.send(Answer::TerminalApproved);
                let view = entry.view.clone();
                state.pending.remove(&id);
                self.emit_terminal_approved(id, &view);
                self.emit(json!({ "type": "secretRequestClosed", "id": id, "reason": "terminal" }));
            }
        }
        Ok(())
    }

    fn emit_terminal_approved(&self, id: u64, view: &Value) {
        self.emit(json!({
            "type": "secretTerminalApproved", "id": id, "processPath": view["processPath"],
            "command": view["command"], "items": view["items"],
        }));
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
                    problem: String::new(),
                    candidates: Vec::new(),
                },
                Found::Missing => Looked {
                    shown: item.clone(),
                    field: field.clone(),
                    id: None,
                    reprompt: false,
                    problem: NO_SUCH_ITEM.into(),
                    candidates: Vec::new(),
                },
                Found::Several => {
                    let named = store.named(item);
                    // Past MAX_CANDIDATES, refused as before: use the id.
                    if named.len() > MAX_CANDIDATES {
                        Looked {
                            shown: item.clone(),
                            field: field.clone(),
                            id: None,
                            reprompt: false,
                            problem: "more than one item has this name".into(),
                            candidates: Vec::new(),
                        }
                    } else {
                        Looked {
                            shown: item.clone(),
                            field: field.clone(),
                            id: None,
                            // Whichever is picked: no grant if any re-prompts.
                            reprompt: named.iter().any(|(_, reprompt)| *reprompt),
                            problem: ambiguous(item),
                            candidates: named.iter().map(|(id, _)| (*id).to_owned()).collect(),
                        }
                    }
                }
            })
            .collect();
        (looked, store.revision())
    }

    /// Draws the card, unless a grant answers. `held` is the id of a request
    /// held for an unlock: it keeps that id and its place under
    /// `MAX_PENDING`, is shown the time it has left, and skips the card if a
    /// terminal approved it meanwhile.
    #[allow(clippy::too_many_arguments)]
    fn admit(
        &self,
        peer: &PeerContext,
        asked: &Asked,
        looked: &[Looked],
        revision: u64,
        session: u64,
        held: Option<u64>,
        deadline: Instant,
    ) -> Result<Admitted, Refusal> {
        let mut state = self.state.lock().unwrap();
        let mut approved = false;
        let mut desktop = true;
        if let Some(id) = held {
            // Gone only with a lock or a close since it was woken.
            match state.pending.remove(&id) {
                Some(entry) if entry.is_held() => {
                    approved = entry.approved;
                    desktop = entry.desktop;
                }
                _ => return Err(failed(state.stale())),
            }
        }
        if state.session != session || state.open.is_none() {
            return Err(failed(state.stale()));
        }
        let now = Instant::now();
        if !approved {
            state.strike_cooldown(now)?;
        }
        // Ids for the panel only, which draws each item from its own list:
        // the item's, or those to pick from.
        let items: Vec<Value> = looked
            .iter()
            .map(|looked| {
                let mut item = json!({
                    "item": visible_text(&looked.shown),
                    "field": visible_text(&looked.field.name()),
                    "found": looked.id.is_some(),
                    "reprompt": looked.reprompt,
                    "problem": looked.problem,
                });
                if let Some(id) = &looked.id {
                    item["id"] = json!(id);
                }
                if !looked.candidates.is_empty() {
                    item["candidates"] = json!(looked.candidates);
                }
                item
            })
            .collect();
        let process_path = visible_text(&peer.executable.to_string_lossy());
        let command = asked.command.as_deref().map(visible_text);
        let view = json!({
            "processPath": process_path,
            "command": command,
            "mode": asked.mode.name(),
            "items": items,
        });
        // Only the person at the card can pick among items sharing a name.
        let unpicked = looked
            .iter()
            .find(|looked| !looked.candidates.is_empty())
            .map(|looked| looked.problem.clone());
        if let (true, Some(id)) = (approved, held) {
            if let Some(why) = unpicked {
                return Err(failed(why));
            }
            self.emit_terminal_approved(id, &view);
            return Ok(Admitted::Approved);
        }
        let all_found = looked
            .iter()
            .all(|looked| looked.id.is_some() || !looked.candidates.is_empty());
        let reprompt = looked.iter().any(|looked| looked.reprompt);
        let grantable = (all_found && !reprompt && state.window_sec > 0).then(|| {
            let requester = Requester {
                uid: peer.uid,
                executable: peer.executable.clone(),
                mode: asked.mode,
                command: asked.command.clone(),
            };
            (requester, view.clone())
        });
        state.grants.retain(|grant| grant.expires > now);
        if let Some((requester, _)) = &grantable {
            // A picked item answers only while it still has the name: it
            // must be among the items the name finds now.
            for grant in state
                .grants
                .iter()
                .filter(|grant| grant.requester == *requester && grant.revision == revision)
            {
                let ids: Vec<Option<String>> = looked
                    .iter()
                    .map(|looked| {
                        looked.id.clone().or_else(|| {
                            grant
                                .picks
                                .get(&(looked.shown.clone(), looked.field.clone()))
                                .filter(|id| looked.candidates.contains(id))
                                .cloned()
                        })
                    })
                    .collect();
                if grant_refs(looked, &ids).is_some_and(|(refs, _)| refs == grant.refs) {
                    return Ok(Admitted::Granted(ids));
                }
            }
        }
        if held.is_none() && state.pending.len() >= MAX_PENDING {
            return Err(denied(
                "too many requests are already waiting for an answer",
            ));
        }
        let id = match held {
            Some(id) => id,
            None => {
                state.next_id = state.next_id.wrapping_add(1);
                state.next_id
            }
        };
        let deadline_ms = match held {
            Some(_) => remaining_ms(deadline),
            None => REQUEST_LIFETIME.as_millis() as u64,
        };
        let (answer_to, answer) = mpsc::channel();
        state.pending.insert(
            id,
            Entry {
                stage: Stage::Card(answer_to),
                deadline,
                view,
                desktop,
                prompt: false,
                approved: false,
                ambiguous: unpicked,
            },
        );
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
            "deadlineMs": deadline_ms,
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
        if !state.pending.get(&id).is_some_and(|entry| !entry.is_held()) {
            return false;
        }
        state.pending.remove(&id);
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

    /// Counts a denial, or clears the strikes; `AllowWindow` with a grant
    /// offered records one for these items (`ids`, as picked).
    fn answered(
        &self,
        decision: Decision,
        session: u64,
        grantable: Option<(Requester, Value)>,
        revision: u64,
        looked: &[Looked],
        ids: &[Option<String>],
    ) {
        let mut state = self.state.lock().unwrap();
        if decision == Decision::Deny {
            Self::strike(&mut state);
            return;
        }
        state.strikes = 0;
        let Some((requester, view)) = grantable else {
            return;
        };
        if decision != Decision::AllowWindow || state.session != session || state.window_sec == 0 {
            return;
        }
        let Some((refs, picks)) = grant_refs(looked, ids) else {
            return;
        };
        state.next_grant = state.next_grant.wrapping_add(1);
        let grant = Grant {
            id: state.next_grant,
            requester,
            refs,
            picks,
            revision,
            expires: Instant::now() + Duration::from_secs(state.window_sec.into()),
            view,
        };
        state.grants.push(grant);
        self.emit_grants(&state);
    }
}

impl Listening {
    fn open(dir: &Path, inner: Arc<Inner>) -> Result<Self, &'static str> {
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
            thread::spawn(move || accept_loop(accept, stop, inner))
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

/// One of `max` places counted in `count`; given back when dropped.
struct Slot(Arc<AtomicUsize>);

impl Slot {
    fn claim(count: &Arc<AtomicUsize>, max: usize) -> Option<Self> {
        let mut n = count.load(Ordering::Acquire);
        while n < max {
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

fn accept_loop(listener: UnixListener, stop: Arc<AtomicBool>, inner: Arc<Inner>) {
    loop {
        let accepted = listener.accept();
        if stop.load(Ordering::Acquire) {
            return;
        }
        match accepted {
            Ok((stream, _)) => {
                let Some(slot) = Slot::claim(&inner.clients, MAX_CLIENTS) else {
                    continue;
                };
                let inner = Arc::clone(&inner);
                let stop = Arc::clone(&stop);
                thread::spawn(move || {
                    let _slot = slot;
                    serve(&inner, stream, &stop);
                });
            }
            Err(_) => thread::sleep(Duration::from_millis(100)),
        }
    }
}

fn serve(inner: &Inner, stream: UnixStream, stop: &AtomicBool) {
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let _ = stream.set_write_timeout(Some(IO_TIMEOUT));
    // The client's version once it has said it; ours before.
    let mut v = PROTOCOL;
    let line = match exchange(inner, &stream, stop, &mut v) {
        Ok(line) => line,
        Err(Refusal::Denied(reason)) => {
            Zeroizing::new(json!({ "v": v, "type": "denied", "reason": reason }).to_string())
        }
        Err(Refusal::Retry(reason, secs)) => Zeroizing::new(
            json!({ "v": v, "type": "denied", "reason": reason, "retryInSec": secs }).to_string(),
        ),
        Err(Refusal::Failed(reason)) => {
            Zeroizing::new(json!({ "v": v, "type": "error", "reason": reason }).to_string())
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
    stop: &AtomicBool,
    version: &mut u8,
) -> Result<Zeroizing<String>, Refusal> {
    let unknown = || failed("could not identify the requesting program");
    let credentials = rustix::net::sockopt::socket_peercred(stream).map_err(|_| unknown())?;
    if credentials.uid.as_raw() != inner.uid {
        return Err(unknown());
    }
    let pid = u32::try_from(credentials.pid.as_raw_nonzero().get()).map_err(|_| unknown())?;
    let peer = PeerContext::capture(inner.uid, pid).map_err(|_| unknown())?;
    let asked = match read_message(stream)? {
        ClientMessage::Resolve {
            v,
            mode,
            refs,
            command,
        } if (OLDEST_PROTOCOL..=PROTOCOL).contains(&v) => {
            *version = v;
            validate(mode, refs, command)?
        }
        ClientMessage::Pending { v: PROTOCOL } => {
            let Some(_slot) = Slot::claim(&inner.terminals, MAX_TERMINALS) else {
                return Err(denied("another terminal is already unlocking or approving"));
            };
            return terminal_session(inner, stream, stop);
        }
        _ => return Err(failed("expected a resolve request")),
    };
    let v = *version;
    let deadline = Instant::now() + REQUEST_LIFETIME;
    let (session, held) = match inner.arrive(&peer, &asked, stop, deadline)? {
        Arrival::Unlocked(session) => (session, None),
        Arrival::Held { id, wake } => {
            if v >= 2 && tell_waiting(inner, stream, id, "unlock", deadline).is_err() {
                inner.unhold(id, false);
                return Err(failed("the requesting program went away"));
            }
            let session = wait_for_unlock(inner, id, &wake, stream, v, deadline)?;
            if client_gone(stream) && inner.unhold(id, false) {
                return Err(failed("cancelled"));
            }
            (session, Some(id))
        }
    };
    let (looked, revision) = inner.look_up(&asked);
    let unpicked = || looked.iter().map(|looked| looked.id.clone()).collect();
    let ids: Vec<Option<String>> =
        match inner.admit(&peer, &asked, &looked, revision, session, held, deadline)? {
            Admitted::Granted(ids) => ids,
            Admitted::Approved => {
                inner.answered(Decision::AllowOnce, session, None, revision, &[], &[]);
                unpicked()
            }
            Admitted::Wait {
                id,
                answer,
                grantable,
            } => {
                // On an unlocked vault, only the terminal path has news.
                if v >= 2
                    && (held.is_some() || inner.terminal_on())
                    && tell_waiting(inner, stream, id, "approval", deadline).is_err()
                {
                    inner.withdraw(id, "cancelled", false);
                    return Err(failed("the requesting program went away"));
                }
                let (decision, picks) = wait(inner, id, &answer, stream, v, deadline)?;
                if decision == Decision::Deny {
                    inner.answered(decision, session, None, revision, &[], &[]);
                    return Err(denied("denied in the panel"));
                }
                let ids = picked(&looked, &picks)?;
                inner.answered(decision, session, grantable, revision, &looked, &ids);
                ids
            }
        };
    // The client may have exec'd another program while it waited.
    if !peer.is_unchanged(PeerContext::capture(peer.uid, peer.pid)) {
        return Err(failed("the requesting program changed while it waited"));
    }
    let mut writer = stream;
    writer
        .write_all(format!("{{\"v\":{v},\"type\":\"approved\"}}\n").as_bytes())
        .and_then(|_| writer.flush())
        .map_err(|_| failed("the requesting program went away"))?;
    match read_message(stream)? {
        ClientMessage::Ready { v: ready } if ready == v => {}
        _ => return Err(failed("expected ready")),
    }
    if !peer.is_unchanged_after_hardening() {
        return Err(failed("the requesting program changed while it waited"));
    }
    if !inner.is_current(session) {
        return Err(failed(inner.stale_reason()));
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
    for (looked, id) in looked.iter().zip(&ids) {
        let named = || {
            format!(
                "bw://{}/{}",
                visible_text(&looked.shown),
                visible_text(&looked.field.name())
            )
        };
        let Some(id) = id.as_deref() else {
            if !looked.candidates.is_empty() {
                return Err(failed(looked.problem.clone()));
            }
            return Err(failed(format!("{}: {}", named(), looked.problem)));
        };
        let value = store
            .reference(id, &looked.field, now)
            .map_err(|why| failed(format!("{}: {why}", named())))?;
        values.push(value);
    }
    drop(store);
    Ok(resolved_line(&values, v))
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

fn read_message(stream: &UnixStream) -> Result<ClientMessage, Refusal> {
    let line = read_line(stream, MAX_MESSAGE as usize)?;
    serde_json::from_slice(&line).map_err(|_| failed("malformed request"))
}

/// After `pending`: the helper's view, then one `unlock` or `authorize`,
/// read for as long as typing a PIN may take. `stop` binds it to the socket
/// it came on.
fn terminal_session(
    inner: &Inner,
    stream: &UnixStream,
    stop: &AtomicBool,
) -> Result<Zeroizing<String>, Refusal> {
    let mut writer = stream;
    writer
        .write_all(format!("{}\n", inner.pending_line()).as_bytes())
        .and_then(|_| writer.flush())
        .map_err(|_| failed("the requesting program went away"))?;
    let _ = stream.set_read_timeout(Some(REQUEST_LIFETIME));
    let follow = parse_follow_up(&read_line(stream, MAX_FOLLOW_UP)?)?;
    let _ = stream.set_read_timeout(Some(IO_TIMEOUT));
    let reply = inner.terminal_auth(follow, stop)?;
    Ok(Zeroizing::new(format!(
        "{{\"v\":{PROTOCOL},\"type\":\"{reply}\"}}"
    )))
}

/// One line from the client, without its newline, at most `max` bytes with
/// it, into a buffer that wipes itself and never grows. It peeks and takes
/// only up to the newline, so nothing sent behind it (a PIN after `pending`)
/// passes through a buffer that is not wiped.
fn read_line(mut stream: &UnixStream, max: usize) -> Result<Zeroizing<Vec<u8>>, Refusal> {
    let mut line = Zeroizing::new(Vec::with_capacity(max));
    let mut chunk = Zeroizing::new([0u8; 4096]);
    loop {
        let room = (max - line.len()).min(chunk.len());
        if room == 0 {
            return Err(failed("the request was cut off or too long"));
        }
        let flags = rustix::net::RecvFlags::PEEK;
        let peeked = match rustix::net::recv(stream, &mut chunk[..room], flags) {
            Ok((peeked, _)) => peeked,
            Err(rustix::io::Errno::INTR) => continue,
            Err(_) => return Err(failed("no request arrived in time")),
        };
        let n = peeked;
        if n == 0 {
            return Err(failed("the request was cut off or too long"));
        }
        let newline = chunk[..n].iter().position(|b| *b == b'\n');
        let take = newline.map_or(n, |at| at + 1);
        stream
            .read_exact(&mut chunk[..take])
            .map_err(|_| failed("no request arrived in time"))?;
        line.extend_from_slice(&chunk[..newline.unwrap_or(n)]);
        if newline.is_some() {
            return Ok(line);
        }
    }
}

/// What a card's answer settles, if anything.
fn settled(answer: Answer) -> Option<Result<(Decision, Picks), Refusal>> {
    match answer {
        Answer::Decision(decision, picks) => Some(Ok((decision, picks))),
        Answer::TerminalApproved => Some(Ok((Decision::AllowOnce, Picks::new()))),
        Answer::Refused(reason) => Some(Err(denied(reason))),
        Answer::Unavailable => None,
    }
}

/// Waits for the card's answer while the client is still there, until
/// `deadline`. A v2 client is told when only a terminal can answer.
fn wait(
    inner: &Inner,
    id: u64,
    answer: &Receiver<Answer>,
    stream: &UnixStream,
    v: u8,
    deadline: Instant,
) -> Result<(Decision, Picks), Refusal> {
    loop {
        match answer.recv_timeout(POLL) {
            Ok(Answer::Unavailable) => {
                if v >= 2 && tell_waiting(inner, stream, id, "approval", deadline).is_err() {
                    inner.withdraw(id, "cancelled", false);
                    return Err(failed("cancelled"));
                }
            }
            Ok(told) => return settled(told).unwrap_or_else(|| Err(failed(inner.stale_reason()))),
            Err(RecvTimeoutError::Disconnected) => return Err(failed(inner.stale_reason())),
            Err(RecvTimeoutError::Timeout) => {
                let expired = Instant::now() >= deadline;
                if !expired && !client_gone(stream) {
                    continue;
                }
                let reason = if expired { "timeout" } else { "cancelled" };
                if !inner.withdraw(id, reason, expired) {
                    // Answered as it was withdrawn.
                    while let Ok(told) = answer.try_recv() {
                        if let Some(result) = settled(told) {
                            return result;
                        }
                    }
                    return Err(failed(inner.stale_reason()));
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

/// Waits, held, for the vault to be unlocked while the client is still
/// there, until `deadline`; the session it was unlocked in. The standing
/// prompt's deadline is enforced by whichever held request looks first.
fn wait_for_unlock(
    inner: &Inner,
    id: u64,
    wake: &Receiver<Wake>,
    stream: &UnixStream,
    v: u8,
    deadline: Instant,
) -> Result<u64, Refusal> {
    let drained = || {
        while let Ok(told) = wake.try_recv() {
            match told {
                Wake::Unlocked(session) => return Ok(session),
                Wake::Refused(reason) => return Err(denied(reason)),
                Wake::Unavailable => {}
            }
        }
        Err(failed(inner.stale_reason()))
    };
    loop {
        match wake.recv_timeout(POLL) {
            Ok(Wake::Unlocked(session)) => return Ok(session),
            Ok(Wake::Refused(reason)) => return Err(denied(reason)),
            Ok(Wake::Unavailable) => {
                if v >= 2 && tell_waiting(inner, stream, id, "unlock", deadline).is_err() {
                    inner.unhold(id, false);
                    return Err(failed("cancelled"));
                }
            }
            Err(RecvTimeoutError::Disconnected) => return Err(failed(inner.stale_reason())),
            Err(RecvTimeoutError::Timeout) => {
                {
                    let mut state = inner.state.lock().unwrap();
                    inner.expire_due(&mut state, Instant::now());
                }
                if Instant::now() >= deadline {
                    if inner.unhold(id, true) {
                        return Err(denied("the vault was not unlocked in time"));
                    }
                    return drained();
                }
                if !client_gone(stream) {
                    continue;
                }
                if inner.unhold(id, false) {
                    return Err(failed("cancelled"));
                }
                // Woken or refused as it went.
                return drained();
            }
        }
    }
}

/// `{"v":2,"type":"waiting",..}`: what request `id` waits for now, and who
/// can answer it.
fn tell_waiting(
    inner: &Inner,
    mut stream: &UnixStream,
    id: u64,
    what: &str,
    deadline: Instant,
) -> std::io::Result<()> {
    let (desktop, terminal) = inner.state.lock().unwrap().surfaces(id);
    let line = format!(
        "{{\"v\":{PROTOCOL},\"type\":\"waiting\",\"id\":{id},\"for\":\"{what}\",\"desktop\":{desktop},\"terminal\":{terminal},\"remainingMs\":{}}}\n",
        remaining_ms(deadline)
    );
    stream
        .write_all(line.as_bytes())
        .and_then(|_| stream.flush())
}

fn remaining_ms(deadline: Instant) -> u64 {
    deadline
        .saturating_duration_since(Instant::now())
        .as_millis()
        .try_into()
        .unwrap_or(u64::MAX)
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

/// `{"v":2,"type":"resolved","values":[..]}`, in the client's version `v`,
/// with each value hex-encoded, built in one buffer sized up front so no copy
/// is left unwiped.
fn resolved_line(values: &[Zeroizing<String>], v: u8) -> Zeroizing<String> {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let head = format!("{{\"v\":{v},\"type\":\"resolved\",\"values\":[");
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
    use std::io::{BufRead, BufReader};

    #[test]
    fn values_are_hex_encoded_in_one_buffer() {
        let line = resolved_line(
            &[
                Zeroizing::new("a\"\n".into()),
                Zeroizing::new(String::new()),
            ],
            1,
        );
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

    /// A server whose socket is open on an abstract address, so nothing is
    /// bound in the real runtime directory; its events and its address.
    fn opened() -> (
        Server,
        Receiver<Zeroizing<String>>,
        std::os::unix::net::SocketAddr,
    ) {
        use std::os::linux::net::SocketAddrExt;
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        let (events, lines) = mpsc::channel();
        let server = Server::new(Arc::default(), events);
        let name = format!(
            "qs-bitwarden-vault-test-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        );
        let address = std::os::unix::net::SocketAddr::from_abstract_name(name).unwrap();
        let listener = UnixListener::bind_addr(&address).unwrap();
        let accept = listener.try_clone().unwrap();
        let stop = Arc::new(AtomicBool::new(false));
        let thread = {
            let (stop, inner) = (Arc::clone(&stop), Arc::clone(&server.inner));
            thread::spawn(move || accept_loop(accept, stop, inner))
        };
        server.inner.state.lock().unwrap().open = Some(Listening {
            path: PathBuf::from("/nonexistent/qs-bitwarden-vault-test"),
            identity: (0, 0),
            listener,
            stop,
            thread,
        });
        (server, lines, address)
    }

    fn events(lines: &Receiver<Zeroizing<String>>) -> Vec<Value> {
        lines
            .try_iter()
            .map(|line| serde_json::from_str(&line).unwrap())
            .collect()
    }

    fn peer() -> PeerContext {
        PeerContext::new(1000, 4242, 7, "/usr/bin/env").unwrap()
    }

    fn asked() -> Asked {
        Asked {
            mode: Mode::Read,
            refs: vec![("Bank".into(), RefField::Password)],
            command: None,
        }
    }

    fn hold(server: &Server, deadline: Instant) -> Result<(u64, Receiver<Wake>), Refusal> {
        match server
            .inner
            .arrive(&peer(), &asked(), &AtomicBool::new(false), deadline)?
        {
            Arrival::Held { id, wake } => Ok((id, wake)),
            Arrival::Unlocked(_) => panic!("not held"),
        }
    }

    #[test]
    fn raise_cooldown_escalates_and_resets_on_unlock() {
        let now = Instant::now();
        let mut raise = Raise::default();
        let after = |raise: &mut Raise| {
            raise.refused(now);
            raise.cooldown_until.unwrap() - now
        };
        let secs = |n| Duration::from_secs(n);
        assert_eq!(
            [
                after(&mut raise),
                after(&mut raise),
                after(&mut raise),
                after(&mut raise)
            ],
            [secs(30), secs(120), secs(300), secs(300)]
        );
        raise.unlocked();
        assert_eq!(raise.cooling(now), None);
        assert_eq!(after(&mut raise), secs(30));
    }

    #[test]
    fn a_lock_keeps_strikes_and_cooldown() {
        let (server, _lines, _) = opened();
        let set = |state: &mut State| {
            state.strikes = 2;
            state.cooldown_until = Some(Instant::now() + COOLDOWN);
            state.raise.refused(Instant::now());
        };
        set(&mut server.inner.state.lock().unwrap());
        server.lock();
        {
            let state = server.inner.state.lock().unwrap();
            assert!(state.open.is_some(), "a lock leaves the socket open");
            assert_eq!(state.vault, Vault::Locked);
            assert_eq!(state.strikes, 2);
            assert!(state.cooldown_until.is_some());
            assert_eq!(state.raise.dismissals, 1);
            assert!(state.raise.cooldown_until.is_some());
        }
        server.close("disabled");
        let state = server.inner.state.lock().unwrap();
        assert!(state.open.is_none());
        assert_eq!(state.strikes, 0);
        assert!(state.cooldown_until.is_none());
        assert_eq!(state.raise.dismissals, 0);
        assert!(state.raise.cooldown_until.is_none());
    }

    #[test]
    fn a_held_request_becomes_the_card_under_its_id() {
        let (server, lines, address) = opened();
        server.lock();
        let next = |kind: &str, id: Option<u64>| -> Value {
            loop {
                let line = lines.recv_timeout(Duration::from_secs(5)).unwrap();
                let event: Value = serde_json::from_str(&line).unwrap();
                if event["type"] == kind && id.is_none_or(|id| event["id"] == id) {
                    return event;
                }
            }
        };
        let connect = |v: u8| {
            let client = UnixStream::connect_addr(&address).unwrap();
            client
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            let request = json!({ "v": v, "type": "resolve", "mode": "read",
                                  "refs": [{ "item": "Bank", "field": "password" }] });
            (&client)
                .write_all(format!("{request}\n").as_bytes())
                .unwrap();
            client
        };
        let read = |reader: &mut BufReader<&UnixStream>| -> std::io::Result<Value> {
            let mut line = String::new();
            reader.read_line(&mut line)?;
            Ok(serde_json::from_str(&line).unwrap())
        };

        let client = connect(2);
        let mut reader = BufReader::new(&client);
        let waiting = read(&mut reader).unwrap();
        assert_eq!(
            (
                waiting["v"].as_u64(),
                waiting["type"].as_str(),
                waiting["for"].as_str()
            ),
            (Some(2), Some("waiting"), Some("unlock")),
            "{waiting}"
        );
        let id = waiting["id"].as_u64().unwrap();
        let raised = next("secretUnlockRequest", None);
        assert_eq!(
            (raised["id"].as_u64(), raised["held"].as_u64()),
            (Some(id), Some(1)),
            "{raised}"
        );
        assert_eq!(
            raised["refs"],
            json!([{ "item": "Bank", "field": "password" }])
        );

        // A version 1 client joins the same prompt, and is told nothing.
        let old = connect(1);
        let mut old_reader = BufReader::new(&old);
        let joined = next("secretUnlockRequest", None);
        assert_eq!(
            (joined["id"].as_u64(), joined["held"].as_u64()),
            (Some(id), Some(2))
        );
        old.set_read_timeout(Some(POLL * 2)).unwrap();
        assert!(read(&mut old_reader).is_err(), "no waiting line for v1");

        server.configure(true, 0, Vault::Unlocked, None);
        let approval = read(&mut reader).unwrap();
        assert_eq!(
            (approval["for"].as_str(), approval["id"].as_u64()),
            (Some("approval"), Some(id)),
            "{approval}"
        );
        let card = next("secretRequest", Some(id));
        assert!(card["deadlineMs"].as_u64().unwrap() < REQUEST_LIFETIME.as_millis() as u64);
        server.decide(id, Decision::Deny, BTreeMap::new());
        let denied = read(&mut reader).unwrap();
        assert_eq!(
            (denied["v"].as_u64(), denied["type"].as_str()),
            (Some(2), Some("denied"))
        );

        // The v1 client is answered in its own version.
        old.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        server.close("disabled");
        let refused = read(&mut old_reader).unwrap();
        assert_eq!(
            (refused["v"].as_u64(), refused["type"].as_str()),
            (Some(1), Some("error"))
        );
    }

    #[test]
    fn a_dismissed_unlock_refuses_what_it_held_with_one_strike() {
        let (server, _lines, _) = opened();
        server.lock();
        let deadline = Instant::now() + REQUEST_LIFETIME;
        let (id, first) = hold(&server, deadline).ok().unwrap();
        let (_, second) = hold(&server, deadline).ok().unwrap();
        // Only a denial answers a prompt: nothing is approved unseen.
        server.decide(id, Decision::AllowOnce, BTreeMap::new());
        assert!(first.try_recv().is_err());
        server.decide(id, Decision::Deny, BTreeMap::new());
        for wake in [first, second] {
            assert!(matches!(
                wake.try_recv(),
                Ok(Wake::Refused("the unlock was dismissed"))
            ));
        }
        assert_eq!(server.inner.state.lock().unwrap().strikes, 1);
        let Err(Refusal::Denied(why)) = hold(&server, deadline) else {
            panic!("not refused");
        };
        assert!(
            why.contains("its unlock was just dismissed; try again in 30s"),
            "{why}"
        );
        server.close("disabled");
    }

    #[test]
    fn an_expired_unlock_refuses_what_it_held() {
        let (server, lines, _) = opened();
        server.lock();
        let (id, wake) = hold(&server, Instant::now()).ok().unwrap();
        // The next request finds the prompt expired, and the cooldown it left.
        assert!(hold(&server, Instant::now() + REQUEST_LIFETIME).is_err());
        assert!(matches!(
            wake.try_recv(),
            Ok(Wake::Refused("the vault was not unlocked in time"))
        ));
        let closed = events(&lines).pop().unwrap();
        assert_eq!(
            (closed["type"].as_str(), closed["id"].as_u64()),
            (Some("secretRequestClosed"), Some(id))
        );
        server.close("disabled");
    }

    #[test]
    fn a_lock_while_locked_keeps_held_requests() {
        let (server, lines, _) = opened();
        server.lock();
        let (id, wake) = hold(&server, Instant::now() + REQUEST_LIFETIME)
            .ok()
            .unwrap();
        events(&lines);
        server
            .inner
            .state
            .lock()
            .unwrap()
            .pending
            .get_mut(&id)
            .unwrap()
            .approved = true;
        server.lock();
        assert!(matches!(wake.try_recv(), Err(mpsc::TryRecvError::Empty)));
        assert!(!events(&lines)
            .iter()
            .any(|event| event["type"] == "secretRequestClosed"));
        let state = server.inner.state.lock().unwrap();
        assert_eq!(state.held(), 1);
        assert_eq!(
            state.raise.standing.as_ref().map(|standing| standing.id),
            Some(id)
        );
        assert_eq!(state.strikes, 0);
        assert!(!state.pending[&id].approved, "approved for another unlock");
    }

    #[test]
    fn terminal_backoff_doubles_caps_and_resets() {
        let now = Instant::now();
        let mut guard = TerminalGuard::default();
        let mut waits = Vec::new();
        for _ in 0..11 {
            guard.begin(now).ok().unwrap();
            guard.end(TerminalOutcome::Wrong, true, now);
            waits.push(guard.retry_in(now));
            // Refused until the wait is over, and one at a time.
            assert!(matches!(guard.begin(now), Err(Refusal::Retry(..))));
            guard.retry_at = Some(now);
        }
        assert_eq!(waits, [1, 2, 4, 8, 16, 32, 64, 128, 256, 300, 300]);
        guard.begin(now).ok().unwrap();
        assert!(matches!(guard.begin(now), Err(Refusal::Denied(_))));
        guard.end(TerminalOutcome::Failed, true, now);
        assert_eq!(guard.failures, 11, "a failed check is not a wrong guess");
        assert_eq!(
            guard.retry_in(now),
            300,
            "but it still waits out the backoff"
        );
        guard.retry_at = Some(now);
        guard.begin(now).ok().unwrap();
        guard.end(TerminalOutcome::Ok, true, now);
        guard.begin(now).ok().unwrap();
        guard.end(TerminalOutcome::Wrong, true, now);
        assert_eq!(guard.retry_in(now), 1);
    }

    #[test]
    fn unlock_messages_are_hex_and_bounded() {
        let parsed = |line: &str| parse_follow_up(line.as_bytes()).ok();
        let unlock =
            parsed(r#"{"v":2,"type":"unlock","method":"pin","secret":"31323334"}"#).unwrap();
        assert_eq!(
            (unlock.request, unlock.method, unlock.secret.as_str()),
            (None, Method::Pin, "1234")
        );
        let authorize =
            parsed(r#"{"v":2,"type":"authorize","id":7,"method":"password","secret":"c3a9"}"#)
                .unwrap();
        assert_eq!(
            (
                authorize.request,
                authorize.method,
                authorize.secret.as_str()
            ),
            (Some(7), Method::Password, "é")
        );
        let longest = "61".repeat(MAX_SECRET);
        assert!(parsed(&format!(
            r#"{{"v":2,"type":"unlock","method":"pin","secret":"{longest}"}}"#
        ))
        .is_some());
        for bad in [
            format!(r#"{{"v":2,"type":"unlock","method":"pin","secret":"{longest}61"}}"#),
            r#"{"v":2,"type":"unlock","method":"pin","secret":""}"#.into(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"313"}"#.into(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"3G"}"#.into(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"3A"}"#.into(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"ff"}"#.into(),
            // Escaped: not hex as sent, and not borrowable either.
            format!(
                r#"{{"v":2,"type":"unlock","method":"pin","secret":"{e}0033{e}0031"}}"#,
                e = "\\u"
            ),
            r#"{"v":2,"type":"unlock","method":"face","secret":"31"}"#.into(),
            r#"{"v":2,"type":"unlock","id":7,"method":"pin","secret":"31"}"#.into(),
            r#"{"v":2,"type":"authorize","method":"pin","secret":"31"}"#.into(),
            r#"{"v":1,"type":"unlock","method":"pin","secret":"31"}"#.into(),
            r#"{"v":2,"type":"unlock","method":"pin","secret":"31","x":1}"#.into(),
        ] {
            assert!(parsed(&bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn a_terminal_unlock_is_handed_to_the_panel_by_name() {
        let (server, lines, address) = opened();
        server.lock();
        server.configure(true, 0, Vault::Locked, Some(TerminalCaps { pin: true }));
        let client = UnixStream::connect_addr(&address).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let mut reader = BufReader::new(&client);
        let mut read = || {
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            serde_json::from_str::<Value>(&line).unwrap()
        };
        (&client)
            .write_all(b"{\"v\":2,\"type\":\"pending\"}\n")
            .unwrap();
        let pending = read();
        assert_eq!(
            pending,
            json!({ "v": 2, "type": "pending", "vault": "locked", "terminal": true,
                    "methods": ["pin", "password"], "retryInSec": 0, "requests": [] })
        );
        (&client)
            .write_all(
                b"{\"v\":2,\"type\":\"unlock\",\"method\":\"pin\",\"secret\":\"31323334\"}\n",
            )
            .unwrap();
        let auth = loop {
            let line = lines.recv_timeout(Duration::from_secs(5)).unwrap();
            let event: Value = serde_json::from_str(&line).unwrap();
            if event["type"] == "secretTerminalAuth" {
                break event;
            }
        };
        assert_eq!(
            (auth["request"].clone(), auth["method"].as_str()),
            (Value::Null, Some("pin"))
        );
        let name = auth["name"].as_str().unwrap().to_owned();
        assert!(name.starts_with("term"));
        assert_eq!(
            server.inner.store.lock().unwrap().secret(&name),
            Some("1234")
        );
        server.terminal_result(
            auth["auth"].as_u64().unwrap(),
            TerminalOutcome::Ok,
            None,
            None,
        );
        assert_eq!(read(), json!({ "v": 2, "type": "unlocked" }));
        assert_eq!(server.inner.store.lock().unwrap().secret(&name), None);
        server.close("disabled");
    }

    #[test]
    fn a_held_request_approved_from_a_terminal_skips_the_card() {
        let (server, lines, address) = opened();
        server.lock();
        let caps = Some(TerminalCaps { pin: true });
        server.configure(true, 0, Vault::Locked, caps);
        let next = |kind: &str| -> Value {
            loop {
                let line = lines.recv_timeout(Duration::from_secs(5)).unwrap();
                let event: Value = serde_json::from_str(&line).unwrap();
                assert_ne!(event["type"], "secretRequest", "no card: {event}");
                if event["type"] == kind {
                    return event;
                }
            }
        };
        let connect = |line: &str| {
            let client = UnixStream::connect_addr(&address).unwrap();
            client
                .set_read_timeout(Some(Duration::from_secs(5)))
                .unwrap();
            (&client).write_all(format!("{line}\n").as_bytes()).unwrap();
            client
        };
        let read = |reader: &mut BufReader<&UnixStream>| {
            let mut line = String::new();
            reader.read_line(&mut line).unwrap();
            serde_json::from_str::<Value>(&line).unwrap()
        };

        let asker = connect(
            r#"{"v":2,"type":"resolve","mode":"read","refs":[{"item":"Bank","field":"password"}]}"#,
        );
        let mut asking = BufReader::new(&asker);
        let waiting = read(&mut asking);
        let id = waiting["id"].as_u64().unwrap();
        assert_eq!(
            (waiting["desktop"].as_bool(), waiting["terminal"].as_bool()),
            (Some(true), Some(true))
        );
        // The screen is locked: only a terminal can answer, and it is told.
        next("secretUnlockRequest");
        server.unavailable(id);
        let waiting = read(&mut asking);
        assert_eq!(
            (waiting["for"].as_str(), waiting["desktop"].as_bool()),
            (Some("unlock"), Some(false))
        );

        let terminal = connect(r#"{"v":2,"type":"pending"}"#);
        let mut answering = BufReader::new(&terminal);
        let pending = read(&mut answering);
        assert_eq!(
            pending["requests"],
            json!([{ "id": id, "mode": "read", "processPath": pending["requests"][0]["processPath"],
                     "command": null, "items": [{ "item": "Bank", "field": "password" }],
                     "remainingMs": pending["requests"][0]["remainingMs"] }])
        );
        (&terminal)
            .write_all(
                format!(
                    r#"{{"v":2,"type":"authorize","id":{id},"method":"pin","secret":"31323334"}}"#
                )
                .as_bytes(),
            )
            .unwrap();
        (&terminal).write_all(b"\n").unwrap();
        let auth = next("secretTerminalAuth");
        assert_eq!(auth["request"].as_u64(), Some(id));
        server.terminal_result(
            auth["auth"].as_u64().unwrap(),
            TerminalOutcome::Ok,
            None,
            None,
        );
        assert_eq!(read(&mut answering)["type"], "authorized");

        server.configure(true, 0, Vault::Unlocked, caps);
        assert_eq!(read(&mut asking)["type"], "approved");
        let approved = next("secretTerminalApproved");
        assert_eq!(approved["id"].as_u64(), Some(id));
        assert_eq!(approved["items"][0]["item"], "Bank");
        server.close("disabled");
    }

    /// Two items named "Twin" (passwords "pb" and "pc") and a "Bank" ("pa"),
    /// on an unlocked vault with a 60 s window.
    fn twins() -> (
        Server,
        Receiver<Zeroizing<String>>,
        std::os::unix::net::SocketAddr,
    ) {
        let (server, lines, address) = opened();
        let read = r#"{"items":[{"id":"a","name":"Bank","login":{"password":"pa"}},
            {"id":"b","name":"Twin","login":{"password":"pb"}},
            {"id":"c","name":"Twin","login":{"password":"pc"}}],"sshKeys":[]}"#;
        server
            .inner
            .store
            .lock()
            .unwrap()
            .strip_vault(read, true)
            .unwrap();
        server.configure(true, 60, Vault::Unlocked, None);
        (server, lines, address)
    }

    fn resolve(address: &std::os::unix::net::SocketAddr, refs: Value) -> UnixStream {
        let client = UnixStream::connect_addr(address).unwrap();
        client
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        let request = json!({ "v": 2, "type": "resolve", "mode": "read", "refs": refs });
        (&client)
            .write_all(format!("{request}\n").as_bytes())
            .unwrap();
        client
    }

    /// The client's last line, after "ready" if it was approved.
    fn outcome(client: &UnixStream) -> Value {
        let mut reader = BufReader::new(client);
        let mut line = String::new();
        reader.read_line(&mut line).unwrap();
        let first: Value = serde_json::from_str(&line).unwrap();
        if first["type"] != "approved" {
            return first;
        }
        (&*client)
            .write_all(b"{\"v\":2,\"type\":\"ready\"}\n")
            .unwrap();
        line.clear();
        reader.read_line(&mut line).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn card(lines: &Receiver<Zeroizing<String>>) -> Value {
        loop {
            let line = lines.recv_timeout(Duration::from_secs(5)).unwrap();
            let event: Value = serde_json::from_str(&line).unwrap();
            if event["type"] == "secretRequest" {
                return event;
            }
        }
    }

    fn picks(entries: &[(&str, &str)]) -> BTreeMap<String, String> {
        entries
            .iter()
            .map(|(at, id)| ((*at).to_owned(), (*id).to_owned()))
            .collect()
    }

    #[test]
    fn a_name_several_items_share_gives_the_item_picked_on_the_card() {
        let (server, lines, address) = twins();
        let twin = json!([{ "item": "Twin", "field": "password" }]);

        let client = resolve(&address, twin.clone());
        let shown = card(&lines);
        assert_eq!(
            shown["items"][0]["candidates"],
            json!(["b", "c"]),
            "{shown}"
        );
        let id = shown["id"].as_u64().unwrap();
        server.decide(id, Decision::AllowOnce, picks(&[("0", "c")]));
        assert_eq!(outcome(&client)["values"], json!(["7063"]));

        // Only one of the items the card offered.
        let client = resolve(&address, twin.clone());
        let id = card(&lines)["id"].as_u64().unwrap();
        server.decide(id, Decision::AllowOnce, picks(&[("0", "a")]));
        let refused = outcome(&client);
        assert_eq!(refused["type"], "error", "{refused}");

        // Approved with no pick (as the panel's auto-approval does): refused,
        // saying what to use instead.
        let client = resolve(&address, twin);
        let id = card(&lines)["id"].as_u64().unwrap();
        server.decide(id, Decision::AllowOnce, BTreeMap::new());
        assert_eq!(
            outcome(&client)["reason"],
            "more than one item is named Twin: use the item id (Ctrl+K \u{2192} Copy bw:// reference in the panel)"
        );
        server.close("disabled");
    }

    #[test]
    fn a_grant_answers_again_with_the_item_picked() {
        let (server, lines, address) = twins();
        let client = resolve(
            &address,
            json!([{ "item": "Twin", "field": "password" }, { "item": "Bank", "field": "password" }]),
        );
        let shown = card(&lines);
        assert_eq!(shown["grantOffered"], true, "{shown}");
        let id = shown["id"].as_u64().unwrap();
        server.decide(id, Decision::AllowWindow, picks(&[("0", "b")]));
        assert_eq!(outcome(&client)["values"], json!(["7062", "7061"]));

        // The same request, its references in another order: no card.
        let client = resolve(
            &address,
            json!([{ "item": "Bank", "field": "password" }, { "item": "Twin", "field": "password" }]),
        );
        assert_eq!(outcome(&client)["values"], json!(["7061", "7062"]));
        assert!(
            lines
                .try_iter()
                .all(|line| !line.contains("\"secretRequest\"")),
            "no card"
        );
        server.close("disabled");
    }

    #[test]
    fn a_terminal_is_told_it_cannot_pick() {
        let (server, lines, address) = twins();
        server.configure(true, 60, Vault::Unlocked, Some(TerminalCaps { pin: true }));
        let client = resolve(&address, json!([{ "item": "Twin", "field": "password" }]));
        let id = card(&lines)["id"].as_u64().unwrap();
        let terminal = UnixStream::connect_addr(&address).unwrap();
        terminal
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        (&terminal)
            .write_all(b"{\"v\":2,\"type\":\"pending\"}\n")
            .unwrap();
        let mut reader = BufReader::new(&terminal);
        let mut line = String::new();
        reader.read_line(&mut line).unwrap();
        let pending: Value = serde_json::from_str(&line).unwrap();
        let why = ambiguous("Twin");
        assert_eq!(
            pending["requests"][0]["items"][0]["problem"],
            json!(why),
            "{pending}"
        );
        (&terminal)
            .write_all(
                format!(
                    "{{\"v\":2,\"type\":\"authorize\",\"id\":{id},\"method\":\"pin\",\"secret\":\"31\"}}\n"
                )
                .as_bytes(),
            )
            .unwrap();
        line.clear();
        reader.read_line(&mut line).unwrap();
        let refused: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(refused["reason"], json!(why), "{refused}");
        drop(client);
        server.close("disabled");
    }

    #[test]
    fn past_the_cap_a_shared_name_is_refused_unpicked() {
        let (server, _lines, _) = opened();
        let items: Vec<Value> = (0..=MAX_CANDIDATES)
            .map(|n| json!({ "id": format!("t{n}"), "name": "Twin" }))
            .collect();
        let read = json!({ "items": items, "sshKeys": [] }).to_string();
        server
            .inner
            .store
            .lock()
            .unwrap()
            .strip_vault(&read, true)
            .unwrap();
        let (looked, _) = server.inner.look_up(&Asked {
            mode: Mode::Read,
            refs: vec![("Twin".into(), RefField::Password)],
            command: None,
        });
        assert!(looked[0].candidates.is_empty());
        assert_eq!(looked[0].problem, "more than one item has this name");
    }
}
