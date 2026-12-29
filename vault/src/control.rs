//! The panel's requests, one JSON object per line on stdin. Strict: unknown
//! fields, types and versions are refused.

use serde::Deserialize;
use std::collections::BTreeMap;

pub const PROTOCOL: u8 = 1;
/// A save carries the item in `env`, and the list read's filter is the
/// longest script; 4 MiB is far past both.
pub const MAX_LINE: usize = 4 * 1024 * 1024;

#[derive(Debug, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase", deny_unknown_fields)]
pub enum Request {
    Hello {
        v: u8,
    },
    /// Run `argv` as the panel would, with `BW_SESSION` or a held secret
    /// added to its environment by name (`inject`), and deal with its stdout
    /// as `capture` says.
    Exec {
        v: u8,
        id: u64,
        argv: Vec<String>,
        #[serde(default)]
        env: BTreeMap<String, Option<String>>,
        #[serde(default)]
        inject: BTreeMap<String, String>,
        #[serde(default)]
        capture: Option<String>,
        #[serde(default)]
        stdin: Option<String>,
        /// Not tracked and not killed: outlives this helper (an unload's
        /// `bw lock`).
        #[serde(default)]
        detach: bool,
    },
    Kill {
        v: u8,
        id: u64,
    },
    /// Drop the session key, every item, and every held secret except those
    /// named in `keep` (a lock still running with its own copy of the key).
    Forget {
        v: u8,
        #[serde(default)]
        keep: Vec<String>,
    },
    /// Copy the session key into a named secret, so a run queued now (a
    /// lock) uses this key even after `forget` or a newer unlock.
    HoldSession {
        v: u8,
        name: String,
    },
    ForgetSecret {
        v: u8,
        name: String,
    },
    /// Drop one item, once the vault no longer has it (deleted or trashed):
    /// nothing else would, until the next full list.
    ForgetItem {
        v: u8,
        id: String,
    },
    /// One item in full, for the edit view.
    Item {
        v: u8,
        q: u64,
        id: String,
    },
    /// Put a login's password on the clipboard without it reaching the panel.
    CopyPassword {
        v: u8,
        q: u64,
        id: String,
        #[serde(rename = "clearSec")]
        clear_sec: u32,
    },
    /// One secret value of an item, for display while the user has it
    /// revealed. `field` names it (`store::SecretField`); anything not on
    /// that list is answered with a failure.
    Field {
        v: u8,
        q: u64,
        id: String,
        field: String,
    },
    /// As `copyPassword`, for any value `field` can name.
    CopyField {
        v: u8,
        q: u64,
        id: String,
        field: String,
        #[serde(rename = "clearSec")]
        clear_sec: u32,
    },
    /// Type a login's username, Tab and password into the focused window
    /// with `wtype`, without either reaching the panel. Answered once `wtype`
    /// has finished, so success means it typed everything.
    AutoType {
        v: u8,
        q: u64,
        id: String,
    },
    Totp {
        v: u8,
        q: u64,
        id: String,
    },
    Search {
        v: u8,
        q: u64,
        query: String,
    },
    /// The vault health audit (`audit::audit`): ids and findings, never a
    /// password or anything derived from one.
    Audit {
        v: u8,
        q: u64,
    },
    /// The first five hex digits of each login password's SHA-1, sorted and
    /// each once, for the breach check the user asked for.
    BreachPrefixes {
        v: u8,
        q: u64,
    },
    /// The range API's answers (prefix -> body) for those prefixes: which
    /// items' passwords are in them is worked out here.
    BreachMatch {
        v: u8,
        q: u64,
        ranges: BTreeMap<String, String>,
    },
    /// The list read staged under `stage` (a `vaultStage` capture's exit
    /// says which) becomes the store's items. Answered: a failure means
    /// that read is no longer the one staged, and nothing changed.
    CommitVault {
        v: u8,
        q: u64,
        stage: u64,
    },
    /// Drop the list read staged under `stage`: the panel will not show it.
    DiscardVault {
        v: u8,
        stage: u64,
    },
    /// Open or close the secret socket (`secret_socket`), with the window
    /// an "Approve for a while" answer lasts (0: never offered), and the
    /// vault's state: "locked" holds requests for an unlock, "unlocked"
    /// (once listed) sends them to the card. None is "unlocked".
    SecretSocket {
        v: u8,
        enabled: bool,
        #[serde(rename = "approvalWindowSec")]
        approval_window_sec: u32,
        #[serde(default)]
        vault: Option<String>,
        /// Present only while unlocking and approving from a terminal is on.
        #[serde(default)]
        terminal: Option<TerminalCaps>,
    },
    /// The desktop cannot answer secret request (or unlock prompt) `id`: the
    /// screen is locked.
    SecretUnavailable {
        v: u8,
        id: u64,
    },
    /// How the panel took the PIN or password a terminal sent as `auth`.
    SecretTerminalResult {
        v: u8,
        auth: u64,
        outcome: TerminalOutcome,
        #[serde(default)]
        attempts: Option<u32>,
        #[serde(default)]
        max: Option<u32>,
    },
    /// The user's answer to the secret request `id`, with the item picked
    /// on the card for each reference whose name several items share, by
    /// reference index ("0", "1", ..).
    SecretDecision {
        v: u8,
        id: u64,
        decision: Decision,
        #[serde(default)]
        picks: BTreeMap<String, String>,
    },
    /// Drop the grant `grant`, or every grant when there is none.
    SecretRevoke {
        v: u8,
        #[serde(default)]
        grant: Option<u64>,
    },
    /// Start or stop answering as a security key (`fido`), through the
    /// broker's socket.
    Passkeys {
        v: u8,
        enabled: bool,
    },
    /// The user's answer to the passkey request `id`: the account picked, or
    /// none for a refusal.
    PasskeyDecision {
        v: u8,
        id: u64,
        #[serde(default)]
        choice: Option<usize>,
    },
    Shutdown {
        v: u8,
    },
}

/// What the panel offers a terminal: the master password always, the PIN
/// when it is set up.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(deny_unknown_fields)]
pub struct TerminalCaps {
    #[serde(default)]
    pub pin: bool,
}

/// The panel's answer to a terminal's PIN or password.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum TerminalOutcome {
    /// Unlocked, or (on an unlocked vault) verified.
    Ok,
    Wrong,
    Failed,
}

/// An answer on the secret approval card.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Decision {
    Deny,
    AllowOnce,
    /// Approve, and the same request from the same program again without
    /// asking until the window ends (only where one was offered).
    AllowWindow,
}

impl Request {
    pub fn version(&self) -> u8 {
        match self {
            Self::Hello { v }
            | Self::Exec { v, .. }
            | Self::Kill { v, .. }
            | Self::Forget { v, .. }
            | Self::HoldSession { v, .. }
            | Self::ForgetSecret { v, .. }
            | Self::ForgetItem { v, .. }
            | Self::Item { v, .. }
            | Self::CopyPassword { v, .. }
            | Self::Field { v, .. }
            | Self::CopyField { v, .. }
            | Self::AutoType { v, .. }
            | Self::Totp { v, .. }
            | Self::Search { v, .. }
            | Self::Audit { v, .. }
            | Self::BreachPrefixes { v, .. }
            | Self::BreachMatch { v, .. }
            | Self::CommitVault { v, .. }
            | Self::DiscardVault { v, .. }
            | Self::SecretSocket { v, .. }
            | Self::SecretDecision { v, .. }
            | Self::SecretUnavailable { v, .. }
            | Self::SecretTerminalResult { v, .. }
            | Self::SecretRevoke { v, .. }
            | Self::Passkeys { v, .. }
            | Self::PasskeyDecision { v, .. }
            | Self::Shutdown { v } => *v,
        }
    }
}

/// What to do with a run's stdout.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Capture {
    /// Hand it to the panel.
    Plain,
    /// A session key (`bw unlock`, `bw login`, a remembered session): keep
    /// it; the panel learns only that there is one.
    Session,
    /// A vault read: keep the items, hand over the rest. Replaces the store.
    Vault,
    /// As `Vault`, but the items are staged: the store is replaced only when
    /// the panel commits the read (`Request::CommitVault`).
    /// With the id the read is staged under, given when it is asked for
    /// (0 as parsed).
    VaultStage(u64),
    /// A saved item: as `Vault`, but updates only the items it names.
    VaultMerge,
    /// Keep stdout as a named secret.
    Secret(String),
    /// Stdout is the `D` data of a `pinentry` answer (the panel's pinentry
    /// script prints it still encoded): decode it and keep it as a named
    /// secret, only when the run exited 0. The panel is told nothing of it.
    Pinentry(String),
}

impl Capture {
    pub fn parse(value: Option<&str>) -> Option<Self> {
        match value.unwrap_or("plain") {
            "plain" => Some(Self::Plain),
            "session" => Some(Self::Session),
            "vault" => Some(Self::Vault),
            "vaultStage" => Some(Self::VaultStage(0)),
            "vaultMerge" => Some(Self::VaultMerge),
            other => other
                .strip_prefix("secret:")
                .filter(|name| valid_name(name))
                .map(|name| Self::Secret(name.to_owned()))
                .or_else(|| {
                    other
                        .strip_prefix("pinentry:")
                        .filter(|name| valid_name(name))
                        .map(|name| Self::Pinentry(name.to_owned()))
                }),
        }
    }
}

/// A held value an `inject` entry names: `session` or `secret:<name>`.
pub enum Source<'a> {
    Session,
    Secret(&'a str),
}

pub fn parse_source(value: &str) -> Option<Source<'_>> {
    if value == "session" {
        return Some(Source::Session);
    }
    value
        .strip_prefix("secret:")
        .filter(|name| valid_name(name))
        .map(Source::Secret)
}

fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 64
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

pub fn valid_env_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= 128
        && !name.as_bytes()[0].is_ascii_digit()
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

pub fn parse(line: &str) -> Result<Request, &'static str> {
    if line.len() > MAX_LINE {
        return Err("line too long");
    }
    let request: Request = serde_json::from_str(line).map_err(|_| "malformed request")?;
    if request.version() != PROTOCOL {
        return Err("wrong protocol version");
    }
    Ok(request)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn requests_are_strict() {
        assert!(matches!(
            parse(r#"{"type":"hello","v":1}"#),
            Ok(Request::Hello { .. })
        ));
        assert!(parse(r#"{"type":"hello","v":2}"#).is_err());
        assert!(parse(r#"{"type":"hello","v":1,"extra":true}"#).is_err());
        assert!(parse(r#"{"type":"unknown","v":1}"#).is_err());
        assert!(matches!(
            parse(r#"{"type":"forgetItem","v":1,"id":"a"}"#),
            Ok(Request::ForgetItem { .. })
        ));
        assert!(parse(r#"{"type":"forgetItem","v":1,"id":"a","extra":1}"#).is_err());
        assert!(parse(r#"{"type":"forgetItem","v":2,"id":"a"}"#).is_err());
        assert!(matches!(
            parse(r#"{"type":"commitVault","v":1,"q":2,"stage":7}"#),
            Ok(Request::CommitVault { q: 2, stage: 7, .. })
        ));
        // A commit names the read it means.
        assert!(parse(r#"{"type":"commitVault","v":1,"q":2}"#).is_err());
        let exec = parse(
            r#"{"type":"exec","v":1,"id":3,"argv":["bw","status"],"inject":{"BW_SESSION":"session"},"env":{"A":"b","C":null}}"#,
        );
        assert!(matches!(exec, Ok(Request::Exec { id: 3, .. })));
    }

    #[test]
    fn secret_socket_requests_are_strict() {
        assert!(matches!(
            parse(r#"{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":120}"#),
            Ok(Request::SecretSocket {
                enabled: true,
                approval_window_sec: 120,
                ..
            })
        ));
        assert!(matches!(
            parse(r#"{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":0,"vault":"locked"}"#),
            Ok(Request::SecretSocket { vault: Some(vault), .. }) if vault == "locked"
        ));
        assert!(matches!(
            parse(
                r#"{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":0,"terminal":{"pin":true}}"#
            ),
            Ok(Request::SecretSocket {
                terminal: Some(TerminalCaps { pin: true }),
                ..
            })
        ));
        assert!(matches!(
            parse(
                r#"{"type":"secretTerminalResult","v":1,"auth":2,"outcome":"wrong","attempts":2,"max":5}"#
            ),
            Ok(Request::SecretTerminalResult {
                auth: 2,
                outcome: TerminalOutcome::Wrong,
                attempts: Some(2),
                max: Some(5),
                ..
            })
        ));
        assert!(matches!(
            parse(r#"{"type":"secretDecision","v":1,"id":3,"decision":"allowWindow"}"#),
            Ok(Request::SecretDecision {
                id: 3,
                decision: Decision::AllowWindow,
                ..
            })
        ));
        assert!(matches!(
            parse(r#"{"type":"secretDecision","v":1,"id":3,"decision":"allowOnce","picks":{"0":"b"}}"#),
            Ok(Request::SecretDecision { picks, .. }) if picks.get("0").map(String::as_str) == Some("b")
        ));
        assert!(matches!(
            parse(r#"{"type":"secretRevoke","v":1}"#),
            Ok(Request::SecretRevoke { grant: None, .. })
        ));
        for bad in [
            r#"{"type":"secretDecision","v":1,"id":3,"decision":"allow"}"#,
            r#"{"type":"secretSocket","v":1,"enabled":true}"#,
            r#"{"type":"secretRevoke","v":1,"grant":1,"all":true}"#,
            r#"{"type":"secretTerminalResult","v":1,"auth":2,"outcome":"maybe"}"#,
            r#"{"type":"secretTerminalResult","v":1,"auth":2,"outcome":"screenLocked"}"#,
        ] {
            assert!(parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn field_requests_are_strict() {
        let field = parse(r#"{"type":"field","v":1,"q":4,"id":"a","field":"notes"}"#);
        assert!(matches!(&field, Ok(Request::Field { q: 4, field, .. }) if field == "notes"));
        assert!(parse(r#"{"type":"field","v":1,"q":4,"id":"a"}"#).is_err());
        assert!(parse(r#"{"type":"field","v":1,"q":4,"id":"a","field":"notes","x":1}"#).is_err());
        assert!(parse(r#"{"type":"field","v":2,"q":4,"id":"a","field":"notes"}"#).is_err());
        let copy =
            parse(r#"{"type":"copyField","v":1,"q":5,"id":"a","field":"cardCode","clearSec":30}"#);
        assert!(matches!(
            copy,
            Ok(Request::CopyField {
                q: 5,
                clear_sec: 30,
                ..
            })
        ));
        // A copy names its clear time, and it is not negative.
        assert!(parse(r#"{"type":"copyField","v":1,"q":5,"id":"a","field":"cardCode"}"#).is_err());
        assert!(parse(
            r#"{"type":"copyField","v":1,"q":5,"id":"a","field":"cardCode","clearSec":-1}"#
        )
        .is_err());
        assert!(parse(
            r#"{"type":"copyField","v":3,"q":5,"id":"a","field":"cardCode","clearSec":30}"#
        )
        .is_err());
    }

    #[test]
    fn auto_type_requests_are_strict() {
        assert!(matches!(
            parse(r#"{"type":"autoType","v":1,"q":7,"id":"a"}"#),
            Ok(Request::AutoType { q: 7, .. })
        ));
        assert!(parse(r#"{"type":"autoType","v":1,"q":7}"#).is_err());
        // Nothing to type but what the helper holds: no text of the panel's.
        assert!(parse(r#"{"type":"autoType","v":1,"q":7,"id":"a","text":"x"}"#).is_err());
        assert!(parse(r#"{"type":"autoType","v":2,"q":7,"id":"a"}"#).is_err());
    }

    #[test]
    fn audit_requests_are_strict() {
        assert!(matches!(
            parse(r#"{"type":"audit","v":1,"q":3}"#),
            Ok(Request::Audit { q: 3, .. })
        ));
        // The audit takes nothing from the panel, and says nothing of a
        // password it is asked about.
        assert!(parse(r#"{"type":"audit","v":1,"q":3,"id":"a"}"#).is_err());
        assert!(parse(r#"{"type":"breachPrefixes","v":1,"q":3,"all":true}"#).is_err());
        assert!(matches!(
            parse(r#"{"type":"breachMatch","v":1,"q":4,"ranges":{"ABCDE":"x"}}"#),
            Ok(Request::BreachMatch { q: 4, .. })
        ));
        assert!(parse(r#"{"type":"breachMatch","v":1,"q":4}"#).is_err());
        assert!(parse(r#"{"type":"breachMatch","v":1,"q":4,"ranges":{"ABCDE":1}}"#).is_err());
    }

    #[test]
    fn captures_and_sources() {
        assert_eq!(Capture::parse(None), Some(Capture::Plain));
        assert_eq!(
            Capture::parse(Some("secret:master")),
            Some(Capture::Secret("master".into()))
        );
        assert_eq!(Capture::parse(Some("secret:")), None);
        assert_eq!(Capture::parse(Some("secret:a b")), None);
        assert_eq!(Capture::parse(Some("other")), None);
        assert_eq!(
            Capture::parse(Some("pinentry:pw3")),
            Some(Capture::Pinentry("pw3".into()))
        );
        assert_eq!(Capture::parse(Some("pinentry:")), None);
        assert_eq!(Capture::parse(Some("pinentry:a b")), None);
        assert!(matches!(parse_source("session"), Some(Source::Session)));
        assert!(matches!(
            parse_source("secret:pw"),
            Some(Source::Secret("pw"))
        ));
        assert!(parse_source("pw").is_none());
        assert!(valid_env_name("BW_SESSION") && !valid_env_name("1A") && !valid_env_name("A=B"));
    }
}
