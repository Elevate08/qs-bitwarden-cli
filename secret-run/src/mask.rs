//! Masks the injected values in the command's stdout and stderr as they
//! stream past. A value split across two reads is still caught: the end of
//! a read that could be the start of a value is held back until the next one
//! settles it. Only bytes that could still turn into a value are held, so a
//! prompt with no newline reaches the terminal at once unless it ends the
//! way a value begins; `idle_flush` covers that case.
//!
//! Held bytes released by a pause or by the end of the stream are still
//! searched for whole values. A value written in pieces with a pause between
//! is not recognised: the pieces pass through, so all of it can show, except
//! for any other value found whole within one side of the pause. Of two values
//! that overlap, only the first is masked and the rest of the second shows.
//!
//! Values shorter than `MIN_MASKED` bytes are not masked: masking every `1`
//! or `yes` in the output would make it unreadable and hide nothing.

use crate::grow;
use zeroize::Zeroizing;

pub const MASK: &[u8] = b"<concealed by qs-bitwarden>";
pub const MIN_MASKED: usize = 4;

pub struct Masker {
    /// Longest first, so the longest value at a position wins.
    values: Vec<Zeroizing<Vec<u8>>>,
    held: Zeroizing<Vec<u8>>,
}

impl Masker {
    pub fn new<'a>(values: impl IntoIterator<Item = &'a [u8]>) -> Self {
        let mut kept: Vec<Zeroizing<Vec<u8>>> = Vec::new();
        for value in values {
            if value.len() >= MIN_MASKED && !kept.iter().any(|known| known.as_slice() == value) {
                kept.push(Zeroizing::new(value.to_vec()));
            }
        }
        kept.sort_by_key(|value| std::cmp::Reverse(value.len()));
        Self {
            values: kept,
            held: Zeroizing::new(Vec::new()),
        }
    }

    pub fn is_empty(&self) -> bool {
        self.values.is_empty()
    }

    /// Whether bytes are being held back for the next read.
    pub fn holding(&self) -> bool {
        !self.held.is_empty()
    }

    /// Masks `chunk` into `out`, holding back what could be a value's start.
    pub fn push(&mut self, chunk: &[u8], out: &mut Vec<u8>) {
        grow(&mut self.held, chunk);
        self.scan(true, out);
    }

    /// Masks what is held into `out`. With `wait_for_longer`, stops where the
    /// end of the buffer cuts off a value and keeps the rest held; without,
    /// goes through to the end and leaves nothing held.
    fn scan(&mut self, wait_for_longer: bool, out: &mut Vec<u8>) {
        let buffer = std::mem::replace(&mut self.held, Zeroizing::new(Vec::new()));
        let mut emitted = 0;
        let mut at = 0;
        while at < buffer.len() {
            let rest = &buffer[at..];
            // A longer value that the end of this read cuts off: wait for
            // more before deciding anything here.
            if wait_for_longer
                && self
                    .values
                    .iter()
                    .any(|value| value.len() > rest.len() && value.starts_with(rest))
            {
                break;
            }
            if let Some(value) = self.values.iter().find(|value| rest.starts_with(value)) {
                out.extend_from_slice(&buffer[emitted..at]);
                out.extend_from_slice(MASK);
                at += value.len();
                emitted = at;
                continue;
            }
            at += 1;
        }
        out.extend_from_slice(&buffer[emitted..at]);
        grow(&mut self.held, &buffer[at..]);
    }

    /// The output went quiet with bytes held back: they are let through,
    /// rather than leaving a prompt unseen. Whole values among them are
    /// masked (leftmost first, the longest at a position); the rest passes as
    /// it is, including the start of a value the command has not finished
    /// writing. What it writes next is not joined to that start, so a value
    /// written in two pieces with a pause between can show in both.
    pub fn idle_flush(&mut self, out: &mut Vec<u8>) {
        self.scan(false, out);
    }

    /// The stream ended: no longer value can follow, so what is held is
    /// masked the same way. Only bytes that are no part of a match show,
    /// which may include a value cut off by the end.
    pub fn finish(&mut self, out: &mut Vec<u8>) {
        self.scan(false, out);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn masked(values: &[&[u8]], chunks: &[&[u8]]) -> Vec<u8> {
        let mut masker = Masker::new(values.iter().copied());
        let mut out = Vec::new();
        for chunk in chunks {
            masker.push(chunk, &mut out);
        }
        masker.finish(&mut out);
        out
    }

    #[test]
    fn values_are_masked_wherever_the_reads_split_them() {
        let want = [b"a ".as_slice(), MASK, b" b ", MASK, b"\n"].concat();
        let text = b"a hunter22 b abcdefgh\n";
        for split in 0..=text.len() {
            let (one, two) = text.split_at(split);
            assert_eq!(
                masked(&[b"hunter22", b"abcdefgh"], &[one, two]),
                want,
                "split at {split}"
            );
        }
        // The longer of two overlapping values wins, even across a read.
        assert_eq!(
            masked(&[b"abcd", b"abcdefgh"], &[b"xabcd", b"efgh!"]),
            [b"x".as_slice(), MASK, b"!"].concat()
        );
        // Too short to mask.
        assert_eq!(masked(&[b"yes"], &[b"yes yes"]), b"yes yes");
    }

    #[test]
    fn a_whole_value_in_the_held_bytes_is_masked_when_released() {
        let tail = [b"x".as_slice(), MASK].concat();
        assert_eq!(masked(&[b"abcd", b"abcdefgh"], &[b"xabcd"]), tail);
        assert_eq!(
            masked(&[b"cdef", b"abcdefgh"], &[b"abcdef"]),
            [b"ab".as_slice(), MASK].concat()
        );

        let mut masker = Masker::new([b"abcd".as_slice(), b"abcdefgh"]);
        let mut out = Vec::new();
        masker.push(b"xabcd", &mut out);
        assert!(masker.holding());
        masker.idle_flush(&mut out);
        assert_eq!(out, tail);
        assert!(!masker.holding());
    }

    #[test]
    fn only_a_possible_start_is_held_back() {
        let mut masker = Masker::new([b"hunter22".as_slice()]);
        let mut out = Vec::new();
        masker.push(b"Password: ", &mut out);
        assert_eq!(out, b"Password: ");
        assert!(!masker.holding());
        masker.push(b"hun", &mut out);
        assert!(masker.holding());
        masker.idle_flush(&mut out);
        assert_eq!(out, b"Password: hun");
    }
}
