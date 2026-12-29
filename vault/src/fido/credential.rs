//! A passkey as `bw` prints it (`login.fido2Credentials[]`).

use serde_json::Value;
use zeroize::Zeroizing;

pub struct Credential {
    pub id: Vec<u8>,
    pub rp_id: String,
    pub user_handle: Vec<u8>,
    pub user_name: String,
    pub item_name: String,
    /// The private key, PKCS#8 DER.
    pub key: Zeroizing<Vec<u8>>,
}

/// The passkeys of `items` that can be used without asking more of the
/// user: an item that asks for the master password again is left out, as is
/// a deleted one, and any passkey that is not ES256 or keeps a signature
/// counter (nothing is written back here, so a counter could not move).
pub fn from_items(items: &[Value]) -> Vec<Credential> {
    let mut found = Vec::new();
    for item in items {
        if item["reprompt"].as_u64().unwrap_or(0) != 0 || !item["deletedDate"].is_null() {
            continue;
        }
        let Some(list) = item["login"]["fido2Credentials"].as_array() else {
            continue;
        };
        found.extend(
            list.iter()
                .filter_map(|c| parse(c, item["name"].as_str().unwrap_or(""))),
        );
    }
    found
}

fn parse(c: &Value, item_name: &str) -> Option<Credential> {
    let text = |name: &str| c[name].as_str();
    if text("keyAlgorithm")? != "ECDSA" || text("keyCurve")? != "P-256" {
        return None;
    }
    if !matches!(text("counter"), None | Some("0")) {
        return None;
    }
    Some(Credential {
        id: credential_id(text("credentialId")?)?,
        rp_id: text("rpId")?.to_owned(),
        user_handle: text("userHandle").and_then(base64).unwrap_or_default(),
        user_name: text("userName").unwrap_or("").to_owned(),
        item_name: item_name.to_owned(),
        key: Zeroizing::new(base64(text("keyValue")?)?),
    })
}

/// Bitwarden writes an id as a GUID (16 bytes) or as `b64.<base64url>`.
fn credential_id(text: &str) -> Option<Vec<u8>> {
    if let Some(rest) = text.strip_prefix("b64.") {
        return base64(rest);
    }
    let hex: Vec<u8> = text.bytes().filter(|b| *b != b'-').collect();
    if hex.len() != 32 {
        return None;
    }
    hex.chunks(2)
        .map(|pair| u8::from_str_radix(std::str::from_utf8(pair).ok()?, 16).ok())
        .collect()
}

/// Either alphabet, padded or not.
fn base64(text: &str) -> Option<Vec<u8>> {
    let mut out = Vec::with_capacity(text.len() * 3 / 4);
    let (mut buffer, mut bits) = (0u32, 0);
    for c in text.trim_end_matches('=').bytes() {
        let value = match c {
            b'A'..=b'Z' => c - b'A',
            b'a'..=b'z' => c - b'a' + 26,
            b'0'..=b'9' => c - b'0' + 52,
            b'+' | b'-' => 62,
            b'/' | b'_' => 63,
            _ => return None,
        };
        buffer = (buffer << 6) | u32::from(value);
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push((buffer >> bits) as u8);
        }
    }
    Some(out)
}
