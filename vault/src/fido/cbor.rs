//! The subset of CBOR that CTAP2 uses: definite lengths only, no tags, no
//! floats.

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Value {
    Uint(u64),
    Nint(u64),
    Bytes(Vec<u8>),
    Text(String),
    Array(Vec<Value>),
    Map(Vec<(Value, Value)>),
    Bool(bool),
}

impl Value {
    pub fn get_uint(&self, key: u64) -> Option<&Value> {
        self.entry(&Value::Uint(key))
    }

    pub fn get_text(&self, key: &str) -> Option<&Value> {
        self.entry(&Value::Text(key.to_owned()))
    }

    fn entry(&self, key: &Value) -> Option<&Value> {
        match self {
            Value::Map(entries) => entries.iter().find(|(k, _)| k == key).map(|(_, v)| v),
            _ => None,
        }
    }
}

/// Deeper than any CTAP2 request; stops a crafted one from using the stack.
const MAX_DEPTH: u8 = 8;

/// One whole item; trailing bytes are an error.
pub fn decode(data: &[u8]) -> Option<Value> {
    let mut rest = data;
    let value = item(&mut rest, 0)?;
    rest.is_empty().then_some(value)
}

fn take<'a>(rest: &mut &'a [u8], n: usize) -> Option<&'a [u8]> {
    if rest.len() < n {
        return None;
    }
    let (head, tail) = rest.split_at(n);
    *rest = tail;
    Some(head)
}

fn item(rest: &mut &[u8], depth: u8) -> Option<Value> {
    if depth > MAX_DEPTH {
        return None;
    }
    let first = take(rest, 1)?[0];
    let (major, info) = (first >> 5, first & 0x1f);
    let arg = match info {
        0..=23 => u64::from(info),
        24..=27 => take(rest, 1 << (info - 24))?
            .iter()
            .fold(0, |n, b| (n << 8) | u64::from(*b)),
        _ => return None,
    };
    let length = usize::try_from(arg).ok();
    Some(match major {
        0 => Value::Uint(arg),
        1 => Value::Nint(arg),
        2 => Value::Bytes(take(rest, length?)?.to_vec()),
        3 => Value::Text(String::from_utf8(take(rest, length?)?.to_vec()).ok()?),
        4 => {
            let mut items = Vec::new();
            for _ in 0..arg {
                items.push(item(rest, depth + 1)?);
            }
            Value::Array(items)
        }
        5 => {
            let mut entries = Vec::new();
            for _ in 0..arg {
                entries.push((item(rest, depth + 1)?, item(rest, depth + 1)?));
            }
            Value::Map(entries)
        }
        7 if info == 20 || info == 21 => Value::Bool(info == 21),
        _ => return None,
    })
}

/// Map keys are written in the order given: callers give CTAP2's canonical
/// order.
pub fn encode(value: &Value, out: &mut Vec<u8>) {
    fn head(out: &mut Vec<u8>, major: u8, arg: u64) {
        let major = major << 5;
        if arg < 24 {
            out.push(major | arg as u8);
        } else if let Ok(n) = u8::try_from(arg) {
            out.extend([major | 24, n]);
        } else if let Ok(n) = u16::try_from(arg) {
            out.push(major | 25);
            out.extend(n.to_be_bytes());
        } else if let Ok(n) = u32::try_from(arg) {
            out.push(major | 26);
            out.extend(n.to_be_bytes());
        } else {
            out.push(major | 27);
            out.extend(arg.to_be_bytes());
        }
    }
    match value {
        Value::Uint(n) => head(out, 0, *n),
        Value::Nint(n) => head(out, 1, *n),
        Value::Bytes(b) => {
            head(out, 2, b.len() as u64);
            out.extend_from_slice(b);
        }
        Value::Text(t) => {
            head(out, 3, t.len() as u64);
            out.extend_from_slice(t.as_bytes());
        }
        Value::Array(items) => {
            head(out, 4, items.len() as u64);
            items.iter().for_each(|i| encode(i, out));
        }
        Value::Map(entries) => {
            head(out, 5, entries.len() as u64);
            for (k, v) in entries {
                encode(k, out);
                encode(v, out);
            }
        }
        Value::Bool(b) => out.push(if *b { 0xf5 } else { 0xf4 }),
    }
}
