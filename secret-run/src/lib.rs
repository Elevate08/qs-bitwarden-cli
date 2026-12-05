//! Puts Bitwarden values into a command's environment, onto stdout or into a
//! file, from `bw://<item>/<field>` references, each request approved on the
//! qs-bitwarden-cli panel's card. The vault helper (vault/src/secret_socket.rs)
//! answers on a socket the panel opens while secret injection is on and the
//! user is signed in; a locked vault holds the request and raises the unlock
//! prompt first. See docs/secret-injection.md.

pub mod client;
pub mod envfile;
pub mod mask;
pub mod reference;
pub mod template;
pub mod tty;

use zeroize::Zeroizing;

pub const NAME: &str = "qs-bitwarden-run";
/// The secret socket's protocol (vault/src/secret_socket.rs).
pub const PROTOCOL: u8 = 2;

/// No core file, here or in the command this starts (it inherits the hard
/// limit, and its environment holds the values). Done first, before anything
/// is read.
pub fn disable_core_dumps() -> Result<(), &'static str> {
    use rustix::process::{self, Resource, Rlimit};
    process::setrlimit(
        Resource::Core,
        Rlimit {
            current: Some(0),
            maximum: Some(0),
        },
    )
    .map_err(|_| "could not turn core dumps off")
}

/// No ptrace or /proc/<pid>/mem access from other processes. Done once the
/// request is approved and before the values are asked for: until then the
/// helper needs this process's /proc/<pid>/exe, which this closes.
pub fn make_undumpable() -> Result<(), &'static str> {
    use rustix::process::{self, DumpableBehavior};
    process::set_dumpable_behavior(DumpableBehavior::NotDumpable)
        .map_err(|_| "could not make the process undumpable")
}

/// Appends without letting `Vec` reallocate in place, which would free the
/// old buffer unwiped.
pub fn grow(buffer: &mut Zeroizing<Vec<u8>>, bytes: &[u8]) {
    let needed = buffer.len() + bytes.len();
    if needed > buffer.capacity() {
        let mut next = Zeroizing::new(Vec::with_capacity(needed.max(buffer.capacity() * 2)));
        next.extend_from_slice(buffer);
        *buffer = next;
    }
    buffer.extend_from_slice(bytes);
}

/// What `--self-test` checks, without a vault helper: the hardening takes,
/// references parse as written, values are masked across reads, and the
/// socket checks refuse a directory others could reach.
pub fn self_test() -> Result<(), &'static str> {
    use rustix::process::{self, DumpableBehavior, Resource};
    disable_core_dumps()?;
    make_undumpable()?;
    let core = process::getrlimit(Resource::Core);
    if core.current != Some(0) || core.maximum != Some(0) {
        return Err("core dumps are not off");
    }
    if !matches!(
        process::dumpable_behavior(),
        Ok(DumpableBehavior::NotDumpable)
    ) {
        return Err("the process is dumpable");
    }

    let parsed = reference::Reference::parse("bw://Work/DB/custom:API_KEY")
        .map_err(|_| "a reference was not understood")?;
    if parsed.item != "Work/DB" || parsed.field != "custom:API_KEY" {
        return Err("a reference's item and field are split wrongly");
    }
    if reference::Reference::parse("bw://Bank/pin").is_ok()
        || reference::Reference::parse("bw://Bank\u{1b}[2J/password").is_ok()
    {
        return Err("a bad reference was accepted");
    }

    let mut masker = mask::Masker::new([b"hunter22".as_slice()]);
    let mut out = Vec::new();
    masker.push(b"pw=hunt", &mut out);
    masker.push(b"er22!", &mut out);
    masker.finish(&mut out);
    if out != [b"pw=".as_slice(), mask::MASK, b"!"].concat() {
        return Err("a value split across two reads is not masked");
    }
    let env = envfile::parse("export A=\"x y\" # note\nB='$C'\n")
        .map_err(|_| "an env file was not understood")?;
    if env.len() != 2 || env[0].1.as_str() != "x y" || env[1].1.as_str() != "$C" {
        return Err("an env file's values are read wrongly");
    }

    let dir = std::env::temp_dir().join(format!("{NAME}-self-test-{}", std::process::id()));
    let checked = (|| {
        use std::os::unix::fs::PermissionsExt;
        std::fs::create_dir(&dir).map_err(|_| "could not make a test directory")?;
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o755))
            .map_err(|_| "could not make a test directory")?;
        if client::check_directory(&dir).is_ok() {
            return Err("a directory others can read was accepted");
        }
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))
            .map_err(|_| "could not make a test directory")?;
        client::check_directory(&dir).map_err(|_| "a private directory was refused")?;
        if client::check_socket(&dir.join("missing.sock")).is_ok() {
            return Err("a missing socket was accepted");
        }
        Ok(())
    })();
    let _ = std::fs::remove_dir(&dir);
    checked
}
