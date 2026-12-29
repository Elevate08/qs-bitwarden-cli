//! Holds the unlocked vault outside the Quickshell panel, so a shell crash
//! cannot write the session key or the decrypted items into a core dump.
//!
//! The panel starts this as a child and talks to it only on stdin/stdout:
//! no FIFO, no port, and no socket unless the panel opens the opt-in secret
//! socket for `qs-bitwarden-run` (`secret_socket`, docs/secret-injection.md). It runs the panel's `bw` commands with the
//! session key added to their environment, keeps each item's secrets, and
//! answers for one item, one password copy or auto-type, one TOTP code or
//! one search at a time. See docs/vault-helper.md.

pub mod assuan;
pub mod audit;
pub mod control;
pub mod fido;
pub mod peer;
pub mod secret_socket;
pub mod store;
pub mod totp;

/// No core file, and no ptrace or /proc/<pid>/mem access from other
/// processes, before any secret is read. Children inherit the core limit.
pub fn harden_process() -> Result<(), &'static str> {
    use rustix::process::{self, DumpableBehavior, Resource, Rlimit};
    process::setrlimit(
        Resource::Core,
        Rlimit {
            current: Some(0),
            maximum: Some(0),
        },
    )
    .map_err(|_| "could not turn core dumps off")?;
    process::set_dumpable_behavior(DumpableBehavior::NotDumpable)
        .map_err(|_| "could not make the process undumpable")
}

/// What `--self-test` checks: the hardening took, and the parts that decide
/// what reaches the panel still behave.
pub fn self_test() -> Result<(), &'static str> {
    use rustix::process::{self, DumpableBehavior, Resource};
    let core = process::getrlimit(Resource::Core);
    if core.current != Some(0) || core.maximum != Some(0) {
        return Err("core dumps are not off");
    }
    if !matches!(
        process::dumpable_behavior(),
        Ok(DumpableBehavior::NotDumpable)
    ) {
        return Err("the process is dumpable");
    }
    let rfc = "otpauth://totp/x?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&digits=8";
    if totp::generate(rfc, 59).map(|(code, _)| code).as_deref() != Some("94287082") {
        return Err("TOTP does not match RFC 6238");
    }
    let mut vault = store::Store::default();
    let read = r#"{"items":[{"id":"x","name":"n","notes":"secret-a","login":{"password":"secret-b","totp":"secret-c"}}],"sshKeys":[]}"#;
    let out = vault
        .strip_vault(read, true)
        .ok_or("a vault read was not understood")?;
    if out.contains("secret-") || vault.item("x").is_none() {
        return Err("a secret would reach the panel");
    }
    // Not the shape of a vault read: nothing of it may be handed on, and
    // what is held stays.
    let other = r#"{"items":[],"sshKeys":[],"data":[{"login":{"password":"secret-d"}}]}"#;
    if vault.strip_vault(other, true).is_some() || vault.item("x").is_none() {
        return Err("an unrecognized vault read was not refused");
    }
    let key = r#"{"items":[{"id":"k","sshKey":{"privateKey":"secret-e"}}],"sshKeys":[{"id":"s","privateKey":"secret-f"}]}"#;
    let out = vault
        .strip_vault(key, true)
        .ok_or("a vault read was not understood")?;
    if out.contains("secret-")
        || [vault.item("k"), vault.item("s")]
            .iter()
            .any(|held| held.is_none_or(|item| item.contains("secret-")))
    {
        return Err("an SSH private key would reach the panel");
    }
    let held = [serde_json::json!({"id":"w","type":1,"login":{"password":"secret-g"}})];
    let today = audit::date_from_unix(0);
    if audit::audit(&held, today).to_string().contains("secret-")
        || audit::breach_prefixes(&held).iter().any(|p| p.len() != 5)
    {
        return Err("the audit would hand a password on");
    }
    // What the secret socket's card shows of a program and of a reference.
    if peer::visible_text("/tmp/\u{202e}x") != "/tmp/\\u202ex"
        || store::RefField::parse("custom:API_KEY").is_none()
        || store::RefField::parse("login.password").is_some()
    {
        return Err("secret references are not checked as written");
    }
    Ok(())
}
