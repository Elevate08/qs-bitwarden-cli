//! The vault's passkeys as a virtual FIDO2 security key, so a
//! browser can sign in with them without the Bitwarden extension. Sign-in
//! only (`authenticatorGetAssertion`): nothing is created or written back.
//!
//! `server` is what the panel drives, `device` the traffic with the root
//! broker, `ctaphid` the USB HID framing, `ctap2` the two commands answered,
//! `cbor` the encoding they use.

pub mod cbor;
pub mod credential;
pub mod ctap2;
pub mod ctaphid;
pub mod device;
pub mod server;
