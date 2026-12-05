//! Watchtower: a health audit of the held items, worked out here so that no
//! password reaches the panel. A report names items by id and says what is
//! wrong with them (reused, weak, an expired or expiring card, a plain
//! `http://` website, no TOTP); it never carries a password, a hash of one,
//! or any part of either.
//!
//! The optional breach check (Have I Been Pwned's k-anonymity range API) is
//! split the same way: `breach_prefixes` gives the panel the first five hex
//! digits of each password's SHA-1, the panel fetches those ranges, and
//! `breach_match` compares the full hashes here.
//!
//! BitwardenModel.js auditItems() mirrors this for a vault held in the shell
//! (no helper); tests/watchtower.test.js holds the two to the same answers.

use serde_json::{json, Map, Value};
use sha1::{Digest, Sha1};
use std::collections::BTreeMap;
use zeroize::Zeroizing;

/// A card expiring within this many days is flagged.
pub const EXPIRY_WARNING_DAYS: i64 = 60;
/// Ranges one `breachMatch` may carry (each about 40 KiB with padding).
pub const MAX_RANGES: usize = 64;

/// Passwords (and the words they are built on) found at the top of every
/// leaked-password list. Compared lowercased, as typed and with common
/// letter-for-digit swaps undone (`p@ssw0rd`); the alphabetic ones of four
/// letters or more also count where they appear inside a longer password.
/// BitwardenModel.js COMMON_PASSWORDS is the same list.
pub const COMMON_PASSWORDS: &[&str] = &[
    "123456",
    "123456789",
    "12345678",
    "1234567890",
    "12345",
    "1234567",
    "1234",
    "111111",
    "000000",
    "123123",
    "654321",
    "666666",
    "121212",
    "112233",
    "123321",
    "7777777",
    "555555",
    "987654321",
    "159753",
    "1q2w3e4r",
    "1qaz2wsx",
    "qazwsx",
    "123qwe",
    "abc123",
    "password",
    "qwerty",
    "qwertyuiop",
    "asdfgh",
    "zxcvbnm",
    "letmein",
    "welcome",
    "admin",
    "login",
    "master",
    "dragon",
    "monkey",
    "shadow",
    "sunshine",
    "princess",
    "football",
    "baseball",
    "soccer",
    "hockey",
    "iloveyou",
    "superman",
    "batman",
    "trustno1",
    "starwars",
    "freedom",
    "whatever",
    "secret",
    "hunter",
    "hunter2",
    "killer",
    "jordan",
    "michael",
    "charlie",
    "jessica",
    "ashley",
    "thomas",
    "daniel",
    "andrew",
    "robert",
    "george",
    "pepper",
    "ginger",
    "cheese",
    "cookie",
    "flower",
    "banana",
    "orange",
    "purple",
    "summer",
    "winter",
    "spring",
    "autumn",
    "computer",
    "internet",
    "matrix",
    "access",
    "changeme",
    "default",
    "guest",
    "mustang",
    "harley",
    "tigger",
    "buster",
    "maggie",
    "biteme",
    "yankees",
    "thunder",
    "taylor",
    "austin",
    "dallas",
    "chelsea",
    "nicole",
    "amanda",
    "joshua",
    "matthew",
    "jennifer",
    "michelle",
    "ranger",
    "passw0rd",
    "bitwarden",
    "love",
    "pass",
    "test",
];

/// Keyboard rows, for runs like `qwer` or `7890`.
const KEYBOARD_ROWS: &[&str] = &["qwertyuiop", "asdfghjkl", "zxcvbnm", "1234567890"];

/// Why a password is weak, in the order the report lists them.
const TOO_SHORT: &str = "Too short";
const COMMON_PASSWORD: &str = "Common password";
const COMMON_WORD: &str = "Common word";
const CONTAINS_USERNAME: &str = "Contains username";
const CONTAINS_SITE: &str = "Contains site name";
const COMMON_PATTERN: &str = "Common pattern";
const SINGLE_CLASS: &str = "Single character class";

/// Bits per character, in thousandths, for each pool a password draws from
/// (lowercase 26, uppercase 26, digits 10, anything else 33): integers, so
/// the shell's copy of the analyzer lands on the same score.
fn pool_millibits(pool: u32) -> u64 {
    match pool {
        10 => 3322,
        26 => 4700,
        33 => 5044,
        36 => 5170,
        43 => 5426,
        52 => 5700,
        59 => 5883,
        62 => 5954,
        69 => 6109,
        85 => 6409,
        95 => 6570,
        _ => 0,
    }
}

/// A password's estimated strength: 0 and 1 are weak, 2 fair, 3 good, 4
/// strong, with what pulled it down.
#[derive(Debug, PartialEq, Eq)]
pub struct Strength {
    pub score: u8,
    pub reasons: Vec<&'static str>,
}

impl Strength {
    pub fn tier(&self) -> &'static str {
        match self.score {
            0 | 1 => "weak",
            2 => "fair",
            3 => "good",
            _ => "strong",
        }
    }
}

/// ASCII-only lowercasing, as the shell's copy does it.
fn lower(c: char) -> char {
    c.to_ascii_lowercase()
}

/// Letter-for-digit and letter-for-symbol swaps undone, one character for
/// one, so positions still line up with the password.
fn unleet(c: char) -> char {
    match c {
        '0' => 'o',
        '1' | '!' => 'i',
        '3' => 'e',
        '4' | '@' => 'a',
        '5' | '$' => 's',
        '7' => 't',
        other => other,
    }
}

/// Marks every place `needle` occurs in `hay`.
fn mark_word(hay: &[char], needle: &[char], covered: &mut [bool]) -> bool {
    if needle.is_empty() || needle.len() > hay.len() {
        return false;
    }
    let mut found = false;
    for start in 0..=hay.len() - needle.len() {
        if hay[start..start + needle.len()] == *needle {
            covered[start..start + needle.len()].fill(true);
            found = true;
        }
    }
    found
}

/// Marks each run of at least `min` characters in which every next one is
/// `step` from the one before (the same direction throughout).
fn mark_runs(
    hay: &[char],
    min: usize,
    covered: &mut [bool],
    step: impl Fn(char, char) -> Option<i32>,
) -> bool {
    let mut found = false;
    let mut start = 0;
    while start < hay.len() {
        let mut end = start + 1;
        let mut direction = None;
        while end < hay.len() {
            match (step(hay[end - 1], hay[end]), direction) {
                (Some(d), None) => direction = Some(d),
                (Some(d), Some(was)) if d == was => {}
                _ => break,
            }
            end += 1;
        }
        if end - start >= min {
            covered[start..end].fill(true);
            found = true;
            start = end;
        } else {
            start += 1;
        }
    }
    found
}

/// `abcd`, `4321`.
fn alphabet_step(a: char, b: char) -> Option<i32> {
    if !a.is_ascii_alphanumeric() || !b.is_ascii_alphanumeric() {
        return None;
    }
    let d = b as i32 - a as i32;
    (d == 1 || d == -1).then_some(d)
}

/// `qwer`, `lkjh`, `7890`.
fn keyboard_step(a: char, b: char) -> Option<i32> {
    KEYBOARD_ROWS.iter().find_map(|row| {
        let i = row.find(a)? as i32;
        let j = row.find(b)? as i32;
        let d = j - i;
        (d == 1 || d == -1).then_some(d)
    })
}

/// `aaa`.
fn repeat_step(a: char, b: char) -> Option<i32> {
    (a == b).then_some(0)
}

/// `1987`, `2024`.
fn mark_years(hay: &[char], covered: &mut [bool]) -> bool {
    let mut found = false;
    for start in 0..hay.len().saturating_sub(3) {
        let window = &hay[start..start + 4];
        if window.iter().all(char::is_ascii_digit)
            && ((window[0] == '1' && window[1] == '9') || (window[0] == '2' && window[1] == '0'))
        {
            covered[start..start + 4].fill(true);
            found = true;
        }
    }
    found
}

/// The name a website goes by, from its host: the label before the
/// top-level domain (`example` of `login.example.com`), or a single label.
fn site_label(host: &str) -> &str {
    let labels: Vec<&str> = host.split('.').filter(|l| !l.is_empty()).collect();
    match labels.len() {
        0 => "",
        1 => labels[0],
        n => labels[n - 2],
    }
}

/// The host of a website as stored: no scheme, user, port or path,
/// lowercased. `[::1]` keeps its brackets.
pub fn uri_host(uri: &str) -> String {
    let rest = uri.trim();
    let rest = rest.find("://").map_or(rest, |at| &rest[at + 3..]);
    let end = rest.find(['/', '?', '#']).unwrap_or(rest.len());
    let authority = &rest[..end];
    let authority = authority
        .rfind('@')
        .map_or(authority, |at| &authority[at + 1..]);
    let host = if authority.starts_with('[') {
        authority
            .find(']')
            .map_or(authority, |at| &authority[..=at])
    } else {
        authority.split(':').next().unwrap_or("")
    };
    host.to_ascii_lowercase()
}

/// A website reached over plain HTTP, other than this machine itself.
pub fn is_insecure_uri(uri: &str) -> bool {
    let trimmed = uri.trim();
    if !trimmed
        .get(..7)
        .is_some_and(|scheme| scheme.eq_ignore_ascii_case("http://"))
    {
        return false;
    }
    let host = uri_host(trimmed);
    !(host.is_empty()
        || host == "localhost"
        || host.ends_with(".localhost")
        || host.starts_with("127.")
        || host == "[::1]")
}

/// How strong `password` is for a login under `username` on `hosts`.
pub fn strength(password: &str, username: &str, hosts: &[String]) -> Strength {
    let original: Zeroizing<Vec<char>> = Zeroizing::new(password.chars().collect());
    let low: Zeroizing<Vec<char>> = Zeroizing::new(original.iter().map(|c| lower(*c)).collect());
    let plain: Zeroizing<Vec<char>> = Zeroizing::new(low.iter().map(|c| unleet(*c)).collect());
    let len = original.len();

    let (mut lowers, mut uppers, mut digits, mut others) = (false, false, false, false);
    for c in original.iter() {
        match c {
            'a'..='z' => lowers = true,
            'A'..='Z' => uppers = true,
            '0'..='9' => digits = true,
            _ => others = true,
        }
    }
    let pool = u32::from(lowers) * 26
        + u32::from(uppers) * 26
        + u32::from(digits) * 10
        + u32::from(others) * 33;
    let classes = [lowers, uppers, digits, others]
        .iter()
        .filter(|on| **on)
        .count();

    // The whole password, as typed or with its swaps undone, and with any
    // digits and symbols at its end left off (`Password123!`).
    let trimmed_len = low
        .iter()
        .rposition(char::is_ascii_alphabetic)
        .map_or(0, |at| at + 1);
    let common = COMMON_PASSWORDS.iter().any(|word| {
        let word: Vec<char> = word.chars().collect();
        *word == **low || *word == **plain || (trimmed_len > 0 && *word == plain[..trimmed_len])
    });

    let mut covered = Zeroizing::new(vec![false; len]);
    let words = COMMON_PASSWORDS
        .iter()
        .filter(|word| word.len() >= 4 && word.bytes().all(|b| b.is_ascii_alphabetic()))
        .fold(false, |found, word| {
            let word: Vec<char> = word.chars().collect();
            mark_word(&plain, &word, &mut covered) | found
        });

    let name: Zeroizing<Vec<char>> = Zeroizing::new(username.chars().map(lower).collect());
    let local_len = name.iter().position(|c| *c == '@').unwrap_or(name.len());
    let mut named = false;
    for token in [&name[..], &name[..local_len]] {
        if token.len() >= 3 {
            named |= mark_word(&low, token, &mut covered);
            named |= mark_word(&plain, token, &mut covered);
        }
    }

    let mut sited = false;
    for host in hosts {
        let label: Vec<char> = site_label(host).chars().collect();
        if label.len() >= 3 {
            sited |= mark_word(&low, &label, &mut covered);
            sited |= mark_word(&plain, &label, &mut covered);
        }
    }

    let patterned = mark_runs(&low, 4, &mut covered, alphabet_step)
        | mark_runs(&low, 4, &mut covered, keyboard_step)
        | mark_runs(&low, 3, &mut covered, repeat_step)
        | mark_years(&low, &mut covered);

    // What is left to guess: each character not covered, and each covered
    // stretch as one.
    let mut effective = 0u64;
    for at in 0..len {
        if !covered[at] || at == 0 || !covered[at - 1] {
            effective += 1;
        }
    }
    let bits = effective * pool_millibits(pool);
    let mut score: u8 = match bits {
        b if b < 28_000 => 0,
        b if b < 36_000 => 1,
        b if b < 50_000 => 2,
        b if b < 64_000 => 3,
        _ => 4,
    };

    let mut reasons = Vec::new();
    if len < 8 {
        reasons.push(TOO_SHORT);
        score = score.min(1);
    }
    if common {
        reasons.push(COMMON_PASSWORD);
        score = 0;
    } else if words {
        reasons.push(COMMON_WORD);
    }
    if named {
        reasons.push(CONTAINS_USERNAME);
        score = score.min(2);
    }
    if sited {
        reasons.push(CONTAINS_SITE);
        score = score.min(2);
    }
    if patterned {
        reasons.push(COMMON_PATTERN);
    }
    if classes == 1 {
        reasons.push(SINGLE_CLASS);
        if len < 16 {
            score = score.min(2);
        }
    }
    Strength { score, reasons }
}

/// A day of the proleptic Gregorian calendar.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Date {
    pub year: i64,
    pub month: u32,
    pub day: u32,
}

/// Days since 1970-01-01 (Howard Hinnant's `days_from_civil`).
pub fn days_from_civil(date: Date) -> i64 {
    let y = if date.month <= 2 {
        date.year - 1
    } else {
        date.year
    };
    let era = y.div_euclid(400);
    let yoe = y - era * 400;
    let m = i64::from(date.month);
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + i64::from(date.day) - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

/// The UTC date `secs` after the epoch.
pub fn date_from_unix(secs: u64) -> Date {
    let z = (secs / 86_400) as i64 + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = (doy - (153 * mp + 2) / 5 + 1) as u32;
    let month = if mp < 10 { mp + 3 } else { mp - 9 } as u32;
    let year = yoe + era * 400 + i64::from(month <= 2);
    Date { year, month, day }
}

fn days_in_month(year: i64, month: u32) -> u32 {
    match month {
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        _ => 31,
    }
}

/// A number stored as a JSON number or a string of digits.
fn number_of(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => {
            let s = s.trim();
            (!s.is_empty() && s.len() <= 4 && s.bytes().all(|b| b.is_ascii_digit()))
                .then(|| s.parse().ok())
                .flatten()
        }
        _ => None,
    }
}

/// "expired" or "expiring" (and the expiry as `MM/YYYY`) for a card past or
/// within `EXPIRY_WARNING_DAYS` of the end of its expiry month.
fn card_expiry(card: &Value, today: Date) -> Option<(&'static str, String)> {
    let month = number_of(card.get("expMonth"))?;
    let mut year = number_of(card.get("expYear"))?;
    if !(1..=12).contains(&month) {
        return None;
    }
    if year < 100 {
        year += 2000;
    }
    let month = month as u32;
    let last = Date {
        year,
        month,
        day: days_in_month(year, month),
    };
    let left = days_from_civil(last) - days_from_civil(today);
    let state = if left < 0 {
        "expired"
    } else if left <= EXPIRY_WARNING_DAYS {
        "expiring"
    } else {
        return None;
    };
    Some((state, format!("{month:02}/{year}")))
}

fn text<'a>(value: &'a Value, path: &[&str]) -> &'a str {
    path.iter()
        .try_fold(value, |node, key| node.get(*key))
        .and_then(Value::as_str)
        .unwrap_or("")
}

fn kind(item: &Value) -> u64 {
    item.get("type").and_then(Value::as_u64).unwrap_or(0)
}

fn uris(item: &Value) -> Vec<&str> {
    item.get("login")
        .and_then(|login| login.get("uris"))
        .and_then(Value::as_array)
        .map(|list| {
            list.iter()
                .filter_map(|entry| entry.get("uri").and_then(Value::as_str))
                .collect()
        })
        .unwrap_or_default()
}

/// A login with a password, as (position in `items`, password).
fn logins_with_passwords(items: &[Value]) -> Vec<(usize, &str)> {
    items
        .iter()
        .enumerate()
        .filter(|(_, item)| kind(item) == 1)
        .map(|(at, item)| (at, text(item, &["login", "password"])))
        .filter(|(_, password)| !password.is_empty())
        .collect()
}

/// The audit of `items` (as `bw` returns them) on `today`: per item with a
/// finding, its id, the issues, and what each one needs to be shown.
pub fn audit(items: &[Value], today: Date) -> Value {
    let logins = logins_with_passwords(items);

    // Reuse: sorted by password, so equal ones sit together, without a map
    // keyed by passwords. Groups are numbered by their first item.
    let mut order: Vec<usize> = (0..logins.len()).collect();
    order.sort_by(|a, b| logins[*a].1.cmp(logins[*b].1));
    let mut groups: Vec<Vec<usize>> = Vec::new();
    for run in order.chunk_by(|a, b| logins[*a].1 == logins[*b].1) {
        if run.len() > 1 {
            let mut members: Vec<usize> = run.iter().map(|at| logins[*at].0).collect();
            members.sort_unstable();
            groups.push(members);
        }
    }
    groups.sort_by_key(|members| members[0]);
    let mut reuse: BTreeMap<usize, (usize, usize)> = BTreeMap::new();
    for (number, members) in groups.iter().enumerate() {
        for at in members {
            reuse.insert(*at, (number + 1, members.len()));
        }
    }

    let mut counts: BTreeMap<&str, u64> =
        ["reused", "weak", "expired", "expiring", "insecure", "no2fa"]
            .into_iter()
            .map(|name| (name, 0))
            .collect();
    let mut found = Vec::new();
    for (at, item) in items.iter().enumerate() {
        let Some(id) = item.get("id").and_then(Value::as_str) else {
            continue;
        };
        let mut issues: Vec<&str> = Vec::new();
        let mut entry = Map::new();
        match kind(item) {
            1 => {
                let password = text(item, &["login", "password"]);
                let links = uris(item);
                if !password.is_empty() {
                    let hosts: Vec<String> = links.iter().map(|uri| uri_host(uri)).collect();
                    let rated = strength(password, text(item, &["login", "username"]), &hosts);
                    if let Some((group, count)) = reuse.get(&at) {
                        issues.push("reused");
                        entry.insert("reuseGroup".into(), json!(group));
                        entry.insert("reuseCount".into(), json!(count));
                    }
                    if rated.score <= 1 {
                        issues.push("weak");
                    }
                    entry.insert(
                        "strength".into(),
                        json!({ "score": rated.score, "tier": rated.tier(), "reasons": rated.reasons }),
                    );
                    if text(item, &["login", "totp"]).is_empty() {
                        issues.push("no2fa");
                    }
                }
                let insecure = links.iter().filter(|uri| is_insecure_uri(uri)).count();
                if insecure > 0 {
                    issues.push("insecure");
                    entry.insert("insecureUris".into(), json!(insecure));
                }
            }
            3 => {
                if let Some((state, expiry)) =
                    item.get("card").and_then(|card| card_expiry(card, today))
                {
                    issues.push(state);
                    entry.insert("expiry".into(), json!(expiry));
                }
            }
            _ => {}
        }
        if issues.is_empty() {
            continue;
        }
        for issue in &issues {
            *counts.entry(issue).or_default() += 1;
        }
        entry.insert("id".into(), json!(id));
        entry.insert("issues".into(), json!(issues));
        found.push(Value::Object(entry));
    }
    json!({ "scanned": items.len(), "counts": counts, "items": found })
}

/// The SHA-1 of `password` as 40 uppercase hex digits.
fn sha1_hex(password: &str) -> Zeroizing<String> {
    const HEX: &[u8; 16] = b"0123456789ABCDEF";
    let mut digest = Zeroizing::new([0u8; 20]);
    digest.copy_from_slice(&Sha1::digest(password.as_bytes()));
    let mut hex = Zeroizing::new(String::with_capacity(40));
    for byte in digest.iter() {
        hex.push(HEX[usize::from(byte >> 4)] as char);
        hex.push(HEX[usize::from(byte & 0xf)] as char);
    }
    hex
}

/// The first five hex digits of each login password's SHA-1, each once and
/// sorted: all the range API is told, and nothing ties one to an item.
pub fn breach_prefixes(items: &[Value]) -> Vec<String> {
    let mut prefixes: Vec<String> = logins_with_passwords(items)
        .iter()
        .map(|(_, password)| sha1_hex(password)[..5].to_owned())
        .collect();
    prefixes.sort_unstable();
    prefixes.dedup();
    prefixes
}

fn is_prefix(text: &str) -> bool {
    text.len() == 5 && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'A'..=b'F'))
}

/// A range body as the API sends it: `SUFFIX:COUNT` lines, the suffix 35
/// hex digits. `None` for anything else (an error page, a truncated read),
/// so a failed fetch is never read as "not breached".
fn parse_range(body: &str) -> Option<Vec<(&str, u64)>> {
    let mut entries = Vec::new();
    for line in body.split('\n') {
        let line = line.trim_end_matches('\r');
        if line.is_empty() {
            continue;
        }
        let (suffix, count) = line.split_once(':')?;
        if suffix.len() != 35 || !suffix.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        if count.is_empty() || count.len() > 19 || !count.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        entries.push((suffix, count.parse().ok()?));
    }
    (!entries.is_empty()).then_some(entries)
}

/// Which logins' passwords appear in the fetched `ranges` (prefix -> body),
/// and how often; and which prefixes had a body that could be read
/// (`checked`). Padding entries (count 0) are not breaches.
pub fn breach_match(items: &[Value], ranges: &BTreeMap<String, String>) -> Value {
    let parsed: BTreeMap<&str, Vec<(&str, u64)>> = ranges
        .iter()
        .filter(|(prefix, _)| is_prefix(prefix))
        .filter_map(|(prefix, body)| Some((prefix.as_str(), parse_range(body)?)))
        .collect();
    let mut breached = Vec::new();
    for (at, password) in logins_with_passwords(items) {
        let hash = sha1_hex(password);
        let Some(entries) = parsed.get(&hash[..5]) else {
            continue;
        };
        let count = entries
            .iter()
            .filter(|(suffix, count)| *count > 0 && suffix.eq_ignore_ascii_case(&hash[5..]))
            .map(|(_, count)| *count)
            .max();
        if let (Some(count), Some(id)) = (count, items[at].get("id").and_then(Value::as_str)) {
            breached.push(json!({ "id": id, "count": count }));
        }
    }
    json!({ "checked": parsed.keys().collect::<Vec<_>>(), "breached": breached })
}

#[cfg(test)]
mod tests {
    use super::*;

    const TODAY: Date = Date {
        year: 2026,
        month: 12,
        day: 2,
    };

    fn rated(password: &str) -> Strength {
        strength(password, "", &[])
    }

    #[test]
    fn strength_tiers_and_reasons() {
        let weak = rated("hunter2");
        assert_eq!(weak.tier(), "weak");
        assert_eq!(weak.reasons, vec![TOO_SHORT, COMMON_PASSWORD]);
        // Swaps undone and a trailing year left off: still a common one.
        assert_eq!(rated("P@ssw0rd2024!").reasons[0], COMMON_PASSWORD);
        assert_eq!(rated("Summer2024!").score, 0);
        let runs = rated("abcdefgh12345678");
        assert!(runs.score <= 1 && runs.reasons.contains(&COMMON_PATTERN));
        assert_eq!(
            rated("aaaaaaaaaaaaaaaaaaaa").reasons,
            vec![COMMON_PATTERN, SINGLE_CLASS]
        );
        assert_eq!(rated("mqzjxwplrkyhufgd").reasons, vec![SINGLE_CLASS]);
        assert_eq!(rated("Xk9#mP2qLr8$Tz4w").tier(), "strong");
        assert_eq!(rated("correct-horse-battery-staple").tier(), "strong");

        let named = strength(
            "jane.doe#Qx81",
            "Jane.Doe@mail.test",
            &["login.example.com".to_owned()],
        );
        assert!(named.reasons.contains(&CONTAINS_USERNAME) && named.score <= 2);
        let sited = strength(
            "Example!9xQ#trv",
            "",
            &[uri_host("https://www.example.com/x")],
        );
        assert!(sited.reasons.contains(&CONTAINS_SITE) && sited.score <= 2);
    }

    #[test]
    fn plain_http_is_flagged_except_for_this_machine() {
        assert!(is_insecure_uri("http://bank.test/login"));
        assert!(is_insecure_uri("HTTP://user@192.168.1.1:8080/"));
        for safe in [
            "https://bank.test",
            "http://localhost:3000",
            "http://app.localhost",
            "http://127.0.0.1/",
            "http://[::1]:8080/",
            "androidapp://com.example",
            "bank.test",
            "abcdefé",
        ] {
            assert!(!is_insecure_uri(safe), "{safe}");
        }
    }

    #[test]
    fn calendar_round_trips() {
        assert_eq!(
            days_from_civil(Date {
                year: 1970,
                month: 1,
                day: 1
            }),
            0
        );
        let secs = 1_796_169_600; // 2026-12-02T00:00:00Z
        assert_eq!(date_from_unix(secs), TODAY);
        assert_eq!(days_from_civil(TODAY) * 86_400, secs as i64);
        assert_eq!(date_from_unix(951_782_400).day, 29); // 2000-02-29
    }

    #[test]
    fn cards_expire_by_the_end_of_their_month() {
        let card = |m: &str, y: &str| json!({ "expMonth": m, "expYear": y });
        assert_eq!(
            card_expiry(&card("11", "2026"), TODAY).unwrap().0,
            "expired"
        );
        assert_eq!(
            card_expiry(&card("12", "2026"), TODAY).unwrap(),
            ("expiring", "12/2026".to_owned())
        );
        // 31 January is 60 days away; the end of February is not.
        assert_eq!(card_expiry(&card("1", "27"), TODAY).unwrap().0, "expiring");
        assert!(card_expiry(&card("2", "2027"), TODAY).is_none());
        assert!(card_expiry(&card("13", "2026"), TODAY).is_none());
        assert!(card_expiry(&json!({ "expMonth": "", "expYear": "2020" }), TODAY).is_none());
    }

    fn vault() -> Vec<Value> {
        vec![
            json!({ "id": "a", "type": 1, "name": "Bank", "login": { "username": "me", "password": "Xk9#mP2qLr8$Tz4w", "totp": "JBSWY3DP",
                    "uris": [{ "uri": "http://bank.test" }, { "uri": "http://localhost" }] } }),
            json!({ "id": "b", "type": 1, "name": "Mail", "login": { "password": "Xk9#mP2qLr8$Tz4w" } }),
            json!({ "id": "c", "type": 1, "name": "Old", "login": { "password": "hunter2" } }),
            json!({ "id": "d", "type": 1, "name": "Empty", "login": { "password": "" } }),
            json!({ "id": "e", "type": 3, "name": "Visa", "card": { "expMonth": "1", "expYear": "2027" } }),
            json!({ "id": "f", "type": 2, "name": "Note", "notes": "hunter2" }),
        ]
    }

    #[test]
    fn the_report_names_items_and_issues_but_no_password() {
        let report = audit(&vault(), TODAY);
        let text = report.to_string();
        assert!(!text.contains("hunter2") && !text.contains("Xk9#") && !text.contains("JBSWY"));
        let items = report["items"].as_array().unwrap();
        let ids: Vec<&str> = items.iter().map(|i| i["id"].as_str().unwrap()).collect();
        assert_eq!(ids, ["a", "b", "c", "e"]);
        assert_eq!(items[0]["issues"], json!(["reused", "insecure"]));
        assert_eq!(
            (
                items[0]["reuseGroup"].clone(),
                items[0]["insecureUris"].clone()
            ),
            (json!(1), json!(1))
        );
        assert_eq!(items[1]["issues"], json!(["reused", "no2fa"]));
        assert_eq!(items[2]["issues"], json!(["weak", "no2fa"]));
        assert_eq!(items[3]["issues"], json!(["expiring"]));
        assert_eq!(report["counts"]["reused"], 2);
        assert_eq!(report["scanned"], 6);
    }

    #[test]
    fn breaches_are_matched_here_from_prefixes_alone() {
        let items = vault();
        // SHA-1("hunter2") = F3BBBD66A63D4BF1747940578EC3D0103530E21D
        let prefixes = breach_prefixes(&items);
        assert_eq!(prefixes.len(), 2);
        assert!(prefixes.contains(&"F3BBB".to_owned()));
        let mut ranges = BTreeMap::new();
        ranges.insert(
            "F3BBB".to_owned(),
            "0000000000000000000000000000000000A:0\r\nD66A63D4BF1747940578EC3D0103530E21D:17043\r\n".to_owned(),
        );
        // An error page is not a range: that prefix is not checked.
        ranges.insert(
            prefixes.iter().find(|p| *p != "F3BBB").unwrap().clone(),
            "<html>".to_owned(),
        );
        let found = breach_match(&items, &ranges);
        assert_eq!(found["checked"], json!(["F3BBB"]));
        assert_eq!(found["breached"], json!([{ "id": "c", "count": 17043 }]));
        assert!(!found.to_string().contains("D66A63"));
        // Padding (count 0) matching the hash is still no breach.
        ranges.insert(
            "F3BBB".to_owned(),
            "D66A63D4BF1747940578EC3D0103530E21D:0".to_owned(),
        );
        assert_eq!(breach_match(&items, &ranges)["breached"], json!([]));
    }
}
