//! `inject`: `{{ bw://<item>/<field> }}` placeholders in a template, spaces
//! inside the braces optional. A `{{ ... }}` that does not hold a `bw://`
//! reference is left as it is (other template languages use the braces).

use crate::reference::Reference;
use zeroize::Zeroizing;

/// The largest template read.
pub const MAX_TEMPLATE: u64 = 1024 * 1024;

pub enum Piece {
    Text(std::ops::Range<usize>),
    Ref(Reference),
}

pub fn parse(template: &[u8]) -> Result<Vec<Piece>, String> {
    let mut pieces = Vec::new();
    let mut text_from = 0;
    let mut at = 0;
    while let Some(open) = find(&template[at..], b"{{").map(|n| at + n) {
        let Some(close) = find(&template[open + 2..], b"}}").map(|n| open + 2 + n) else {
            break;
        };
        let inner = std::str::from_utf8(&template[open + 2..close]).map(str::trim);
        match inner {
            Ok(inner) if inner.starts_with(crate::reference::SCHEME) => {
                let reference = Reference::parse(inner)
                    .map_err(|why| format!("{}: {why}", inner.escape_debug()))?;
                if open > text_from {
                    pieces.push(Piece::Text(text_from..open));
                }
                pieces.push(Piece::Ref(reference));
                at = close + 2;
                text_from = at;
            }
            _ => at = open + 2,
        }
    }
    if text_from < template.len() {
        pieces.push(Piece::Text(text_from..template.len()));
    }
    Ok(pieces)
}

/// The template with each reference replaced by its value (`values` in
/// the order of `refs`, which lists each reference once).
pub fn render(
    template: &[u8],
    pieces: &[Piece],
    refs: &[Reference],
    values: &[Zeroizing<Vec<u8>>],
) -> Zeroizing<Vec<u8>> {
    let value_of = |reference: &Reference| {
        let at = refs
            .iter()
            .position(|known| known == reference)
            .unwrap_or(0);
        values[at].as_slice()
    };
    let size = pieces
        .iter()
        .map(|piece| match piece {
            Piece::Text(range) => range.len(),
            Piece::Ref(reference) => value_of(reference).len(),
        })
        .sum();
    let mut out = Zeroizing::new(Vec::with_capacity(size));
    for piece in pieces {
        match piece {
            Piece::Text(range) => out.extend_from_slice(&template[range.clone()]),
            Piece::Ref(reference) => out.extend_from_slice(value_of(reference)),
        }
    }
    out
}

fn find(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack
        .windows(needle.len())
        .position(|window| window == needle)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn placeholders_are_replaced_and_other_braces_kept() {
        let template = b"user={{bw://DB/username}}\npass={{ bw://DB/password }}\n{{ .Values.x }} {{ bw://DB/username }}";
        let pieces = parse(template).unwrap();
        let refs = vec![
            Reference::parse("bw://DB/username").unwrap(),
            Reference::parse("bw://DB/password").unwrap(),
        ];
        let values = vec![
            Zeroizing::new(b"me".to_vec()),
            Zeroizing::new(b"s3cret".to_vec()),
        ];
        let out = render(template, &pieces, &refs, &values);
        assert_eq!(
            out.as_slice(),
            b"user=me\npass=s3cret\n{{ .Values.x }} me".as_slice()
        );
        assert!(parse(b"{{ bw://DB/pin }}").is_err());
        assert!(parse(b"open {{ bw://DB/password").is_ok());
    }
}
