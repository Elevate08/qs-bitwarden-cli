//! The virtual key's traffic: the root broker (`passkey-broker/`) owns
//! `/dev/uhid` and relays its 64-byte HID reports over a unix socket, and
//! this is the loop that answers them.

use super::credential::Credential;
use super::ctap2::{self, Approver};
use super::ctaphid::{self, Assembler, Message, REPORT};
use std::io::{self, Read, Write};
use std::os::unix::net::UnixStream;
use std::sync::mpsc;
use std::thread;
use std::time::Duration;

fn send(device: &mut UnixStream, channel: u32, command: u8, data: &[u8]) -> io::Result<()> {
    for report in ctaphid::reports(channel, command, data) {
        device.write_all(&report)?;
    }
    Ok(())
}

/// Answers the key until the broker closes the connection (or the caller
/// shuts it down). `credentials` is read afresh for each request.
pub fn serve(
    mut device: UnixStream,
    credentials: impl Fn() -> Vec<Credential> + Send + Sync + 'static,
    approver: impl Approver + Send + Sync + 'static,
) -> io::Result<()> {
    let (events, inbox) = mpsc::channel::<[u8; REPORT]>();
    let mut reader = device.try_clone()?;
    thread::spawn(move || {
        let mut report = [0u8; REPORT];
        while reader.read_exact(&mut report).is_ok() {
            if events.send(report).is_err() {
                break;
            }
        }
    });

    let credentials = std::sync::Arc::new(credentials);
    let approver = std::sync::Arc::new(approver);
    let mut assembler = Assembler::default();
    let mut next_channel = 1u32;
    // The one CBOR request being answered, on its own thread so keepalives
    // go out and a cancel comes in while the user decides.
    let mut busy: Option<(u32, mpsc::Receiver<Vec<u8>>)> = None;
    loop {
        let event = match inbox.recv_timeout(Duration::from_millis(100)) {
            Ok(event) => Some(event),
            Err(mpsc::RecvTimeoutError::Timeout) => None,
            Err(mpsc::RecvTimeoutError::Disconnected) => return Ok(()),
        };
        if let Some((channel, answer)) = &busy {
            match answer.try_recv() {
                Ok(data) => {
                    send(&mut device, *channel, ctaphid::CBOR, &data)?;
                    busy = None;
                }
                // 2: waiting for the user.
                Err(mpsc::TryRecvError::Empty) if event.is_none() => {
                    send(&mut device, *channel, ctaphid::KEEPALIVE, &[2])?;
                }
                Err(mpsc::TryRecvError::Empty) => {}
                Err(mpsc::TryRecvError::Disconnected) => {
                    send(&mut device, *channel, ctaphid::CBOR, &[ctap2::OTHER])?;
                    busy = None;
                }
            }
        }
        let Some(report) = event else {
            continue;
        };
        let Message {
            channel,
            command,
            data,
        } = match assembler.push(&report) {
            Ok(Some(message)) => message,
            Ok(None) => continue,
            Err((channel, code)) => {
                send(&mut device, channel, ctaphid::ERROR, &[code])?;
                continue;
            }
        };
        match command {
            ctaphid::INIT => {
                let mut reply = data;
                reply.resize(8, 0);
                let assigned = if channel == ctaphid::BROADCAST {
                    next_channel += 1;
                    next_channel
                } else {
                    channel
                };
                reply.extend(assigned.to_be_bytes());
                // Protocol 2, version 0.0.0; CBOR, no U2F messages.
                reply.extend([2, 0, 0, 0, 0x04 | 0x08]);
                send(&mut device, channel, ctaphid::INIT, &reply)?;
            }
            ctaphid::PING => send(&mut device, channel, ctaphid::PING, &data)?,
            ctaphid::CANCEL => {
                if busy.as_ref().is_some_and(|(c, _)| *c == channel) {
                    // The card goes; whatever it answers is dropped.
                    approver.cancel();
                    send(
                        &mut device,
                        channel,
                        ctaphid::CBOR,
                        &[ctap2::KEEPALIVE_CANCEL],
                    )?;
                    busy = None;
                }
            }
            ctaphid::CBOR if busy.is_some() => {
                send(
                    &mut device,
                    channel,
                    ctaphid::ERROR,
                    &[ctaphid::ERR_CHANNEL_BUSY],
                )?;
            }
            ctaphid::CBOR => {
                let (done, answer) = mpsc::channel();
                let (credentials, approver) = (credentials.clone(), approver.clone());
                thread::spawn(move || {
                    let _ = done.send(ctap2::handle(&data, &credentials(), &*approver));
                });
                busy = Some((channel, answer));
            }
            _ => send(
                &mut device,
                channel,
                ctaphid::ERROR,
                &[ctaphid::ERR_INVALID_COMMAND],
            )?,
        }
    }
}
