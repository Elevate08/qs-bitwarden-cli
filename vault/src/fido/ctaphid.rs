//! CTAPHID: messages cut into 64-byte HID reports.

pub const REPORT: usize = 64;
pub const BROADCAST: u32 = 0xffff_ffff;

pub const PING: u8 = 0x01;
pub const INIT: u8 = 0x06;
pub const CBOR: u8 = 0x10;
pub const CANCEL: u8 = 0x11;
pub const KEEPALIVE: u8 = 0x3b;
pub const ERROR: u8 = 0x3f;

pub const ERR_INVALID_COMMAND: u8 = 0x01;
pub const ERR_INVALID_SEQ: u8 = 0x04;
pub const ERR_CHANNEL_BUSY: u8 = 0x06;

/// The largest message the framing can carry (57 + 128 * 59).
const MAX_MESSAGE: usize = 7609;

#[derive(Debug, PartialEq, Eq)]
pub struct Message {
    pub channel: u32,
    pub command: u8,
    pub data: Vec<u8>,
}

/// Puts one message at a time back together.
#[derive(Default)]
pub struct Assembler {
    pending: Option<(Message, usize, u8)>,
}

impl Assembler {
    /// The next report. `Err` is an error code for the given channel.
    pub fn push(&mut self, report: &[u8]) -> Result<Option<Message>, (u32, u8)> {
        if report.len() < 7 {
            return Ok(None);
        }
        let channel = u32::from_be_bytes([report[0], report[1], report[2], report[3]]);
        if report[4] & 0x80 != 0 {
            let command = report[4] & 0x7f;
            // Another channel may not interrupt, except to set one up.
            if matches!(&self.pending, Some((m, ..)) if m.channel != channel) && command != INIT {
                return Err((channel, ERR_CHANNEL_BUSY));
            }
            let length = usize::from(u16::from_be_bytes([report[5], report[6]]));
            if length > MAX_MESSAGE {
                return Err((channel, ERR_INVALID_SEQ));
            }
            let data = report[7..].iter().copied().take(length).collect();
            self.pending = Some((
                Message {
                    channel,
                    command,
                    data,
                },
                length,
                0,
            ));
        } else {
            let Some((message, length, next)) = &mut self.pending else {
                return Ok(None);
            };
            if message.channel != channel {
                return Ok(None);
            }
            if report[4] != *next {
                self.pending = None;
                return Err((channel, ERR_INVALID_SEQ));
            }
            *next += 1;
            let left = *length - message.data.len();
            message.data.extend(report[5..].iter().copied().take(left));
        }
        Ok(match &self.pending {
            Some((m, length, _)) if m.data.len() == *length => self.pending.take().map(|p| p.0),
            _ => None,
        })
    }
}

/// `data` as the reports that carry it.
pub fn reports(channel: u32, command: u8, data: &[u8]) -> Vec<[u8; REPORT]> {
    let data = &data[..data.len().min(MAX_MESSAGE)];
    let mut first = [0; REPORT];
    first[..4].copy_from_slice(&channel.to_be_bytes());
    first[4] = command | 0x80;
    first[5..7].copy_from_slice(&(data.len() as u16).to_be_bytes());
    let (head, rest) = data.split_at(data.len().min(REPORT - 7));
    first[7..7 + head.len()].copy_from_slice(head);
    let mut out = vec![first];
    for (sequence, chunk) in rest.chunks(REPORT - 5).enumerate() {
        let mut report = [0; REPORT];
        report[..4].copy_from_slice(&channel.to_be_bytes());
        report[4] = sequence as u8;
        report[5..5 + chunk.len()].copy_from_slice(chunk);
        out.push(report);
    }
    out
}
