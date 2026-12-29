//! Tries the virtual passkey without the panel: serves the passkeys of an
//! items file (the shape of `bw list items`) through the broker's socket and
//! asks with zenity.
//!
//! cargo run --example passkey-try -- items.json [socket]

use qs_bitwarden_vault::fido::credential::{self, Credential};
use qs_bitwarden_vault::fido::ctap2::Approver;
use qs_bitwarden_vault::fido::{device, server};
use std::os::unix::net::UnixStream;
use std::process::Command;

struct Zenity;

impl Approver for Zenity {
    fn approve(&self, rp_id: &str, offered: &[&Credential]) -> Option<usize> {
        let first = offered.first()?;
        let text = format!(
            "Sign in to {rp_id} as {} ({})?",
            first.user_name, first.item_name
        );
        let ok = Command::new("zenity")
            .args([
                "--question",
                "--no-markup",
                "--timeout=30",
                "--title=Passkey",
            ])
            .arg(format!("--text={text}"))
            .status()
            .is_ok_and(|s| s.success());
        ok.then_some(0)
    }
}

fn main() {
    let mut args = std::env::args().skip(1);
    let path = args.next().expect("usage: passkey-try items.json [socket]");
    let socket = args.next().unwrap_or_else(|| server::BROKER.into());
    let load = move || {
        let text = std::fs::read_to_string(&path).unwrap_or_default();
        let items: Vec<serde_json::Value> = serde_json::from_str(&text).unwrap_or_default();
        credential::from_items(&items)
    };
    let result = UnixStream::connect(&socket).and_then(|s| device::serve(s, load, Zenity));
    if let Err(why) = result {
        eprintln!("passkey-try: {socket}: {why}");
        std::process::exit(1);
    }
}
