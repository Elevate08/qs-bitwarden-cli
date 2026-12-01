//! Bounded, allowlisted SSH-agent protocol handling (RFC 9987): identity
//! listing, signing, and `session-bind@openssh.com` (read for whether the
//! connection is forwarded, and for the server host key a login goes to).
//! Anything else, and anything malformed, gets the same one-byte failure with
//! no diagnostics.

use sha2::{Digest, Sha256};
use signature::Verifier;
use ssh_encoding::{Decode, Encode};
use ssh_key::{Fingerprint, PublicKey, Signature};

/// Largest accepted agent message body, excluding its four-byte prefix.
pub const MAX_FRAME_LEN: usize = 256 * 1024;

const FAILURE: u8 = 5;
const SUCCESS: u8 = 6;
const REQUEST_IDENTITIES: u8 = 11;
const IDENTITIES_ANSWER: u8 = 12;
const SIGN_REQUEST: u8 = 13;
const SIGN_RESPONSE: u8 = 14;
const EXTENSION: u8 = 27;
const SESSION_BIND: &[u8] = b"session-bind@openssh.com";

/// RFC 4252 SSH_MSG_USERAUTH_REQUEST, which follows the session id in login
/// signature data.
const USERAUTH_REQUEST: u8 = 50;
/// PROTOCOL.sshsig's preamble, which starts `ssh-keygen -Y sign` (Git) data.
const SSHSIG_PREAMBLE: &[u8] = b"SSHSIG";
/// Longest login name or namespace shown or granted. Longer is not something
/// OpenSSH produces, so it is unrecognised rather than truncated.
const MAX_SIGN_DETAIL: usize = 256;
/// Largest session identifier a bind may carry: a key-exchange hash, 64 bytes
/// at most today.
const MAX_SESSION_ID: usize = 256;
/// Largest server host key a bind or host-bound login may carry. An RSA-16384
/// public blob is about 2 KiB.
const MAX_HOST_KEY: usize = 16 * 1024;

/// Parsed allowlisted request: key selection and payload, never private
/// material.
#[derive(Debug, Eq, PartialEq)]
pub enum AgentRequest {
    Identities,
    Sign {
        public_blob: Vec<u8>,
        message: Vec<u8>,
        flags: u32,
    },
    /// `session-bind@openssh.com` (OpenSSH 8.9+), sent on every connection;
    /// `is_forwarding` is true on one relaying a remote host's requests. The
    /// host key and session id name the server a later login on that session
    /// goes to, once the server's signature over the session id verifies under
    /// that host key; a bind that does not verify names no server. Who sent it
    /// is still recorded: the local client, or on a connection already
    /// forwarded the remote host (`SessionBinding::relayed`).
    SessionBind {
        forwarding: bool,
        binding: SessionBinding,
    },
}

/// One bound session: its key-exchange hash and the server's host key, as
/// its SHA-256 fingerprint ("" when the bind's signature did not verify).
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SessionBinding {
    pub session_id: Vec<u8>,
    pub host_key: String,
    /// Arrived on a connection that was already forwarded (or had a bind
    /// refused), so the remote host wrote it and may name any server it
    /// likes. Set by the connection (`server::record_bind`); a bind is
    /// decoded with it false.
    pub relayed: bool,
}

/// What a sign request asks for, with what is known of where a login's
/// server came from.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Classified {
    pub kind: SignKind,
    /// The login's server is named only by a bind the remote host of a
    /// forwarded connection sent: its claim, which nothing here checks. Never
    /// set when the host key is in the signed data (the host-bound method),
    /// since that signature is of no use on another server, nor when the
    /// local client's own bind names it.
    pub host_claimed: bool,
}

/// What a sign request asks for, read from the signed data. Grants are scoped
/// to it (with the key and program), so approving Git signatures does not
/// also approve logins.
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SignKind {
    /// A PROTOCOL.sshsig signature (as for Git); the namespace (`git`,
    /// `file`, ...) says what it is for.
    SshSig { namespace: String },
    /// An RFC 4252 public-key login, as the user named, to the server whose
    /// host key fingerprint is `host` ("" when the client reported none). A
    /// grant for a login covers that one server only.
    UserAuth { user: String, host: String },
    /// Anything else. Signed only on a prompt answered for that request.
    Other,
}

impl SignKind {
    /// The `operation` field the panel reads.
    pub fn operation(&self) -> &'static str {
        match self {
            Self::SshSig { .. } => "sshsig",
            Self::UserAuth { .. } => "ssh-auth",
            Self::Other => "ssh-sign",
        }
    }

    /// The namespace or login name that goes with `operation`, or "".
    pub fn detail(&self) -> &str {
        match self {
            Self::SshSig { namespace } => namespace,
            Self::UserAuth { user, .. } => user,
            Self::Other => "",
        }
    }

    /// The server host key fingerprint a login goes to, or "".
    pub fn host(&self) -> &str {
        match self {
            Self::UserAuth { host, .. } => host,
            _ => "",
        }
    }
}

/// Classify the data to be signed with `public_blob`. Both shapes must parse
/// whole or it is `Other`; they cannot be confused (`SSHS` as a login's
/// length prefix exceeds the frame limit). `binds` are the connection's
/// session binds, which name the server a login goes to, and say whether
/// that is only the remote host's claim.
pub fn classify(public_blob: &[u8], message: &[u8], binds: &[SessionBinding]) -> Classified {
    if let Some(namespace) = sshsig_namespace(message) {
        return Classified {
            kind: SignKind::SshSig { namespace },
            host_claimed: false,
        };
    }
    userauth(public_blob, message, binds).unwrap_or(Classified {
        kind: SignKind::Other,
        host_claimed: false,
    })
}

/// SHA256 fingerprint of an SSH public key blob, as `ssh-keygen -l` prints it.
/// Computed over the raw blob so any host key algorithm has one.
pub fn host_key_fingerprint(blob: &[u8]) -> String {
    Fingerprint::Sha256(Sha256::digest(blob).into()).to_string()
}

/// PROTOCOL.sshsig: the preamble, then namespace, reserved, hash algorithm
/// and the message hash, each an SSH string.
fn sshsig_namespace(message: &[u8]) -> Option<String> {
    let mut fields = message.strip_prefix(SSHSIG_PREAMBLE)?;
    let namespace = Vec::<u8>::decode(&mut fields).ok()?;
    let _reserved = Vec::<u8>::decode(&mut fields).ok()?;
    let hash = Vec::<u8>::decode(&mut fields).ok()?;
    let _digest = Vec::<u8>::decode(&mut fields).ok()?;
    if !fields.is_empty() || !matches!(hash.as_slice(), b"sha256" | b"sha512") {
        return None;
    }
    display_detail(namespace)
}

/// RFC 4252 section 7 and OpenSSH's host-bound variant. The key inside must be
/// the signing key, as OpenSSH's agent requires. The server is the host key
/// of the bind for this session, or the host-bound method's own; if both are
/// present they must agree, as OpenSSH's agent requires, or it is `Other`.
///
/// The bind is the newest for the session that the local client sent; only
/// without one, the newest the remote host of a forwarded connection sent
/// (`relayed`). So a remote host cannot rename a session its local client
/// bound, and where it names one itself the result says so (`host_claimed`).
fn userauth(public_blob: &[u8], message: &[u8], binds: &[SessionBinding]) -> Option<Classified> {
    let mut fields = message;
    let session_id = Vec::<u8>::decode(&mut fields).ok()?;
    if u8::decode(&mut fields).ok()? != USERAUTH_REQUEST {
        return None;
    }
    let user = Vec::<u8>::decode(&mut fields).ok()?;
    let _service = Vec::<u8>::decode(&mut fields).ok()?;
    let method = Vec::<u8>::decode(&mut fields).ok()?;
    let hostbound = match method.as_slice() {
        b"publickey" => false,
        b"publickey-hostbound-v00@openssh.com" => true,
        _ => return None,
    };
    if u8::decode(&mut fields).ok()? != 1 {
        return None;
    }
    let _algorithm = Vec::<u8>::decode(&mut fields).ok()?;
    let key = Vec::<u8>::decode(&mut fields).ok()?;
    let signed_host = if hostbound {
        let host_key = Vec::<u8>::decode(&mut fields).ok()?;
        if host_key.is_empty() || host_key.len() > MAX_HOST_KEY {
            return None;
        }
        Some(host_key_fingerprint(&host_key))
    } else {
        None
    };
    if !fields.is_empty() || key != public_blob {
        return None;
    }
    let newest = |relayed: bool| {
        binds
            .iter()
            .rev()
            .find(|bind| bind.relayed == relayed && bind.session_id == session_id)
    };
    let bind = newest(false).or_else(|| newest(true));
    let host_claimed = signed_host.is_none() && bind.is_some_and(|bind| bind.relayed);
    let bound_host = bind
        .map(|bind| bind.host_key.clone())
        .filter(|host| !host.is_empty());
    let host = match (bound_host, signed_host) {
        (Some(bound), Some(signed)) if bound != signed => return None,
        (bound, signed) => bound.or(signed).unwrap_or_default(),
    };
    Some(Classified {
        kind: SignKind::UserAuth {
            user: display_detail(user)?,
            host,
        },
        host_claimed,
    })
}

/// Whether a character draws as nothing or changes how its neighbours are
/// drawn: controls, line and paragraph separators, zero-width and
/// direction marks, bidi embeddings and isolates, and the byte order mark.
/// Text containing one can pass for something else on a prompt.
pub(crate) fn is_invisible(c: char) -> bool {
    c.is_control()
        || matches!(
            c,
            '\u{200b}'..='\u{200f}'
                | '\u{2028}'..='\u{202e}'
                | '\u{2066}'..='\u{2069}'
                | '\u{feff}'
        )
}

/// `text` with every invisible character written out as `\uXXXX`, for text
/// the agent shows but does not compare (a process path, a key's name).
pub fn visible_text(text: &str) -> String {
    let mut shown = String::with_capacity(text.len());
    for c in text.chars() {
        if is_invisible(c) {
            shown.push_str(&format!("\\u{:04x}", u32::from(c)));
        } else {
            shown.push(c);
        }
    }
    shown
}

/// A namespace or login fit to display and compare exactly: non-empty,
/// bounded UTF-8 without invisible characters.
fn display_detail(bytes: Vec<u8>) -> Option<String> {
    if bytes.is_empty() || bytes.len() > MAX_SIGN_DETAIL {
        return None;
    }
    let text = String::from_utf8(bytes).ok()?;
    (!text.chars().any(is_invisible)).then_some(text)
}

pub fn decode_request(frame: &[u8]) -> Option<AgentRequest> {
    let header: [u8; 4] = frame.get(..4)?.try_into().ok()?;
    let declared = usize::try_from(u32::from_be_bytes(header)).ok()?;
    if declared == 0 || declared > MAX_FRAME_LEN || frame.len() != declared.checked_add(4)? {
        return None;
    }

    let payload = &frame[4..];
    match payload.first().copied()? {
        REQUEST_IDENTITIES if payload.len() == 1 => Some(AgentRequest::Identities),
        SIGN_REQUEST => decode_sign_request(&payload[1..]),
        EXTENSION => decode_session_bind(&payload[1..]),
        _ => None,
    }
}

/// Whether a frame `decode_request` refused could have been a
/// `session-bind@openssh.com`: an extension request that names it, or whose
/// name cannot be read at all. The caller must then assume the refused bind
/// said "forwarding". OpenSSH's client carries on after a refused bind, so a
/// server that makes its own bind unparseable (a host key over
/// `MAX_HOST_KEY`, say) would otherwise leave the relayed connection looking
/// local and able to ride the local `ssh`'s grants.
pub fn may_be_session_bind(frame: &[u8]) -> bool {
    let Some((&EXTENSION, mut fields)) = frame.get(4..).and_then(<[u8]>::split_first) else {
        return false;
    };
    match Vec::<u8>::decode(&mut fields) {
        Ok(name) => name == SESSION_BIND,
        Err(_) => true,
    }
}

fn decode_session_bind(mut fields: &[u8]) -> Option<AgentRequest> {
    if Vec::<u8>::decode(&mut fields).ok()? != SESSION_BIND {
        return None;
    }
    let host_key = Vec::<u8>::decode(&mut fields).ok()?;
    let session_id = Vec::<u8>::decode(&mut fields).ok()?;
    let signature = Vec::<u8>::decode(&mut fields).ok()?;
    let forwarding = match u8::decode(&mut fields).ok()? {
        0 => false,
        1 => true,
        _ => return None,
    };
    if !fields.is_empty()
        || host_key.is_empty()
        || host_key.len() > MAX_HOST_KEY
        || session_id.is_empty()
        || session_id.len() > MAX_SESSION_ID
    {
        return None;
    }
    let host_key = verified_host(&host_key, &session_id, &signature);
    Some(AgentRequest::SessionBind {
        forwarding,
        binding: SessionBinding {
            session_id,
            host_key,
            relayed: false,
        },
    })
}

/// The bind's host key fingerprint, only when `signature` is the server's
/// signature over `session_id` under that key, or under the key a host
/// certificate certifies (as OpenSSH's agent checks it; the certificate itself
/// is the client's to judge). "" otherwise. Ed25519, RSA and ECDSA host keys
/// verify; anything else names no server, so a login on it gets no grant.
fn verified_host(host_key: &[u8], session_id: &[u8], signature: &[u8]) -> String {
    let key = PublicKey::from_bytes(host_key)
        .ok()
        .or_else(|| certified_key(host_key));
    let verified = match (key, Signature::try_from(signature)) {
        (Some(key), Ok(signature)) => Verifier::verify(&key, session_id, &signature).is_ok(),
        _ => false,
    };
    if verified {
        host_key_fingerprint(host_key)
    } else {
        String::new()
    }
}

/// The plain public key inside an OpenSSH host certificate, read from the
/// fields that lead it (PROTOCOL.certkeys): the type, a nonce, then the key's
/// own fields. Read by hand because ssh-key 0.6.7 refuses a certificate valid
/// "forever" (`valid_before` of 2^64-1), which is what `ssh-keygen -s` writes
/// by default.
fn certified_key(certificate: &[u8]) -> Option<PublicKey> {
    let mut fields = certificate;
    let algorithm = Vec::<u8>::decode(&mut fields).ok()?;
    let plain = algorithm.strip_suffix(b"-cert-v01@openssh.com")?;
    let key_fields = match plain {
        b"ssh-ed25519" => 1,
        b"ssh-rsa" | b"ecdsa-sha2-nistp256" | b"ecdsa-sha2-nistp384" | b"ecdsa-sha2-nistp521" => 2,
        _ => return None,
    };
    let _nonce = Vec::<u8>::decode(&mut fields).ok()?;
    let mut key = Vec::new();
    plain.encode(&mut key).ok()?;
    for _ in 0..key_fields {
        Vec::<u8>::decode(&mut fields).ok()?.encode(&mut key).ok()?;
    }
    PublicKey::from_bytes(&key).ok()
}

fn decode_sign_request(mut fields: &[u8]) -> Option<AgentRequest> {
    let key_blob = Vec::<u8>::decode(&mut fields).ok()?;
    let message = Vec::<u8>::decode(&mut fields).ok()?;
    let flags = u32::decode(&mut fields).ok()?;
    if !fields.is_empty() {
        return None;
    }
    Some(AgentRequest::Sign {
        public_blob: key_blob,
        message,
        flags,
    })
}

pub fn signature_response(signature: Signature) -> Option<Vec<u8>> {
    signature_payload(signature).map(response)
}

fn signature_payload(signature: Signature) -> Option<Vec<u8>> {
    let signature_bytes = Vec::<u8>::try_from(signature).ok()?;
    let mut payload = vec![SIGN_RESPONSE];
    signature_bytes.encode(&mut payload).ok()?;
    (payload.len() <= MAX_FRAME_LEN).then_some(payload)
}

pub fn identities_response(public: &[(&[u8], &str)]) -> Vec<u8> {
    let mut payload = vec![IDENTITIES_ANSWER];
    let Some(count) = u32::try_from(public.len()).ok() else {
        return failure_response();
    };
    if count.encode(&mut payload).is_err() {
        return failure_response();
    }
    for (blob, comment) in public {
        if blob.encode(&mut payload).is_err()
            || comment.encode(&mut payload).is_err()
            || payload.len() > MAX_FRAME_LEN
        {
            return failure_response();
        }
    }
    response(payload)
}

pub fn failure_response() -> Vec<u8> {
    response(vec![FAILURE])
}

pub fn success_response() -> Vec<u8> {
    response(vec![SUCCESS])
}

fn response(payload: Vec<u8>) -> Vec<u8> {
    if payload.len() > MAX_FRAME_LEN {
        return vec![0, 0, 0, 1, FAILURE];
    }
    let mut frame = Vec::with_capacity(payload.len() + 4);
    let Ok(length) = u32::try_from(payload.len()) else {
        return vec![0, 0, 0, 1, FAILURE];
    };
    frame.extend_from_slice(&length.to_be_bytes());
    frame.extend_from_slice(&payload);
    frame
}

#[cfg(test)]
mod tests {
    use super::{
        classify, decode_request, host_key_fingerprint, response, signature_payload, visible_text,
        AgentRequest, Classified, SessionBinding, SignKind, MAX_FRAME_LEN,
    };
    use crate::signing;
    use rand_core::OsRng;
    use signature::{Signer, Verifier};
    use ssh_encoding::{Decode, Encode};
    use ssh_key::private::{Ed25519Keypair, RsaKeypair};
    use ssh_key::{Algorithm, EcdsaCurve, HashAlg, PrivateKey, Signature};

    /// A private identity for testing the wire handling directly; production
    /// signing goes through `KeyStore` and `ApprovalManager`.
    struct Identity {
        key: PrivateKey,
        public_blob: Vec<u8>,
        comment: String,
    }

    impl Identity {
        fn new(key: PrivateKey, comment: &str) -> Self {
            let public_blob = key.public_key().to_bytes().unwrap();
            let comment = comment.to_owned();
            Self {
                key,
                public_blob,
                comment,
            }
        }
    }

    /// Handle one length-prefixed frame. The length is checked before
    /// anything is sliced or allocated; the reply always fits the cap.
    fn handle_frame(frame: &[u8], identities: &[Identity]) -> Vec<u8> {
        response(handle(frame, identities).unwrap_or_else(|| vec![FAILURE]))
    }

    /// The kind alone, for a request whose server nobody claimed.
    fn classify_sign(public_blob: &[u8], message: &[u8], binds: &[SessionBinding]) -> SignKind {
        classify(public_blob, message, binds).kind
    }

    fn assert_refused(frame: &[u8], identities: &[Identity]) {
        assert_eq!(
            response_payload(&handle_frame(frame, identities)),
            &[FAILURE]
        );
    }

    /// A login as `git`, to the server with this host key fingerprint.
    fn git_login(host: &str) -> SignKind {
        SignKind::UserAuth {
            user: "git".into(),
            host: host.into(),
        }
    }

    fn hostbound(key: &[u8], host: &[u8]) -> Vec<u8> {
        let method = b"publickey-hostbound-v00@openssh.com";
        userauth(b"git", method, key, Some(host))
    }

    fn handle(frame: &[u8], identities: &[Identity]) -> Option<Vec<u8>> {
        match decode_request(frame)? {
            AgentRequest::Identities => identities_answer(identities),
            AgentRequest::Sign {
                public_blob,
                message,
                flags,
            } => sign_response_fields(&public_blob, &message, flags, identities),
            AgentRequest::SessionBind { .. } => Some(vec![SUCCESS]),
        }
    }

    fn identities_answer(identities: &[Identity]) -> Option<Vec<u8>> {
        let mut payload = vec![IDENTITIES_ANSWER];
        u32::try_from(identities.len())
            .ok()?
            .encode(&mut payload)
            .ok()?;
        for identity in identities {
            identity.public_blob.encode(&mut payload).ok()?;
            identity.comment.encode(&mut payload).ok()?;
            if payload.len() > MAX_FRAME_LEN {
                return None;
            }
        }
        Some(payload)
    }

    fn sign_response_fields(
        key_blob: &[u8],
        message: &[u8],
        flags: u32,
        identities: &[Identity],
    ) -> Option<Vec<u8>> {
        let identity = identities
            .iter()
            .find(|identity| identity.public_blob == key_blob)?;
        let signature = signing::sign(&identity.key, message, flags)?;
        signature_payload(signature)
    }

    const FAILURE: u8 = 5;
    const SUCCESS: u8 = 6;
    const REQUEST_IDENTITIES: u8 = 11;
    const IDENTITIES_ANSWER: u8 = 12;
    const SIGN_REQUEST: u8 = 13;
    const SIGN_RESPONSE: u8 = 14;
    const RSA_SHA2_256: u32 = 2;
    const RSA_SHA2_512: u32 = 4;

    fn frame(payload: &[u8]) -> Vec<u8> {
        let mut encoded = Vec::with_capacity(payload.len() + 4);
        u32::try_from(payload.len())
            .unwrap()
            .encode(&mut encoded)
            .unwrap();
        encoded.extend_from_slice(payload);
        encoded
    }

    fn string(value: &[u8], out: &mut Vec<u8>) {
        value.encode(out).unwrap();
    }

    fn response_payload(response: &[u8]) -> &[u8] {
        let declared = u32::from_be_bytes(response[..4].try_into().unwrap()) as usize;
        assert_eq!(declared, response.len() - 4);
        &response[4..]
    }

    fn sign_request(key_blob: &[u8], message: &[u8], flags: u32) -> Vec<u8> {
        let mut payload = vec![SIGN_REQUEST];
        string(key_blob, &mut payload);
        string(message, &mut payload);
        flags.encode(&mut payload).unwrap();
        frame(&payload)
    }

    fn signature(response: &[u8]) -> Signature {
        let payload = response_payload(response);
        assert_eq!(payload[0], SIGN_RESPONSE);
        let mut encoded = &payload[1..];
        let signature_bytes = Vec::<u8>::decode(&mut encoded).unwrap();
        assert!(encoded.is_empty());
        Signature::try_from(signature_bytes.as_slice()).unwrap()
    }

    #[test]
    fn lists_openssh_encoded_identities() {
        let ed25519 = PrivateKey::random(&mut OsRng, Algorithm::Ed25519).unwrap();
        let rsa = PrivateKey::from(RsaKeypair::random(&mut OsRng, 2048).unwrap());
        let identities = [
            Identity::new(ed25519, "vault ed25519"),
            Identity::new(rsa, "vault rsa"),
        ];

        let response = handle_frame(&frame(&[REQUEST_IDENTITIES]), &identities);
        let payload = response_payload(&response);
        assert_eq!(payload[0], IDENTITIES_ANSWER);
        let mut fields = &payload[1..];
        assert_eq!(u32::decode(&mut fields).unwrap(), 2);
        for identity in identities.iter() {
            assert_eq!(
                Vec::<u8>::decode(&mut fields).unwrap(),
                identity.public_blob
            );
            assert_eq!(String::decode(&mut fields).unwrap(), identity.comment);
        }
        assert!(fields.is_empty());
    }

    #[test]
    fn signs_ed25519_requests_and_rejects_nonzero_flags() {
        let key = PrivateKey::random(&mut OsRng, Algorithm::Ed25519).unwrap();
        let identity = Identity::new(key, "ed25519");
        let message = b"bounded agent protocol vector";

        let signed = signature(&handle_frame(
            &sign_request(&identity.public_blob, message, 0),
            std::slice::from_ref(&identity),
        ));
        assert_eq!(signed.algorithm(), Algorithm::Ed25519);
        Verifier::verify(identity.key.public_key(), message, &signed).unwrap();

        let request = sign_request(&identity.public_blob, message, RSA_SHA2_256);
        assert_refused(&request, &[identity]);
    }

    #[test]
    fn signs_rsa_with_exactly_the_requested_sha2_algorithm() {
        let key = PrivateKey::from(RsaKeypair::random(&mut OsRng, 2048).unwrap());
        let identity = Identity::new(key, "rsa");
        let message = b"rsa protocol vector";

        for (flags, hash) in [
            (RSA_SHA2_256, HashAlg::Sha256),
            (RSA_SHA2_512, HashAlg::Sha512),
        ] {
            let signed = signature(&handle_frame(
                &sign_request(&identity.public_blob, message, flags),
                std::slice::from_ref(&identity),
            ));
            assert_eq!(signed.algorithm(), Algorithm::Rsa { hash: Some(hash) });
            Verifier::verify(identity.key.public_key(), message, &signed).unwrap();
        }

        for flags in [0, RSA_SHA2_256 | RSA_SHA2_512, 8] {
            let request = sign_request(&identity.public_blob, message, flags);
            assert_refused(&request, std::slice::from_ref(&identity));
        }
    }

    #[test]
    fn malformed_and_disallowed_requests_receive_only_bounded_failure() {
        let cases = [
            Vec::new(),
            vec![0, 0, 0, 2, REQUEST_IDENTITIES],
            frame(&[REQUEST_IDENTITIES, 0]),
            frame(&[17]),
            frame(&[18]),
            frame(&[19]),
            frame(&[20]),
            frame(&[21]),
            frame(&[22]),
            frame(&[23]),
            frame(&[25]),
            frame(&[26]),
            frame(&[27, 0, 0, 0, 1, 0xff]),
            frame(&[255]),
        ];

        for request in cases {
            assert_refused(&request, &[]);
        }
    }

    #[test]
    fn lengths_are_rejected_before_body_allocation_or_parsing() {
        let oversized_header = u32::try_from(MAX_FRAME_LEN + 1).unwrap().to_be_bytes();
        assert_refused(&oversized_header, &[]);

        let mut invalid_string = vec![SIGN_REQUEST];
        invalid_string.extend_from_slice(&u32::MAX.to_be_bytes());
        assert_refused(&frame(&invalid_string), &[]);

        let mut unknown_key = vec![SIGN_REQUEST];
        string(b"not an advertised public key", &mut unknown_key);
        string(b"message", &mut unknown_key);
        0_u32.encode(&mut unknown_key).unwrap();
        assert_refused(&frame(&unknown_key), &[]);

        unknown_key.push(0);
        assert_refused(&frame(&unknown_key), &[]);
    }
    fn session_bind(name: &[u8], forwarding: u8, trailing: &[u8]) -> Vec<u8> {
        let host = PrivateKey::from(Ed25519Keypair::from_seed(&[7; 32]));
        let signature = host.try_sign(b"session identifier").unwrap();
        let blob = host.public_key().to_bytes().unwrap();
        bind_frame(
            name,
            &blob,
            b"session identifier",
            &signature,
            forwarding,
            trailing,
        )
    }

    /// A bind of `session_id` to the server with `host_blob`, carrying
    /// `signature` as the server's.
    fn bind_frame(
        name: &[u8],
        host_blob: &[u8],
        session_id: &[u8],
        signature: &Signature,
        forwarding: u8,
        trailing: &[u8],
    ) -> Vec<u8> {
        let mut encoded = Vec::new();
        signature.encode(&mut encoded).unwrap();
        let mut payload = vec![27];
        string(name, &mut payload);
        string(host_blob, &mut payload);
        string(session_id, &mut payload);
        string(&encoded, &mut payload);
        payload.push(forwarding);
        payload.extend_from_slice(trailing);
        frame(&payload)
    }

    fn bound_host(frame: &[u8]) -> String {
        match decode_request(frame) {
            Some(AgentRequest::SessionBind { binding, .. }) => binding.host_key,
            other => panic!("not a bind: {other:?}"),
        }
    }

    /// OpenSSH's agent checks the server's signature over the session id
    /// before trusting a bind's host key; a bind that fails names no server.
    #[test]
    fn a_bind_names_its_server_only_when_the_host_signature_verifies() {
        let session = b"session identifier".as_slice();
        let sign = |key: &PrivateKey, data: &[u8]| match key.algorithm() {
            Algorithm::Rsa { .. } => signing::sign(key, data, 4).unwrap(),
            _ => key.try_sign(data).unwrap(),
        };
        let ecdsa = |curve| PrivateKey::random(&mut OsRng, Algorithm::Ecdsa { curve }).unwrap();
        // A host certificate's leading fields: its type, a nonce, the key's
        // own fields. The rest (validity, CA, signature) is not read here.
        let certificate = |host: &PrivateKey| {
            let mut plain = host.public_key().to_bytes().unwrap();
            let mut fields = plain.as_slice();
            let name = Vec::<u8>::decode(&mut fields).unwrap();
            let mut blob = Vec::new();
            [name.as_slice(), b"-cert-v01@openssh.com"]
                .concat()
                .encode(&mut blob)
                .unwrap();
            b"nonce".as_slice().encode(&mut blob).unwrap();
            blob.extend_from_slice(fields);
            u64::MAX.encode(&mut blob).unwrap();
            plain.clear();
            blob
        };
        let rsa = PrivateKey::from(
            RsaKeypair::random(&mut OsRng, crate::rsa_keys::MIN_RSA_KEY_BITS).unwrap(),
        );
        let hosts = [
            PrivateKey::random(&mut OsRng, Algorithm::Ed25519).unwrap(),
            rsa,
            ecdsa(EcdsaCurve::NistP256),
            ecdsa(EcdsaCurve::NistP384),
            ecdsa(EcdsaCurve::NistP521),
        ];
        let plain = hosts
            .iter()
            .map(|host| (host.public_key().to_bytes().unwrap(), host));
        let certified = hosts.iter().map(|host| (certificate(host), host));
        for (blob, signer) in plain.chain(certified) {
            let name = b"session-bind@openssh.com";
            let good = bind_frame(name, &blob, session, &sign(signer, session), 0, b"");
            assert_eq!(bound_host(&good), host_key_fingerprint(&blob));
            let other_session = sign(signer, b"another session");
            let forged = bind_frame(name, &blob, session, &other_session, 0, b"");
            assert_eq!(bound_host(&forged), "");
        }
    }

    fn bound(session_id: &[u8], host_key: &[u8]) -> SessionBinding {
        SessionBinding {
            session_id: session_id.to_vec(),
            host_key: host_key_fingerprint(host_key),
            relayed: false,
        }
    }

    /// A bind the remote host of a forwarded connection sent.
    fn relayed(session_id: &[u8], host_key: &[u8]) -> SessionBinding {
        SessionBinding {
            relayed: true,
            ..bound(session_id, host_key)
        }
    }

    #[test]
    fn session_bind_is_read_for_its_forwarding_flag_and_bound_host() {
        let host = PrivateKey::from(Ed25519Keypair::from_seed(&[7; 32]));
        let binding = bound(
            b"session identifier",
            &host.public_key().to_bytes().unwrap(),
        );
        assert_eq!(
            decode_request(&session_bind(b"session-bind@openssh.com", 0, b"")),
            Some(AgentRequest::SessionBind {
                forwarding: false,
                binding: binding.clone()
            })
        );
        assert_eq!(
            decode_request(&session_bind(b"session-bind@openssh.com", 1, b"")),
            Some(AgentRequest::SessionBind {
                forwarding: true,
                binding
            })
        );
        assert_eq!(
            response_payload(&handle_frame(
                &session_bind(b"session-bind@openssh.com", 1, b""),
                &[]
            )),
            &[SUCCESS]
        );

        // Other extensions, a non-boolean flag or a trailing byte all fail.
        for malformed in [
            session_bind(b"restrict-destination-v00@openssh.com", 1, b""),
            session_bind(b"session-bind@openssh.com", 2, b""),
            session_bind(b"session-bind@openssh.com", 1, b"x"),
        ] {
            assert_eq!(decode_request(&malformed), None);
            assert_refused(&malformed, &[]);
        }
    }

    #[test]
    fn a_refused_bind_is_recognised_so_the_server_can_fail_closed() {
        // A host key past MAX_HOST_KEY: what a padded host certificate from a
        // hostile server looks like. Refused, but still known to be a bind.
        let mut oversized = vec![27];
        string(b"session-bind@openssh.com", &mut oversized);
        string(&vec![0; super::MAX_HOST_KEY + 1], &mut oversized);
        string(b"session identifier", &mut oversized);
        string(b"host signature", &mut oversized);
        oversized.push(1);
        let oversized = frame(&oversized);

        for refused in [
            oversized,
            session_bind(b"session-bind@openssh.com", 2, b""),
            session_bind(b"session-bind@openssh.com", 1, b"x"),
            // Nothing after the name: a truncated bind.
            frame(
                &[
                    &[27_u8][..],
                    &24_u32.to_be_bytes(),
                    b"session-bind@openssh.com",
                ]
                .concat(),
            ),
            // A name whose length runs past the frame cannot be ruled out.
            frame(&[27, 0xff, 0xff, 0xff, 0xff, b's']),
        ] {
            assert_eq!(decode_request(&refused), None);
            assert!(super::may_be_session_bind(&refused));
        }

        // Only extension frames, and not ones naming something else.
        for other in [
            session_bind(b"restrict-destination-v00@openssh.com", 1, b""),
            frame(&[REQUEST_IDENTITIES, 0]),
            frame(&[SIGN_REQUEST]),
            frame(&[27, 0, 0, 0, 1, 0xff]),
            vec![0, 0, 0, 1],
            Vec::new(),
        ] {
            assert!(!super::may_be_session_bind(&other));
        }
    }

    fn sshsig(namespace: &[u8], hash: &[u8]) -> Vec<u8> {
        let mut data = b"SSHSIG".to_vec();
        string(namespace, &mut data);
        string(b"", &mut data);
        string(hash, &mut data);
        string(&[0xab; 32], &mut data);
        data
    }

    fn userauth(user: &[u8], method: &[u8], key: &[u8], host_key: Option<&[u8]>) -> Vec<u8> {
        let mut data = Vec::new();
        string(&[7; 32], &mut data);
        data.push(50);
        string(user, &mut data);
        string(b"ssh-connection", &mut data);
        string(method, &mut data);
        data.push(1);
        string(b"ssh-ed25519", &mut data);
        string(key, &mut data);
        if let Some(host_key) = host_key {
            string(host_key, &mut data);
        }
        data
    }

    #[test]
    fn host_key_fingerprints_match_ssh_keygen() {
        // `ssh-keygen -lf` on this ed25519 host key prints this fingerprint.
        let blob = [
            0, 0, 0, 11, b's', b's', b'h', b'-', b'e', b'd', b'2', b'5', b'5', b'1', b'9', 0, 0, 0,
            32,
        ]
        .iter()
        .copied()
        .chain([0x42; 32])
        .collect::<Vec<u8>>();
        assert_eq!(
            host_key_fingerprint(&blob),
            "SHA256:LgZpRzWEAbVvBimxTv69/UB88PD8jyOSDqfozr+iNX0"
        );
    }

    #[test]
    fn sign_requests_are_classified_by_what_they_sign() {
        let key = b"the requested key";
        assert_eq!(
            classify_sign(key, &sshsig(b"git", b"sha512"), &[]),
            SignKind::SshSig {
                namespace: "git".into()
            }
        );
        assert_eq!(
            classify_sign(key, &userauth(b"git", b"publickey", key, None), &[]),
            git_login("")
        );
        assert_eq!(
            classify_sign(
                key,
                &userauth(
                    b"deploy",
                    b"publickey-hostbound-v00@openssh.com",
                    key,
                    Some(b"server host key")
                ),
                &[]
            ),
            SignKind::UserAuth {
                user: "deploy".into(),
                host: host_key_fingerprint(b"server host key")
            }
        );

        let mut trailing = sshsig(b"git", b"sha512");
        trailing.push(0);
        let unrecognised = [
            b"payload".to_vec(),
            trailing,
            sshsig(b"", b"sha512"),
            sshsig(b"git", b"md5"),
            sshsig(b"git\n", b"sha512"),
            // Characters that draw as nothing, or reorder what follows.
            sshsig("git\u{202e}gis".as_bytes(), b"sha512"),
            sshsig("g\u{200b}it".as_bytes(), b"sha512"),
            sshsig("git\u{feff}".as_bytes(), b"sha512"),
            sshsig("a\u{2066}b".as_bytes(), b"sha512"),
            sshsig("a\u{2028}b".as_bytes(), b"sha512"),
            sshsig(&[b'n'; 257], b"sha512"),
            sshsig(&[0xff, 0xfe], b"sha512"),
            // A login for a different key than the one asked to sign it.
            userauth(b"git", b"publickey", b"another key", None),
            // Host-bound without the host key, and a method that is not one.
            userauth(b"git", b"publickey-hostbound-v00@openssh.com", key, None),
            userauth(b"git", b"password", key, None),
        ];
        for data in unrecognised {
            assert_eq!(classify_sign(key, &data, &[]), SignKind::Other);
        }
    }

    #[test]
    fn a_login_goes_to_the_host_its_session_was_bound_to() {
        let key = b"the requested key";
        let login = userauth(b"git", b"publickey", key, None);
        let binds = [
            bound(&[9; 32], b"first hop host key"),
            bound(&[7; 32], b"github host key"),
        ];
        let github = git_login(&host_key_fingerprint(b"github host key"));
        assert_eq!(classify_sign(key, &login, &binds), github);
        // A bind for another session says nothing about this login.
        assert_eq!(classify_sign(key, &login, &binds[..1]), git_login(""));

        // Host-bound logins must name the host their session is bound to.
        let signed = |host: &[u8]| classify_sign(key, &hostbound(key, host), &binds);
        assert_eq!(signed(b"github host key"), github);
        assert_eq!(signed(b"some other host key"), SignKind::Other);
    }

    /// The forwarded-agent case: after the local client's forwarding bind
    /// (for the hop), the hop sends a bind of its own naming a server and a
    /// session of its choosing, then asks for a plain login on that session.
    /// The host is still reported, as the remote host's claim.
    #[test]
    fn a_server_named_only_by_the_remote_host_is_marked_as_its_claim() {
        let key = b"the requested key";
        let login = userauth(b"git", b"publickey", key, None);
        let github = host_key_fingerprint(b"github host key");
        let binds = [
            bound(&[9; 32], b"first hop host key"),
            relayed(&[7; 32], b"github host key"),
        ];
        assert_eq!(
            classify(key, &login, &binds),
            Classified {
                kind: git_login(&github),
                host_claimed: true
            }
        );

        // The local client's own bind for the session is its report, not a
        // claim; so is no bind at all (nothing is named).
        for local in [
            vec![bound(&[7; 32], b"github host key")],
            vec![bound(&[9; 32], b"first hop host key")],
            vec![],
        ] {
            assert!(!classify(key, &login, &local).host_claimed);
        }

        // A host-bound login carries the host key in the data that is
        // signed, so the signature works nowhere else: not a claim, whoever
        // sent the bind, and none is needed.
        for with in [&binds[..], &[]] {
            assert_eq!(
                classify(key, &hostbound(key, b"github host key"), with),
                Classified {
                    kind: git_login(&github),
                    host_claimed: false
                }
            );
        }
        // A relayed bind that disagrees with the signed host is still
        // unrecognised data, as a local one is.
        assert_eq!(
            classify(key, &hostbound(key, b"some other host key"), &binds),
            Classified {
                kind: SignKind::Other,
                host_claimed: false
            }
        );

        // Nothing but a login has a server to claim.
        let mut sshsig = b"SSHSIG".to_vec();
        for field in [&b"git"[..], b"", b"sha512", &[0; 64]] {
            string(field, &mut sshsig);
        }
        assert_eq!(
            classify(key, &sshsig, &binds),
            Classified {
                kind: SignKind::SshSig {
                    namespace: "git".into()
                },
                host_claimed: false
            }
        );
        assert!(!classify(key, b"anything else", &binds).host_claimed);
    }

    /// The remote host cannot rename a session the local client bound: the
    /// local bind is the one read, however many relayed ones follow it.
    /// Among binds from the same side the newest still wins.
    #[test]
    fn a_relayed_bind_does_not_replace_the_local_clients_bind_for_a_session() {
        let key = b"the requested key";
        let login = userauth(b"git", b"publickey", key, None);
        let to = |host: &[u8], host_claimed: bool| Classified {
            kind: git_login(&host_key_fingerprint(host)),
            host_claimed,
        };
        assert_eq!(
            classify(
                key,
                &login,
                &[
                    bound(&[7; 32], b"first hop host key"),
                    relayed(&[7; 32], b"github host key"),
                    relayed(&[7; 32], b"another host key"),
                ]
            ),
            to(b"first hop host key", false)
        );
        assert_eq!(
            classify(
                key,
                &login,
                &[
                    relayed(&[7; 32], b"github host key"),
                    relayed(&[7; 32], b"another host key"),
                ]
            ),
            to(b"another host key", true)
        );
        assert_eq!(
            classify(
                key,
                &login,
                &[
                    bound(&[7; 32], b"first host key"),
                    bound(&[7; 32], b"second host key"),
                ]
            ),
            to(b"second host key", false)
        );
    }

    #[test]
    fn logins_to_different_hosts_are_different_kinds() {
        let to = git_login;
        assert_ne!(to("SHA256:a"), to("SHA256:b"));
        assert_ne!(to("SHA256:a"), to(""));
        assert_eq!(to("SHA256:a").host(), "SHA256:a");
        assert_eq!(SignKind::Other.host(), "");
    }

    #[test]
    fn visible_text_escapes_what_cannot_be_seen() {
        assert_eq!(visible_text("/usr/bin/ssh"), "/usr/bin/ssh");
        assert_eq!(visible_text("caf\u{e9} \u{1f511}"), "caf\u{e9} \u{1f511}");
        assert_eq!(
            visible_text("/home/u/x\n/usr/bin/ssh-keygen"),
            "/home/u/x\\u000a/usr/bin/ssh-keygen"
        );
        assert_eq!(visible_text("a\u{202e}b\u{200b}c"), "a\\u202eb\\u200bc");
        assert_eq!(
            visible_text("\u{7f}\u{85}\u{feff}"),
            "\\u007f\\u0085\\ufeff"
        );
        assert_eq!(visible_text("x\u{2066}y\u{2069}"), "x\\u2066y\\u2069");
    }

    #[test]
    fn each_kind_names_its_operation_and_detail() {
        let sig = SignKind::SshSig {
            namespace: "git".into(),
        };
        assert_eq!((sig.operation(), sig.detail()), ("sshsig", "git"));
        let login = SignKind::UserAuth {
            user: "root".into(),
            host: String::new(),
        };
        assert_eq!((login.operation(), login.detail()), ("ssh-auth", "root"));
        assert_eq!(
            (SignKind::Other.operation(), SignKind::Other.detail()),
            ("ssh-sign", "")
        );
    }
}
