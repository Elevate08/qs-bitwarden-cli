//! `--env-file`: dotenv lines, `KEY=value`, read the way most tools read
//! them. `#` starts a comment line, or a comment after an unquoted value
//! when a space comes before it; `export ` before a key is allowed. A value
//! in single quotes is taken as written; one in double quotes understands
//! `\n`, `\t`, `\r`, `\"`, `\\` and `\$`. No variable is expanded, and a value
//! does not run over lines.

use zeroize::Zeroizing;

/// The largest env file read.
pub const MAX_FILE: u64 = 1024 * 1024;

pub fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && !name.as_bytes()[0].is_ascii_digit()
        && name.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

/// Every `KEY=value` in `text`, in order; the error names the line.
pub fn parse(text: &str) -> Result<Vec<(String, Zeroizing<String>)>, String> {
    let mut out = Vec::new();
    for (n, line) in text.lines().enumerate() {
        let line = line.trim_start();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let line = line
            .strip_prefix("export ")
            .map(str::trim_start)
            .unwrap_or(line);
        let (key, raw) = line
            .split_once('=')
            .ok_or_else(|| format!("line {}: expected KEY=value", n + 1))?;
        let key = key.trim_end();
        if !valid_name(key) {
            return Err(format!("line {}: {:?} is not a variable name", n + 1, key));
        }
        let value = value(raw.trim_start()).map_err(|why| format!("line {}: {why}", n + 1))?;
        out.push((key.to_owned(), value));
    }
    Ok(out)
}

fn value(raw: &str) -> Result<Zeroizing<String>, &'static str> {
    let mut out = Zeroizing::new(String::with_capacity(raw.len()));
    let rest = if let Some(body) = raw.strip_prefix('\'') {
        let end = body.find('\'').ok_or("a single quote is not closed")?;
        out.push_str(&body[..end]);
        &body[end + 1..]
    } else if let Some(body) = raw.strip_prefix('"') {
        let mut chars = body.char_indices();
        let mut end = None;
        while let Some((at, c)) = chars.next() {
            match c {
                '"' => {
                    end = Some(at + 1);
                    break;
                }
                '\\' => match chars.next().map(|(_, c)| c) {
                    Some('n') => out.push('\n'),
                    Some('t') => out.push('\t'),
                    Some('r') => out.push('\r'),
                    Some(c @ ('"' | '\\' | '$')) => out.push(c),
                    Some(other) => {
                        out.push('\\');
                        out.push(other);
                    }
                    None => return Err("a double quote is not closed"),
                },
                c => out.push(c),
            }
        }
        &body[end.ok_or("a double quote is not closed")?..]
    } else {
        let end = raw
            .char_indices()
            .find(|(at, c)| *c == '#' && raw[..*at].ends_with([' ', '\t']))
            .map_or(raw.len(), |(at, _)| at);
        out.push_str(raw[..end].trim_end());
        ""
    };
    let rest = rest.trim_start();
    if !rest.is_empty() && !rest.starts_with('#') {
        return Err("unexpected text after a quoted value");
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lines_are_read_as_dotenv_writes_them() {
        let text = "# comment\n\nexport DB_URL=bw://Prod DB/password\nA = plain # note\nB=\"a\\n\\\"b\\\" $HOME\"\nC='lit # \\n'\nD=x#y\nE=\n";
        let parsed: Vec<(String, String)> = parse(text)
            .unwrap()
            .into_iter()
            .map(|(k, v)| (k, v.to_string()))
            .collect();
        let want = [
            ("DB_URL", "bw://Prod DB/password"),
            ("A", "plain"),
            ("B", "a\n\"b\" $HOME"),
            ("C", "lit # \\n"),
            ("D", "x#y"),
            ("E", ""),
        ];
        assert_eq!(parsed.len(), want.len());
        for ((k, v), (wk, wv)) in parsed.iter().zip(want) {
            assert_eq!((k.as_str(), v.as_str()), (wk, wv));
        }
        for bad in [
            "NOEQUALS",
            "1A=x",
            "A-B=x",
            "A='open",
            "A=\"open",
            "A=\"x\" y",
        ] {
            assert!(parse(bad).is_err(), "{bad:?}");
        }
    }
}
