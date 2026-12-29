//! The virtual passkey without its device: framing, CBOR and a signed
//! sign-in.

use p256::ecdsa::signature::Verifier;
use p256::ecdsa::{Signature, SigningKey, VerifyingKey};
use p256::pkcs8::EncodePrivateKey;
use p256::SecretKey;
use qs_bitwarden_vault::fido::cbor::{self, Value};
use qs_bitwarden_vault::fido::credential::{self, Credential};
use qs_bitwarden_vault::fido::ctap2::{self, Approver};
use qs_bitwarden_vault::fido::ctaphid::{self, Assembler};
use serde_json::json;
use sha2::{Digest, Sha256};

struct Answer(Option<usize>);

impl Approver for Answer {
    fn approve(&self, _: &str, _: &[&Credential]) -> Option<usize> {
        self.0
    }
}

fn key() -> SigningKey {
    SigningKey::from_slice(&[7; 32]).unwrap()
}

fn base64url(bytes: &[u8]) -> String {
    const ALPHABET: &[u8] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
    let mut out = String::new();
    for chunk in bytes.chunks(3) {
        let mut block = [0; 3];
        block[..chunk.len()].copy_from_slice(chunk);
        let n = u32::from_be_bytes([0, block[0], block[1], block[2]]);
        for i in 0..=chunk.len() {
            out.push(ALPHABET[(n >> (18 - 6 * i) & 63) as usize] as char);
        }
    }
    out
}

fn item() -> serde_json::Value {
    let der = SecretKey::from_slice(&[7; 32])
        .unwrap()
        .to_pkcs8_der()
        .unwrap();
    json!({"id":"i","name":"Example","reprompt":0,"login":{"fido2Credentials":[{
        "credentialId":"00112233-4455-6677-8899-aabbccddeeff",
        "keyType":"public-key","keyAlgorithm":"ECDSA","keyCurve":"P-256",
        "keyValue":base64url(der.as_bytes()),"rpId":"example.com",
        "userHandle":base64url(b"user-1"),"userName":"ana","counter":"0"}]}})
}

fn request(rp_id: &str, up: bool) -> Vec<u8> {
    let mut out = vec![0x02];
    cbor::encode(
        &Value::Map(vec![
            (Value::Uint(1), Value::Text(rp_id.into())),
            (Value::Uint(2), Value::Bytes(vec![9; 32])),
            (
                Value::Uint(5),
                Value::Map(vec![(Value::Text("up".into()), Value::Bool(up))]),
            ),
        ]),
        &mut out,
    );
    out
}

/// The flags of a signed answer, after checking its signature.
fn verified_flags(answer: &[u8]) -> u8 {
    assert_eq!(answer[0], ctap2::OK);
    let map = cbor::decode(&answer[1..]).unwrap();
    let (Some(Value::Bytes(auth_data)), Some(Value::Bytes(signature))) =
        (map.get_uint(2), map.get_uint(3))
    else {
        panic!("no authData or signature");
    };
    assert_eq!(auth_data[..32], Sha256::digest(b"example.com")[..]);
    let mut message = auth_data.clone();
    message.extend([9; 32]);
    VerifyingKey::from(&key())
        .verify(&message, &Signature::from_der(signature).unwrap())
        .expect("signature");
    auth_data[32]
}

#[test]
fn an_approved_sign_in_is_signed_with_presence_and_verification() {
    let held = credential::from_items(&[item()]);
    let answer = ctap2::handle(&request("example.com", true), &held, &Answer(Some(0)));
    assert_eq!(verified_flags(&answer), 0x05);
}

#[test]
fn a_refusal_signs_nothing() {
    let held = credential::from_items(&[item()]);
    let answer = ctap2::handle(&request("example.com", true), &held, &Answer(None));
    assert_eq!(answer, [ctap2::OPERATION_DENIED]);
}

#[test]
fn a_silent_probe_claims_no_presence() {
    let held = credential::from_items(&[item()]);
    let answer = ctap2::handle(&request("example.com", false), &held, &Answer(None));
    assert_eq!(verified_flags(&answer), 0);
}

#[test]
fn another_site_gets_nothing() {
    let held = credential::from_items(&[item()]);
    let answer = ctap2::handle(&request("evil.example", true), &held, &Answer(Some(0)));
    assert_eq!(answer, [ctap2::NO_CREDENTIALS]);
}

#[test]
fn reprompt_deleted_and_counting_passkeys_are_left_out() {
    let mut reprompt = item();
    reprompt["reprompt"] = json!(1);
    let mut deleted = item();
    deleted["deletedDate"] = json!("2026-01-01T00:00:00Z");
    let mut counting = item();
    counting["login"]["fido2Credentials"][0]["counter"] = json!("3");
    assert!(credential::from_items(&[reprompt, deleted, counting]).is_empty());
}

#[test]
fn a_long_message_survives_the_reports() {
    let data: Vec<u8> = (0..500).map(|n| n as u8).collect();
    let mut assembler = Assembler::default();
    let done: Vec<_> = ctaphid::reports(5, ctaphid::CBOR, &data)
        .iter()
        .filter_map(|r| assembler.push(r).unwrap())
        .collect();
    assert_eq!(done.len(), 1);
    assert_eq!(done[0].data, data);
}

#[test]
fn cbor_refuses_truncated_and_oversized_input() {
    for bad in [&[0x58][..], &[0x5a, 0xff, 0xff, 0xff, 0xff], &[0x9b; 9]] {
        assert_eq!(cbor::decode(bad), None);
    }
    assert_eq!(cbor::decode(&[0x81; 40]), None);
}

// ---- the server the panel drives, with a socket standing for the broker ----

use qs_bitwarden_vault::fido::server::Server;
use qs_bitwarden_vault::store::Store;
use std::io::{Read, Write};
use std::os::unix::net::{UnixListener, UnixStream};
use std::sync::mpsc::{self, Receiver};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use zeroize::Zeroizing;

struct Rig {
    server: Server,
    store: Arc<Mutex<Store>>,
    events: Receiver<Zeroizing<String>>,
    browser: UnixStream,
}

impl Rig {
    fn new(name: &str) -> Self {
        let path = std::env::temp_dir().join(format!("qsbw-fido-{name}-{}", std::process::id()));
        let _ = std::fs::remove_file(&path);
        let listener = UnixListener::bind(&path).unwrap();
        let store = Arc::new(Mutex::new(Store::default()));
        let read = json!({"items":[item()],"sshKeys":[]}).to_string();
        store.lock().unwrap().strip_vault(&read, true).unwrap();
        let (out, events) = mpsc::channel();
        let server = Server::new(Arc::clone(&store), out, &path);
        server.configure(true);
        let (browser, _) = listener.accept().unwrap();
        browser
            .set_read_timeout(Some(Duration::from_secs(5)))
            .unwrap();
        std::fs::remove_file(&path).unwrap();
        let rig = Self {
            server,
            store,
            events,
            browser,
        };
        assert_eq!(rig.event()["enabled"], true);
        rig
    }

    fn event(&self) -> serde_json::Value {
        let line = self.events.recv_timeout(Duration::from_secs(5)).unwrap();
        serde_json::from_str(&line).unwrap()
    }

    fn ask(&mut self) {
        for report in ctaphid::reports(2, ctaphid::CBOR, &request("example.com", true)) {
            self.browser.write_all(&report).unwrap();
        }
    }

    /// The CBOR answer, past any keepalives.
    fn answer(&mut self) -> Vec<u8> {
        let mut assembler = Assembler::default();
        loop {
            let mut report = [0; 64];
            self.browser.read_exact(&mut report).unwrap();
            match assembler.push(&report).unwrap() {
                Some(m) if m.command == ctaphid::CBOR => return m.data,
                _ => {}
            }
        }
    }
}

#[test]
fn a_sign_in_waits_for_the_card() {
    let mut rig = Rig::new("card");
    rig.ask();
    let card = rig.event();
    assert_eq!(card["type"], "passkeyRequest");
    assert_eq!(card["rpId"], "example.com");
    assert_eq!(card["accounts"][0]["user"], "ana");
    assert!(!card.to_string().contains("keyValue"));
    let id = card["id"].as_u64().unwrap();
    rig.server.decide(id + 1, Some(0)); // another card's answer: ignored
    rig.server.decide(id, Some(0));
    assert_eq!(verified_flags(&rig.answer()), 0x05);
}

#[test]
fn a_lock_while_the_card_is_up_signs_nothing() {
    let mut rig = Rig::new("lock");
    rig.ask();
    let id = rig.event()["id"].as_u64().unwrap();
    rig.store.lock().unwrap().forget(&[]);
    rig.server.decide(id, Some(0));
    assert_eq!(rig.answer(), [ctap2::OPERATION_DENIED]);
}

#[test]
fn a_locked_vault_says_so_and_offers_nothing() {
    let mut rig = Rig::new("locked");
    rig.store.lock().unwrap().forget(&[]);
    rig.ask();
    assert_eq!(rig.event()["type"], "passkeyLocked");
    assert_eq!(rig.answer(), [ctap2::NO_CREDENTIALS]);
}

#[test]
fn a_missing_broker_is_reported() {
    let (out, events) = mpsc::channel();
    Server::new(Arc::default(), out, "/nonexistent/broker").configure(true);
    let line = events.recv_timeout(Duration::from_secs(5)).unwrap();
    assert!(line.contains("not installed"), "{}", *line);
}
