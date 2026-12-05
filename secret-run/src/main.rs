//! qs-bitwarden-run: `run`, `read` and `inject` with `bw://` references, each
//! request approved on the qs-bitwarden-cli panel; `unlock` and `approve`
//! answer from a terminal when nobody is at the desktop. See `lib.rs` and
//! docs/secret-injection.md.

use qs_bitwarden_run::client::{self, Method, Mode, Pending, PendingRequest};
use qs_bitwarden_run::mask::Masker;
use qs_bitwarden_run::reference::{Reference, MAX_REFS, SCHEME};
use qs_bitwarden_run::{
    disable_core_dumps, envfile, make_undumpable, self_test, template, tty, NAME, PROTOCOL,
};
use std::collections::BTreeMap;
use std::ffi::{OsStr, OsString};
use std::fs::OpenOptions;
use std::io::{IsTerminal, Read, Write};
use std::os::fd::AsFd;
use std::os::unix::ffi::{OsStrExt, OsStringExt};
use std::os::unix::fs::{MetadataExt, OpenOptionsExt};
use std::os::unix::process::{CommandExt, ExitStatusExt};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use zeroize::Zeroizing;

const USAGE: &str = "\
usage: qs-bitwarden-run run [--env-file <path>]... [--no-masking] -- <command> [args...]
       qs-bitwarden-run read [-n | --no-newline] <bw://item/field>
       qs-bitwarden-run inject [-i <template>] [-o <output>]
       qs-bitwarden-run unlock [--stdin] [--pin | --password]
       qs-bitwarden-run approve [<id>] [--password]
       qs-bitwarden-run --version | --self-test | --help

A reference is bw://<item>/<field>: the item by id or exact name (it may hold
slashes), the field one of password, username, totp, notes, number, code or
custom:<name>. Every request is approved in the qs-bitwarden panel, which must
have secret injection turned on; a locked vault raises the unlock prompt first.

  run     Runs <command> with each environment variable whose whole value is a
          reference (from the environment or an --env-file) set to that value.
          The values are masked in its output unless --no-masking is given.
  read    Prints one value; a newline follows only on a terminal.
  inject  Replaces {{ bw://item/field }} in a template (stdin, or -i) and
          writes the result to stdout, or to -o as a new file only you can
          read (0600).
  unlock  Unlocks the vault from this terminal with the PIN (or the master
          password with --password), typed here with echo off. --stdin reads
          a PIN from a pipe or file instead; never the master password.
  approve Approves a request held for the panel, once, with the PIN (or
          --password) typed here: for when nobody can answer at the desktop.
          With several held, give the id the waiting message names.

unlock and approve need \"Unlock and approve from a terminal (headless
sessions)\" turned on in the panel, and a running desktop session.

See docs/secret-injection.md.";

enum Failure {
    Usage(String),
    Other(String),
}

impl From<String> for Failure {
    fn from(message: String) -> Self {
        Self::Other(message)
    }
}

impl From<&str> for Failure {
    fn from(message: &str) -> Self {
        Self::Other(message.to_owned())
    }
}

fn usage(message: impl Into<String>) -> Failure {
    Failure::Usage(message.into())
}

fn main() {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    let first = args.first().and_then(|arg| arg.to_str());
    let result = match first {
        Some("--version") => {
            println!("{NAME} {} (protocol {PROTOCOL})", env!("CARGO_PKG_VERSION"));
            Ok(0)
        }
        Some("--self-test") => match self_test() {
            Ok(()) => {
                println!("{NAME}: self-test passed");
                Ok(0)
            }
            Err(why) => Err(Failure::Other(format!("self-test failed: {why}"))),
        },
        Some("--help" | "-h") => {
            println!("{USAGE}");
            Ok(0)
        }
        Some(command @ ("run" | "read" | "inject" | "unlock" | "approve")) => {
            match disable_core_dumps() {
                Err(why) => Err(Failure::Other(format!("{why}; refusing to run"))),
                Ok(()) => match command {
                    "run" => run(&args[1..]),
                    "read" => read(&args[1..]),
                    "inject" => inject(&args[1..]),
                    "unlock" => unlock(&args[1..]),
                    _ => approve(&args[1..]),
                },
            }
        }
        Some(other) => Err(usage(format!("unknown command {other:?}"))),
        None => Err(usage("a command is needed")),
    };
    match result {
        Ok(code) => std::process::exit(code),
        Err(Failure::Usage(message)) => {
            eprintln!("{NAME}: {message}\n\n{USAGE}");
            std::process::exit(2);
        }
        Err(Failure::Other(message)) => {
            eprintln!("{NAME}: {message}");
            std::process::exit(1);
        }
    }
}

/// A file read whole, refused past `limit` bytes.
fn read_bounded(mut from: impl Read, limit: u64, what: &str) -> Result<Zeroizing<Vec<u8>>, String> {
    let mut data = Zeroizing::new(Vec::new());
    let mut chunk = Zeroizing::new([0u8; 8192]);
    loop {
        let n = match from.read(&mut chunk[..]) {
            Ok(0) => return Ok(data),
            Ok(n) => n,
            Err(why) if why.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(why) => return Err(format!("could not read {what}: {why}")),
        };
        qs_bitwarden_run::grow(&mut data, &chunk[..n]);
        if data.len() as u64 > limit {
            return Err(format!("{what} is larger than {limit} bytes"));
        }
    }
}

fn open(path: &OsStr) -> Result<std::fs::File, String> {
    std::fs::File::open(path).map_err(|why| format!("{}: {why}", path.to_string_lossy()))
}

fn run(args: &[OsString]) -> Result<i32, Failure> {
    let mut env_files = Vec::new();
    let mut masking = true;
    let mut at = 0;
    while at < args.len() {
        match args[at].to_str() {
            Some("--") => {
                at += 1;
                break;
            }
            Some("--env-file") => {
                let path = args
                    .get(at + 1)
                    .ok_or_else(|| usage("--env-file needs a path"))?;
                env_files.push(path.clone());
                at += 2;
            }
            Some(arg) if arg.starts_with("--env-file=") => {
                env_files.push(OsString::from(&arg["--env-file=".len()..]));
                at += 1;
            }
            Some("--no-masking") => {
                masking = false;
                at += 1;
            }
            Some(arg) if arg.starts_with('-') => {
                return Err(usage(format!("unknown option {arg:?}")))
            }
            _ => break,
        }
    }
    let command = &args[at..];
    let Some(name) = command.first() else {
        return Err(usage("run needs a command"));
    };

    let mut env: BTreeMap<OsString, OsString> = std::env::vars_os().collect();
    for file in &env_files {
        let raw = read_bounded(open(file)?, envfile::MAX_FILE, &file.to_string_lossy())?;
        let text = std::str::from_utf8(&raw)
            .map_err(|_| format!("{}: not UTF-8", file.to_string_lossy()))?;
        for (key, value) in
            envfile::parse(text).map_err(|why| format!("{}: {why}", file.to_string_lossy()))?
        {
            env.insert(key.into(), OsString::from(value.as_str()));
        }
    }

    // A variable is a reference only when its whole value is one.
    let mut refs: Vec<Reference> = Vec::new();
    let mut wanted: Vec<(OsString, usize)> = Vec::new();
    for (key, value) in &env {
        let Some(text) = value.to_str().filter(|text| text.starts_with(SCHEME)) else {
            continue;
        };
        let reference =
            Reference::parse(text).map_err(|why| format!("{}: {why}", key.to_string_lossy()))?;
        let index = match refs.iter().position(|known| *known == reference) {
            Some(index) => index,
            None => {
                refs.push(reference);
                refs.len() - 1
            }
        };
        wanted.push((key.clone(), index));
    }
    if refs.len() > MAX_REFS {
        return Err(format!("at most {MAX_REFS} different references at a time").into());
    }

    let program = locate(name, env.get(OsStr::new("PATH")))?;
    let values = if refs.is_empty() {
        Vec::new()
    } else {
        client::resolve(Mode::Run, &refs, Some(&program))?
    };
    if values.iter().any(|value| value.contains(&0)) {
        return Err("a value holds a NUL byte, which an environment variable cannot".into());
    }

    let mut child = Command::new(&program);
    child.arg0(name).args(&command[1..]).env_clear();
    for (key, value) in &env {
        if !wanted.iter().any(|(name, _)| name == key) {
            child.env(key, value);
        }
    }
    for (key, index) in &wanted {
        child.env(key, OsStr::from_bytes(&values[*index]));
    }
    drop(env);

    let masker = || Masker::new(values.iter().map(|value| value.as_slice()));
    if !masking || masker().is_empty() {
        let why = child.exec();
        return Err(format!("could not run {}: {why}", name.to_string_lossy()).into());
    }
    run_masked(child, name, masker(), masker())
}

/// Runs the command with its stdout and stderr through a `Masker` each, and
/// returns its exit code (128 + the signal, if one ended it).
fn run_masked(mut child: Command, name: &OsStr, out: Masker, err: Masker) -> Result<i32, Failure> {
    // Ctrl-C and Ctrl-\ reach the command from the terminal as well: it
    // decides what they mean, and this process stays to pass on its output.
    // SAFETY: signal(2) with SIG_IGN/SIG_DFL installs no handler; in the
    // child it runs between fork and exec, where it is async-signal-safe.
    unsafe {
        libc::signal(libc::SIGINT, libc::SIG_IGN);
        libc::signal(libc::SIGQUIT, libc::SIG_IGN);
        child.pre_exec(|| {
            libc::signal(libc::SIGINT, libc::SIG_DFL);
            libc::signal(libc::SIGQUIT, libc::SIG_DFL);
            // Should this process die, the command does not run on unwatched.
            rustix::process::set_parent_process_death_signal(Some(rustix::process::Signal::TERM))
                .map_err(std::io::Error::from)
        });
    }
    let mut running = child
        .stdin(Stdio::inherit())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|why| format!("could not run {}: {why}", name.to_string_lossy()))?;
    let stdout = running.stdout.take().ok_or("no stdout pipe")?;
    let stderr = running.stderr.take().ok_or("no stderr pipe")?;
    let pumps = [
        std::thread::spawn(move || pump(stdout, std::io::stdout(), out)),
        std::thread::spawn(move || pump(stderr, std::io::stderr(), err)),
    ];
    let status = running
        .wait()
        .map_err(|why| format!("lost {}: {why}", name.to_string_lossy()))?;
    for pump in pumps {
        let _ = pump.join();
    }
    Ok(status
        .code()
        .unwrap_or_else(|| 128 + status.signal().unwrap_or(0)))
}

/// Copies `from` to `to` masked, until `from` ends. Writing failures do not
/// stop the reading, so the command never blocks on a full pipe.
fn pump(mut from: impl Read + AsFd, mut to: impl Write, mut masker: Masker) {
    use rustix::event::{poll, PollFd, PollFlags, Timespec};
    let idle = Timespec {
        tv_sec: 0,
        tv_nsec: 200_000_000,
    };
    let mut chunk = Zeroizing::new([0u8; 8192]);
    let mut out = Zeroizing::new(Vec::with_capacity(16 * 1024));
    let mut writable = true;
    loop {
        if masker.holding() {
            let mut fds = [PollFd::new(&from, PollFlags::IN)];
            if matches!(poll(&mut fds, Some(&idle)), Ok(0)) {
                masker.idle_flush(&mut out);
            }
        }
        if out.is_empty() {
            let n = match from.read(&mut chunk[..]) {
                Ok(0) => break,
                Ok(n) => n,
                Err(why) if why.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            };
            masker.push(&chunk[..n], &mut out);
        }
        writable = writable && to.write_all(&out).and_then(|_| to.flush()).is_ok();
        out.clear();
    }
    masker.finish(&mut out);
    if writable {
        let _ = to.write_all(&out).and_then(|_| to.flush());
    }
}

/// The command's absolute path, symlinks resolved, as the card shows it and
/// as it is run: `PATH` searched for a bare name.
fn locate(name: &OsStr, path: Option<&OsString>) -> Result<PathBuf, String> {
    let executable = |candidate: &Path| {
        std::fs::metadata(candidate).is_ok_and(|meta| meta.is_file() && meta.mode() & 0o111 != 0)
    };
    let found = if name.as_bytes().contains(&b'/') {
        Some(PathBuf::from(name))
    } else {
        path.into_iter()
            .flat_map(std::env::split_paths)
            .filter(|dir| dir.is_absolute())
            .map(|dir| dir.join(name))
            .find(|candidate| executable(candidate))
    };
    let found = found
        .filter(|candidate| executable(candidate))
        .ok_or_else(|| format!("{}: command not found", name.to_string_lossy()))?;
    std::fs::canonicalize(&found).map_err(|why| format!("{}: {why}", found.display()))
}

fn read(args: &[OsString]) -> Result<i32, Failure> {
    let mut newline = true;
    let mut target = None;
    for arg in args {
        match arg.to_str() {
            Some("-n" | "--no-newline") => newline = false,
            Some(text) if text.starts_with(SCHEME) && target.is_none() => target = Some(text),
            _ => {
                return Err(usage(format!(
                    "unexpected argument {:?}",
                    arg.to_string_lossy()
                )))
            }
        }
    }
    let target = target.ok_or_else(|| usage("read needs a bw:// reference"))?;
    let reference = Reference::parse(target)?;
    let values = client::resolve(Mode::Read, std::slice::from_ref(&reference), None)?;
    let stdout = std::io::stdout();
    let terminal = stdout.is_terminal();
    let mut out = stdout.lock();
    out.write_all(&values[0])
        .and_then(|_| {
            if newline && terminal {
                out.write_all(b"\n")
            } else {
                Ok(())
            }
        })
        .and_then(|_| out.flush())
        .map_err(|why| format!("could not write the value: {why}"))?;
    Ok(0)
}

fn inject(args: &[OsString]) -> Result<i32, Failure> {
    let mut input = None;
    let mut output = None;
    let mut at = 0;
    while at < args.len() {
        let flag = args[at].to_str().unwrap_or("");
        let slot = match flag {
            "-i" | "--in-file" => &mut input,
            "-o" | "--out-file" => &mut output,
            _ => {
                return Err(usage(format!(
                    "unexpected argument {:?}",
                    args[at].to_string_lossy()
                )))
            }
        };
        let value = args
            .get(at + 1)
            .ok_or_else(|| usage(format!("{flag} needs a path")))?;
        if slot.replace(value.clone()).is_some() {
            return Err(usage(format!("{flag} given twice")));
        }
        at += 2;
    }
    let template = match &input {
        Some(path) => read_bounded(open(path)?, template::MAX_TEMPLATE, &path.to_string_lossy())?,
        None => read_bounded(
            std::io::stdin().lock(),
            template::MAX_TEMPLATE,
            "the template",
        )?,
    };
    let pieces = template::parse(&template)?;
    let mut refs: Vec<Reference> = Vec::new();
    for piece in &pieces {
        if let template::Piece::Ref(reference) = piece {
            if !refs.contains(reference) {
                refs.push(reference.clone());
            }
        }
    }
    if refs.len() > MAX_REFS {
        return Err(format!("at most {MAX_REFS} different references at a time").into());
    }
    let values = if refs.is_empty() {
        Vec::new()
    } else {
        client::resolve(Mode::Inject, &refs, None)?
    };
    let rendered = template::render(&template, &pieces, &refs, &values);
    match &output {
        Some(path) => write_private(Path::new(path), &rendered)?,
        None => {
            let mut out = std::io::stdout().lock();
            out.write_all(&rendered)
                .and_then(|_| out.flush())
                .map_err(|why| format!("could not write the result: {why}"))?;
        }
    }
    Ok(0)
}

/// Writes `data` to `path` as a new 0600 file: a temporary file beside it,
/// made fresh (never through a link or onto an existing file), then renamed
/// over it.
fn write_private(path: &Path, data: &[u8]) -> Result<(), String> {
    let name = path
        .file_name()
        .ok_or_else(|| format!("{}: names no file", path.display()))?;
    let dir = path
        .parent()
        .filter(|dir| !dir.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut temp_name = OsString::from(".");
    temp_name.push(name);
    temp_name.push(format!(".qsbw-{}", std::process::id()));
    let temp = dir.join(OsString::from_vec(temp_name.into_vec()));
    let written = OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&temp)
        .and_then(|mut file| file.write_all(data).and_then(|_| file.sync_all()))
        .and_then(|_| std::fs::rename(&temp, path));
    written.map_err(|why| {
        let _ = std::fs::remove_file(&temp);
        format!("{}: {why}", path.display())
    })
}

/// The method asked for, or the PIN when the panel has one set up.
fn choose_method(pending: &Pending, asked: Option<Method>) -> Result<Method, String> {
    let method = asked.unwrap_or(if pending.offers(Method::Pin) {
        Method::Pin
    } else {
        Method::Password
    });
    if !pending.offers(method) {
        return Err(match method {
            Method::Pin => "no PIN is set up in the qs-bitwarden panel; use --password".into(),
            Method::Password => "the master password cannot be used from a terminal now".into(),
        });
    }
    Ok(method)
}

/// Refuses before anything is typed when the terminal path is off or still
/// backing off after wrong attempts.
fn check_terminal(pending: &Pending) -> Result<(), String> {
    if !pending.terminal {
        return Err("unlocking and approving from a terminal is off: turn on \"Unlock and approve from a terminal (headless sessions)\" in the qs-bitwarden panel's Secret Injection settings".into());
    }
    if pending.retry_in_sec > 0 {
        return Err(format!(
            "too many wrong attempts: try again in {} s",
            pending.retry_in_sec
        ));
    }
    Ok(())
}

fn label(method: Method) -> &'static str {
    match method {
        Method::Pin => "PIN",
        Method::Password => "master password",
    }
}

fn unlock(args: &[OsString]) -> Result<i32, Failure> {
    let mut stdin = false;
    let mut asked = None;
    for arg in args {
        let method = match arg.to_str() {
            Some("--stdin") => {
                stdin = true;
                continue;
            }
            Some("--pin") => Method::Pin,
            Some("--password") => Method::Password,
            _ => {
                return Err(usage(format!(
                    "unexpected argument {:?}",
                    arg.to_string_lossy()
                )))
            }
        };
        if asked.replace(method).is_some_and(|before| before != method) {
            return Err(usage("--pin and --password together"));
        }
    }
    if stdin {
        if asked == Some(Method::Password) {
            return Err(usage(
                "--stdin takes a PIN only: the master password is typed at a terminal",
            ));
        }
        asked = Some(Method::Pin);
        if std::io::stdin().is_terminal() {
            return Err("--stdin reads a PIN from a pipe or file, and stdin is a terminal: leave out --stdin to be asked for it".into());
        }
    }

    let (session, pending) = client::pending()?;
    if pending.vault == "unlocked" {
        eprintln!("{NAME}: the vault is already unlocked");
        return Ok(0);
    }
    check_terminal(&pending)?;
    let method = choose_method(&pending, asked)?;
    make_undumpable()?;
    let secret = if stdin {
        // fd 0 read directly: std's stdin buffers through memory it never
        // wipes.
        let fd = std::io::stdin()
            .as_fd()
            .try_clone_to_owned()
            .map_err(|why| format!("could not read stdin: {why}"))?;
        tty::read_piped(std::fs::File::from(fd))?
    } else {
        tty::prompt(&format!("Unlock the Bitwarden vault: {}: ", label(method)))?
    };
    if secret.is_empty() {
        return Err(format!("no {} given", label(method)).into());
    }
    session.unlock(method, &secret)?;
    eprintln!("{NAME}: the vault is unlocked");
    Ok(0)
}

fn approve(args: &[OsString]) -> Result<i32, Failure> {
    let mut id = None;
    let mut asked = None;
    for arg in args {
        match arg.to_str() {
            Some("--password") => asked = Some(Method::Password),
            Some(text) if id.is_none() && !text.starts_with('-') => {
                id = Some(
                    text.parse::<u64>()
                        .map_err(|_| usage(format!("{text:?} is not a request id")))?,
                );
            }
            _ => {
                return Err(usage(format!(
                    "unexpected argument {:?}",
                    arg.to_string_lossy()
                )))
            }
        }
    }

    let (session, pending) = client::pending()?;
    check_terminal(&pending)?;
    let request = match (id, pending.requests.as_slice()) {
        (_, []) => return Err("no request is waiting for approval".into()),
        (None, [only]) => only,
        (None, several) => {
            for request in several {
                eprintln!("{}", describe(request));
            }
            return Err(format!(
                "{} requests are waiting: run `{NAME} approve <id>` with one of the ids above",
                several.len()
            )
            .into());
        }
        (Some(id), all) => all
            .iter()
            .find(|request| request.id == id)
            .ok_or_else(|| format!("no request {id} is waiting for approval"))?,
    };
    eprintln!("{}", describe(request));
    // Only the person at the card can pick among items that share a name.
    if let Some(item) = request.items.iter().find(|item| !item.problem.is_empty()) {
        return Err(format!(
            "request {} cannot be approved here: {}",
            request.id, item.problem
        )
        .into());
    }
    let method = choose_method(&pending, asked)?;
    make_undumpable()?;
    let secret = tty::prompt(&format!(
        "Approve request {} once with your {}: ",
        request.id,
        label(method)
    ))?;
    if secret.is_empty() {
        return Err(format!("no {} given", label(method)).into());
    }
    session.authorize(request.id, method, &secret)?;
    eprintln!("{NAME}: approved request {}", request.id);
    Ok(0)
}

/// A held request as the helper sees it, control characters escaped: the
/// user approves on the strength of this text.
fn describe(request: &PendingRequest) -> String {
    let shown = |text: &str| text.escape_debug().to_string();
    let mut out = format!(
        "{NAME}: request {} ({}, {} s left)",
        request.id,
        shown(&request.mode),
        request.remaining_ms / 1000
    );
    if let Some(path) = &request.process_path {
        out.push_str(&format!("\n  from:    {}", shown(path)));
    }
    if let Some(command) = &request.command {
        out.push_str(&format!("\n  runs:    {}", shown(command)));
    }
    let items: Vec<String> = request
        .items
        .iter()
        .map(|item| format!("{} / {}", shown(&item.item), shown(&item.field)))
        .collect();
    out.push_str(&format!("\n  values:  {}", items.join(", ")));
    for item in request.items.iter().filter(|item| !item.problem.is_empty()) {
        out.push_str(&format!("\n  cannot:  {}", shown(&item.problem)));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_request_lists_why_a_terminal_cannot_approve_it() {
        let request: PendingRequest = serde_json::from_str(
            r#"{"id":7,"mode":"read","items":[{"item":"Twin","field":"password","problem":"more than one item is named Twin"}]}"#,
        )
        .unwrap();
        assert!(describe(&request).ends_with("\n  cannot:  more than one item is named Twin"));
    }
}
