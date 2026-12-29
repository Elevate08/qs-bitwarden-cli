//! The virtual key as the panel runs it: on and off, the card for each
//! sign-in, and what a lock does to it.
//!
//! Events: `passkeyStatus` {enabled, error}, `passkeyRequest` {id, rpId,
//! accounts: [{user, item}]}, `passkeyRequestClosed` {id} and `passkeyLocked`
//! {rpId}. None carries a secret.

use super::credential::{self, Credential};
use super::ctap2::Approver;
use super::device;
use crate::store::Store;
use serde_json::{json, Value};
use std::net::Shutdown;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::sync::mpsc::{self, Sender};
use std::sync::{Arc, Mutex};
use std::thread;
use std::time::Duration;
use zeroize::Zeroizing;

/// The socket `passkey-broker/qs-bitwarden-fido.socket` listens on.
pub const BROKER: &str = "/run/qs-bitwarden-fido.sock";
/// A card nobody answers is a refusal.
const ANSWER_WITHIN: Duration = Duration::from_secs(30);

#[derive(Default)]
struct State {
    /// The connection to the broker while the key is up, and which one it is.
    stream: Option<(u64, UnixStream)>,
    connections: u64,
    /// The request on the card: its id and where the answer goes.
    pending: Option<(u64, Sender<Option<usize>>)>,
    requests: u64,
}

#[derive(Clone)]
pub struct Server {
    store: Arc<Mutex<Store>>,
    out: Sender<Zeroizing<String>>,
    broker: PathBuf,
    state: Arc<Mutex<State>>,
}

impl Server {
    pub fn new(
        store: Arc<Mutex<Store>>,
        out: Sender<Zeroizing<String>>,
        broker: impl AsRef<Path>,
    ) -> Self {
        Self {
            store,
            out,
            broker: broker.as_ref().to_owned(),
            state: Arc::default(),
        }
    }

    fn send(&self, message: Value) {
        let _ = self.out.send(Zeroizing::new(message.to_string()));
    }

    fn status(&self, enabled: bool, error: &str) {
        self.send(json!({ "type": "passkeyStatus", "enabled": enabled, "error": error }));
    }

    pub fn configure(&self, enabled: bool) {
        if !enabled {
            let stream = self.state.lock().unwrap().stream.take();
            if let Some((_, stream)) = stream {
                let _ = stream.shutdown(Shutdown::Both);
                self.status(false, "");
            }
            self.answer(None);
            return;
        }
        let mut state = self.state.lock().unwrap();
        if state.stream.is_some() {
            drop(state);
            return self.status(true, "");
        }
        let connected =
            UnixStream::connect(&self.broker).and_then(|s| s.try_clone().map(|keep| (s, keep)));
        let Ok((stream, keep)) = connected else {
            drop(state);
            return self.status(false, "The passkey broker is not installed or not running.");
        };
        state.connections += 1;
        let connection = state.connections;
        state.stream = Some((connection, keep));
        drop(state);
        self.status(true, "");

        let server = self.clone();
        let store = Arc::clone(&self.store);
        thread::spawn(move || {
            let held = move || store.lock().unwrap().with_items(credential::from_items);
            let _ = device::serve(stream, held, server.clone());
            // Still ours: the broker closed it, not `configure(false)`.
            let mut state = server.state.lock().unwrap();
            if state.stream.as_ref().is_some_and(|(c, _)| *c == connection) {
                state.stream = None;
                drop(state);
                server.answer(None);
                server.status(false, "The passkey broker closed the connection.");
            }
        });
    }

    /// Answers whatever is on the card.
    fn answer(&self, choice: Option<usize>) {
        if let Some((_, reply)) = &self.state.lock().unwrap().pending {
            let _ = reply.send(choice);
        }
    }

    pub fn decide(&self, id: u64, choice: Option<usize>) {
        if let Some((pending, reply)) = &self.state.lock().unwrap().pending {
            if *pending == id {
                let _ = reply.send(choice);
            }
        }
    }

    /// The vault locked: a card still up is refused.
    pub fn lock(&self) {
        self.answer(None);
    }
}

impl Approver for Server {
    fn approve(&self, rp_id: &str, offered: &[&Credential]) -> Option<usize> {
        let generation = self.store.lock().unwrap().generation();
        let (reply, answer) = mpsc::channel();
        let id = {
            let mut state = self.state.lock().unwrap();
            if state.pending.is_some() {
                return None;
            }
            state.requests += 1;
            let id = state.requests;
            state.pending = Some((id, reply));
            id
        };
        let accounts: Vec<Value> = offered
            .iter()
            .map(|c| json!({ "user": c.user_name, "item": c.item_name }))
            .collect();
        self.send(json!({
            "type": "passkeyRequest", "id": id, "rpId": rp_id, "accounts": accounts
        }));
        let choice = answer.recv_timeout(ANSWER_WITHIN).ok().flatten();
        self.state.lock().unwrap().pending = None;
        self.send(json!({ "type": "passkeyRequestClosed", "id": id }));
        // Locked, or another vault, while the card was up: nothing is signed.
        choice.filter(|_| self.store.lock().unwrap().generation() == generation)
    }

    fn cancel(&self) {
        self.answer(None);
    }

    fn nothing_held(&self, rp_id: &str) {
        self.send(json!({ "type": "passkeyLocked", "rpId": rp_id }));
    }
}
