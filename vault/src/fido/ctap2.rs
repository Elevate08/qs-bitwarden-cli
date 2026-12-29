//! `authenticatorGetInfo` and `authenticatorGetAssertion`.

use super::cbor::{self, Value};
use super::credential::Credential;
use p256::ecdsa::signature::Signer;
use p256::ecdsa::{Signature, SigningKey};
use p256::pkcs8::DecodePrivateKey;
use sha2::{Digest, Sha256};

pub const OK: u8 = 0x00;
pub const INVALID_COMMAND: u8 = 0x01;
pub const INVALID_CBOR: u8 = 0x12;
pub const OPERATION_DENIED: u8 = 0x27;
pub const KEEPALIVE_CANCEL: u8 = 0x2d;
pub const NO_CREDENTIALS: u8 = 0x2e;
pub const OTHER: u8 = 0x7f;

const GET_ASSERTION: u8 = 0x02;
const GET_INFO: u8 = 0x04;
const USER_PRESENT: u8 = 0x01;
const USER_VERIFIED: u8 = 0x04;

/// Asks the user which of these passkeys (never empty) to sign in with.
/// `None` is a refusal.
pub trait Approver {
    fn approve(&self, rp_id: &str, offered: &[&Credential]) -> Option<usize>;

    /// The browser gave up on the request `approve` is waiting on.
    fn cancel(&self) {}

    /// A site asked and there is no passkey at all to look in, as on a
    /// locked vault.
    fn nothing_held(&self, _rp_id: &str) {}
}

/// The answer to one CTAP2 request: a status byte, then CBOR when it is OK.
pub fn handle(request: &[u8], credentials: &[Credential], approver: &dyn Approver) -> Vec<u8> {
    let answer = match request.split_first() {
        Some((&GET_INFO, _)) => Ok(info()),
        Some((&GET_ASSERTION, body)) => assertion(body, credentials, approver),
        _ => Err(INVALID_COMMAND),
    };
    match answer {
        Ok(value) => {
            let mut out = vec![OK];
            cbor::encode(&value, &mut out);
            out
        }
        Err(status) => vec![status],
    }
}

fn text(t: &str) -> Value {
    Value::Text(t.to_owned())
}

fn info() -> Value {
    Value::Map(vec![
        (Value::Uint(1), Value::Array(vec![text("FIDO_2_0")])),
        (Value::Uint(3), Value::Bytes(vec![0; 16])),
        (
            Value::Uint(4),
            Value::Map(vec![
                (text("rk"), Value::Bool(true)),
                (text("up"), Value::Bool(true)),
                // The unlocked vault plus the approval stands for user
                // verification, as it does in Bitwarden's own clients.
                (text("uv"), Value::Bool(true)),
            ]),
        ),
    ])
}

fn assertion(
    body: &[u8],
    credentials: &[Credential],
    approver: &dyn Approver,
) -> Result<Value, u8> {
    let request = cbor::decode(body).ok_or(INVALID_CBOR)?;
    let (Some(Value::Text(rp_id)), Some(Value::Bytes(client_data_hash))) =
        (request.get_uint(1), request.get_uint(2))
    else {
        return Err(INVALID_CBOR);
    };
    let allowed: Vec<&[u8]> = match request.get_uint(3) {
        Some(Value::Array(list)) => list
            .iter()
            .filter_map(|d| match d.get_text("id") {
                Some(Value::Bytes(id)) => Some(id.as_slice()),
                _ => None,
            })
            .collect(),
        _ => Vec::new(),
    };
    let listed = matches!(request.get_uint(3), Some(Value::Array(l)) if !l.is_empty());
    let offered: Vec<&Credential> = credentials
        .iter()
        .filter(|c| c.rp_id == *rp_id)
        .filter(|c| !listed || allowed.contains(&c.id.as_slice()))
        .collect();
    if offered.is_empty() {
        if credentials.is_empty() {
            approver.nothing_held(rp_id);
        }
        return Err(NO_CREDENTIALS);
    }
    // `up: false` is a browser asking whether the key holds any of these.
    // It is answered unasked, and the signature says nobody was present.
    let silent = matches!(
        request.get_uint(5).and_then(|o| o.get_text("up")),
        Some(Value::Bool(false))
    );
    let (chosen, flags) = if silent {
        (offered[0], 0)
    } else {
        let at = approver.approve(rp_id, &offered).ok_or(OPERATION_DENIED)?;
        let chosen = *offered.get(at).ok_or(OPERATION_DENIED)?;
        (chosen, USER_PRESENT | USER_VERIFIED)
    };

    let mut auth_data = Sha256::digest(rp_id.as_bytes()).to_vec();
    auth_data.push(flags);
    auth_data.extend(0u32.to_be_bytes());
    let key = SigningKey::from_pkcs8_der(&chosen.key).map_err(|_| OTHER)?;
    let mut message = auth_data.clone();
    message.extend_from_slice(client_data_hash);
    let signature: Signature = key.sign(&message);

    let mut answer = vec![
        (
            Value::Uint(1),
            Value::Map(vec![
                (text("id"), Value::Bytes(chosen.id.clone())),
                (text("type"), text("public-key")),
            ]),
        ),
        (Value::Uint(2), Value::Bytes(auth_data)),
        (
            Value::Uint(3),
            Value::Bytes(signature.to_der().as_bytes().to_vec()),
        ),
    ];
    if !chosen.user_handle.is_empty() {
        answer.push((
            Value::Uint(4),
            Value::Map(vec![(text("id"), Value::Bytes(chosen.user_handle.clone()))]),
        ));
    }
    Ok(Value::Map(answer))
}
