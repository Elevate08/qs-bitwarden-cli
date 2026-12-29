// BitwardenModel.js -- pure helpers for the plugin: CLI command builders,
// output parsers, filtering and form builders.

.pragma library

const KEYRING_SERVICE = "qs-bitwarden-cli"
const KEYRING_ACCOUNT = "session"
const KEYRING_MASTER = "master_password"
const KEYRING_FIDO = "fido_password"

// `secret-tool store` reads stdin to EOF and Process.write() cannot close
// stdin, so secrets reach it through this env var, piped in by a shell. Never
// put a secret in argv: /proc/<pid>/cmdline is world-readable.
const KEYRING_SECRET_ENV = "QSBW_SECRET"
const KEYRING_PIN = "pin_blob"
const PIN_ENV = "QSBW_PIN"

// PBKDF2 rounds of the legacy PIN blob (AES-256-CBC, no MAC). Read only, to
// migrate it into the envelope on the next PIN unlock.
const PIN_ITERATIONS = 600000

// Each PIN guess costs Argon2id at 256 MiB x 4 passes, but the stored item is
// not a lock on guessing: a program running as the user can decrypt it with
// `systemd-creds --user` and try PINs offline on every core (see
// PIN_GUESSES_PER_SECOND). So six digits is the floor and eight the
// recommendation; six and seven are allowed with a warning.
const PIN_MIN_LENGTH = 6
const PIN_RECOMMENDED_LENGTH = 8
// PINs set under the old floor of 4 still unlock; only new ones must meet it.
const PIN_UNLOCK_MIN_LENGTH = 4

function keyringSecretEnvVar() {
  return KEYRING_SECRET_ENV
}

function keyringAttributes(account) {
  return " service " + shellQuote(KEYRING_SERVICE) + " account " + shellQuote(account)
}

function keyringReadScript(account) {
  return "secret-tool lookup" + keyringAttributes(account) + " 2>/dev/null | head -c " + MAX_TOKEN_BYTES
}

function keyringLookupEntryCommand(account) {
  // Strip only secret-tool's trailing newline; trim() would also eat
  // meaningful spaces in a password or client secret.
  var script = "stored=$(" + keyringReadScript(account) + "); "
    + "__lookup_rc=$?; [ \"$__lookup_rc\" -eq 0 ] || exit \"$__lookup_rc\"; "
    + "printf '%s' \"$stored\""
  return ["bash", "-c", cappedScript(script)]
}

function keyringClearEntryCommand(account) {
  return ["secret-tool", "clear", "service", KEYRING_SERVICE, "account", account]
}

// The same as a script step that succeeds once the entry is gone. libsecret's
// clear returns 1 without stderr when no matching item exists; service
// failures also return 1, with an error on stderr. The clear's stderr is
// captured (a trailing '.' keeps a newline-only error from being dropped) and
// read: absent is success, anything else is not.
function keyringClearEntryScript(account) {
  return "__clear_error=$(secret-tool clear" + keyringAttributes(account)
    + " 2>&1 >/dev/null; __status=$?; printf '.'; exit \"$__status\"); __clear_rc=$?; __clear_error=\"${__clear_error%.}\"; "
    + "[ \"$__clear_rc\" -eq 0 ] || { [ \"$__clear_rc\" -eq 1 ] && [ -z \"$__clear_error\" ]; }"
}

function keyringHasEntryCommand(account) {
  var script = "if secret-tool lookup" + keyringAttributes(account)
    + " >/dev/null 2>&1; then echo yes; else echo no; fi"
  return ["bash", "-c", script]
}

function shellQuote(value) {
  return "'" + String(value || "").replace(/'/g, "'\\''") + "'"
}

// The first entry of `list` whose `key` is `value`, or null.
function findBy(list, key, value) {
  for (var i = 0; list && i < list.length; i++) {
    if (list[i][key] === value) return list[i]
  }
  return null
}

function shallowCopy(source) {
  var out = {}
  for (var k in source) out[k] = source[k]
  return out
}

// -------------------------------------------------------------------------
// Accounts
// -------------------------------------------------------------------------
//
// `bw` holds one account per data directory, so each account the panel knows
// lives in a slot: "default" is bw's own directory (the one a terminal `bw`
// sees), any other a private directory named by 16 hex digits, given to bw in
// BITWARDENCLI_APPDATA_DIR. A slot's keyring entries are the legacy names with
// "@<slot>" appended, so the default slot's are unchanged and no lookup for
// one slot can match another's (secret-tool matches attributes exactly).
var DEFAULT_ACCOUNT_SLOT = "default"
var ACCOUNT_SLOT_RE = /^[0-9a-f]{16}$/
var APPDATA_ENV = "BITWARDENCLI_APPDATA_DIR"
var ACCOUNTS_ENV = "QSBW_ACCOUNTS"
var ACCOUNTS_VERSION = 1
var MAX_ACCOUNTS = 10
var MAX_ACCOUNTS_BYTES = 64 * 1024
var ACCOUNTS_SUBDIR = "qs-bitwarden-cli/accounts"
var ACCOUNTS_DIR = "${XDG_DATA_HOME:-$HOME/.local/share}/" + ACCOUNTS_SUBDIR

function defaultAccountSlot() { return DEFAULT_ACCOUNT_SLOT }
function appDataEnvVar() { return APPDATA_ENV }
function accountsEnvVar() { return ACCOUNTS_ENV }
function maxAccounts() { return MAX_ACCOUNTS }

function isAccountSlot(slot) {
  return slot === DEFAULT_ACCOUNT_SLOT || ACCOUNT_SLOT_RE.test(String(slot))
}

// Anything that is not a slot means the default one.
function accountSlot(slot) {
  return typeof slot === "string" && isAccountSlot(slot) ? slot : DEFAULT_ACCOUNT_SLOT
}

function keyringEntryName(base, slot) {
  var s = accountSlot(slot)
  return s === DEFAULT_ACCOUNT_SLOT ? base : base + "@" + s
}

// The slot's bw data directory, or "" for the default slot (bw's own). Built
// from the caller's environment, since a Process environment is not a shell.
function accountAppDataDir(slot, xdgDataHome, home) {
  var s = accountSlot(slot)
  if (s === DEFAULT_ACCOUNT_SLOT) return ""
  var base = String(xdgDataHome || "")
  if (!base || base.charAt(0) !== "/") {
    var h = String(home || "")
    if (!h || h.charAt(0) !== "/") return ""
    base = h.replace(/\/+$/, "") + "/.local/share"
  }
  return base.replace(/\/+$/, "") + "/" + ACCOUNTS_SUBDIR + "/" + s
}

// For scripts not started with the vault's environment (a terminal login):
// the same directory, derived in the shell.
function accountAppDataExport(slot) {
  var s = accountSlot(slot)
  if (s === DEFAULT_ACCOUNT_SLOT) return ""
  return "export " + APPDATA_ENV + "=\"" + ACCOUNTS_DIR + "/" + s + "\"; "
}

// bw creates its data directory with its default umask; create a slot's
// first, private, and refuse a symlink in its place.
function appDataDirPrelude() {
  return "if [ -n \"${" + APPDATA_ENV + ":-}\" ]; then "
    + "__acct_parent=\"$(dirname -- \"$" + APPDATA_ENV + "\")\"; "
    + "if [ -L \"$__acct_parent\" ]; then exit 1; fi; "
    + "(umask 077 && mkdir -p -- \"$__acct_parent\") || exit 1; "
    + "__acct_dir=\"$" + APPDATA_ENV + "\"; " + privateDirScript("__acct_dir")
    + "fi; "
}

// A fresh slot not already in `taken`. Not a secret, so Math.random is enough.
function newAccountSlot(taken) {
  var used = {}
  for (var i = 0; taken && i < taken.length; i++) used[taken[i]] = true
  for (var attempt = 0; attempt < 32; attempt++) {
    var slot = ""
    while (slot.length < 16) slot += Math.floor(Math.random() * 16).toString(16)
    if (!used[slot]) return slot
  }
  return ""
}

function emptyAccountRegistry() {
  return { version: ACCOUNTS_VERSION, active: DEFAULT_ACCOUNT_SLOT, accounts: [] }
}

function cleanAccountText(value, max) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/[\x00-\x1f\x7f]/g, "").slice(0, max)
}

// The registry file: which slots hold which account, and the active one.
// Nothing in it is secret; anything malformed is dropped rather than trusted.
function parseAccountRegistry(raw) {
  var parsed = null
  try { parsed = JSON.parse(String(raw || "")) } catch (e) { parsed = null }
  var out = emptyAccountRegistry()
  if (!parsed || typeof parsed !== "object" || Number(parsed.version) !== ACCOUNTS_VERSION) return out
  var seen = {}
  var list = Array.isArray(parsed.accounts) ? parsed.accounts : []
  for (var i = 0; i < list.length && out.accounts.length < MAX_ACCOUNTS; i++) {
    var a = list[i]
    if (!a || typeof a !== "object" || typeof a.slot !== "string" || !isAccountSlot(a.slot)) continue
    if (seen[a.slot]) continue
    seen[a.slot] = true
    out.accounts.push({
      slot: a.slot,
      email: cleanAccountText(a.email, 320),
      userId: cleanAccountText(a.userId, 128),
      server: cleanAccountText(a.server, 512),
      lastUsed: Math.max(0, Math.floor(Number(a.lastUsed)) || 0)
    })
  }
  if (typeof parsed.active === "string" && isAccountSlot(parsed.active)) out.active = parsed.active
  return out
}

function serializeAccountRegistry(registry) {
  var r = registry || emptyAccountRegistry()
  return JSON.stringify({ version: ACCOUNTS_VERSION, active: accountSlot(r.active), accounts: r.accounts || [] })
}

function copyAccountRegistry(registry) {
  var r = registry || emptyAccountRegistry()
  var accounts = []
  for (var i = 0; r.accounts && i < r.accounts.length; i++) {
    var a = r.accounts[i]
    accounts.push({ slot: a.slot, email: a.email, userId: a.userId, server: a.server, lastUsed: a.lastUsed })
  }
  return { version: ACCOUNTS_VERSION, active: accountSlot(r.active), accounts: accounts }
}

function registryAccount(registry, slot) {
  return findBy(registry && registry.accounts, "slot", slot)
}

function registryHasAccount(registry, slot) {
  return registryAccount(registry, slot) !== null
}

// Records what `bw status` says the slot holds. Another slot already holding
// the same account (same user on the same server) is retired: two sign-ins of
// one account would only disagree. Returns { registry, retired: [slots] }.
function registryNoteAccount(registry, slot, info, now) {
  var r = copyAccountRegistry(registry)
  var s = accountSlot(slot)
  var userId = cleanAccountText(info && info.userId, 128)
  var server = cleanAccountText(info && info.server, 512)
  var retired = []
  var kept = []
  for (var i = 0; i < r.accounts.length; i++) {
    var a = r.accounts[i]
    if (a.slot !== s && userId && a.userId === userId && a.server === server) retired.push(a.slot)
    else kept.push(a)
  }
  r.accounts = kept
  var entry = registryAccount(r, s)
  if (!entry) {
    if (r.accounts.length >= MAX_ACCOUNTS) return { registry: registry, retired: [], full: true }
    entry = { slot: s, email: "", userId: "", server: "", lastUsed: 0 }
    r.accounts.push(entry)
  }
  entry.email = cleanAccountText(info && info.email, 320) || entry.email
  entry.userId = userId || entry.userId
  entry.server = server
  entry.lastUsed = Math.max(0, Math.floor(Number(now)) || 0)
  r.active = s
  return { registry: r, retired: retired, full: false }
}

function registryRemoveAccount(registry, slot) {
  var r = copyAccountRegistry(registry)
  r.accounts = r.accounts.filter(function(a) { return a.slot !== slot })
  return r
}

function registrySetActive(registry, slot, now) {
  var r = copyAccountRegistry(registry)
  r.active = accountSlot(slot)
  var entry = registryAccount(r, r.active)
  if (entry && now !== undefined) entry.lastUsed = Math.max(0, Math.floor(Number(now)) || 0)
  return r
}

// Where a new sign-in goes: the default slot while nothing holds it, so a
// single account always lives where a terminal `bw` finds it.
function slotForNewAccount(registry) {
  if (!registryHasAccount(registry, DEFAULT_ACCOUNT_SLOT)) return DEFAULT_ACCOUNT_SLOT
  var taken = (registry.accounts || []).map(function(a) { return a.slot })
  return newAccountSlot(taken)
}

// The account to show after `leaving` goes away: the most recently used
// other one, or "" if none.
function registryNextAccount(registry, leaving) {
  var best = null
  var list = registry && registry.accounts ? registry.accounts : []
  for (var i = 0; i < list.length; i++) {
    if (list[i].slot === leaving) continue
    if (!best || list[i].lastUsed > best.lastUsed) best = list[i]
  }
  return best ? best.slot : ""
}

function accountServerLabel(server) {
  var s = String(server || "").trim().replace(/\/+$/, "")
  if (!s || s === BITWARDEN_US_SERVER || s === "https://bitwarden.com") return ""
  if (s === BITWARDEN_EU_SERVER || s === "https://bitwarden.eu") return "EU"
  return s.replace(/^https?:\/\//i, "")
}

// Rows for the account picker, sorted by email; nothing secret.
function accountRows(registry, activeSlot) {
  var list = registry && registry.accounts ? registry.accounts.slice() : []
  list.sort(function(a, b) {
    var x = String(a.email).toLowerCase()
    var y = String(b.email).toLowerCase()
    return x < y ? -1 : (x > y ? 1 : (a.slot < b.slot ? -1 : 1))
  })
  return list.map(function(a) {
    var server = accountServerLabel(a.server)
    return {
      slot: a.slot,
      email: a.email || "Account",
      server: server,
      label: (a.email || "Account") + (server ? " (" + server + ")" : ""),
      active: a.slot === activeSlot
    }
  })
}

// A slot that another sign-in replaced: its keyring entries and learned
// suggestions too (a logout clears those itself first).
function accountSlotRetireCommand(slot) {
  var s = accountSlot(slot)
  var script = nestedScript(keyringClearAllCommand(s)) + "; "
    + nestedScript(associationsClearCommand(s)) + "; "
    + nestedScript(accountSlotRemoveCommand(s))
  return ["bash", "-c", script]
}

function accountRegistryReadCommand() {
  return privateFileReadCommand(ACCOUNTS_DIR, "registry.json", MAX_ACCOUNTS_BYTES, "printf '{}'")
}

// Payload in the environment; written to a private temp file and renamed,
// like the learned associations.
function accountRegistryWriteCommand() {
  var script = "set -e; __parent=\"$(dirname -- \"" + ACCOUNTS_DIR + "\")\"; "
    + "[ ! -L \"$__parent\" ]; (umask 077 && mkdir -p -- \"$__parent\"); "
    + "d=\"" + ACCOUNTS_DIR + "\"; " + privateDirScript("d")
    + "umask 077; tmp=$(mktemp -- \"$d/.registry.XXXXXXXX\"); "
    + "trap 'rm -f -- \"$tmp\"' EXIT HUP INT TERM; "
    + "printf '%s' \"$" + ACCOUNTS_ENV + "\" > \"$tmp\"; chmod 600 \"$tmp\"; "
    + "mv -fT -- \"$tmp\" \"$d/registry.json\"; trap - EXIT HUP INT TERM"
  return ["bash", "-c", script]
}

// Signs a slot out of bw and deletes its data directory. The default slot's
// directory is bw's own and is never deleted, only signed out of.
function accountSlotRemoveCommand(slot) {
  var s = accountSlot(slot)
  var script = accountAppDataExport(s) + "bw logout >/dev/null 2>&1; "
  if (s !== DEFAULT_ACCOUNT_SLOT) {
    script += "d=\"" + ACCOUNTS_DIR + "\"; "
      + "if [ -d \"$d\" ] && [ ! -L \"$d\" ] && [ -e \"$d/" + s + "\" ]; then rm -rf -- \"$d/" + s + "\"; fi; "
  }
  script += "exit 0"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Secrets never go in argv. The session token travels in BW_SESSION.
const SESSION_ENV = "BW_SESSION"

// bw reads these natively (--passwordenv, `login --apikey`), so the master
// password and API key reach no argv. Values are set by authEnv() in Service.qml.
const PASSWORD_ENV = "BW_PASSWORD"
const CLIENT_ID_ENV = "BW_CLIENTID"
const CLIENT_SECRET_ENV = "BW_CLIENTSECRET"

// bw takes the two-step code only from --code, an argv every local user can
// read. The login command carries TWOFACTOR_CODE_FLAG instead, which
// bw-login-code.js swaps for --code=$QSBW_CODE inside bw's own process.argv.
// Both names are repeated in that file.
const TWOFACTOR_CODE_ENV = "QSBW_CODE"
const TWOFACTOR_CODE_FLAG = "--qsbw-code-from-env"

// Auth commands run non-interactively so a hidden prompt fails fast. The
// exception is deviceVerificationLoginCommand().
const NOINTERACTION_ENV = "BW_NOINTERACTION"
// First bw release Bitwarden documents SSH keys for.
const SSH_CLI_MIN_VERSION = "2025.1.2"
// Earlier bw releases throw on SSH items with missing public fields, failing
// the whole `bw list items`; the panel names this release as the fix.
const SSH_MALFORMED_ITEM_FIX_VERSION = "2026.8.0"

// The new-device verification code: piped to bw by printf, so it reaches no argv.
const DEVICE_CODE_ENV = "QSBW_DEVICE_CODE"

function sessionEnvVar() {
  return SESSION_ENV
}

// NODE_OPTIONS for every `bw`: the user's own, plus two preloads from the
// plugin directory: bw-login-code.js, which hands bw the two-step code without
// an argv, and bw-fast-exit.js, which saves the ~2 s bw idles after answering.
// Node reads NODE_OPTIONS with double quotes and backslash escapes. No plugin
// directory (not a file URL) leaves the options as they were.
var BW_LOGIN_CODE_FILE = "bw-login-code.js"
var BW_FAST_EXIT_FILE = "bw-fast-exit.js"

function bwNodeOptions(pluginDir, existing) {
  var base = String(existing || "").trim()
  var dir = String(pluginDir || "").replace(/\/+$/, "")
  if (dir === "") return base
  var options = []
  var files = [BW_LOGIN_CODE_FILE, BW_FAST_EXIT_FILE]
  for (var i = 0; i < files.length; i++) {
    var file = dir + "/" + files[i]
    options.push("--require \"" + file.replace(/(["\\])/g, "\\$1") + "\"")
  }
  var option = options.join(" ")
  return base ? base + " " + option : option
}

// Node's compile cache for `bw` (NODE_COMPILE_CACHE, Node 22.1+): V8's code
// cache of the modules bw loads, about a sixth of each start. Off unless the
// `bwCompileCache` setting is on. It holds compiled code, nothing of the
// vault, and is shared by every account. It is code Node will run in a
// process that sees the master password, so the variable is set only to the
// directory bwCompileCacheCommand() accepted, only for `bw` itself, and is
// otherwise taken out of the environment of every `bw` and `node` the plugin
// starts: a value the shell was started with has been checked by no one.
var BW_COMPILE_CACHE_ENV = "NODE_COMPILE_CACHE"
var BW_COMPILE_CACHE_PARENT = "qs-bitwarden-cli"
var BW_COMPILE_CACHE_SUBDIR = BW_COMPILE_CACHE_PARENT + "/node-compile-cache"

function bwCompileCacheEnvVar() { return BW_COMPILE_CACHE_ENV }

// `node` for the plugin's own `node -e` checks, which share a script (and so
// an environment) with `bw`: started without the variable, cache on or off.
var NODE_UNCACHED = "env -u " + BW_COMPILE_CACHE_ENV + " node"

// For a script that runs where the plugin's environment does not reach (a
// terminal started through the session manager has the user manager's).
var BW_COMPILE_CACHE_UNSET = "unset " + BW_COMPILE_CACHE_ENV + "; "
// ...and, for a variable `unset` cannot remove (one a startup file named by
// BASH_ENV made readonly), every `bw` of that script started through `env`.
var BW_UNCACHED_FUNCTION = "bw() { command env -u " + BW_COMPILE_CACHE_ENV + " bw \"$@\"; }; "

// A directory from the environment that can be taken at its word: absolute,
// with no `..` to be read one way by a shell and another by Node, and no
// control character (a trailing newline is dropped by `$(...)`).
function plainAbsoluteDir(value) {
  var dir = String(value || "")
  if (dir.charAt(0) !== "/" || /[\x00-\x1f\x7f]/.test(dir)) return ""
  var parts = dir.split("/")
  for (var i = 0; i < parts.length; i++) if (parts[i] === "..") return ""
  return dir.replace(/\/+$/, "") || "/"
}

// The cache home the cache directory goes under: XDG_CACHE_HOME, or ~/.cache
// when that is unset or empty. "" leaves the cache off, which is also what
// an XDG_CACHE_HOME that is set but not usable does: it is not second-guessed.
function bwCompileCacheHome(xdgCacheHome, home) {
  if (xdgCacheHome) return plainAbsoluteDir(xdgCacheHome)
  var h = plainAbsoluteDir(home)
  return h === "" ? "" : h.replace(/\/+$/, "") + "/.cache"
}

// The environment of a probe that needs no secret and no setting: only PATH,
// with a fixed locale (so a `[ -~]` range means bytes). Used with
// `clearEnvironment: true`, so no BW_SESSION and no BASH_ENV reach it.
function plainProbeEnv(path) {
  return { PATH: String(path || "") || "/usr/local/bin:/usr/bin:/bin", LC_ALL: "C" }
}

// How long the cache directory scan may take before the cache goes unused.
var BW_COMPILE_CACHE_SCAN_TIMEOUT_S = 5

// Prints the cache directory and exits 0 only when it may be used. `home` is
// bwCompileCacheHome(). Everything is checked on the canonical path (symlinks
// resolved), and that path is what is printed, so what was checked is what
// Node is given:
// - the path is printable ASCII, as given and as resolved, so the text QML
//   reads back is the bytes that were checked (Qt would put U+FFFD for a
//   byte that is not UTF-8);
// - every directory from the cache home up to / belongs to this user or root
//   and is writable by no one else (a shared directory such as /tmp above it
//   would let another user swap the path);
// - the plugin's directory and the cache directory in it are real
//   directories of this user's that no one else can write to, created mode
//   0700 if missing (by mode, not umask, and checked again once made);
// - everything already in the plugin's directory is a regular file or a
//   directory of this user's that no one else can write to: Node follows a
//   symlink it finds there. One `find`, stopping at the first that is not.
// - the plugin's directory holds nothing but the cache directory.
// Every check on what is already there comes before anything is made or
// changed, so a refusal changes no existing file or mode and `bw` runs without
// the cache (a `mkdir` or `chmod` failing part-way may leave the empty
// directories it made). A path that passed has its two directories set to
// exactly 0700, setgid and sticky bits cleared; Node recreates a deleted inner
// one with the default umask, and with the outer one private that is out of
// reach of everyone else.
function bwCompileCacheCommand(home) {
  var script = "exec 2>/dev/null; LC_ALL=C; "
    // Before anything is made: a path QML could not read back, or one that
    // is not a plain absolute path.
    + "case \"$1\" in *[!\\ -~]*|*/../*|*/..) exit 1 ;; /*) ;; *) exit 1 ;; esac; __u=\"$(id -u)\" || exit 1; "
    // $1: a directory; $2: `root` if root may own it too.
    + "__ok() { [ -d \"$1\" ] && [ ! -L \"$1\" ] || return 1; "
    + "__s=\"$(stat -c '%u %a' -- \"$1\" 2>/dev/null)\" || return 1; "
    + "case \"${__s#* }\" in *[0145][0145]) ;; *) return 1 ;; esac; "
    + "[ \"${__s%% *}\" = \"$__u\" ] || { [ \"$2\" = root ] && [ \"${__s%% *}\" = 0 ]; }; }; "
    // Sets __c to the canonical form of $1 and checks it up to /. The
    // trailing x keeps `$(...)` from eating a newline that is the path's.
    + "__chain() { __c=\"$(realpath -e -- \"$1\" && printf x)\" || return 1; __c=\"${__c%x}\"; __c=\"${__c%?}\"; "
    + "case \"$__c\" in *[!\\ -~]*) return 1 ;; /*) ;; *) return 1 ;; esac; "
    + "__a=\"$__c\"; while :; do __ok \"$__a\" root || return 1; [ \"$__a\" = / ] && break; "
    + "__a=\"${__a%/*}\"; [ -n \"$__a\" ] || __a=/; done; }; "
    + "__there() { [ -e \"$1\" ] || [ -L \"$1\" ]; }; "
    // A cache home not there yet is made only inside a directory that passes.
    + "if ! __there \"$1\"; then __h=\"${1%/}\"; "
    + "__chain \"${__h%/*}/\" || exit 1; [ \"$__c\" = / ] && __c=''; "
    + "mkdir -m 700 -- \"$__c/${__h##*/}\" || exit 1; fi; "
    + "__chain \"$1\" || exit 1; "
    + "[ \"$__c\" = / ] && __c=''; "
    + "__p=\"$__c/" + BW_COMPILE_CACHE_PARENT + "\"; __x=\"$__c/" + BW_COMPILE_CACHE_SUBDIR + "\"; "
    // What is already there, before anything is made. No -L: a symlink is
    // reported, not followed.
    + "if __there \"$__p\"; then __ok \"$__p\" || exit 1; "
    // Nothing but the cache directory may be in the plugin's directory: with
    // XDG_CACHE_HOME set to the data or state home it would hold the plugin's
    // accounts or learned picks, which is not this check's to scan or chmod.
    + "__o=\"$(timeout " + BW_COMPILE_CACHE_SCAN_TIMEOUT_S + " find \"$__p\" -mindepth 1 -maxdepth 1 ! -name node-compile-cache -printf x -quit)\" || exit 1; [ -z \"$__o\" ] || exit 1; "
    + "if __there \"$__x\"; then __ok \"$__x\" || exit 1; fi; "
    + "__bad=\"$(timeout " + BW_COMPILE_CACHE_SCAN_TIMEOUT_S + " find \"$__p\" -mindepth 1 "
    + "\\( ! \\( -type f -o -type d \\) -o ! -uid \"$__u\" -o -perm /022 \\) -printf x -quit)\" || exit 1; "
    + "[ -z \"$__bad\" ] || exit 1; fi; "
    + "for __d in \"$__p\" \"$__x\"; do "
    + "__there \"$__d\" || mkdir -m 700 -- \"$__d\" || exit 1; "
    + "__ok \"$__d\" || exit 1; "
    + "done; "
    + "[ \"$(realpath -e -- \"$__x\" && printf x)\" = \"$__x\"$'\\n'x ] || exit 1; "
    // Five digits: GNU chmod keeps a directory's setgid bit for `700`.
    + "chmod 00700 -- \"$__p\" \"$__x\" || exit 1; "
    + "printf '%s\\n' \"$__x\""
  return ["bash", "-c", script, "_", String(home || "")]
}

// For a `bw` or `node` the plugin starts outside bwEnv() (the pinentry,
// which is typed the master password; `bw login` in a terminal; `bw -v`;
// the signed-out slot's `bw logout`; the `node -e` of the SSH export and of
// opening an attachment): `env` with an inherited NODE_COMPILE_CACHE
// removed, so none of them loads compiled code nobody checked.
function withoutCompileCache(env) {
  var out = env || {}
  out[BW_COMPILE_CACHE_ENV] = null
  return out
}

// The directory the probe printed, if it exited 0 and printed exactly one line
// that is plainly the cache directory, in printable ASCII; "" otherwise. This,
// not a path put together again here, is what `bw` is given.
function bwCompileCacheAccepted(exitCode, output) {
  var text = String(output === undefined || output === null ? "" : output)
  if (exitCode !== 0 || !/^[\x20-\x7e]+\n$/.test(text)) return ""
  var dir = text.slice(0, -1)
  if (plainAbsoluteDir(dir) !== dir) return ""
  var tail = "/" + BW_COMPILE_CACHE_SUBDIR
  if (dir.length < tail.length || dir.slice(-tail.length) !== tail) return ""
  return dir.indexOf("/./") === -1 && dir.indexOf("//") === -1 ? dir : ""
}

// What the setting's row says when the cache is on but not in use.
function bwCompileCacheNote(on, home, state) {
  if (!on) return ""
  if (home === "") return "Not in use: XDG_CACHE_HOME is not a plain absolute path, or HOME is not set, so there is nowhere to keep it."
  if (state === "refused") return "Not in use: the cache directory, one above it or something in it is not yours alone, the qs-bitwarden-cli directory there holds something other than the cache, or the path has characters other than printable ASCII. bw starts without it."
  return ""
}

function passwordEnvVar() {
  return PASSWORD_ENV
}

function clientIdEnvVar() {
  return CLIENT_ID_ENV
}

function clientSecretEnvVar() {
  return CLIENT_SECRET_ENV
}

function twoFactorCodeEnvVar() {
  return TWOFACTOR_CODE_ENV
}

function noInteractionEnvVar() {
  return NOINTERACTION_ENV
}

function deviceCodeEnvVar() {
  return DEVICE_CODE_ENV
}

// Producer-side (`head -c`) caps on every stream the shell collects.
var MAX_ITEMS_BYTES = 16 * 1024 * 1024       // 16 MB: large vault item list
var MAX_DETAIL_BYTES = 4 * 1024 * 1024      // 4 MB: single item with custom fields & notes
var MAX_SENDS_BYTES = 8 * 1024 * 1024       // 8 MB: send list
var MAX_COLLECTIONS_BYTES = 2 * 1024 * 1024 // 2 MB: org collections
var MAX_FOLDERS_BYTES = 2 * 1024 * 1024     // 2 MB: folder list
var MAX_ORGS_BYTES = 2 * 1024 * 1024        // 2 MB: organizations list
var MAX_STATUS_BYTES = 64 * 1024            // 64 KB: status json
var MAX_TOKEN_BYTES = 4096                  // 4 KB: session token / password / TOTP
var MAX_HANDOFF_BYTES = 4096                // 4 KB: session handoff file
var MAX_ASSOC_BYTES = 1024 * 1024           // 1 MB: learned associations file
var MAX_STDERR_BYTES = 8192                 // 8 KB: diagnostic stderr output
var MAX_MISC_BYTES = 64 * 1024              // 64 KB: create/edit/delete responses

// Attachments stream to disk: cap the file size, the transfer time, and keep
// free space in reserve.
var MAX_ATTACHMENT_BYTES = 512 * 1024 * 1024        // 512 MB: Bitwarden's own per-file ceiling
var ATTACHMENT_TIMEOUT_SECS = 900                   // 15 min: a stalled transfer must not hold the queue
var ATTACHMENT_FREE_SLACK_BYTES = 64 * 1024 * 1024  // 64 MB: never fill the disk to the last byte

// `pipefail` keeps bw's exit status through a `head -c` cap, except 141: the
// SIGPIPE the cap sends when it truncates a healthy stream.
function cappedScript(script, maxStderrBytes) {
  var out = ""
  if (maxStderrBytes) {
    out += "exec 2> >(head -c " + Number(maxStderrBytes) + " >&2); "
  }
  out += "set -o pipefail; " + script
  // `case`, not `[ ] &&`, which fails on no match and would trip `set -e`.
  out += "\n__rc=$?\ncase \"$__rc\" in 141) __rc=0 ;; esac\nexit \"$__rc\""
  return out
}

// Arguments are shell-quoted. Callers put `--` before server-chosen ids so an
// id shaped like a flag stays positional; our own flags go before it.
function buildCappedCommand(args, maxStdoutBytes, maxStderrBytes) {
  var inner = "bw"
  if (args && args.length > 0) {
    for (var i = 0; i < args.length; i++) {
      var arg = String(args[i])
      if (/^[a-zA-Z0-9_\-\.\/]+$/.test(arg)) {
        inner += " " + arg
      } else {
        inner += " " + shellQuote(arg)
      }
    }
  }
  if (maxStdoutBytes) {
    inner += " | head -c " + Number(maxStdoutBytes)
  }
  return ["bash", "-c", cappedScript(inner, maxStderrBytes)]
}

// A bw session key is base64 (88 chars for bw's 64 bytes). Anything not
// shaped like one yields "", which callers treat as failure.
var SESSION_TOKEN_RE = /^[A-Za-z0-9+/=_-]{32,}$/

function isSessionToken(value) {
  return SESSION_TOKEN_RE.test(String(value || "").trim())
}

function extractSessionToken(raw) {
  var s = String(raw || "").trim()

  // `export BW_SESSION="..."`, which is what bw prints without --raw.
  var match = s.match(/BW_SESSION="?([^"\n\r]+)"?/)
  if (match && match[1] && isSessionToken(match[1])) {
    return match[1].trim()
  }

  // --raw prints the key alone, but stray output can share the stream.
  var lines = s.split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    if (isSessionToken(line)) {
      return line
    }
  }
  return ""
}

// -------------------------------------------------------------------------
// Vault generation
// -------------------------------------------------------------------------
//
// Nothing cancels a running `bw`, so a read started before a lock can land
// afterwards and repopulate the panel. Every reader records the vault
// generation it started under; the generation advances on lock, logout and
// unlock, and a result from an older generation is discarded.
function vaultReadIsStale(startedEpoch, currentEpoch, hasSession) {
  if (!hasSession) return true
  return Number(startedEpoch) !== Number(currentEpoch)
}

// -------------------------------------------------------------------------
// Collector scrubbing
// -------------------------------------------------------------------------
//
// A StdioCollector keeps its last output until its process runs again; there
// is no clear(). So after a lock, secrets (session keys, passwords, item
// lists, TOTPs) would stay in the shell's memory. A buffer is emptied by
// re-running its process with a command that prints nothing, and that
// command doubles as the marker that an empty result is a scrub, not an answer.
var SCRUB_COMMAND = ["bash", "-c", ""]

function scrubCommand() {
  return SCRUB_COMMAND.slice()
}

function isScrubCommand(cmd) {
  if (!cmd || Number(cmd.length) !== SCRUB_COMMAND.length) return false
  for (var i = 0; i < SCRUB_COMMAND.length; i++) {
    if (String(cmd[i]) !== SCRUB_COMMAND[i]) return false
  }
  return true
}

// Retry interval for a process still running at lock time. No retry limit:
// giving up would leave its final output resident.
var SCRUB_RETRY_MS = 1000

function scrubRetryMs() { return SCRUB_RETRY_MS }

// One pass over the scrub queue: `start` is scrubbed now, `waiting` is checked
// again next tick, anything else is done. Running processes are left alone
// (their read is still wanted), and so is one stopped whose exit is still to
// come (VaultProcess keeps its `runId`): setting its command would start
// nothing, and that run's exit would pass for the scrub's.
function scrubPass(procs) {
  var start = []
  var waiting = []
  for (var i = 0; i < (procs || []).length; i++) {
    var p = procs[i]
    if (!p) continue
    if (p.running || (p.runId !== undefined && p.runId !== 0)) { waiting.push(p); continue }
    if (isScrubCommand(p.command)) continue
    start.push(p)
    waiting.push(p)
  }
  return { start: start, waiting: waiting }
}

// Drop a process from the queue once its scrub finished. Checking `command`
// later cannot prove that, since it describes the newest run.
function finishScrub(procs, finished) {
  var remaining = []
  for (var i = 0; i < (procs || []).length; i++) {
    if (procs[i] && procs[i] !== finished) remaining.push(procs[i])
  }
  return remaining
}

// -------------------------------------------------------------------------
// CLI Commands
// -------------------------------------------------------------------------

function statusCommand() {
  return buildCappedCommand(["status"], MAX_STATUS_BYTES)
}

// -------------------------------------------------------------------------
// Authentication prewarming
// -------------------------------------------------------------------------
//
// A password FIFO lets bw start up while the user types: bw waits on it via
// --passwordfile and the password is written only on submit. FIFOs live in a
// private dir under XDG_RUNTIME_DIR, one per auth flow, and are removed on
// every exit path.
var RUNTIME_SUBDIR = "qs-bitwarden-cli"

function authPasswordFifoName(channel) {
  if (channel === "unlock") return "unlock-password.fifo"
  if (channel === "login") return "login-password.fifo"
  return ""
}

function supervisedProcessPrelude(cleanupCommand) {
  var script = "__auth_job=''; "
  script += "__auth_cleanup() { trap - EXIT HUP INT TERM; "
  script += "if [ -n \"${__auth_job:-}\" ]; then "
  script += "kill -TERM -- \"-$__auth_job\" 2>/dev/null || true; "
  script += "wait \"$__auth_job\" 2>/dev/null || true; fi; "
  if (cleanupCommand) script += cleanupCommand + "; "
  script += "}; "
  script += "trap '__auth_cleanup' EXIT; "
  script += "trap '__auth_cleanup; exit 143' HUP INT TERM; "
  return script
}

// Creates the directory in shell variable `name` mode 0700, or accepts it if
// it is a real directory (not a symlink); exits 1 otherwise.
function privateDirScript(name) {
  var d = "\"$" + name + "\""
  return "if [ -e " + d + " ]; then [ -d " + d + " ] && [ ! -L " + d + " ] || exit 1; "
    + "else (umask 077 && mkdir -p -- " + d + ") || exit 1; fi; chmod 700 -- " + d + " || exit 1; "
}

// Reads at most `maxBytes` of `file` in `dir`, following no symlink at either.
// `missing` is the shell command that stands in for a file that is not there
// or cannot be read; without one, nothing is printed.
function privateFileReadCommand(dir, file, maxBytes, missing) {
  var script = "d=\"" + dir + "\"; f=\"$d/" + file + "\"; "
    + "if [ -d \"$d\" ] && [ ! -L \"$d\" ] && [ -f \"$f\" ] && [ ! -L \"$f\" ]; then "
    + "head -c " + maxBytes + " \"$f\" 2>/dev/null || "
    + (missing ? missing + "; else " + missing : "true") + "; fi"
  return ["bash", "-c", script]
}

// Writes stdin to `file` in `dir` through a private temp file and a rename,
// so a symlink is replaced, not followed, and the file is always 0600. A
// payload over `maxBytes` is refused rather than written truncated.
function privateFileWriteCommand(dir, file, tmpPrefix, maxBytes) {
  var script = "set -e; d=\"" + dir + "\"; "
    + privateDirScript("d")
    + "umask 077; tmp=$(mktemp -- \"$d/." + tmpPrefix + ".XXXXXXXX\"); "
    + "trap 'rm -f -- \"$tmp\"' EXIT HUP INT TERM; "
    + "head -c " + (maxBytes + 1) + " > \"$tmp\"; "
    + "[ \"$(wc -c < \"$tmp\")\" -le " + maxBytes + " ]; chmod 600 \"$tmp\"; "
    + "mv -fT -- \"$tmp\" \"$d/" + file + "\"; trap - EXIT HUP INT TERM"
  return ["bash", "-c", script]
}

function authFifoPrelude(channel) {
  var fifoName = authPasswordFifoName(channel)
  if (!fifoName) return ""

  // Refuse a symlinked directory so the FIFO cannot be redirected.
  var script = "test -n \"${XDG_RUNTIME_DIR:-}\" || exit 1; "
  script += "__auth_dir=\"$XDG_RUNTIME_DIR/" + RUNTIME_SUBDIR + "\"; "
  script += privateDirScript("__auth_dir")
  script += "__auth_fifo=\"$__auth_dir/" + fifoName + "\"; "
  script += "rm -f -- \"$__auth_fifo\"; "
  script += "mkfifo -m 600 -- \"$__auth_fifo\" || exit 1; "
  // QProcess kills only this wrapper, so bw runs in its own process group
  // that the cleanup trap can signal.
  script += supervisedProcessPrelude("rm -f -- \"$__auth_fifo\"")
  return script
}

// `prelude` runs first, outside the supervised job (appDataDirPrelude()).
function supervisedProcessCommand(command, prelude) {
  var script = (prelude || "") + supervisedProcessPrelude("")
  script += supervisedProcessRun(command)
  return ["bash", "-c", script]
}

function supervisedProcessRun(command) {
  // Clear the job id after a normal wait so the EXIT trap cannot signal a
  // reaped (and possibly reused) process group.
  var script = "set -m; (" + cappedScript(command, MAX_STDERR_BYTES) + ") & "
  script += "__auth_job=$!; wait \"$__auth_job\"; __auth_rc=$?; "
  script += "__auth_job=''; exit \"$__auth_rc\""
  return script
}

function supervisedAuthCommand(channel, command, prelude) {
  var script = (prelude || "") + authFifoPrelude(channel)
  // `set -m` gives bw its own process group; the interruptible `wait` lets the
  // signal traps run while bw blocks on the FIFO.
  script += supervisedProcessRun(command)
  return ["bash", "-c", script]
}

function unlockPrewarmCommand() {
  var command = "bw unlock --passwordfile \"$__auth_fifo\" --raw | head -c " + MAX_TOKEN_BYTES
  return supervisedAuthCommand("unlock", command)
}

// Every two-step method bw can act on, in bw's order. The CLI never offers
// Duo or WebAuthn, and bw cannot report which methods an account has, so a
// picker over these three is complete.
var TWO_FACTOR_METHODS = [
  { method: 0, label: "Authenticator app",
    hint: "The rotating 6-digit code from your authenticator." },
  { method: 3, label: "YubiKey OTP",
    hint: "Touch the key to type its one-time password." },
  { method: 1, label: "Email",
    hint: "Bitwarden sends a code to your login address when you choose this." }
]

function twoFactorMethods() {
  return TWO_FACTOR_METHODS.map(shallowCopy)
}

// --method is the only unquoted login argument, so only values from this
// table may reach it.
function isTwoFactorMethod(method) {
  return findBy(TWO_FACTOR_METHODS, "method", method) !== null
}

function twoFactorMethodLabel(method) {
  var entry = findBy(TWO_FACTOR_METHODS, "method", method)
  return entry ? entry.label : ""
}

// Remembered two-step methods, keyed by a hash of the account email. The map
// is written with `omarchy bar set <id> <key> <value>`, which has no stdin or
// file form for the value, so it would sit in argv (world-readable) with every
// email in it. Hashed, argv shows no address in plain text. The hash is
// unkeyed, so whoever can read argv or shell.json and guesses an address can
// confirm it and see its method. Maps written before 1.11.8 are keyed by the
// plain email: read by either key, rewritten hashed on the next write.
var MAX_REMEMBERED_ACCOUNTS = 10

// SHA-256 of a string as 64 hex digits. TotpModel.js has one over byte arrays;
// it cannot be imported here, as the tests evaluate this file on its own.
var SHA256_K = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
]

function sha256Hex(text) {
  var bytes = []
  var utf8 = unescape(encodeURIComponent(String(text)))
  for (var i = 0; i < utf8.length; i++) bytes.push(utf8.charCodeAt(i))
  var bitLength = bytes.length * 8
  bytes.push(0x80)
  while (bytes.length % 64 !== 56) bytes.push(0)
  for (var hi = 3; hi >= 0; hi--) bytes.push((Math.floor(bitLength / 4294967296) >>> (hi * 8)) & 0xff)
  for (var lo = 3; lo >= 0; lo--) bytes.push((bitLength >>> (lo * 8)) & 0xff)
  var h = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
  var w = new Array(64)
  function rotr(x, n) { return (x >>> n) | (x << (32 - n)) }
  for (var off = 0; off < bytes.length; off += 64) {
    for (var t = 0; t < 64; t++) {
      if (t < 16) {
        w[t] = (bytes[off + t * 4] << 24) | (bytes[off + t * 4 + 1] << 16)
          | (bytes[off + t * 4 + 2] << 8) | bytes[off + t * 4 + 3]
      } else {
        var s0 = rotr(w[t - 15], 7) ^ rotr(w[t - 15], 18) ^ (w[t - 15] >>> 3)
        var s1 = rotr(w[t - 2], 17) ^ rotr(w[t - 2], 19) ^ (w[t - 2] >>> 10)
        w[t] = (w[t - 16] + s0 + w[t - 7] + s1) | 0
      }
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], k = h[7]
    for (var r = 0; r < 64; r++) {
      var t1 = (k + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + SHA256_K[r] + w[r]) | 0
      var t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) | 0
      k = g; g = f; f = e; e = (d + t1) | 0
      d = c; c = b; b = a; a = (t1 + t2) | 0
    }
    h[0] = (h[0] + a) | 0; h[1] = (h[1] + b) | 0; h[2] = (h[2] + c) | 0; h[3] = (h[3] + d) | 0
    h[4] = (h[4] + e) | 0; h[5] = (h[5] + f) | 0; h[6] = (h[6] + g) | 0; h[7] = (h[7] + k) | 0
  }
  return h.map(function(x) { return ("00000000" + (x >>> 0).toString(16)).slice(-8) }).join("")
}

// Bitwarden compares login emails case-insensitively.
function twoFactorPlainKey(email) {
  return String(email || "").trim().toLowerCase()
}

function twoFactorAccountKey(email) {
  var plain = twoFactorPlainKey(email)
  return plain ? sha256Hex(plain) : ""
}

// An email cannot be 64 hex digits (it has an @), so this tells the two kinds
// of key apart.
function isTwoFactorHashKey(key) {
  return /^[0-9a-f]{64}$/.test(String(key))
}

// The key a stored entry is kept under from now on: hashed keys as they are,
// plain emails (an older map) hashed.
function twoFactorStoredKey(key) {
  return isTwoFactorHashKey(key) ? String(key) : twoFactorAccountKey(key)
}

function twoFactorStoreHasPlainKeys(store) {
  if (!store || typeof store !== "object") return false
  for (var k in store) if (!isTwoFactorHashKey(k)) return true
  return false
}

// A stored value as a method, or -1. shell.json is unvalidated and the method
// goes into argv, so it is checked against the table on read.
function twoFactorMethodOf(raw) {
  // Number() alone reads null, "" and false as 0 (Authenticator).
  var m = (typeof raw === "number" || (typeof raw === "string" && String(raw).trim() !== ""))
    ? Math.floor(Number(raw))
    : NaN
  return isFinite(m) && isTwoFactorMethod(m) ? m : -1
}

// Anything but a valid entry is "not remembered" (-1).
function rememberedTwoFactorMethodFor(store, email) {
  var key = twoFactorAccountKey(email)
  if (!key || !store || typeof store !== "object") return -1
  var found = twoFactorMethodOf(store[key])
  return found >= 0 ? found : twoFactorMethodOf(store[twoFactorPlainKey(email)])
}

// Rebuilt, not mutated, so unknown or invalid entries are dropped and plain
// email keys become hashed; capped at MAX_REMEMBERED_ACCOUNTS. Hashed keys go
// first: when both forms exist for one account the hashed one is the newer
// answer, and a plain key (first in JSON order) must not shadow it.
function twoFactorKeptEntries(store, key, room) {
  var next = {}
  var kept = 0
  if (store && typeof store === "object") {
    for (var pass = 0; pass < 2; pass++) {
      for (var k in store) {
        if (isTwoFactorHashKey(k) !== (pass === 0)) continue
        var other = twoFactorStoredKey(k)
        if (!other || other === key || next[other] !== undefined) continue
        var existing = twoFactorMethodOf(store[k])
        if (existing < 0) continue
        if (kept >= room) continue
        next[other] = existing
        kept++
      }
    }
  }
  return next
}

// The map with plain email keys hashed and nothing added, or null when it has
// none (nothing to write).
function migrateTwoFactorStore(store) {
  if (!twoFactorStoreHasPlainKeys(store)) return null
  return twoFactorKeptEntries(store, "", MAX_REMEMBERED_ACCOUNTS)
}

function rememberTwoFactorMethodIn(store, email, method) {
  var key = twoFactorAccountKey(email)
  if (!key || !isTwoFactorMethod(method)) return null
  var next = twoFactorKeptEntries(store, key, MAX_REMEMBERED_ACCOUNTS - 1)
  next[key] = method
  return next
}

function forgetTwoFactorMethodIn(store, email) {
  var key = twoFactorAccountKey(email)
  if (!key || !store || typeof store !== "object") return null
  return twoFactorKeptEntries(store, key, MAX_REMEMBERED_ACCOUNTS)
}

// `bw config server <url> && `, or "" for the default server.
function serverConfigPrefix(serverUrl) {
  var url = String(serverUrl || "").trim()
  // The URL stays in argv (here and in the terminal login): `bw config server`
  // takes it only as an argument. A server URL is not a secret.
  return url ? "bw config server " + shellQuote(url) + " >/dev/null 2>&1 && " : ""
}

function emailLoginPrewarmCommand(email, hasCode, serverUrl, method) {
  var command = serverConfigPrefix(serverUrl)
  // The email stays in argv: `bw login` takes it only as an argument.
  command += "bw login " + shellQuote(email) + " --passwordfile \"$__auth_fifo\""
  if (isTwoFactorMethod(method)) command += " --method " + String(method)
  if (hasCode) command += " " + TWOFACTOR_CODE_FLAG
  command += " --raw | head -c " + MAX_TOKEN_BYTES
  return supervisedAuthCommand("login", command, appDataDirPrelude())
}

// Bounds the one interactive login so one that never prompts cannot hold the
// master password until the panel closes.
var DEVICE_VERIFICATION_TIMEOUT_S = 60

// The only login with bw's prompts enabled. New-device verification reads its
// code from an inquirer prompt and no flag, so the code is piped to stdin
// (from the env, so it reaches no argv). A pipe still ends: an unexpected
// second prompt fails with ERR_USE_AFTER_CLOSE instead of hanging, and
// `timeout` covers a bw that never prompts.
function deviceVerificationLoginCommand(email, serverUrl, method) {
  var command = serverConfigPrefix(serverUrl)
  command += "printf '%s\\n' \"$" + DEVICE_CODE_ENV + "\" | "
  // The code is for this pipe only, not `bw`'s environment. The email stays in
  // argv here too: `bw login` takes it only as an argument.
  command += "env -u " + DEVICE_CODE_ENV + " timeout " + DEVICE_VERIFICATION_TIMEOUT_S + "s bw login " + shellQuote(email)
    + " --passwordfile \"$__auth_fifo\""
  if (isTwoFactorMethod(method)) command += " --method " + String(method)
  command += " --raw | head -c " + MAX_TOKEN_BYTES
  return supervisedAuthCommand("login", command, appDataDirPrelude())
}

// stderr then stdout, lower-cased, for matching bw's messages.
function combinedOutput(stdoutText, stderrText) {
  return (String(stderrText || "") + "\n" + String(stdoutText || "")).toLowerCase()
}

// inquirer's error for input that is not coming: bw hit an unexpected prompt.
function loginPromptRanOutOfInput(stdoutText, stderrText) {
  return /err_use_after_close|readline was closed/.test(combinedOutput(stdoutText, stderrText))
}

// Interactive bw echoes its prompt and keystrokes on stderr. Strip escapes,
// prompt lines and any line containing the code, leaving bw's own message.
function sanitizeInteractiveStderr(raw, secret) {
  var text = String(raw || "")
    .replace(/\x1b\[[0-9;?]*[A-Za-z]/g, "")
    .replace(/\x1b[@-Z\\-_]/g, "")
    .replace(/\r/g, "\n")
  var code = String(secret || "").trim()
  var parts = text.split("\n")
  var kept = []
  for (var i = 0; i < parts.length; i++) {
    var line = parts[i].trim()
    if (!line) continue
    if (line.charAt(0) === "?") continue
    if (code && line.indexOf(code) !== -1) continue
    kept.push(line)
  }
  // One line of context at most (a node crash prints a stack trace).
  return kept.join(" ").slice(0, 300)
}

// The shape of a login attempt for the journal, never its content: stdout is
// counted, stderr is sanitized.
function loginDiagnostic(stdoutText, stderrText, exitCode, branch) {
  return "exit=" + String(exitCode)
    + " stdout=" + String(stdoutText || "").length + "b"
    + " branch=" + String(branch || "?")
    + " stderr=" + JSON.stringify(sanitizeInteractiveStderr(stderrText, "").slice(0, 200))
}

function loginCodeIsRequiredChallenge(stdoutText, stderrText) {
  return /(?:^|[\r\n])\s*code\s+is\s+required[.!]?\s*(?=$|[\r\n])/.test(combinedOutput(stdoutText, stderrText))
}

function loginNeedsSecondFactor(stdoutText, stderrText) {
  return /(?:two[ _-]?(?:step|factor)|2fa|verification[ _-]?code)/.test(combinedOutput(stdoutText, stderrText))
    || loginCodeIsRequiredChallenge(stdoutText, stderrText)
}

// New-device verification, which --code cannot answer. Its first reply is the
// same "Code is required." as a two-step challenge; only a retry that sent a
// code and still gets it tells them apart (a rejected code says "invalid").
function loginNeedsDeviceVerification(stdoutText, stderrText, codeWasSent) {
  if (!codeWasSent) return false
  return loginCodeIsRequiredChallenge(stdoutText, stderrText)
}

// bw rejected the placeholder for the two-step code: bw-login-code.js did not
// run (a standalone bw ignores NODE_OPTIONS), so the code was never sent.
function loginCodeChannelMissing(stdoutText, stderrText) {
  return combinedOutput(stdoutText, stderrText).indexOf("unknown option '" + TWOFACTOR_CODE_FLAG + "'") !== -1
}

// bw's reply when several providers are usable and none was chosen: a menu it
// cannot show. The panel asks the user for --method instead of guessing.
function loginNeedsMethodChoice(stdoutText, stderrText) {
  return /no\s+provider\s+selected/.test(combinedOutput(stdoutText, stderrText))
}

// Every two-step method on the account is one the CLI cannot do (passkey,
// Duo): only an API key login works.
function loginHasNoUsableProvider(stdoutText, stderrText) {
  return /no\s+providers\s+available\s+for\s+this\s+client/.test(combinedOutput(stdoutText, stderrText))
}

// Writes BW_PASSWORD into the FIFO (exit 3 if it is empty or missing). The
// script names the variable, never its value; `timeout` stops a dead reader
// from blocking the writer forever.
function authPasswordWriteCommand(channel) {
  var fifoName = authPasswordFifoName(channel)
  if (!fifoName) return []

  var script = "test -n \"${XDG_RUNTIME_DIR:-}\" || exit 1; "
  // A password the helper no longer holds arrives as an unset variable. Fail
  // here: bw takes an empty one for no password at all and exits 0.
  script += "test -n \"${" + PASSWORD_ENV + ":-}\" || exit 3; "
  script += "__auth_dir=\"$XDG_RUNTIME_DIR/" + RUNTIME_SUBDIR + "\"; "
  script += "__auth_fifo=\"$__auth_dir/" + fifoName + "\"; "
  // Started alongside the reader, so on the first login after boot the dir
  // and FIFO may not exist yet: wait for both.
  script += "for __auth_wait in {1..200}; do "
  script += "if [ -d \"$__auth_dir\" ] && [ ! -L \"$__auth_dir\" ] && [ -p \"$__auth_fifo\" ] && [ ! -L \"$__auth_fifo\" ]; then "
  script += "exec timeout 10s bash -c 'printf \"%s\" \"$" + PASSWORD_ENV + "\" > \"$1\"' _ \"$__auth_fifo\"; "
  script += "fi; sleep 0.01; done; exit 1"
  return ["bash", "-c", script]
}

// The custom server receives the master password. Returns "" if the URL is
// usable (empty means the default server), else why it was refused: only
// http(s), and plain http only to loopback (e.g. a local Vaultwarden or tunnel).
var SERVER_SCHEME_RE = /^([a-zA-Z][a-zA-Z0-9+.-]*):\/\//
var LOOPBACK_HOST_RE = /^(?:localhost|127(?:\.\d{1,3}){3}|\[::1\]|::1)$/i
var BITWARDEN_US_SERVER = "https://vault.bitwarden.com"
var BITWARDEN_EU_SERVER = "https://vault.bitwarden.eu"

// Both regions are explicit because bw remembers its last server. Unknown
// input falls back to US, never to a stale custom URL.
function loginServerUrlFor(region, customUrl) {
  var choice = String(region || "").toLowerCase()
  if (choice === "eu") return BITWARDEN_EU_SERVER
  if (choice === "custom") return String(customUrl || "").trim()
  return BITWARDEN_US_SERVER
}

function validateServerUrl(raw) {
  var url = String(raw || "").trim()
  if (!url) return ""

  // bw's URL parser treats `\` as `/` in http(s) authorities; the parser below
  // does not, so `http://evil\@localhost` could pass as loopback.
  if (url.indexOf("\\") !== -1) return "Server URL must not contain backslashes"

  var m = url.match(SERVER_SCHEME_RE)
  if (!m) return "Server URL must start with https:// (or http:// for localhost)"

  var scheme = m[1].toLowerCase()
  if (scheme !== "http" && scheme !== "https") {
    return "Server URL must be http or https, not " + scheme + ":"
  }

  // Host is everything up to the first /, ? or #, minus any userinfo.
  var rest = url.slice(m[0].length)
  var host = rest.split(/[\/?#]/)[0]
  var at = host.lastIndexOf("@")
  if (at !== -1) host = host.slice(at + 1)
  host = host.replace(/:\d*$/, "")
  if (!host) return "Server URL is missing a host name"

  if (scheme === "http" && !LOOPBACK_HOST_RE.test(host)) {
    return "Refusing to send your master password over plain http to " + host
      + ". Use https:// (http is allowed only for localhost)."
  }

  return ""
}

// `login --apikey` authenticates but does not unlock, so the master password
// is still needed for the second step. Both come from the environment.
function apiKeyLoginCommand(serverUrl) {
  var script = serverConfigPrefix(serverUrl)
  script += "bw login --apikey >/dev/null 2>&1 && "
  script += "bw unlock --passwordenv " + PASSWORD_ENV + " --raw | head -c " + MAX_TOKEN_BYTES
  return supervisedProcessCommand(script, appDataDirPrelude())
}

// -------------------------------------------------------------------------
// Terminal login handoff
// -------------------------------------------------------------------------
//
// `bw login` in a terminal handles what the panel cannot (SSO, Duo, hardware
// keys). The terminal writes its session key to a file under XDG_RUNTIME_DIR,
// which the panel reads once and deletes. `--raw` keeps prompts on stderr.

// No /tmp fallback if XDG_RUNTIME_DIR is unset: fail closed rather than write
// a session key somewhere world-writable.
var HANDOFF_BASENAME = "session-handoff"

// `mode` is "login" or "unlock"; the panel already knows which, so no slow
// `bw status` probe first. `slot` is the account's (a detached terminal gets
// none of the vault's environment).
function terminalLoginCommand(mode, serverUrl, slot) {
  var verb = (mode === "unlock") ? "unlock" : "login"
  var configureServer = verb === "login" ? serverConfigPrefix(serverUrl) : ""
  // The terminal may be started by the session manager with the user
  // manager's environment, not this launcher's: the script itself drops a
  // NODE_COMPILE_CACHE before any `bw`. No cache here, setting on or off.
  var inner = "set -u; " + BW_COMPILE_CACHE_UNSET + BW_UNCACHED_FUNCTION + accountAppDataExport(slot) + appDataDirPrelude()
    + "d=\"${XDG_RUNTIME_DIR:?no XDG_RUNTIME_DIR -- refusing to write a session key}/"
    + RUNTIME_SUBDIR + "\"; f=\"$d/" + HANDOFF_BASENAME + "\"; "
    // umask before mkdir so the dir is created 0700; a failed chmod means the
    // dir is not ours.
    + "umask 077; " + privateDirScript("d")
    // Remove a stale entry before opening the output path, so a pre-created
    // symlink is unlinked rather than followed by shell redirection.
    + "rm -f -- \"$f\" || exit 1; "
    // Argv, as `bw config server` needs (see serverConfigPrefix()).
    + configureServer
    + "if bw " + verb + " --raw > \"$f\" && [ -s \"$f\" ]; then "
    // Bring the panel back itself rather than making the user find it again.
    // Only the method name crosses this boundary; the key never does.
    + "omarchy-shell io.github.elevate08.qs-bitwarden-cli open >/dev/null 2>&1 || true; "
    + "echo; echo 'Done. Returning to the Bitwarden panel...'; sleep 1; "
    + "else rm -f \"$f\"; echo; echo 'Not completed -- nothing was handed to the panel.'; "
    + "read -p 'Press enter to close...'; fi"
  var script = "omarchy launch terminal -e bash -c " + shellQuote(inner)
    + " || alacritty -e bash -c " + shellQuote(inner)
  return ["bash", "-c", script]
}

// How long after launching a terminal login its handoff is still accepted.
var HANDOFF_WINDOW_MS = 10 * 60 * 1000

// How long a login awaiting a second factor survives the panel closing, so an
// emailed code can be read. Shorter than the handoff window: it holds the
// master password, not a session key.
var SECOND_FACTOR_WINDOW_MS = 5 * 60 * 1000

// Wall-clock, like the auto-lock, so time spent suspended counts. A clock
// stepped backwards closes the window rather than reopening it.
function windowOpen(startedAt, now, windowMs) {
  var began = Number(startedAt)
  if (!isFinite(began) || began <= 0) return false
  var elapsed = Number(now) - began
  if (!isFinite(elapsed) || elapsed < 0) return false
  return elapsed <= windowMs
}

function secondFactorWindowOpen(startedAt, now) {
  return windowOpen(startedAt, now, SECOND_FACTOR_WINDOW_MS)
}

function handoffWindowOpen(startedAt, now) {
  return windowOpen(startedAt, now, HANDOFF_WINDOW_MS)
}

// Reads and deletes the handoff file. The key is only read while `expecting`
// (shortly after we launched a terminal login), so no other process can hand
// the panel a session key at a time of its choosing; the file is deleted
// either way. A missing runtime dir means nothing was handed over.
function sessionHandoffReadCommand(expecting) {
  var script = "d=\"${XDG_RUNTIME_DIR:-}\"; [ -n \"$d\" ] || exit 0; "
    + "d=\"$d/" + RUNTIME_SUBDIR + "\"; "
    + "[ -d \"$d\" ] && [ ! -L \"$d\" ] || exit 0; "
    + "f=\"$d/" + HANDOFF_BASENAME + "\"; "
    + "[ -s \"$f\" ] && [ -f \"$f\" ] && [ ! -L \"$f\" ] || exit 0; "
  if (expecting) {
    script += "head -c " + MAX_HANDOFF_BYTES + " \"$f\"; "
  }
  script += "rm -f \"$f\""
  return ["bash", "-c", script]
}

// -------------------------------------------------------------------------
// Locking on screen lock and on suspend
// -------------------------------------------------------------------------
//
// Screen lock and suspend both lock the vault, like `omarchy-system-lock`
// does for 1Password.

// Screen lock is polled: Omarchy's lock screen (ext-session-lock) never tells
// logind, so only the shell's lock plugin knows, via IPC. Only "true" means
// locked; a missing plugin must never read as locked.
function screenLockStateCommand() {
  return ["bash", "-c", "omarchy-shell lock isLocked 2>/dev/null | head -c 16"]
}

function screenIsLocked(raw) {
  return String(raw || "").trim() === "true"
}

// Polled (~50 ms per call) only while a reading could matter, and only when
// no bar tells of lock changes as they happen; with one, a slow check that
// it still does (Service.qml, screenLockBar).
var SCREEN_LOCK_POLL_MS = 3000
var SCREEN_LOCK_CHECK_MS = 30000

function screenLockPollMs(events) {
  return events === true ? SCREEN_LOCK_CHECK_MS : SCREEN_LOCK_POLL_MS
}

// Suspend is an event: logind's PrepareForSleep(true), for every path into
// sleep. A delay inhibitor, held until the panel says the vault is locked,
// gives it time to drop the key before memory is frozen. Inhibitors release
// only on exit, so each loop iteration takes a fresh one. The monitor is
// killed by pid once sed matches; waiting for a broken pipe would hold the
// inhibitor until the next signal, which is the resume.
var SLEEP_SIGNAL_TOKEN = "sleep"
var WAKE_SIGNAL_TOKEN = "wake"
// What the panel writes to the monitor's stdin once `bw lock` (and the
// keyring clear) has finished.
var SLEEP_ACK_TOKEN = "ack"
// The inhibitor is held until the ack or this many seconds, whichever comes
// first: `bw lock` is a 1-3 s cold start, and logind's InhibitDelayMaxSec
// (5 s by default) ends the wait anyway.
var SLEEP_ACK_TIMEOUT_S = 4

function sleepSignalToken() { return SLEEP_SIGNAL_TOKEN }
function wakeSignalToken() { return WAKE_SIGNAL_TOKEN }
function sleepAckLine() { return SLEEP_ACK_TOKEN + "\n" }

function sleepMonitorCommand() {
  var monitor = "gdbus monitor --system --dest org.freedesktop.login1"
    + " --object-path /org/freedesktop/login1 2>/dev/null"

  // -u so the match leaves sed the moment it is read, rather than sitting in a
  // block buffer until after the machine has already suspended.
  var match = "sed -une '/PrepareForSleep (true,/{s/.*/x/p;q}'"

  // stdin is the ack pipe (fd 4 below). Acks left from an earlier cycle are
  // drained before the token goes out, so only this cycle's ack can end the
  // wait; the panel acks only after reading the token.
  var inner = "exec 3< <(" + monitor + "); g=$!; "
    + "m=\"$(" + match + " <&3)\"; "
    + "kill \"$g\" 2>/dev/null; exec 3<&-; "
    // gdbus ended without a sleep: not a resume, so no wake token.
    + "[ -n \"$m\" ] || exit 1; "
    + "while read -r -t 0.05 _; do :; done; "
    + "echo " + shellQuote(SLEEP_SIGNAL_TOKEN) + "; "
    + "read -r -t " + SLEEP_ACK_TIMEOUT_S + " _; exit 0"

  // Never exits on its own; failures wait before retrying so it cannot spin.
  // Quickshell kills only its direct child on reload, so a watcher on stdin
  // kills this process group (setsid makes $$ its id) when the owner dies.
  // The panel must keep stdinEnabled true. The watcher also relays the
  // panel's ack into an anonymous pipe (opened read-write, so it never
  // blocks and never reaches EOF) that each inhibited wait reads as stdin;
  // systemd-inhibit passes stdin through but closes other descriptors.
  var script = "exec 4<> <(:); "
    + "(while IFS= read -r l; do [ \"$l\" = " + shellQuote(SLEEP_ACK_TOKEN) + " ] && printf '%s\\n' "
    + shellQuote(SLEEP_ACK_TOKEN) + " >&4; done; kill -KILL -- -$$) <&0 & "
    + "while :; do "
    + "command -v gdbus >/dev/null 2>&1 || { sleep 300; continue; }; "
    + "if systemd-inhibit --what=sleep --mode=delay"
    + " --who=" + shellQuote("Bitwarden")
    + " --why=" + shellQuote("Locking the vault before sleep")
    + " bash -c " + shellQuote(inner) + " <&4; then "
    // Resume. Reported once the inhibitor is gone, since nothing waits on it.
    + "echo " + shellQuote(WAKE_SIGNAL_TOKEN) + "; "
    + "else sleep 5; fi; "
    + "done"
  return ["setsid", "bash", "-c", script]
}

function activeWindowCommand() {
  var script = "hyprctl activewindow -j 2>/dev/null | grep -q '\"class\": \"[^\"]' "
    + "&& (hyprctl activewindow -j 2>/dev/null | head -c 65536) "
    + "|| (hyprctl clients -j 2>/dev/null | head -c 1048576)"
  return ["sh", "-c", script]
}

// -------------------------------------------------------------------------
// Opening an item's URI
// -------------------------------------------------------------------------
//
// Item URIs are untrusted (shared collections are editable by others) and
// xdg-open launches any scheme, so only http(s) is opened. `host:8080` is a
// port, not a scheme.
var HTTP_URL_RE = /^https?:\/\//i
var URL_SCHEME_RE = /^([a-zA-Z][a-zA-Z0-9+.-]*):(?!\d)/

// Returns { ok: true, url } for something safe to open, or { ok: false,
// scheme } naming what was refused.
function normalizeOpenableUrl(raw) {
  var target = String(raw || "").trim()
  if (!target) return { ok: false, scheme: "" }
  // Browsers treat `\` as `/` in http(s) authorities; refuse the ambiguity.
  if (target.indexOf("\\") !== -1) return { ok: false, scheme: "", reason: "ambiguous" }
  // One argv element, shown in a notification: no controls, spaces or DEL.
  if (/[\u0000-\u0020\u007f]/.test(target)) return { ok: false, scheme: "", reason: "ambiguous" }

  if (HTTP_URL_RE.test(target)) return { ok: true, url: target }

  var scheme = target.match(URL_SCHEME_RE)
  if (scheme) return { ok: false, scheme: scheme[1].toLowerCase() }

  // No scheme: a bare host, optionally with a port and path.
  return { ok: true, url: "https://" + target }
}

function logoutCommand() {
  return ["bw", "logout"]
}

// -------------------------------------------------------------------------
// Clipboard
// -------------------------------------------------------------------------
//
// The copied value reaches wl-copy on stdin, from this env var, never in argv
// (/proc/<pid>/cmdline is world-readable). `env -u` drops the variable before
// wl-copy starts, and `exec` leaves no shell behind holding it in its
// environment while the copy is served.
//
// The timed clear is the copy's own lifetime, not a timer in the shell:
// wl-copy stays in the foreground under `timeout`, and when it ends the
// compositor drops the selection. That survives a shell restart (one follows
// every bar edit) and never touches a later copy: wl-copy exits as soon as
// anything else takes the clipboard. --sensitive marks the copy for clipboard
// history to skip (x-kde-passwordManagerHint).
var CLIPBOARD_ENV = "QSBW_CLIP"
var CLIPBOARD_SENSITIVE_TYPE = "x-kde-passwordManagerHint"

function clipboardEnvVar() { return CLIPBOARD_ENV }

function clipboardCopyCommand(clearSec) {
  var sec = Math.floor(Number(clearSec))
  var copy = isFinite(sec) && sec > 0
    ? "timeout " + sec + "s wl-copy --foreground --sensitive"
    : "wl-copy --sensitive"
  return ["bash", "-c", "exec env -u " + CLIPBOARD_ENV + " " + copy
    + " < <(printf '%s' \"$" + CLIPBOARD_ENV + "\")"]
}

// A non-secret (the auto-type keybinding line) for the user to paste
// elsewhere: no --sensitive mark, so clipboard history keeps it and a lock
// leaves it alone, and no timed clear. Same env-var route as a secret.
function clipboardCopyPlainCommand() {
  return ["bash", "-c", "exec env -u " + CLIPBOARD_ENV + " wl-copy"
    + " < <(printf '%s' \"$" + CLIPBOARD_ENV + "\")"]
}

// -------------------------------------------------------------------------
// Auto-type
// -------------------------------------------------------------------------
//
// Off unless `autoTypeEnabled`. Ctrl+C or a row's button in the panel copies
// a login's password and arms it, after any re-prompt; the `autoType` IPC
// then types its username, Tab and password into the focused window, once,
// within AUTO_TYPE_ARM_MS. With the vault helper the helper types it
// (`autoType` request, vault/src/main.rs) and the shell never sees the
// password; without it the shell writes the text to wtype's stdin. Never in
// argv or an environment.

var AUTO_TYPE_ARM_MS = 30000
// Typing a long login takes seconds; a helper that has not answered by then
// predates the request (it refuses it with no reply) or is stuck.
var AUTO_TYPE_ANSWER_MS = 15000

function autoTypeArmMs() { return AUTO_TYPE_ARM_MS }
function autoTypeAnswerMs() { return AUTO_TYPE_ANSWER_MS }

// The same wtype run as the helper's (WTYPE_ARGS): a pause so the shortcut is
// let go first, a short delay between keys, the text on stdin, and a UTF-8
// locale (under C wtype stops at the first non-ASCII character and still
// exits 0). `exec` from bash so a missing wtype is exit 127, not a start
// failure Process would not report.
function autoTypeCommand() {
  return ["bash", "-c", "LC_ALL=C.UTF-8 exec wtype -s 250 -d 12 -"]
}

// What is typed, as the helper builds it (auto_type_text()): username, Tab,
// password, or the password alone. wtype presses Return for a newline and Tab
// for a tab, and xkb maps backspace, delete and escape to their keys, so a
// value with any control character is refused.
function autoTypeText(username, password) {
  var user = String(username || "")
  var pass = String(password || "")
  if (!pass) return { ok: false, reason: "empty", text: "" }
  if (/[\u0000-\u001f\u007f-\u009f]/.test(user + pass)) return { ok: false, reason: "unsafe", text: "" }
  return { ok: true, reason: "", text: user ? user + "\t" + pass : pass }
}

function autoTypeFailureMessage(reason) {
  switch (String(reason || "")) {
    case "missing": return "Auto-type needs wtype, which is not installed"
    case "unsafe": return "Not auto-typed: the username or password holds a line break, tab or other control character"
    case "empty": return "Not auto-typed: this login has no password"
    case "busy": return "Not auto-typed: another auto-type is still typing"
    case "not-held": return "Not auto-typed: the vault helper does not hold this item yet; sync and arm it again"
    case "gone": return "Not auto-typed: the armed item is no longer in the vault"
    case "unread": return "Not auto-typed: could not read this password"
    case "timeout": return "Auto-type timed out: the vault helper, wtype or bw did not finish in time"
    case "stopped": return "Auto-type was stopped by the vault locking"
    default: return "Auto-type failed (wtype could not type into the focused window)"
  }
}

// The panel is usually closed when auto-type runs, so a failure is a desktop
// notification too. The text is one of the messages above: no item data.
function autoTypeFailedNoticeCommand(message) {
  return ["notify-send", "-a", "Bitwarden", "Auto-type", String(message || "")]
}

// -------------------------------------------------------------------------
// Auto-type keybinding
// -------------------------------------------------------------------------
//
// The `autoType` IPC does nothing until a key runs it. Omarchy 4 configures
// Hyprland in Lua: ~/.config/hypr/hyprland.lua requires `hypr.bindings`, the
// user's ~/.config/hypr/bindings.lua, and Hyprland reloads on save (Omarchy's
// bootstrap drops the cached module, so a reload reads the file again). The
// settings screen appends one o.bind() line there, after a comment line saying
// the plugin added it, and removes only that exact pair.
//
// `hyprctl binds -j` reports an o.bind() as dispatcher "__lua" with an opaque
// closure number, so the command cannot be read back from it. The binding is
// found in bindings.lua by its command, and in hyprctl by its description, or
// by an `exec` dispatcher whose argument is the command (a hyprland.conf
// bind). Conflicts are checked against hyprctl, which also lists Omarchy's
// defaults and every other file's binds; bindings.lua alone without it.
//
// The chord is the only text the user types. It is held to
// [A-Za-z0-9_+ ], so it can sit inside a Lua string as is, and the line still
// reaches the script as an argument, never spliced into it.

var AUTO_TYPE_IPC_COMMAND = "omarchy-shell io.github.elevate08.qs-bitwarden-cli autoType"
var AUTO_TYPE_BIND_DESCRIPTION = "Bitwarden auto-type"
var AUTO_TYPE_BIND_COMMENT = "-- Added by the qs-bitwarden-cli plugin (Settings > Quick Access & auto-type > Auto-type logins)."
// What the comment said before the settings were split into pages: such a
// pair is still the plugin's to remove.
var AUTO_TYPE_BIND_OLD_COMMENT = "-- Added by the qs-bitwarden-cli plugin (Settings > General > Auto-type logins)."
var AUTO_TYPE_BINDINGS_REL = ".config/hypr/bindings.lua"
var AUTO_TYPE_HYPRLAND_REL = ".config/hypr/hyprland.lua"
// Free on a stock Omarchy 4, which gives SUPER + SHIFT + A to its ChatGPT web
// app. The first goes with the README's SUPER + CTRL + SLASH for the panel.
var AUTO_TYPE_CHORD_SUGGESTIONS = ["SUPER + CTRL + BACKSLASH", "SUPER + ALT + A", "SUPER + ALT + BACKSLASH"]
// The `quickAccess` IPC is bound the same way, by the same engine: each
// feature is a spec of what its line says.
var QUICK_ACCESS_IPC_COMMAND = "omarchy-shell io.github.elevate08.qs-bitwarden-cli quickAccess"
var QUICK_ACCESS_BIND_DESCRIPTION = "Bitwarden quick access"
var QUICK_ACCESS_BIND_COMMENT = "-- Added by the qs-bitwarden-cli plugin (Settings > Quick Access & auto-type > Quick Access)."
var QUICK_ACCESS_BIND_OLD_COMMENT = "-- Added by the qs-bitwarden-cli plugin (Settings > General > Quick Access)."
// Free on a stock Omarchy 4, which scales the monitor down with
// SUPER + ALT + SLASH and gives SUPER + SHIFT + P to Google Photos.
var QUICK_ACCESS_CHORD_SUGGESTIONS = ["CTRL + SHIFT + SPACE", "CTRL + ALT + SPACE", "SUPER + ALT + P"]
var AUTO_TYPE_KEYBIND = {
  ipc: "autoType", command: AUTO_TYPE_IPC_COMMAND, description: AUTO_TYPE_BIND_DESCRIPTION,
  comment: AUTO_TYPE_BIND_COMMENT, oldComment: AUTO_TYPE_BIND_OLD_COMMENT, suggestions: AUTO_TYPE_CHORD_SUGGESTIONS, label: "auto-type",
  registered: "Arm a login, then press it in the window to type into.",
  unbound: "No keybinding yet: register one under Settings > Quick Access & auto-type."
}
var QUICK_ACCESS_KEYBIND = {
  ipc: "quickAccess", command: QUICK_ACCESS_IPC_COMMAND, description: QUICK_ACCESS_BIND_DESCRIPTION,
  comment: QUICK_ACCESS_BIND_COMMENT, oldComment: QUICK_ACCESS_BIND_OLD_COMMENT, suggestions: QUICK_ACCESS_CHORD_SUGGESTIONS, label: "Quick Access",
  registered: "Press it anywhere to open Quick Access.",
  unbound: "No keybinding yet: register one under Settings > Quick Access & auto-type."
}
// Hyprland's modmask bits.
var CHORD_MODIFIER_BITS = { SUPER: 64, SHIFT: 1, CTRL: 4, ALT: 8 }
var CHORD_MODIFIER_ORDER = ["SUPER", "SHIFT", "CTRL", "ALT"]
var CHORD_MAX_LENGTH = 64
// What the inspection reads of bindings.lua and of `hyprctl binds -j`.
var AUTO_TYPE_BINDINGS_READ_BYTES = 262144
var HYPR_BINDS_READ_BYTES = 4194304

function autoTypeBindingsDisplayPath() {
  return "~/" + AUTO_TYPE_BINDINGS_REL
}

function autoTypeChordSuggestions() { return AUTO_TYPE_CHORD_SUGGESTIONS.slice() }

// The chord grammar o.bind() takes: modifiers from SUPER, SHIFT, CTRL and ALT
// joined by " + ", then one key name. Case and spacing are forgiven and
// normalized; anything else is refused with the reason. One of SUPER, CTRL or
// ALT is required, so plain typing (Shift included) can never set it off.
function autoTypeChord(raw) { return keybindChord(AUTO_TYPE_KEYBIND, raw) }

function keybindChord(spec, raw) {
  var example = spec.suggestions[0]
  var text = (raw === undefined || raw === null) ? "" : String(raw)
  function fail(message) { return { ok: false, chord: "", modmask: 0, key: "", message: message } }
  if (text.trim() === "") return fail("Type a key combination, such as " + example + ".")
  if (text.length > CHORD_MAX_LENGTH) return fail("That is too long for a key combination.")
  if (!/^[A-Za-z0-9_+ ]+$/.test(text)) {
    return fail("Use only letters, digits, _ and +, as in " + example + ".")
  }
  var parts = text.split("+")
  for (var i = 0; i < parts.length; i++) {
    parts[i] = parts[i].trim()
    if (parts[i] === "") return fail("Put one key name between each +.")
    if (/\s/.test(parts[i])) return fail("Join the modifiers and the key with +, as in " + example + ".")
  }
  if (parts.length < 2) return fail("Hold SUPER, CTRL or ALT with the key, as in " + example + ".")
  var key = parts.pop()
  var mods = []
  var modmask = 0
  for (var m = 0; m < parts.length; m++) {
    var name = parts[m].toUpperCase()
    if (name === "CONTROL") name = "CTRL"
    if (!CHORD_MODIFIER_BITS.hasOwnProperty(name)) {
      return fail("\"" + parts[m] + "\" is not a modifier; use SUPER, SHIFT, CTRL or ALT.")
    }
    if (modmask & CHORD_MODIFIER_BITS[name]) return fail(name + " is in there twice.")
    modmask |= CHORD_MODIFIER_BITS[name]
    mods.push(name)
  }
  var upperKey = key.toUpperCase()
  if (CHORD_MODIFIER_BITS.hasOwnProperty(upperKey) || upperKey === "CONTROL") {
    return fail("End with the key to press, after the modifiers.")
  }
  if (!(modmask & (CHORD_MODIFIER_BITS.SUPER | CHORD_MODIFIER_BITS.CTRL | CHORD_MODIFIER_BITS.ALT))) {
    return fail("Hold SUPER, CTRL or ALT with the key, so ordinary typing never sets it off.")
  }
  // Hyprland looks key names up case-insensitively; XF86 names keep their
  // usual spelling.
  var normalKey = /^XF86/i.test(key) ? "XF86" + key.slice(4) : upperKey
  return { ok: true, chord: mods.concat([normalKey]).join(" + "), modmask: modmask, key: normalKey, message: "" }
}

// "SUPER + SHIFT + A" from a `hyprctl binds -j` entry; "" for a keycode,
// mouse or other bind with no key name.
function chordFromHyprBind(bind) {
  if (!bind || typeof bind.key !== "string" || bind.key === "") return ""
  var mask = Number(bind.modmask) || 0
  var names = []
  for (var i = 0; i < CHORD_MODIFIER_ORDER.length; i++) {
    if (mask & CHORD_MODIFIER_BITS[CHORD_MODIFIER_ORDER[i]]) names.push(CHORD_MODIFIER_ORDER[i])
  }
  return names.concat([bind.key]).join(" + ")
}

// Whether a hyprctl bind is pressed with this parsed chord (autoTypeChord()).
// Only the top-level submap, and never a mouse bind.
function hyprBindHasChord(bind, parsed) {
  if (!bind || !parsed || !parsed.ok) return false
  if (bind.mouse === true || (bind.submap && bind.submap !== "")) return false
  return (Number(bind.modmask) || 0) === parsed.modmask
    && String(bind.key || "").toUpperCase() === parsed.key.toUpperCase()
}

// `hyprctl binds -j` as a list of { modmask, key, description, dispatcher,
// arg, submap, mouse }, or null when it is not a JSON array.
function parseHyprBinds(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw).trim()
  if (text === "") return null
  var data
  try { data = JSON.parse(text) } catch (e) { return null }
  if (!Array.isArray(data)) return null
  var out = []
  for (var i = 0; i < data.length; i++) {
    var b = data[i]
    if (!b || typeof b !== "object") continue
    out.push({
      modmask: Math.floor(Number(b.modmask)) || 0,
      key: typeof b.key === "string" ? b.key : "",
      description: typeof b.description === "string" ? b.description : "",
      dispatcher: typeof b.dispatcher === "string" ? b.dispatcher : "",
      arg: typeof b.arg === "string" ? b.arg : "",
      submap: typeof b.submap === "string" ? b.submap : "",
      mouse: b.mouse === true
    })
  }
  return out
}

function keybindIpcPattern(spec, space) {
  return "io\\.github\\.elevate08\\.qs-bitwarden-cli" + space + "+" + spec.ipc
}

function isKeybindCommand(spec, text) {
  return new RegExp(keybindIpcPattern(spec, "\\s") + "(?![A-Za-z0-9_])").test(String(text || ""))
}

function isAutoTypeCommand(text) { return isKeybindCommand(AUTO_TYPE_KEYBIND, text) }
function isQuickAccessCommand(text) { return isKeybindCommand(QUICK_ACCESS_KEYBIND, text) }

// A hyprctl bind that runs the spec's IPC: an `exec` of the command, or
// (o.bind() shows only "__lua") the description this plugin writes.
function hyprBindRunsKeybind(spec, bind) {
  if (!bind) return false
  if (/^exec/.test(bind.dispatcher) && isKeybindCommand(spec, bind.arg)) return true
  return bind.description === spec.description
}

function hyprBindRunsAutoType(bind) { return hyprBindRunsKeybind(AUTO_TYPE_KEYBIND, bind) }

// The line the plugin appends for `chord`, or "" if the chord is not valid.
function keybindLine(spec, chord) {
  var parsed = keybindChord(spec, chord)
  if (!parsed.ok) return ""
  return "o.bind(\"" + parsed.chord + "\", \"" + spec.description + "\", \"" + spec.command + "\")"
}

function autoTypeBindLine(chord) { return keybindLine(AUTO_TYPE_KEYBIND, chord) }
function quickAccessBindLine(chord) { return keybindLine(QUICK_ACCESS_KEYBIND, chord) }

// What bindings.lua holds: every o.bind() with a plain string chord and
// command, and the line(s) that run the spec's IPC (`hit` the first, `count`
// how many). Comment lines are skipped. `removable` is the comment-and-line
// pair this plugin appends, found exactly once and unchanged.
function parseKeybindLines(spec, text) {
  var lines = String(text === undefined || text === null ? "" : text).split("\n")
  var binds = []
  var hit = null
  var count = 0
  var pairs = 0
  var pairChord = ""
  var bindRe = /^\s*o\.bind\(\s*"([^"\\]*)"\s*,\s*(?:nil|"((?:[^"\\]|\\.)*)")\s*,\s*"((?:[^"\\]|\\.)*)"/
  var chordRe = /^\s*(?:o|hl)\.bind\(\s*"([^"\\]*)"/
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/\r$/, "")
    if (/^\s*--/.test(line)) continue
    var m = line.match(bindRe)
    if (m) binds.push({ chord: m[1], description: m[2] === undefined ? "" : m[2], command: m[3], line: i + 1 })
    if (!isKeybindCommand(spec, line)) continue
    count++
    var c = line.match(chordRe)
    var parsed = keybindChord(spec, c ? c[1] : "")
    var above = i > 0 ? lines[i - 1].replace(/\r$/, "") : ""
    var ours = i > 0 && (above === spec.comment || above === spec.oldComment)
      && parsed.ok && line === keybindLine(spec, parsed.chord)
    if (ours) { pairs++; pairChord = parsed.chord }
    if (!hit) {
      hit = {
        chord: parsed.ok ? parsed.chord : (c ? c[1] : ""),
        description: m ? (m[2] === undefined ? "" : m[2]) : "",
        line: i + 1,
        ours: ours
      }
    }
  }
  return {
    binds: binds,
    hit: hit,
    count: count,
    removable: pairs === 1,
    removableChord: pairs === 1 ? pairChord : ""
  }
}

function parseBindingsLua(text) {
  var found = parseKeybindLines(AUTO_TYPE_KEYBIND, text)
  return { binds: found.binds, autoType: found.hit, autoTypeCount: found.count,
    removable: found.removable, removableChord: found.removableChord }
}

// Reads the live binds (compacted to one line by jq, a required tool), whether
// hyprland.lua loads bindings.lua, and the file itself, last, after a `---`
// line. Read-only.
function autoTypeKeybindInspectCommand() {
  var filter = "if type == \"array\" then [.[] | {modmask, key, description, dispatcher, arg, submap, mouse}] else empty end"
  var script = "test -n \"${HOME:-}\" || { echo home=0; exit 0; }; echo home=1; "
    + "__f=\"$HOME/" + AUTO_TYPE_BINDINGS_REL + "\"; __main=\"$HOME/" + AUTO_TYPE_HYPRLAND_REL + "\"; "
    + "if command -v hyprctl >/dev/null 2>&1 "
    + "&& __b=$(hyprctl binds -j 2>/dev/null | head -c " + HYPR_BINDS_READ_BYTES + " | jq -c " + shellQuote(filter) + " 2>/dev/null) "
    + "&& [ -n \"$__b\" ]; then printf 'binds=%s\\n' \"$__b\"; else echo binds=; fi; "
    + "if " + hyprlandLoadsBindingsShell() + "; then echo requires=1; else echo requires=0; fi; "
    + "if [ ! -e \"$__f\" ] && [ ! -L \"$__f\" ]; then echo file=absent; "
    + "elif [ ! -f \"$__f\" ] || [ ! -r \"$__f\" ]; then echo file=unusable; "
    + "else echo file=present; echo ---; head -c " + AUTO_TYPE_BINDINGS_READ_BYTES + " -- \"$__f\"; fi"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Whether ~/.config/hypr/hyprland.lua requires hypr.bindings outside a
// comment, as Omarchy 4's template does: the only case where a missing
// bindings.lua is created.
function hyprlandLoadsBindingsShell() {
  return "grep -Eq " + shellQuote("^[[:space:]]*require[[:space:]]*\\(?[[:space:]]*[\"']hypr\\.bindings[\"']")
    + " -- \"$__main\" 2>/dev/null"
}

function parseAutoTypeKeybindInspection(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw)
  var cut = text.indexOf("\n---\n")
  var header = cut >= 0 ? text.slice(0, cut) : text
  var found = probeFields(header)
  if (found["home"] === undefined) return null
  var file = String(found["file"] || "")
  return {
    home: found["home"] === "1",
    binds: parseHyprBinds(found["binds"]),
    requires: found["requires"] === "1",
    file: file === "present" || file === "absent" || file === "unusable" ? file : "unusable",
    // bindings.lua's own text, read per spec by keybindState().
    source: cut >= 0 ? text.slice(cut + 5) : ""
  }
}

function autoTypeKeybindState(inspection) { return keybindState(AUTO_TYPE_KEYBIND, inspection) }
function quickAccessKeybindState(inspection) { return keybindState(QUICK_ACCESS_KEYBIND, inspection) }

function keybindState(spec, inspection) {
  var where = autoTypeBindingsDisplayPath()
  if (!inspection) {
    return { checked: false, bound: false, chord: "", live: false, removable: false, removableChord: "",
      hyprctl: false, binds: [], fileBinds: [], canRegister: false,
      status: "Checking the keybinding...", detail: "", blocked: "", setupNote: "" }
  }
  var binds = inspection.binds || []
  var parsed = parseKeybindLines(spec, inspection.source)
  var state = {
    checked: true, bound: false, chord: "", live: false, removable: false, removableChord: "",
    hyprctl: inspection.binds !== null && inspection.binds !== undefined,
    binds: binds, fileBinds: parsed.binds, canRegister: false,
    status: "No keybinding yet", detail: "", blocked: "",
    // The setup screen's line under wtype.
    setupNote: spec.unbound
  }

  var hit = parsed.hit
  var live = null
  for (var i = 0; i < binds.length; i++) {
    if (hyprBindRunsKeybind(spec, binds[i])) { live = binds[i]; break }
  }

  if (hit) {
    var hitChord = keybindChord(spec, hit.chord)
    state.bound = true
    state.chord = hit.chord
    state.removable = parsed.removable
    state.removableChord = parsed.removableChord
    // An o.bind() of the command with its own description, or ours.
    for (var j = 0; j < binds.length; j++) {
      if (hyprBindHasChord(binds[j], hitChord)
          && (hyprBindRunsKeybind(spec, binds[j]) || binds[j].description === hit.description)) {
        state.live = true
        break
      }
    }
    state.detail = (parsed.removable && parsed.count === 1
      ? "Added by this plugin on line " + hit.line + " of " + where + "."
      : "Set on line " + hit.line + " of " + where + "; change or remove it there.")
      + (parsed.count > 1 ? " " + parsed.count + " lines there run " + spec.label + "." : "")
    if (state.hyprctl && !state.live) {
      state.detail += " Hyprland has not loaded it yet: save the file again or run hyprctl reload."
    }
  } else if (live) {
    state.bound = true
    state.live = true
    state.chord = chordFromHyprBind(live)
    state.detail = "Set outside " + where + "; change or remove it where you added it."
  }
  if (state.bound) {
    state.status = state.chord ? "Bound to " + state.chord : "Bound to a key"
    state.setupNote = "Keybinding: " + (state.chord || "set") + "."
    return state
  }

  if (!inspection.home) {
    state.blocked = "No HOME is set, so there is no " + where + " to add it to."
  } else if (inspection.file === "present") {
    state.canRegister = true
  } else if (inspection.file === "absent" && inspection.requires) {
    state.canRegister = true
    state.detail = where + " does not exist yet; registering creates it, and your hyprland.lua already loads it."
  } else if (inspection.file === "absent") {
    state.blocked = "Your ~/" + AUTO_TYPE_HYPRLAND_REL + " does not load " + where
      + ", so the plugin will not create it. Copy the line and add it where your bindings live."
  } else {
    state.blocked = where + " is not a regular file this plugin can read, so it is left alone. "
      + "Copy the line and add it yourself."
  }
  return state
}

// The chord field's verdict: the normalized chord, or why it cannot be used,
// a key already taken included (named by its description, and by its command
// when bindings.lua has it).
function autoTypeChordCheck(text, state) { return keybindChordCheck(AUTO_TYPE_KEYBIND, text, state) }
function quickAccessChordCheck(text, state) { return keybindChordCheck(QUICK_ACCESS_KEYBIND, text, state) }

function keybindChordCheck(spec, text, state) {
  var parsed = keybindChord(spec, text)
  if (!parsed.ok) return { ok: false, chord: "", line: "", message: parsed.message, note: "" }
  var out = { ok: true, chord: parsed.chord, line: keybindLine(spec, parsed.chord), message: "", note: "" }
  var fileBinds = (state && state.fileBinds) || []
  var fileHolder = null
  for (var f = 0; f < fileBinds.length; f++) {
    var fc = keybindChord(spec, fileBinds[f].chord)
    if (fc.ok && fc.modmask === parsed.modmask && fc.key.toUpperCase() === parsed.key.toUpperCase()) {
      fileHolder = fileBinds[f]
    }
  }
  var holder = null
  if (state && state.hyprctl) {
    var binds = state.binds || []
    for (var i = 0; i < binds.length; i++) {
      if (hyprBindHasChord(binds[i], parsed)) { holder = binds[i]; break }
    }
    // A line in bindings.lua that Hyprland does not have (an unbind after it,
    // or not loaded yet) is not a conflict.
    if (!holder) return out
  } else {
    if (state && state.checked) {
      out.note = "hyprctl is not available, so only " + autoTypeBindingsDisplayPath() + " was checked for this key."
    }
    if (!fileHolder) return out
  }
  var label = holder && holder.description ? holder.description
    : (fileHolder && fileHolder.description ? fileHolder.description : "")
  var command = holder && /^exec/.test(holder.dispatcher) && holder.arg ? holder.arg
    : (fileHolder ? fileHolder.command : "")
  if ((holder && hyprBindRunsKeybind(spec, holder)) || isKeybindCommand(spec, command)) {
    out.ok = false
    out.message = parsed.chord + " already runs " + spec.label + "."
    return out
  }
  out.ok = false
  out.message = parsed.chord + " is already bound"
    + (label ? " to \"" + label + "\"" : "")
    + (command ? " (" + command + ")" : (label ? "" : " to another command"))
    + ". Pick another key, or unbind that one in " + autoTypeBindingsDisplayPath() + " first."
  return out
}

// The chord the field starts with: the first suggestion nothing holds.
function autoTypeChordSuggestion(state) { return keybindChordSuggestion(AUTO_TYPE_KEYBIND, state) }
function quickAccessChordSuggestion(state) { return keybindChordSuggestion(QUICK_ACCESS_KEYBIND, state) }
function quickAccessChordSuggestions() { return QUICK_ACCESS_CHORD_SUGGESTIONS.slice() }

function keybindChordSuggestion(spec, state) {
  for (var i = 0; i < spec.suggestions.length; i++) {
    if (keybindChordCheck(spec, spec.suggestions[i], state).ok) return spec.suggestions[i]
  }
  return spec.suggestions[0]
}

// Exit codes of the register and remove scripts.
var KEYBIND_EXIT_NO_HOME = 3
var KEYBIND_EXIT_FILE = 4
var KEYBIND_EXIT_BOUND = 5
var KEYBIND_EXIT_NOT_LOADED = 6
var KEYBIND_EXIT_WRITE = 7
var KEYBIND_EXIT_NOT_OURS = 8

// After a change: reload Hyprland's config (not the monitors) and report its
// first config errors, if any.
function keybindApplyShell() {
  return "if command -v hyprctl >/dev/null 2>&1; then "
    + "if hyprctl reload config-only >/dev/null 2>&1; then echo reloaded; "
    + "__err=$(hyprctl configerrors -j 2>/dev/null | jq -r '.[]? | strings | select(length > 0)' 2>/dev/null "
    + "| head -n 3 | tr -d '\\000-\\010\\013-\\037' | tr '\\n' ' ' | head -c 400); "
    + "[ -z \"$__err\" ] || printf 'errors=%s\\n' \"$__err\"; "
    + "else echo reload-failed; fi; "
    + "else echo no-hyprctl; fi"
}

// Appends the comment and the bind line ($2, $1) to bindings.lua, once:
// refused if a line there already runs the IPC, or if the file is anything
// but a regular file (a symlink to one is followed, as an editor would). A
// missing file is created only when hyprland.lua loads it. A blank line
// separates it from what is there; a last line with no newline gets one.
function autoTypeKeybindRegisterCommand(chord) { return keybindRegisterCommand(AUTO_TYPE_KEYBIND, chord) }
function quickAccessKeybindRegisterCommand(chord) { return keybindRegisterCommand(QUICK_ACCESS_KEYBIND, chord) }

function keybindRegisterCommand(spec, chord) {
  var line = keybindLine(spec, chord)
  if (!line) return []
  var script = "test -n \"${HOME:-}\" || exit " + KEYBIND_EXIT_NO_HOME + "; "
    + "__f=\"$HOME/" + AUTO_TYPE_BINDINGS_REL + "\"; __main=\"$HOME/" + AUTO_TYPE_HYPRLAND_REL + "\"; "
    + "if [ -e \"$__f\" ] || [ -L \"$__f\" ]; then "
    + "[ -f \"$__f\" ] && [ -r \"$__f\" ] && [ -w \"$__f\" ] || exit " + KEYBIND_EXIT_FILE + "; "
    + "if grep -v '^[[:space:]]*--' -- \"$__f\" | grep -Eq "
    + shellQuote(keybindIpcPattern(spec, "[[:space:]]") + "([^A-Za-z0-9_]|$)")
    + "; then exit " + KEYBIND_EXIT_BOUND + "; fi; "
    + "else " + hyprlandLoadsBindingsShell() + " || exit " + KEYBIND_EXIT_NOT_LOADED + "; fi; "
    + "__sep=''; if [ -s \"$__f\" ]; then __sep='\\n'; "
    + "[ -z \"$(tail -c 1 -- \"$__f\")\" ] || __sep='\\n\\n'; fi; "
    + "printf '%b%s\\n%s\\n' \"$__sep\" \"$2\" \"$1\" >> \"$__f\" || exit " + KEYBIND_EXIT_WRITE + "; "
    + "echo appended; "
    + keybindApplyShell()
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES), "qsbw-keybind", line, spec.comment]
}

// Prints the file without the comment-and-line pair a plugin action wrote
// (QSBW_NOTE, or the older wording QSBW_OLD_NOTE when set, above QSBW_LINE)
// and the blank line before it; exits 1, printing nothing of use, unless
// that pair is there exactly once.
var REMOVE_PAIR_AWK = "{ a[NR] = $0 } END { n = 0; old = ENVIRON[\"QSBW_OLD_NOTE\"]; "
  + "for (i = 1; i < NR; i++) if ((a[i] == ENVIRON[\"QSBW_NOTE\"] || (old != \"\" && a[i] == old)) "
  + "&& a[i + 1] == ENVIRON[\"QSBW_LINE\"]) { n++; at = i }; "
  + "if (n != 1) exit 1; blank = (at > 1 && a[at - 1] == \"\") ? at - 1 : 0; "
  + "for (i = 1; i <= NR; i++) if (i != at && i != at + 1 && i != blank) print a[i] }"

// Removes the comment-and-line pair autoTypeKeybindRegisterCommand() wrote
// for `chord`, and the blank line it put before them, only when that exact
// pair is there exactly once (its comment in this or the older wording);
// anything else is left for the user. The file is rewritten through a
// temporary file beside it (the symlink's target, if it is one) and renamed
// over it, keeping its mode.
function autoTypeKeybindRemoveCommand(chord) { return keybindRemoveCommand(AUTO_TYPE_KEYBIND, chord) }
function quickAccessKeybindRemoveCommand(chord) { return keybindRemoveCommand(QUICK_ACCESS_KEYBIND, chord) }

function keybindRemoveCommand(spec, chord) {
  var line = keybindLine(spec, chord)
  if (!line) return []
  var script = "test -n \"${HOME:-}\" || exit " + KEYBIND_EXIT_NO_HOME + "; "
    + "__f=\"$HOME/" + AUTO_TYPE_BINDINGS_REL + "\"; "
    + "[ -f \"$__f\" ] && [ -r \"$__f\" ] && [ -w \"$__f\" ] || exit " + KEYBIND_EXIT_FILE + "; "
    + "__real=$(readlink -f -- \"$__f\") && [ -n \"$__real\" ] || exit " + KEYBIND_EXIT_FILE + "; "
    + "__tmp=$(mktemp -- \"$(dirname -- \"$__real\")/.bindings.lua.XXXXXX\") || exit " + KEYBIND_EXIT_WRITE + "; "
    + "QSBW_LINE=\"$1\" QSBW_NOTE=\"$2\" QSBW_OLD_NOTE=\"$3\" awk " + shellQuote(REMOVE_PAIR_AWK) + " \"$__real\" > \"$__tmp\"; __awk=$?; "
    + "if [ \"$__awk\" -eq 1 ]; then rm -f -- \"$__tmp\"; exit " + KEYBIND_EXIT_NOT_OURS + "; fi; "
    + "if [ \"$__awk\" -ne 0 ]; then rm -f -- \"$__tmp\"; exit " + KEYBIND_EXIT_WRITE + "; fi; "
    + "chmod --reference=\"$__real\" -- \"$__tmp\" 2>/dev/null; "
    + "mv -f -- \"$__tmp\" \"$__real\" || { rm -f -- \"$__tmp\"; exit " + KEYBIND_EXIT_WRITE + "; }; "
    + "echo removed; "
    + keybindApplyShell()
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES), "qsbw-keybind", line, spec.comment, spec.oldComment]
}

// { ok, message } for the row, from either script.
function parseAutoTypeKeybindResult(exitCode, stdout, chord) {
  return parseKeybindResult(AUTO_TYPE_KEYBIND, exitCode, stdout, chord)
}
function parseQuickAccessKeybindResult(exitCode, stdout, chord) {
  return parseKeybindResult(QUICK_ACCESS_KEYBIND, exitCode, stdout, chord)
}

function parseKeybindResult(spec, exitCode, stdout, chord) {
  var where = autoTypeBindingsDisplayPath()
  var failures = {}
  failures[KEYBIND_EXIT_NO_HOME] = { code: "NO_HOME", message: "No HOME is set, so there is no " + where + "." }
  failures[KEYBIND_EXIT_FILE] = { code: "FILE",
    message: where + " is not a regular file this plugin can read and write, so it was left alone." }
  failures[KEYBIND_EXIT_BOUND] = { code: "BOUND",
    message: where + " already has a line that runs " + spec.label + ", so nothing was added." }
  failures[KEYBIND_EXIT_NOT_LOADED] = { code: "NOT_LOADED",
    message: where + " does not exist and your hyprland.lua does not load it, so it was not created. "
      + "Copy the line and add it where your bindings live." }
  failures[KEYBIND_EXIT_WRITE] = { code: "WRITE", message: "Could not write " + where + "." }
  failures[KEYBIND_EXIT_NOT_OURS] = { code: "NOT_OURS",
    message: "The line this plugin added is no longer there exactly as written, so nothing was removed. "
      + "Edit " + where + " yourself." }
  var shown = String(chord || "")
  return parseExitCodeResult(exitCode, stdout, function(out) {
    var lines = out.split("\n")
    var action = lines[0]
    if (action !== "appended" && action !== "removed") return null
    var applied = lines.indexOf("reloaded") > 0
    var errors = ""
    for (var i = 1; i < lines.length; i++) {
      if (lines[i].indexOf("errors=") === 0) errors = lines[i].slice(7).trim()
    }
    var message = action === "appended"
      ? (applied
        ? "Registered " + shown + ". " + spec.registered
        : "Added " + shown + " to " + where + ". Hyprland uses it once it reloads its config (hyprctl reload).")
      : (applied
        ? "Removed the keybinding this plugin added."
        : "Removed the keybinding this plugin added. Hyprland drops it once it reloads its config (hyprctl reload).")
    if (errors) message += " Hyprland reports a config error: " + errors
    return { ok: true, code: action === "appended" ? "APPENDED" : "REMOVED", message: message, warning: errors !== "" }
  }, failures, "Could not update " + where + ".")
}

// Clears the clipboard only while it holds a copy marked sensitive (ours, or
// another password manager's), so a lock or account switch never wipes what
// the user copied themselves since.
function clipboardClearSensitiveCommand() {
  return ["bash", "-c", "if wl-paste --list-types 2>/dev/null | grep -qx "
    + shellQuote(CLIPBOARD_SENSITIVE_TYPE) + "; then wl-copy --clear; fi; exit 0"]
}

// `bw list items` returns decrypted ciphers, SSH private keys included. A jq
// filter keeps only supported types: 1-4 whole (edit and detail need
// rawObject; an sshKey subtree on one fails the read), type 5 as public
// metadata only, others dropped.
var JQ_ITEM_HELPERS = [
  "def string_or_empty: if type == \"string\" then . else \"\" end;",
  "def string_or_null: if type == \"string\" then . else null end;",
  "def bool_or_false: if type == \"boolean\" then . else false end;",
  "def reprompt_or_zero: if . == 0 or . == 1 then . else 0 end;",
  "def item_type: try (.type | tonumber) catch null;",
  "def ordinary_type: item_type as $t | ($t == 1 or $t == 2 or $t == 3 or $t == 4);",
  "def ssh_type: item_type == 5;"
]

var SANITIZED_ITEMS_FILTER = JQ_ITEM_HELPERS.concat([
  "if type != \"array\" then",
  "  error(\"expected one item array\")",
  "elif any(.[] | objects | select(ordinary_type); has(\"sshKey\")) then",
  "  error(\"ordinary item carries an SSH key subtree\")",
  "else",
  "  {",
  "    sshCapability: (if any(.[] | objects; ssh_type) then \"confirmed\" else \"unconfirmed\" end),",
  "    items: [.[] | objects | select(ordinary_type)],",
  "    sshKeys: [.[] | objects | select(ssh_type) | {",
  "      id: (.id | string_or_empty),",
  "      name: (.name | string_or_empty),",
  "      type: 5,",
  "      organizationId: (.organizationId | string_or_null),",
  "      folderId: (.folderId | string_or_null),",
  "      favorite: (.favorite | bool_or_false),",
  "      reprompt: (.reprompt | reprompt_or_zero),",
  "      publicKey: ((try (.sshKey.publicKey // .publicKey) catch null) | string_or_empty),",
  "      fingerprint: ((try (.sshKey.fingerprint // .sshKey.keyFingerprint // .fingerprint // .keyFingerprint) catch null) | string_or_empty)",
  "    }]",
  "  }",
  "end"
]).join("\n")

// The agent branch's projection: eligible private keys framed by the load
// nonce. Re-prompt items and empty keys are dropped here (the companion also
// refuses them) so fewer copies travel. The shape must match the companion's
// `deny_unknown_fields` decoder exactly. The key travels as base64 under its
// own field name: a PEM's newlines would be JSON escapes, which the companion
// could only unescape through copies it cannot wipe, and the new name makes
// a companion or panel from before this change fail the load, not misread it.
var AGENT_KEYS_FILTER = JQ_ITEM_HELPERS.concat([
  "if type != \"array\" then",
  "  error(\"expected one item array\")",
  "else",
  "  {",
  "    loadId: ($ENV.QSBW_LOAD_ID // \"\"),",
  "    items: [.[] | objects | select(ssh_type)",
  "      | select((.reprompt | reprompt_or_zero) == 0)",
  "      | {",
  "        itemId: (.id | string_or_empty),",
  "        name: (.name | string_or_empty),",
  "        privateKeyB64: ((try (.sshKey.privateKey // .privateKey) catch null) | string_or_empty | @base64),",
  "        publicKey: ((try (.sshKey.publicKey // .publicKey) catch null) | string_or_empty),",
  "        fingerprint: ((try (.sshKey.fingerprint // .sshKey.keyFingerprint // .fingerprint // .keyFingerprint) catch null) | string_or_empty),",
  "        requiresReprompt: false",
  "      }",
  "      | select(.privateKeyB64 != \"\")]",
  "  }",
  "end"
]).join("\n")

// jq accepts non-JSON extensions and rewrites bad UTF-8, so input is first
// validated as strict JSON by node (which bw already requires). Nothing is
// written unless the whole input parses.
function strictJsonStdinScript(rejectExpr, writeStmt) {
  return [
    "const maxBytes = Number(process.argv[1]);",
    "const chunks = [];",
    "let byteLength = 0;",
    "process.stdin.on(\"data\", function (chunk) {",
    "  byteLength += chunk.length;",
    "  chunks.push(chunk);",
    "});",
    "process.stdin.on(\"end\", function () {",
    "  if (byteLength > maxBytes) process.exit(1);",
    "  const raw = Buffer.concat(chunks, byteLength);",
    "  try {",
    "    const decoder = new (require(\"util\").TextDecoder)(\"utf-8\", { fatal: true });",
    "    const parsed = JSON.parse(decoder.decode(raw));",
    "    if (" + rejectExpr + ") process.exit(1);",
    "  } catch (error) {",
    "    process.exit(1);",
    "  }",
    "  " + writeStmt,
    "});"
  ].join("\n")
}

var STRICT_JSON_PASSTHROUGH = strictJsonStdinScript(
  "!Array.isArray(parsed)",
  "process.stdout.write(raw);"
)

// The same validator for the single object `bw create/edit item` prints,
// wrapped in [] so the array-based sanitizing filter applies unchanged. Node
// must parse the untrusted bytes first, so this is not left to `jq -s`.
var STRICT_JSON_ONE_OBJECT = strictJsonStdinScript(
  "parsed === null || typeof parsed !== \"object\" || Array.isArray(parsed)",
  "process.stdout.write(\"[\"); process.stdout.write(raw); process.stdout.write(\"]\");"
)

// Printed when the save succeeded but sanitizing its output failed; the panel
// then reloads the list instead of reporting a failure.
var SAVED_UNSANITIZED_MARKER = "__QSBW_SAVED_UNSANITIZED__"

var SANITIZED_LIST_ERROR = "Could not safely read vault items."
var SANITIZED_LIST_SSH_FIX_HINT = " Bitwarden CLI before " + SSH_MALFORMED_ITEM_FIX_VERSION
  + " can fail on malformed SSH key items. Upgrading to " + SSH_MALFORMED_ITEM_FIX_VERSION
  + " or newer may fix this."

// The optional `tee` branch feeding the SSH agent's FIFO. It must never break
// the item list it sits inside:
//  1. It never blocks: O_RDWR on a FIFO does not wait for a reader.
//  2. It writes only to the fd opened with O_NOFOLLOW and fstat-checked, so
//     the path cannot be swapped under it.
//  3. It always drains stdin (the trailing `cat`), so `tee` never sees EPIPE.
// Its status is invisible to pipefail by design; the agent validates each
// load by nonce and schema.
function agentBranchScript() {
  var fifoWriter = [
    "const fs = require(\"fs\");",
    "let fd = null;",
    "try {",
    "  const flags = fs.constants.O_RDWR | fs.constants.O_NOFOLLOW;",
    "  const opened = fs.openSync(process.argv[1], flags);",
    "  const stat = fs.fstatSync(opened);",
    "  if ((stat.mode & fs.constants.S_IFMT) === fs.constants.S_IFIFO) fd = opened;",
    "  else fs.closeSync(opened);",
    "} catch (error) {}",
    "process.stdin.on(\"data\", function (chunk) {",
    "  if (fd === null) return;",
    "  try {",
    "    let offset = 0;",
    "    while (offset < chunk.length) offset += fs.writeSync(fd, chunk, offset);",
    "  } catch (error) { try { fs.closeSync(fd); } catch (ignored) {}; fd = null; }",
    "});",
    "process.stdin.on(\"end\", function () { if (fd !== null) fs.closeSync(fd); });"
  ].join("\n")
  var inner = "__qsbw_fifo=\"$XDG_RUNTIME_DIR/" + RUNTIME_SUBDIR + "/ssh-keys.fifo\"; "
    // A cheap pre-check (the fstat is the real one) that skips the whole
    // decrypt-and-filter pass when the agent is gone.
    + "if [ -p \"$__qsbw_fifo\" ]; then "
    // The nonce is read from the environment, not argv, where ps could see it.
    + "timeout 10 jq -c "
    + shellQuote(AGENT_KEYS_FILTER) + " 2>/dev/null | timeout 10 " + NODE_UNCACHED + " -e "
    + shellQuote(fifoWriter) + " \"$__qsbw_fifo\" 2>/dev/null || true; "
    + "fi; "
    + "cat >/dev/null 2>&1 || true"
  return "tee >(" + inner + ") | "
}

function sanitizedListCommand(opts) {
  // Caps allow one byte over the limit so overflow is detectable. All
  // diagnostics are suppressed (bw and jq may quote decrypted data); QML sees
  // only SANITIZED_LIST_ERROR. vaultListFailureMessage() adds the SSH hint.
  var agentBranch = Boolean(opts && opts.agentBranch)
  var maxPlusOne = MAX_ITEMS_BYTES + 1
  var script = "export LC_ALL=C BW_NOINTERACTION=true; set -o pipefail; "
  script += "__qsbw_items=$({ bw list items | head -c " + maxPlusOne
    + " | " + NODE_UNCACHED + " -e " + shellQuote(STRICT_JSON_PASSTHROUGH) + " " + MAX_ITEMS_BYTES
    // After the validator, so the agent only sees a strict JSON array.
    + " | " + (agentBranch ? agentBranchScript() : "")
    + "jq -c " + shellQuote(SANITIZED_ITEMS_FILTER)
    + " | head -c " + maxPlusOne + "; } 2>/dev/null)\n"
  script += "__rc=$?\n"
  script += "if [ \"$__rc\" -ne 0 ] || [ \"${#__qsbw_items}\" -gt " + MAX_ITEMS_BYTES + " ]; then\n"
  script += "  printf '%s\\n' " + shellQuote(SANITIZED_LIST_ERROR) + " >&2\n"
  script += "  exit 1\n"
  script += "fi\n"
  script += "printf '%s' \"$__qsbw_items\""
  // Only the fan-out form has extra processes a lock must reap.
  return agentBranch ? supervisedProcessCommand(script) : ["bash", "-c", script]
}

function listOrganizationsCommand() {
  return buildCappedCommand(["list", "organizations"], MAX_ORGS_BYTES)
}

function listFoldersCommand() {
  return buildCappedCommand(["list", "folders"], MAX_FOLDERS_BYTES)
}

// Org-owned items go in collections (at least one is required), not folders.
function listOrgCollectionsCommand(organizationId) {
  return buildCappedCommand(["list", "org-collections", "--organizationid", String(organizationId)], MAX_COLLECTIONS_BYTES)
}

function parseJsonArray(raw) {
  try {
    var parsed = JSON.parse(raw)
    return Array.isArray(parsed) ? parsed : []
  } catch (e) {
    return []
  }
}

// The parsed object (arrays included), or null for anything else.
function parseJsonObject(raw) {
  try {
    var parsed = JSON.parse(raw)
    return parsed && typeof parsed === "object" ? parsed : null
  } catch (e) {
    return null
  }
}

function compareNames(a, b) {
  return a.name.localeCompare(b.name, undefined, { sensitivity: "base" })
}

// Favorites first, then by name.
function compareItems(a, b) {
  if (a.favorite !== b.favorite) return a.favorite ? -1 : 1
  return compareNames(a, b)
}

// Sorts the list in place by `compare` (compareItems by default): a stable
// bottom-up merge sort, about n compares on a sorted list. Qt's own sort takes
// about n*n/4 on a sorted list with one early row at its end (what a created
// SSH key, a create, a rename or one breached login leaves), which froze the
// shell for a minute at 20,000 items.
function sortItems(list, compare) {
  var cmp = compare || compareItems, n = list.length, a = list.slice(), b = new Array(n), t, k
  for (var w = 1; w < n; w *= 2) {
    for (var lo = 0; lo < n; lo += 2 * w) {
      var mid = Math.min(lo + w, n), hi = Math.min(lo + 2 * w, n), i = lo, j = mid
      if (mid === hi || cmp(a[mid - 1], a[mid]) <= 0) {
        for (k = lo; k < hi; k++) b[k] = a[k]
        continue
      }
      for (k = lo; k < hi; k++) b[k] = j < hi && (i >= mid || cmp(a[j], a[i]) < 0) ? a[j++] : a[i++]
    }
    t = a; a = b; b = t
  }
  for (k = 0; k < n; k++) list[k] = a[k]
  return list
}

function nameById(entries, id) {
  if (!id || !Array.isArray(entries)) return ""
  for (var i = 0; i < entries.length; i++) {
    if (entries[i].id === id) return entries[i].name
  }
  return ""
}

function parseCollections(raw) {
  var arr = parseJsonArray(raw)
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var c = arr[i]
    if (!c || typeof c !== "object" || !c.id) continue
    out.push({
      id: String(c.id),
      name: String(c.name || "Collection"),
      organizationId: c.organizationId ? String(c.organizationId) : ""
    })
  }
  out.sort(compareNames)
  return out
}

var FOLDER_ENV = "QSBW_FOLDER"

function folderEnvVar() {
  return FOLDER_ENV
}

function folderPayload(name) {
  return JSON.stringify({ name: String(name || "").trim() })
}

// `bw encode` is plain base64 but costs a full CLI startup (~2.7 s per save);
// coreutils gives identical output (asserted by a test) in milliseconds.
var ENCODE_CMD = "base64 -w0"

function createFolderCommand() {
  var script = "printf '%s' \"$" + FOLDER_ENV + "\" | " + ENCODE_CMD + " | bw create folder | head -c " + MAX_MISC_BYTES
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function getItemCommand(id, typeCode) {
  if (Number(typeCode) === 5) return []
  return buildCappedCommand(["get", "item", "--", String(id)], MAX_DETAIL_BYTES, MAX_STDERR_BYTES)
}

function getPasswordCommand(id, typeCode) {
  if (Number(typeCode) === 5) return []
  return buildCappedCommand(["get", "password", "--raw", "--", String(id)], MAX_TOKEN_BYTES, MAX_STDERR_BYTES)
}

function getTotpCommand(id, typeCode) {
  if (Number(typeCode) === 5) return []
  return buildCappedCommand(["get", "totp", "--raw", "--", String(id)], MAX_TOKEN_BYTES)
}

// A `bw sync` whose server takes the connection and never answers never ends
// (bw 2026.2.0), and one whose response is cut off exits 0 having printed
// nothing. So the run is bounded by `timeout` (--foreground keeps bw in the
// run's process group, where a stop still reaches it) and an exit 0 with
// nothing on stdout is a failure. A sync that succeeded always prints its
// message unless BW_QUIET or BW_RAW hides it, so those are unset for it, with
// BW_RESPONSE and BW_CLEANEXIT; the wording itself is not checked. The bound
// is a sync of about 24,000 synthetic items at 200 KB/s; see
// docs/development.md.
var SYNC_TIMEOUT_S = 300

function syncCommand() {
  var run = "timeout --foreground -k 5s " + SYNC_TIMEOUT_S + "s"
    + " env -u BW_QUIET -u BW_RAW -u BW_RESPONSE -u BW_CLEANEXIT bw sync | head -c " + MAX_MISC_BYTES
  return ["bash", "-c", cappedScript("__out=\"$(" + run + ")\" || exit; [ -n \"$__out\" ] || exit 1")]
}

// `bw status`'s lastSync (an ISO date) as ms epoch, 0 if there is none.
function lastSyncMs(value) {
  var at = Date.parse(String(value || ""))
  return isNaN(at) || at < 0 ? 0 : at
}

// How long ago the vault last synced, "" if not known. A time ahead of
// `nowMs` (a server's clock, a tick from before the sync) is "just now".
function formatLastSync(lastSyncAt, nowMs) {
  var at = Number(lastSyncAt)
  if (!(at > 0)) return ""
  var minutes = Math.floor((Number(nowMs) - at) / 60000)
  if (!(minutes >= 1)) return "just now"
  if (minutes < 60) return minutes + "m ago"
  if (minutes < 1440) return Math.floor(minutes / 60) + "h ago"
  return Math.floor(minutes / 1440) + "d ago"
}

// The panel footer's sync line, "" when there is nothing to say.
function syncStatusText(userSyncing, autoSyncFailed, lastSyncLabel) {
  if (userSyncing) return "Syncing..."
  if (autoSyncFailed) return "Auto-sync failed"
  return lastSyncLabel ? "Synced " + lastSyncLabel : ""
}

function lockCommand() {
  return buildCappedCommand(["lock"], MAX_MISC_BYTES)
}

// -------------------------------------------------------------------------
// Create, edit, delete
// -------------------------------------------------------------------------

// Item JSON contains the password, so it travels in the environment.
var ITEM_ENV = "QSBW_ITEM"

function itemEnvVar() {
  return ITEM_ENV
}

// `bw create/edit item` print the saved cipher, which lets the panel update
// one item instead of re-listing the vault. It is fully decrypted, so it goes
// through the same strict-JSON + jq sanitizer as the list. The save's status
// is captured first: a sanitizer failure after a successful save prints
// SAVED_UNSANITIZED_MARKER (the panel reloads) instead of a false failure.
// `prelude`, when given, runs first and may set the item itself
// (favoriteItemCommand(), rotationSaveCommand()).
function savePipelineScript(saveCommand, prelude) {
  var maxPlusOne = MAX_MISC_BYTES + 1
  // Keep stderr separate so bw warnings cannot corrupt the captured JSON.
  var script = "exec 2> >(head -c " + MAX_STDERR_BYTES + " >&2); "
  script += "export LC_ALL=C BW_NOINTERACTION=true; set -o pipefail; "
  if (prelude) script += prelude
  script += "__qsbw_saved=$(printf '%s' \"$" + ITEM_ENV + "\" | " + ENCODE_CMD
    + " | " + saveCommand + " | head -c " + maxPlusOne + ")\n"
  script += "__rc=$?\n"
  script += "case \"$__rc\" in 141) __rc=0 ;; esac\n"
  script += "if [ \"$__rc\" -ne 0 ]; then exit \"$__rc\"; fi\n"
  // Saved. From here nothing may turn a stored item into a reported failure.
  script += "__qsbw_env=$({ printf '%s' \"$__qsbw_saved\""
    + " | " + NODE_UNCACHED + " -e " + shellQuote(STRICT_JSON_ONE_OBJECT) + " " + MAX_MISC_BYTES
    + " | jq -c " + shellQuote(SANITIZED_ITEMS_FILTER)
    + " | head -c " + maxPlusOne + "; } 2>/dev/null)\n"
  script += "if [ $? -ne 0 ] || [ -z \"$__qsbw_env\" ] || [ \"${#__qsbw_env}\" -gt " + MAX_MISC_BYTES + " ]; then\n"
  script += "  printf '%s' " + shellQuote(SAVED_UNSANITIZED_MARKER) + "\n"
  script += "  exit 0\n"
  script += "fi\n"
  script += "printf '%s' \"$__qsbw_env\""
  return ["bash", "-c", script]
}

function createItemCommand(itemData) {
  var orgArg = (itemData && itemData.organizationId) ? (" --organizationid " + shellQuote(itemData.organizationId)) : ""
  return savePipelineScript("bw create item" + orgArg)
}

function editItemCommand(itemId, typeCode) {
  if (Number(typeCode) === 5) return []
  return savePipelineScript("bw edit item -- " + shellQuote(itemId))
}

// Flips one flag of the vault's own item: fetched, changed and written back in
// one shell, so no secret of it reaches QML. Anything but that one item, whole,
// from `bw get` writes nothing.
function favoriteItemCommand(itemId, typeCode, favorite) {
  if (Number(typeCode) === 5) return []
  // Not exported on to `bw`: the save reads the variable as it does a payload.
  var prelude = "export -n " + ITEM_ENV + "\n"
  prelude += ITEM_ENV + "=$(bw get item -- " + shellQuote(itemId) + " | head -c " + MAX_DETAIL_BYTES
    + " | jq -ce --arg id " + shellQuote(itemId)
    + " " + shellQuote("if type == \"object\" and .id == $id then .favorite = " + (favorite ? "true" : "false")
      + " else error(\"unexpected item\") end") + ") || exit 1\n"
  return savePipelineScript("bw edit item -- " + shellQuote(itemId), prelude)
}

// The list row, or the open detail (`opened`, not marked as saving), with the
// favorite flag a save in flight will give it.
function favoriteRow(row, favorite, opened) {
  if (!row) return row
  var out = Object.assign({}, row, { favorite: Boolean(favorite) })
  if (row.rawObject) out.rawObject = Object.assign({}, row.rawObject, { favorite: Boolean(favorite) })
  if (!opened) out.pending = true
  return out
}

// A login with a password and a first website this panel will open.
function canOpenAndArm(item) {
  if (!item || !isLoginItem(item)) return false
  if (!(item.hasPassword !== undefined ? item.hasPassword : Boolean(item.password))) return false
  var uris = toList(item.uris)
  return uris.length > 0 && normalizeOpenableUrl(uris[0]).ok
}

function deleteItemCommand(itemId, typeCode) {
  if (Number(typeCode) === 5) return []
  return buildCappedCommand(["delete", "item", "--", String(itemId)], MAX_MISC_BYTES, MAX_STDERR_BYTES)
}

// -------------------------------------------------------------------------
// Remembered session
// -------------------------------------------------------------------------
//
// The session token must not survive a reboot. It is stored in libsecret's
// in-memory `session` collection where available (falling back to the
// default), and prefixed with the kernel boot id, so a token from another
// boot is refused and cleared. Every failure reads as "no token".
const KEYRING_SESSION_COLLECTION = "session"
const BOOT_ID_PATH = "/proc/sys/kernel/random/boot_id"

function keyringStoreCommand(slot) {
  var attrs = keyringAttributes(keyringEntryName(KEYRING_ACCOUNT, slot))
  // Only the boot id is read in the script; the token comes from the env.
  var script = "store() { printf '%s %s' \"$(cat " + shellQuote(BOOT_ID_PATH) + ")\" \"$"
    + KEYRING_SECRET_ENV + "\" | secret-tool store \"$@\" --label="
    + shellQuote("Bitwarden Vault Session") + attrs + "; }; "
    + "store --collection=" + shellQuote(KEYRING_SESSION_COLLECTION) + " 2>/dev/null || store"
  return ["bash", "-c", script]
}

function keyringLookupCommand(slot) {
  var attrs = keyringAttributes(keyringEntryName(KEYRING_ACCOUNT, slot))
  var script = "boot=$(cat " + shellQuote(BOOT_ID_PATH) + " 2>/dev/null | head -c 128) || exit 0; "
    + "[ -n \"$boot\" ] || exit 0; "
    + "stored=$(secret-tool lookup" + attrs + " 2>/dev/null | head -c " + MAX_TOKEN_BYTES + ") || exit 0; "
    + "case \"$stored\" in "
    + "\"$boot \"?*) printf '%s' \"${stored#* }\" ;; "
    // From another boot, or unprefixed: clear it.
    + "*) [ -n \"$stored\" ] && secret-tool clear" + attrs + " >/dev/null 2>&1 ;; "
    + "esac; exit 0"
  return ["bash", "-c", cappedScript(script)]
}

// Exits 0 only once no session entry is left: `secret-tool clear` exits 1 when
// nothing matched and skips locked matches, so its own status says nothing.
// The check searches without unlocking (no keyring prompt) and counts the
// output rather than capturing it, since it contains the secret.
function keyringClearCommand(slot) {
  var attrs = keyringAttributes(keyringEntryName(KEYRING_ACCOUNT, slot))
  var script = "secret-tool clear" + attrs + " >/dev/null 2>&1; "
    + "__left=$(secret-tool search" + attrs + " 2>/dev/null | wc -c | tr -d '[:space:]'); "
    + "[ \"${__left:-0}\" = 0 ]"
  return ["bash", "-c", script]
}

// -------------------------------------------------------------------------
// Legacy quick-unlock entries
// -------------------------------------------------------------------------
//
// Before the envelope, fingerprint and FIDO2 unlock kept the master password
// in plaintext keyring entries and PIN unlock kept an AES-CBC blob. They are
// now only read, migrated into the envelope and deleted.

function keyringLookupMasterPasswordCommand(slot) {
  return keyringLookupEntryCommand(keyringEntryName(KEYRING_MASTER, slot))
}

function keyringClearMasterPasswordCommand(slot) {
  return keyringClearEntryCommand(keyringEntryName(KEYRING_MASTER, slot))
}

// Presence check that never prints the secret.
function keyringHasMasterPasswordCommand(slot) {
  return keyringHasEntryCommand(keyringEntryName(KEYRING_MASTER, slot))
}

function keyringClearFidoPasswordCommand(slot) {
  return keyringClearEntryCommand(keyringEntryName(KEYRING_FIDO, slot))
}

// Presence check that never puts the secret on stdout.
function keyringHasFidoPasswordCommand(slot) {
  return keyringHasEntryCommand(keyringEntryName(KEYRING_FIDO, slot))
}

// -------------------------------------------------------------------------
// PIN
// -------------------------------------------------------------------------

function pinEnvVar() { return PIN_ENV }
function pinMinLength() { return PIN_MIN_LENGTH }
function pinRecommendedLength() { return PIN_RECOMMENDED_LENGTH }
function pinUnlockMinLength() { return PIN_UNLOCK_MIN_LENGTH }

function validatePin(pin, confirm) {
  var p = String(pin || "")
  if (p.length < PIN_MIN_LENGTH) return "PIN must be at least " + PIN_MIN_LENGTH + " digits"
  if (!/^[0-9]+$/.test(p)) return "PIN must contain only digits"
  if (confirm !== undefined && String(confirm || "") !== p) return "PINs do not match"
  return ""
}

// Offline PIN guesses per second against a copied envelope, at the
// envelope's Argon2id parameters, measured on a 16-thread laptop running 16
// guesses in parallel (one guess alone takes about 0.46 s). Used only in the
// warning text; a faster machine is faster still.
var PIN_GUESSES_PER_SECOND = 17

function pinGuessTime(length) {
  var seconds = Math.pow(10, length) / PIN_GUESSES_PER_SECOND
  var minutes = seconds / 60
  var hours = seconds / 3600
  var days = hours / 24
  if (minutes < 90) return "about " + Math.max(1, Math.round(minutes)) + " minutes"
  if (hours < 48) return "about " + Math.round(hours) + " hours"
  if (days < 60) return "about " + Math.round(days) + " days"
  if (days < 730) return "about " + Math.round(days / 30.44) + " months"
  return "about " + Math.round(days / 365.25) + " years"
}

function pinWeakWarning(pin) {
  var p = String(pin || "")
  if (p.length < PIN_MIN_LENGTH || p.length >= PIN_RECOMMENDED_LENGTH) return ""
  var combinations = Math.pow(10, p.length).toLocaleString("en-US")
  return "A " + p.length + "-digit PIN is only " + combinations + " combinations: a program running "
    + "as you can copy the stored item and try every PIN in " + pinGuessTime(p.length)
    + " on a 16-thread laptop. Use " + PIN_RECOMMENDED_LENGTH + " or more: "
    + PIN_RECOMMENDED_LENGTH + " digits is " + pinGuessTime(PIN_RECOMMENDED_LENGTH) + "."
}

function isPinWeak(pin) {
  return pinWeakWarning(pin) !== ""
}

// Decrypts the legacy PIN blob. Non-zero exit: wrong PIN or no blob.
function pinUnlockCommand(slot) {
  var script = "secret-tool lookup" + keyringAttributes(keyringEntryName(KEYRING_PIN, slot)) + " 2>/dev/null | head -c 8192"
    + " | openssl enc -d -aes-256-cbc -pbkdf2 -iter " + PIN_ITERATIONS
    + " -md sha256 -pass env:" + PIN_ENV + " -base64 -A | head -c " + MAX_TOKEN_BYTES
  return ["bash", "-c", cappedScript(script)]
}

// -------------------------------------------------------------------------
// Typed secrets in a pinentry
// -------------------------------------------------------------------------
//
// The master password and the PIN are typed into the plugin's own pinentry,
// a separate process, instead of the panel: a string typed into the shell
// stays in its heap after it is cleared. The script below is the Assuan
// client. It runs through the vault helper with capture "pinentry:<name>", so
// what it prints (the answer, still percent-encoded) is decoded and held there
// and the shell is told nothing of it. Everything the user can influence (account email,
// error text) is an argument, encoded for Assuan, never part of the script.

// The pinentry is the plugin's own and nothing else: pinentry/omarchy-pinentry,
// a Node Assuan server that draws its prompt as a card in a Quickshell of its
// own, run by absolute path from the plugin's directory. Its `--check` says
// whether it can show a prompt here (quickshell, the shell kit, a Wayland
// display and a runtime dir); node missing fails it too. There is no other
// program to fall back to: where it cannot run, the panel says so and offers
// its own field (typedSecretEntry()).
var OMARCHY_PINENTRY_FILE = "pinentry/omarchy-pinentry"
// Shell that sets __prog from "$1", the frontend's absolute path, when it is
// executable and its `--check` passes, else to "".
var PINENTRY_RESOLVE = "__prog=\"$1\"; if [ -z \"$__prog\" ] || [ ! -x \"$__prog\" ]"
  + " || ! \"$__prog\" --check >/dev/null 2>&1; then __prog=\"\"; fi"
var PINENTRY_TEXT_MAX = 400
var PINENTRY_DESC_ENV = "QSBW_PE_DESC"
var PINENTRY_ERR_ENV = "QSBW_PE_ERR"
// Pinentry closes itself after this long without an answer (SETTIMEOUT), so a
// forgotten window does not keep the panel hidden and SSH prompts held back.
// The script waits a little longer, for a pinentry that ignores it.
var PINENTRY_TIMEOUT_S = 120
var PINENTRY_GIVE_UP_S = PINENTRY_TIMEOUT_S + 30
// Exit codes of the script (and 127, 126 and 128+ for a program that is
// missing, a helper that does not know the capture, or a kill).
var PINENTRY_EXIT = { cancelled: 1, empty: 3, failed: 4, short: 5, missing: 127 }

function pinentryExitCodes() {
  return shallowCopy(PINENTRY_EXIT)
}

// pinentry's own "operation cancelled" is GPG_ERR_CANCELED (99) from source
// 5, 83886179; any code whose low 16 bits are 99 is read as a cancel. Its
// timeout, GPG_ERR_TIMEOUT (62), is one too: nobody answered.
var PINENTRY_SCRIPT = [
  "__title=\"$2\"; __prompt=\"$3\"; __min=\"${4:-0}\"",
  // The description and error can name the account, so they come in the
  // environment, not argv, and are gone before any child starts: the
  // frontend's `--check` below as much as the prompt itself.
  "__desc=\"$" + PINENTRY_DESC_ENV + "\"; __err=\"$" + PINENTRY_ERR_ENV + "\"",
  "unset " + PINENTRY_DESC_ENV + " " + PINENTRY_ERR_ENV,
  PINENTRY_RESOLVE,
  "[ -n \"$__prog\" ] || exit " + PINENTRY_EXIT.missing,
  // Assuan data: only %, CR and LF need encoding.
  "__enc() { __e=\"$1\"; __e=\"${__e//%/%25}\"; __e=\"${__e//$'\\r'/%0D}\"; __e=\"${__e//$'\\n'/%0A}\"; }",
  "coproc PE { exec \"$__prog\" 2>/dev/null; }",
  "__pid=\"$PE_PID\"",
  "trap 'kill \"$__pid\" 2>/dev/null' EXIT",
  "trap '' PIPE",
  // 0: OK, 1: ERR, 2: gone or silent for $1 seconds.
  "__reply() { while IFS= read -r -t \"$1\" -u \"${PE[0]}\" __l; do",
  "  case \"$__l\" in OK|OK\\ *) return 0 ;; ERR|ERR\\ *) return 1 ;; esac",
  "done; return 2; }",
  "__ask() { printf '%s\\n' \"$1\" >&\"${PE[1]}\" || exit " + PINENTRY_EXIT.failed + "; __reply 30; }",
  "__reply 10 || exit " + PINENTRY_EXIT.failed,
  "__enc \"$__title\"; __ask \"SETTITLE $__e\"",
  "__enc \"$__desc\"; __ask \"SETDESC $__e\"",
  "__enc \"$__prompt\"; __ask \"SETPROMPT $__e\"",
  "if [ -n \"$__err\" ]; then __enc \"$__err\"; __ask \"SETERROR $__e\"; fi",
  "__ask \"SETTIMEOUT " + PINENTRY_TIMEOUT_S + "\"",
  "printf 'GETPIN\\n' >&\"${PE[1]}\" || exit " + PINENTRY_EXIT.failed,
  "__d=''",
  "while IFS= read -r -t " + PINENTRY_GIVE_UP_S + " -u \"${PE[0]}\" __l; do",
  "  case \"$__l\" in",
  "    'D '*) __d=\"$__d${__l:2}\" ;;",
  "    OK|OK\\ *)",
  "      printf 'BYE\\n' >&\"${PE[1]}\"",
  "      [ -n \"$__d\" ] || exit " + PINENTRY_EXIT.empty,
  // The length of what was typed: each %XX stands for one character, and
  // the rest is counted in characters, not bytes, whatever the shell's
  // locale (pinentry keeps its own: the subshell's setting goes no further).
  "      __n=$(LC_ALL=C.UTF-8; __t=\"${__d//[^%]/}\"; echo $(( ${#__d} - 2 * ${#__t} )))",
  "      if [[ \"$__min\" =~ ^[0-9]+$ ]] && (( __n < __min )); then exit " + PINENTRY_EXIT.short + "; fi",
  "      printf '%s' \"$__d\"; exit 0 ;;",
  "    ERR|ERR\\ *)",
  "      __c=\"${__l#ERR }\"; __c=\"${__c%% *}\"",
  "      if [[ \"$__c\" =~ ^[0-9]+$ ]] && (( (10#$__c & 65535) == 99 || (10#$__c & 65535) == 62 )); then exit " + PINENTRY_EXIT.cancelled + "; fi",
  "      exit " + PINENTRY_EXIT.failed + " ;;",
  "  esac",
  "done",
  "exit " + PINENTRY_EXIT.failed
].join("\n")

// The notice after a run that failed. Not remembered: the next attempt
// opens the prompt again, and the field is used only when picked.
function pinentryFailedNotice() {
  return "The unlock prompt stopped before answering. Try again, or type it here instead."
}

function pinentryMissingNotice() {
  return "The unlock prompt cannot open here (it needs quickshell, node and a Wayland display)."
    + " Typed here, it stays in the shell's memory until the shell restarts."
}

// `bw unlock` refusing the password itself, as opposed to any other failure
// (a missing account, a broken install), which is shown as it is. Up to
// 2025 bw said "Invalid master password."; from 2026.2 its SDK fails to
// decrypt the user key, logs "The decryption operation failed" and exits with
// "The provided key is not the expected type".
var WRONG_MASTER_PASSWORD = [/invalid master password/i, /the decryption operation failed/i,
  /the provided key is not the expected type/i]

function isWrongMasterPassword(stderrText) {
  var text = String(stderrText || "")
  return WRONG_MASTER_PASSWORD.some(function(pattern) { return pattern.test(text) })
}

// bw's stderr without the SDK's log lines ("ERROR bitwarden_crypto::...:"),
// which are not meant for the person reading the panel.
function bwErrorText(stderrText) {
  return String(stderrText || "").replace(/\u001b\[[0-9;]*m/g, "").split("\n")
    .filter(function(line) { return !/^\s*(ERROR|WARN|INFO|DEBUG|TRACE)\s+bitwarden_\w+(::\w+)*\s*:/.test(line) })
    .map(function(line) { return line.trim() }).filter(Boolean).join("\n")
}

function pinentryText(value) {
  return String(value === undefined || value === null ? "" : value)
    .replace(/\u0000/g, "").slice(0, PINENTRY_TEXT_MAX)
}

// The frontend's absolute path in the plugin at `pluginDir`, or "" for a
// directory that is not a clean absolute path. Passed to the scripts as an
// argument value, never as script text.
function omarchyPinentryPath(pluginDir) {
  var dir = cleanAbsoluteDir(pluginDir)
  return dir ? (dir === "/" ? "" : dir) + "/" + OMARCHY_PINENTRY_FILE : ""
}

function bundledPinentry(path) {
  return typeof path === "string" && path.charAt(0) === "/" && path.indexOf("\u0000") === -1 ? path : ""
}

// `frontend`: omarchyPinentryPath(). `opts`: { title, description, prompt,
// error } as plain text, and `minLength`: an answer of fewer characters exits
// short (nothing is held).
function pinentryCommand(frontend, opts) {
  var o = opts || {}
  return ["bash", "-c", PINENTRY_SCRIPT, "_", bundledPinentry(frontend),
    pinentryText(o.title), pinentryText(o.prompt),
    String(Math.max(0, Math.floor(Number(o.minLength) || 0)))]
}

// The environment pinentryCommand() reads its description and error from
// (/proc/<pid>/cmdline is world-readable, and the description names the account).
function pinentryEnvironment(opts) {
  var o = opts || {}
  var env = {}
  env[PINENTRY_DESC_ENV] = pinentryText(o.description)
  env[PINENTRY_ERR_ENV] = pinentryText(o.error)
  return withoutCompileCache(env)
}

// Prints "found" or "missing": whether the frontend at `frontend` (as for
// pinentryCommand()) is there and its `--check` passes.
function pinentryProbeCommand(frontend) {
  return ["bash", "-c", PINENTRY_RESOLVE + "; [ -n \"$__prog\" ] && echo found || echo missing", "_",
    bundledPinentry(frontend)]
}

// Whether a probe run says the program is missing. Only the probe's own
// answer counts: one that was killed (any program running as you can) or
// stopped early says nothing, and the prompt is still tried; one that really
// cannot run then fails, and the panel offers its field when picked.
function pinentryProbeMissing(exitCode, stdoutText) {
  return exitCode === 0 && String(stdoutText || "").trim() === "missing"
}

// Where the master password and PIN are typed: "pinentry", "wait" or "field"
// (the panel's own). `o`: { usePinentry, missing, declined, helperState }.
// Pinentry runs under the vault helper, so until the helper is up the panel
// waits: offering the field instead would put what is typed into the shell
// whenever the helper is starting, restarting or stopped (which a program
// running as you can cause by killing it). The field is used only when
// pinentry is off, cannot run here or was declined, or when the vault is held
// in the shell as allowVaultWithoutHelper allows.
function typedSecretEntry(o) {
  if (!o.usePinentry || o.missing || o.declined) return "field"
  if (o.helperState === "active") return "pinentry"
  if (o.helperState === "fallback") return "field"
  return "wait"
}

// purpose: "unlock" (master password), "pin", "reprompt".
function pinentryDescription(purpose, email) {
  var who = String(email || "").trim()
  var suffix = who ? " for " + who : ""
  if (purpose === "pin") return "Enter the PIN that unlocks Bitwarden" + suffix
  if (purpose === "reprompt") return "Confirm your Bitwarden master password" + suffix
  return "Unlock Bitwarden" + suffix
}

function pinentryPrompt(purpose) {
  return purpose === "pin" ? "PIN:" : "Master password:"
}

function keyringClearPinCommand(slot) {
  return keyringClearEntryCommand(keyringEntryName(KEYRING_PIN, slot))
}

function keyringHasPinCommand(slot) {
  return keyringHasEntryCommand(keyringEntryName(KEYRING_PIN, slot))
}

// -------------------------------------------------------------------------
// The quick-unlock envelope in the keyring
// -------------------------------------------------------------------------
//
// One keyring item holds the master password, encrypted once, plus a way in
// per enabled quick-unlock method (layout: unlock-key/src/lib.rs). Each
// builder is one pipeline:
//
//   secret-tool lookup -> systemd-creds --user decrypt -> qs-bitwarden-unlock-key
//     -> systemd-creds --user encrypt -> verify -> secret-tool store
//
// with `argon2` deriving keys from the password or PIN. QML only ever gets a
// secret-free summary, or the password on unlock. Secrets travel only in env
// vars via `printf` (a builtin); salts, parameters and ids may be in argv.
// Writes commit last: the new envelope is re-opened and checked before
// `secret-tool store`, so any failure leaves the old one intact.
var KEYRING_ENVELOPE = "unlock_envelope"
var ENVELOPE_LABEL = "Bitwarden quick unlock (encrypted)"
// The systemd-creds name, bound into the seal.
var ENVELOPE_CREDENTIAL_NAME = "qs-bitwarden-unlock"
var NEW_SECRET_ENV = "QSBW_NEW_SECRET"
var FIDO_HMAC_ENV = "QSBW_FIDO_HMAC"
var FIDO_SALT_ENV = "QSBW_FIDO_SALT"
// Argon2id for new wraps (256 MiB, 4 passes: about 0.46 s per derivation on
// a 16-thread laptop; see PIN_GUESSES_PER_SECOND for what that means for a
// PIN). Existing wraps use their recorded parameters; the tool refuses any
// below Bitwarden's defaults, and a new PIN wrap below these, so they must
// not be lowered.
var ENVELOPE_ARGON2 = { m: 262144, t: 4, p: 1 }
var MAX_ENVELOPE_SEALED_BYTES = 256 * 1024

// Exit statuses of these scripts. 2-8 are the unlock tool's own, passed
// through: 3 wrong key, 4 malformed, 5 limits, 6 another account, 7 no such
// method, 8 internal.
var ENVELOPE_EXIT = {
  absent: 10,     // no envelope in the keyring
  unseal: 11,     // systemd-creds could not open it, or it is not an envelope
  kdf: 12,        // argon2 failed
  store: 13,      // secret-tool could not store the new envelope
  verify: 14      // the new envelope did not re-open as it should have
}

function envelopeNewSecretEnvVar() { return NEW_SECRET_ENV }
function envelopeExitCodes() { return ENVELOPE_EXIT }

var ENVELOPE_BASE64_RE = /^[A-Za-z0-9+/]+={0,2}$/

// Exits as a usage error, for arguments that should never reach a builder.
function envelopeRefused() { return ["bash", "-c", "exit 2"] }

// A ["bash", "-c", script] command as a step inside another script.
function nestedScript(cmd) { return "bash -c " + shellQuote(cmd[2]) }

function envelopeArgsOk(tool, account) {
  return typeof tool === "string" && tool.charAt(0) === "/"
    && account && typeof account.id === "string" && account.id !== ""
    && typeof account.server === "string"
    && (account.slot === undefined || isAccountSlot(account.slot))
    && !/[\x00-\x1f\x7f]/.test(account.id + account.server)
}

// The account the tool checks the envelope against. It travels in the
// environment (QSBW_ACCOUNT_ID, QSBW_SERVER), never argv: a user id and server
// URL are readable by any local user in /proc/<pid>/cmdline, and every script
// below runs as `bash -c <script>`, so they must not be in the script text
// either. A job's runner exports these (envelopeAccountEnv()).
var ENVELOPE_ACCOUNT_ID_ENV = "QSBW_ACCOUNT_ID"
var ENVELOPE_SERVER_ENV = "QSBW_SERVER"

function envelopeAccountEnv(account) {
  var env = {}
  env[ENVELOPE_ACCOUNT_ID_ENV] = String(account && account.id || "")
  env[ENVELOPE_SERVER_ENV] = String(account && account.server || "")
  return env
}

// Functions every envelope script starts with.
// `slot` picks the account's envelope entry; see keyringEntryName().
function envelopePrelude(tool, slot) {
  return "__tool=" + shellQuote(tool) + "; "
    + "__name=" + shellQuote(ENVELOPE_CREDENTIAL_NAME) + "; "
    + "__lookup() { secret-tool lookup" + keyringAttributes(keyringEntryName(KEYRING_ENVELOPE, slot))
    + " 2>/dev/null | head -c " + MAX_ENVELOPE_SEALED_BYTES + "; }; "
    + "__unseal() { printf '%s' \"$1\" | systemd-creds --user decrypt --name=\"$__name\" - - 2>/dev/null; }; "
    // The sealed bytes must hold no CR or LF. systemd-creds wraps its base64 at
    // 79 columns, and a passwordless gnome-keyring (Omarchy's default, from
    // /usr/share/omarchy/install/user/default-keyring.sh) writes the secret
    // verbatim into the text file behind the default collection. A multi-line
    // secret makes that file unreadable at the next login ("keyring was in an
    // invalid or unrecognized format") and the whole collection disappears.
    // decrypt takes the joined form, so envelopes stored wrapped still open.
    // A failed seal must fail, not report tr's 0: cappedScript() sets pipefail
    // already, and the subshell keeps that true of __seal on its own.
    + "__seal() { (set -o pipefail; "
    + "systemd-creds --user encrypt --name=\"$__name\" - - 2>/dev/null | tr -d '\\n\\r'); }; "
    // secret salt t m(KiB) p -> 64 hex digits; the secret reaches argon2 on stdin.
    + "__kdf() { printf '%s' \"$1\" | argon2 \"$2\" -id -t \"$3\" -k \"$4\" -p \"$5\" -l 32 -r 2>/dev/null; }; "
    + "__salt() { head -c 16 /dev/urandom | base64 -w0; }; "
    // The current envelope, sealed, and its secret-free summary.
    + "__load() { "
    + "__sealed=\"$(__lookup)\"; [ -n \"$__sealed\" ] || exit " + ENVELOPE_EXIT.absent + "; "
    + "__summary=\"$(__unseal \"$__sealed\" | \"$__tool\" inspect)\" || exit " + ENVELOPE_EXIT.unseal + "; }; "
    // `<jq path>` of a wrap's kdf -> "salt t m p", or nothing if absent.
    + "__params() { printf '%s' \"$__summary\" | jq -r \"$1\"' // empty | \"\\(.salt) \\(.t) \\(.m) \\(.p)\"'; }; "
    // Derive the key for a wrap already in the envelope, from a secret.
    + "__wrap_key() { local __line __s __t __m __p; __line=\"$(__params \"$1\")\"; "
    + "[ -n \"$__line\" ] || exit 7; read -r __s __t __m __p <<< \"$__line\"; "
    + "__kdf \"$2\" \"$__s\" \"$__t\" \"$__m\" \"$__p\" || exit " + ENVELOPE_EXIT.kdf + "; }; "
    // The new envelope must re-open, for the right account...
    + "__verify_account() { __unseal \"$__new\" | \"$__tool\" inspect "
    + "| " + ENVELOPE_ACCOUNT_ID_ENV + "=\"$1\" " + ENVELOPE_SERVER_ENV + "=\"$2\" "
    + "jq -e '.account.id == $ENV." + ENVELOPE_ACCOUNT_ID_ENV + " and .account.server == $ENV." + ENVELOPE_SERVER_ENV + "' "
    + ">/dev/null || exit " + ENVELOPE_EXIT.verify + "; }; "
    // ...and yield exactly the password through the way just written. cmp on
    // streams keeps a trailing newline significant; the way's key ($__vk)
    // goes in the tool's env, never argv.
    + "__verify_opens() { cmp -s <(printf '%s' \"$1\") "
    + "<(__unseal \"$__new\" | QSBW_UNLOCK_KEY=\"$__vk\" \"$__tool\" open \"${@:2}\") "
    + "|| exit " + ENVELOPE_EXIT.verify + "; }; "
    + "__store() { printf '%s' \"$__new\" | secret-tool store --label=" + shellQuote(ENVELOPE_LABEL)
    + keyringAttributes(keyringEntryName(KEYRING_ENVELOPE, slot)) + " || exit " + ENVELOPE_EXIT.store + "; }; "
}

function envelopeArgon2Args(saltVar) {
  return " --salt \"$" + saltVar + "\" --m " + ENVELOPE_ARGON2.m
    + " --t " + ENVELOPE_ARGON2.t + " --p " + ENVELOPE_ARGON2.p
}

function envelopeNewKey(secretExpr, saltVar) {
  return "__kdf " + secretExpr + " \"$" + saltVar + "\" " + ENVELOPE_ARGON2.t + " "
    + ENVELOPE_ARGON2.m + " " + ENVELOPE_ARGON2.p
}

// Secret-free summary: enabled methods, staleness, FIDO2 credentials and
// salts. Exit 10: no envelope.
function unlockEnvelopeInspectCommand(tool, slot) {
  if (typeof tool !== "string" || tool.charAt(0) !== "/") return envelopeRefused()
  var script = envelopePrelude(tool, slot) + "__load; printf '%s' \"$__summary\""
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// The master password, through one method. `via` is
//   { kind: "master" }        password in KEYRING_SECRET_ENV (a check, not an unlock)
//   { kind: "pin" }           PIN in PIN_ENV
//   { kind: "fingerprint" }   no secret: the caller has already had PAM's yes
//   { kind: "fido", cred }    hmac-secret for `cred` in FIDO_HMAC_ENV
function unlockEnvelopeOpenCommand(tool, account, via) {
  if (!envelopeArgsOk(tool, account) || !via) return envelopeRefused()
  var open = "\"$__tool\" open"
  var script = envelopePrelude(tool, account.slot) + "__load; "
  if (via.kind === "master" || via.kind === "pin") {
    var secret = via.kind === "master" ? KEYRING_SECRET_ENV : PIN_ENV
    script += "__k=\"$(__wrap_key '." + via.kind + "' \"$" + secret + "\")\" || exit $?; "
      + "__unseal \"$__sealed\" | QSBW_UNLOCK_KEY=\"$__k\" " + open + " --via " + via.kind
  } else if (via.kind === "fingerprint") {
    script += "__unseal \"$__sealed\" | " + open + " --via fingerprint"
  } else if (via.kind === "fido" && ENVELOPE_BASE64_RE.test(String(via.cred || ""))) {
    script += "__unseal \"$__sealed\" | QSBW_UNLOCK_KEY=\"$" + FIDO_HMAC_ENV + "\" " + open
      + " --via fido --cred " + shellQuote(via.cred)
  } else {
    return envelopeRefused()
  }
  script += " | head -c " + MAX_TOKEN_BYTES
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Creates the envelope from a password `bw` just accepted (KEYRING_SECRET_ENV),
// replacing any existing one. The only writer of the stored password.
function unlockEnvelopeCreateCommand(tool, account) {
  if (!envelopeArgsOk(tool, account)) return envelopeRefused()
  var script = envelopePrelude(tool, account.slot)
    + "__s=\"$(__salt)\"; "
    + "__k=\"$(" + envelopeNewKey("\"$" + KEYRING_SECRET_ENV + "\"", "__s") + ")\" || exit "
    + ENVELOPE_EXIT.kdf + "; "
    + "__new=\"$(QSBW_UNLOCK_PASSWORD=\"$" + KEYRING_SECRET_ENV + "\" QSBW_UNLOCK_NEW_KEY=\"$__k\" "
    + "\"$__tool\" create" + envelopeArgon2Args("__s") + " | __seal)\" "
    + "|| exit $?; "
    + "__verify_account \"$" + ENVELOPE_ACCOUNT_ID_ENV + "\" \"$" + ENVELOPE_SERVER_ENV + "\"; "
    + "__vk=\"$__k\"; __verify_opens \"$" + KEYRING_SECRET_ENV + "\""
    + " --via master; "
    + "__store"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Change the envelope in the keyring. `op` is one of
//   { kind: "add-pin" }                       password in KEYRING_SECRET_ENV, PIN in PIN_ENV
//   { kind: "add-fingerprint" }               password in KEYRING_SECRET_ENV
//   { kind: "add-fido", cred, rp, salt }      password in KEYRING_SECRET_ENV,
//                                             hmac-secret for `salt` in FIDO_HMAC_ENV
//   { kind: "remove", method, cred }          no secret
//   { kind: "delete" }                        no secret: the envelope entry itself goes
//   { kind: "mark-stale" }                    no secret
//   { kind: "rotate", auth }                  new password in NEW_SECRET_ENV; `auth` is a
//                                             `via` as for opening, with its secret where
//                                             unlockEnvelopeOpenCommand expects it
// Adds are authorized by the typed master password opening the `master`
// wrap; nothing typed is stored. `delete` opens nothing: it clears the slot's
// entry, and an entry already gone is the state it wanted (exit 1 only for a
// keyring error; see keyringClearEntryScript()).
function unlockEnvelopeUpdateCommand(tool, account, op) {
  if (!envelopeArgsOk(tool, account) || !op) return envelopeRefused()
  if (op.kind === "delete") {
    return ["bash", "-c", cappedScript(keyringClearEntryScript(keyringEntryName(KEYRING_ENVELOPE, account.slot))
      + " || exit 1", MAX_STDERR_BYTES)]
  }
  var masterKey = "__mk=\"$(__wrap_key '.master' \"$" + KEYRING_SECRET_ENV + "\")\" || exit $?; "
  var transform = ""
  var verifyOpen = ""
  var pre = ""

  if (op.kind === "add-pin") {
    pre = masterKey + "__s=\"$(__salt)\"; "
      + "__pk=\"$(" + envelopeNewKey("\"$" + PIN_ENV + "\"", "__s") + ")\" || exit " + ENVELOPE_EXIT.kdf + "; "
    transform = "QSBW_UNLOCK_KEY=\"$__mk\" QSBW_UNLOCK_NEW_KEY=\"$__pk\" \"$__tool\" add"
      + " --auth master --method pin" + envelopeArgon2Args("__s")
    verifyOpen = "__vk=\"$__pk\"; __verify_opens \"$" + KEYRING_SECRET_ENV + "\" --via pin; "
  } else if (op.kind === "add-fingerprint") {
    pre = masterKey
    transform = "QSBW_UNLOCK_KEY=\"$__mk\" \"$__tool\" add --auth master --method fingerprint"
    verifyOpen = "__vk=''; __verify_opens \"$" + KEYRING_SECRET_ENV + "\" --via fingerprint; "
  } else if (op.kind === "add-fido") {
    // `saltFromEnv`: a fresh salt drawn earlier in the same pipeline.
    var saltArg = op.saltFromEnv ? "\"$" + FIDO_SALT_ENV + "\"" : shellQuote(op.salt)
    if (!ENVELOPE_BASE64_RE.test(String(op.cred || ""))
        || (!op.saltFromEnv && !ENVELOPE_BASE64_RE.test(String(op.salt || "")))
        || !op.rp || /[\x00-\x1f\x7f]/.test(String(op.rp))) return envelopeRefused()
    pre = masterKey
    transform = "QSBW_UNLOCK_KEY=\"$__mk\" QSBW_UNLOCK_NEW_KEY=\"$" + FIDO_HMAC_ENV + "\" \"$__tool\" add"
      + " --auth master --method fido --cred " + shellQuote(op.cred) + " --rp " + shellQuote(op.rp)
      + " --fido-salt " + saltArg
    verifyOpen = "__vk=\"$" + FIDO_HMAC_ENV + "\"; __verify_opens \"$" + KEYRING_SECRET_ENV + "\""
      + " --via fido --cred " + shellQuote(op.cred) + "; "
  } else if (op.kind === "remove") {
    if (op.method === "pin" || op.method === "fingerprint") {
      transform = "\"$__tool\" remove --method " + op.method
    } else if (op.method === "fido" && ENVELOPE_BASE64_RE.test(String(op.cred || ""))) {
      transform = "\"$__tool\" remove --method fido --cred " + shellQuote(op.cred)
    } else {
      return envelopeRefused()
    }
  } else if (op.kind === "mark-stale") {
    transform = "\"$__tool\" mark-stale"
  } else if (op.kind === "rotate" && op.auth) {
    var auth = op.auth
    var authArgs = ""
    if (auth.kind === "master" || auth.kind === "pin") {
      var authSecret = auth.kind === "master" ? KEYRING_SECRET_ENV : PIN_ENV
      pre = "__ak=\"$(__wrap_key '." + auth.kind + "' \"$" + authSecret + "\")\" || exit $?; "
      authArgs = "QSBW_UNLOCK_KEY=\"$__ak\" "
    } else if (auth.kind === "fido" && ENVELOPE_BASE64_RE.test(String(auth.cred || ""))) {
      authArgs = "QSBW_UNLOCK_KEY=\"$" + FIDO_HMAC_ENV + "\" "
    } else if (auth.kind !== "fingerprint") {
      return envelopeRefused()
    }
    pre += "__s=\"$(__salt)\"; "
      + "__nk=\"$(" + envelopeNewKey("\"$" + NEW_SECRET_ENV + "\"", "__s") + ")\" || exit " + ENVELOPE_EXIT.kdf + "; "
    transform = authArgs + "QSBW_UNLOCK_PASSWORD=\"$" + NEW_SECRET_ENV + "\" QSBW_UNLOCK_NEW_KEY=\"$__nk\" "
      + "\"$__tool\" rotate --auth " + auth.kind
      + (auth.kind === "fido" ? " --auth-cred " + shellQuote(auth.cred) : "")
      + envelopeArgon2Args("__s")
    verifyOpen = "__vk=\"$__nk\"; __verify_opens \"$" + NEW_SECRET_ENV + "\" --via master; "
  } else {
    return envelopeRefused()
  }

  var script = envelopePrelude(tool, account.slot) + "__load; " + pre
    + "__new=\"$(__unseal \"$__sealed\" | " + transform + " | __seal)\" || exit $?; "
    + "__verify_account \"$" + ENVELOPE_ACCOUNT_ID_ENV + "\" \"$" + ENVELOPE_SERVER_ENV + "\"; "
    + verifyOpen
    + "__store"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Run at every start, ahead of other envelope work: undoes what __seal()
// stored before it joined its lines (see there).
//  1. An envelope the keyring still serves with a line break in it is stored
//     again on one line, once the joined form is shown to decrypt. The keyring
//     rewrites its file cleanly, before the next login can refuse it.
//  2. scripts/repair-keyring.sh --auto repairs a default keyring file that
//     already holds one, which gnome-keyring has refused to load.
// `slots` are the accounts whose entries to look at. Prints rejoined=<n>, a
// rejoin_failed=<account> line for each one that would not decrypt or store,
// then the script's file=<status>. No secret leaves the pipes.
function keyringRepairCommand(pluginDir, slots) {
  if (typeof pluginDir !== "string" || pluginDir.charAt(0) !== "/") return envelopeRefused()
  var names = []
  var list = [DEFAULT_ACCOUNT_SLOT].concat(Array.isArray(slots) ? slots : [])
  for (var i = 0; i < list.length; i++) {
    if (!isAccountSlot(list[i])) continue
    var name = keyringEntryName(KEYRING_ENVELOPE, list[i])
    if (names.indexOf(name) < 0) names.push(name)
  }
  var script = "__n=0; "
    + "for __a in " + names.map(shellQuote).join(" ") + "; do "
    + "__v=\"$(secret-tool lookup service " + shellQuote(KEYRING_SERVICE) + " account \"$__a\" 2>/dev/null "
    + "| head -c " + MAX_ENVELOPE_SEALED_BYTES + ")\" || continue; "
    + "case \"$__v\" in *$'\\n'*|*$'\\r'*) ;; *) continue ;; esac; "
    + "__j=\"$(printf '%s' \"$__v\" | tr -d '\\n\\r')\"; __v=''; "
    + "if printf '%s' \"$__j\" | systemd-creds --user decrypt --name=" + shellQuote(ENVELOPE_CREDENTIAL_NAME)
    + " - - >/dev/null 2>&1 && printf '%s' \"$__j\" | secret-tool store --label=" + shellQuote(ENVELOPE_LABEL)
    + " service " + shellQuote(KEYRING_SERVICE) + " account \"$__a\"; "
    + "then __n=$((__n + 1)); else echo \"rejoin_failed=$__a\"; fi; __j=''; "
    + "done; "
    + "echo \"rejoined=$__n\"; "
    + "bash " + shellQuote(pluginDir.replace(/\/+$/, "") + "/scripts/repair-keyring.sh") + " --auto"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// keyringRepairCommand()'s output -> { rejoined, rejoinFailed: [account],
// file: "skipped" | "clean" | "repaired" | "failed" | "unsupported" }. No
// status line means the script died, which counts as failed.
function parseKeyringRepair(raw) {
  var out = { rejoined: 0, rejoinFailed: [], file: "failed" }
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var m = /^(rejoined|rejoin_failed|file)=(.*)$/.exec(lines[i].replace(/\r$/, ""))
    if (!m) continue
    if (m[1] === "rejoined") out.rejoined = Math.max(0, parseInt(m[2], 10) || 0)
    else if (m[1] === "rejoin_failed") out.rejoinFailed.push(m[2])
    else if (/^(skipped|clean|repaired|failed|unsupported)$/.test(m[2])) out.file = m[2]
  }
  return out
}

// Desktop notification after a keyring file repair: gnome-keyring loads a
// refused file cleanly only after a restart (Omarchy has no logout).
function repairedKeyringNoticeCommand() {
  return ["notify-send", "-a", "Bitwarden", "Keyring repaired",
    "Restart the computer to get your saved passwords and keys back."]
}

// -------------------------------------------------------------------------
// Removing a method from every account
// -------------------------------------------------------------------------
//
// The quick-unlock settings are shared switches, but each account's envelope
// holds its own ways in: one left stored for an account not on screen would be
// invisible, since the settings row then reads "off". This removes one method
// from each listed slot's envelope, and that slot's legacy entry for the
// method, in one process queued like any envelope write.
//
// Fingerprint is the exception: its wrap holds the data key in the clear
// (a fingerprint releases no secret), and the key is the envelope's for as
// long as it exists, so a program that read it while fingerprint unlock was
// on could open every later copy of the envelope after the wrap is gone (see
// "How quick unlock stores your password" in the README). So turning
// fingerprint off deletes the envelope of every account that has the wrap,
// PIN and FIDO2 ways in included; the next unlock with the master password
// stores the password again under a new key. An envelope without the wrap is
// left alone, and a wrap removed for any other reason (a setup that was
// canceled as its wrap landed) is a plain `remove`.

// The legacy keyring entry each method used before the envelope.
var LEGACY_ENTRY_FOR_METHOD = { pin: KEYRING_PIN, fingerprint: KEYRING_MASTER, fido: KEYRING_FIDO }
// One wrap per method, except FIDO2 (one per key, at most 16 in the tool).
var MAX_PURGE_ROUNDS = 17

// One slot: remove `method` until none is left (fingerprint: delete the
// envelope). Exits 0 when there is no envelope or nothing to remove; the
// account the envelope names is checked against itself after each write
// (remove needs no account arguments).
function envelopeMethodPurgeScript(tool, slot, method) {
  var present = method === "pin" ? ".pin != null"
    : (method === "fingerprint" ? ".fingerprint == true" : "(.fido | length) > 0")
  var script = envelopePrelude(tool, slot)
    + "for __round in $(seq 1 " + MAX_PURGE_ROUNDS + "); do "
    // libsecret uses exit 1 for absence and for errors (with stderr).
    // FD 3 captures diagnostics separately; the last line carries status
    // and base64-framed stdout, so even newline-only stderr is preserved.
    // No envelope or diagnostics need a temporary file.
    + "__lookup_result=\"$({ __sealed=\"$(secret-tool lookup" + keyringAttributes(keyringEntryName(KEYRING_ENVELOPE, slot))
    + " 2>&3 | head -c " + MAX_ENVELOPE_SEALED_BYTES + ")\"; __lookup_rc=$?; "
    + "printf '\\n%s:%s' \"$__lookup_rc\" \"$(printf '%s' \"$__sealed\" | base64 -w0)\"; } 3>&1)\"; "
    + "__lookup_data=\"${__lookup_result##*$'\\n'}\"; __lookup_error=\"${__lookup_result%$'\\n'*}\"; "
    + "__lookup_rc=\"${__lookup_data%%:*}\"; [ -z \"$__lookup_error\" ] || exit 1; "
    + "__sealed=\"$(printf '%s' \"${__lookup_data#*:}\" | base64 -d)\" || exit 1; "
    + "if [ \"$__lookup_rc\" -eq 1 ] && [ -z \"$__sealed\" ]; then exit 0; fi; "
    + "[ \"$__lookup_rc\" -eq 0 ] && [ -n \"$__sealed\" ] || exit 1; "
    + "__summary=\"$(__unseal \"$__sealed\" | \"$__tool\" inspect)\" || exit " + ENVELOPE_EXIT.unseal + "; "
    + "printf '%s' \"$__summary\" | jq -e " + shellQuote(present) + " >/dev/null; __present_rc=$?; "
    + "case \"$__present_rc\" in 0) ;; 1) exit 0 ;; *) exit 1 ;; esac; "
  if (method === "fingerprint") {
    // The data key is in this wrap in the clear: the whole envelope goes.
    script += keyringClearEntryScript(keyringEntryName(KEYRING_ENVELOPE, slot)) + " || exit 1; exit 0; "
  } else {
    script += "__id=\"$(printf '%s' \"$__summary\" | jq -r '.account.id')\"; "
      + "__server=\"$(printf '%s' \"$__summary\" | jq -r '.account.server')\"; "
    if (method === "fido") {
      script += "__c=\"$(printf '%s' \"$__summary\" | jq -r '.fido[0].cred // empty')\"; "
        + "case \"$__c\" in ''|*[!A-Za-z0-9+/=]*) exit 4 ;; esac; "
        + "__new=\"$(__unseal \"$__sealed\" | \"$__tool\" remove --method fido --cred \"$__c\" | __seal)\" || exit $?; "
    } else {
      script += "__new=\"$(__unseal \"$__sealed\" | \"$__tool\" remove --method " + method + " | __seal)\" || exit $?; "
    }
    script += "__verify_account \"$__id\" \"$__server\"; __store; "
  }
  script += "done; exit 8"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Every listed slot, each in its own shell (an envelope step exits on
// failure); exits 1 if any slot could not be cleared.
function quickUnlockPurgeCommand(tool, slots, method) {
  if (typeof tool !== "string" || tool.charAt(0) !== "/" || !LEGACY_ENTRY_FOR_METHOD[method]) {
    return envelopeRefused()
  }
  var seen = {}
  var list = []
  for (var i = 0; slots && i < slots.length; i++) {
    var slot = slots[i]
    if (typeof slot !== "string" || !isAccountSlot(slot) || seen[slot]) continue
    seen[slot] = true
    list.push(slot)
  }
  var script = "rc=0; "
  for (var j = 0; j < list.length; j++) {
    script += nestedScript(envelopeMethodPurgeScript(tool, list[j], method)) + " || rc=1; "
      // Absent counts as cleared (keyringClearEntryScript()).
      + keyringClearEntryScript(keyringEntryName(LEGACY_ENTRY_FOR_METHOD[method], list[j])) + " || rc=1; "
  }
  script += "exit \"$rc\""
  return ["bash", "-c", script]
}

// Checks a typed master password against the stored one, printing nothing:
// exit 0 when it matches, 3 when it does not, else the envelope step's code
// (10: no envelope). The password is in KEYRING_SECRET_ENV, never argv.
function unlockEnvelopeCheckCommand(tool, account) {
  var open = unlockEnvelopeOpenCommand(tool, account, { kind: "master" })
  if (open[2] === envelopeRefused()[2]) return envelopeRefused()
  return ["bash", "-c", nestedScript(open) + " >/dev/null"]
}

// Quick unlock also needs `argon2` (ships with bitwarden-cli) and a working
// `systemd-creds --user` (systemd 256+), probed with a real throwaway seal.
function quickUnlockPrereqCommand() {
  var script = "if command -v argon2 >/dev/null 2>&1; then echo argon2=1; else echo argon2=0; fi; "
    + "if printf probe | systemd-creds --user encrypt --name=qs-bitwarden-probe - - >/dev/null 2>&1; "
    + "then echo creds=1; else echo creds=0; fi"
  return ["bash", "-c", script]
}

function parseQuickUnlockPrereqs(raw) {
  var text = String(raw || "")
  var argon2 = /^argon2=1$/m.test(text)
  var creds = /^creds=1$/m.test(text)
  var message = ""
  if (!argon2) {
    message = "Quick unlock needs `argon2`, which comes with the Bitwarden CLI package. "
      + "Reinstall bitwarden-cli."
  } else if (!creds) {
    message = "Quick unlock needs `systemd-creds --user` (systemd 256 or later) to seal the "
      + "stored password to this machine, and it is not working here."
  }
  return { argon2: argon2, creds: creds, ready: argon2 && creds, message: message }
}

// Verifies a typed master password with `bw` when there is no envelope to
// check it against. `bw unlock` mints a new session key, which the caller
// adopts.
function bwVerifyPasswordCommand() {
  var script = "bw unlock --passwordenv " + KEYRING_SECRET_ENV + " --raw 2>/dev/null | head -c " + MAX_TOKEN_BYTES
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Legacy migration exits: 0 migrated (legacy entry deleted), 20 no legacy
// entry, 21 envelope for this account will not open with this password (one
// is stale; left alone), else the failing envelope step's code.
var LEGACY_MIGRATION_EXIT = { none: 20, mismatch: 21 }

function legacyMigrationExitCodes() { return LEGACY_MIGRATION_EXIT }

// Moves a legacy entry into the envelope in one shell, so the password never
// reaches QML. The legacy entry is deleted only after the envelope opens
// through the new wrap. The password comes from the legacy entry
// (`passwordFromKeyring`) or is already in KEYRING_SECRET_ENV.
function legacyMigrationCommand(tool, account, legacyAccount, addOp, passwordFromKeyring) {
  if (!envelopeArgsOk(tool, account)) return envelopeRefused()
  var script = ""
  if (passwordFromKeyring) {
    script += "__pw=\"$(" + keyringReadScript(keyringEntryName(legacyAccount, account.slot)) + ")\"; "
      + "[ -n \"$__pw\" ] || exit " + LEGACY_MIGRATION_EXIT.none + "; "
      + "export " + KEYRING_SECRET_ENV + "=\"$__pw\"; unset __pw; "
  } else {
    script += "[ -n \"${" + KEYRING_SECRET_ENV + ":-}\" ] || exit " + LEGACY_MIGRATION_EXIT.none + "; "
  }
  // Is there an envelope, and does this password open it?
  script += nestedScript(unlockEnvelopeOpenCommand(tool, account, { kind: "master" })) + " >/dev/null; __rc=$?; "
    + "case \"$__rc\" in "
    + "0) ;; "
    // None, another account's, or unsealable: this password becomes the envelope.
    + ENVELOPE_EXIT.absent + "|6|" + ENVELOPE_EXIT.unseal + ") "
    + nestedScript(unlockEnvelopeCreateCommand(tool, account)) + " || exit $? ;; "
    + "3) exit " + LEGACY_MIGRATION_EXIT.mismatch + " ;; "
    + "*) exit \"$__rc\" ;; esac; "
    + nestedScript(unlockEnvelopeUpdateCommand(tool, account, addOp)) + " || exit $?; "
    // The update verified the new wrap before storing, so this is safe.
    + "secret-tool clear" + keyringAttributes(keyringEntryName(legacyAccount, account.slot))
    + " >/dev/null 2>&1; exit 0"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function legacyFingerprintMigrationCommand(tool, account) {
  return legacyMigrationCommand(tool, account, KEYRING_MASTER, { kind: "add-fingerprint" }, true)
}

// Run at the PIN unlock that decrypted the blob: password in
// KEYRING_SECRET_ENV, PIN in PIN_ENV.
function legacyPinMigrationCommand(tool, account) {
  return legacyMigrationCommand(tool, account, KEYRING_PIN, { kind: "add-pin" }, false)
}

// -------------------------------------------------------------------------
// FIDO2 through hmac-secret
// -------------------------------------------------------------------------
//
// Uses the existing pam-u2f registration in /etc/fido2/fido2 (rp
// `pam://<hostname>`). `fido2-assert -h` returns the credential's
// hmac-secret, which is the key to the envelope's FIDO wrap; the key requires
// a touch for it. The random client data hash is discarded: only the
// hmac-secret is used.
var FIDO_EXIT = {
  assert: 31,     // fido2-assert failed: no touch in time, a refusal, or a busy key
  noSecret: 32,   // it answered, but without an hmac-secret
  legacyUsed: 40  // unlocked with the old plaintext entry; migration did not finish
}

function fidoExitCodes() { return FIDO_EXIT }

function fidoTargetOk(target) {
  return target && typeof target.device === "string" && /^\/dev\/[A-Za-z0-9_.\/-]+$/.test(target.device)
    && ENVELOPE_BASE64_RE.test(String(target.cred || ""))
    && typeof target.rp === "string" && /^pam:\/\/[A-Za-z0-9.-]+$/.test(target.rp)
}

// One touch; the hmac-secret for `saltExpr` is exported in FIDO_HMAC_ENV,
// never as an argument.
function fidoAssertScript(target, saltExpr) {
  return "__cdh=\"$(head -c 32 /dev/urandom | base64 -w0)\"; "
    + "__out=\"$(printf '%s\\n%s\\n%s\\n%s\\n' \"$__cdh\" " + shellQuote(target.rp) + " "
    + shellQuote(target.cred) + " " + saltExpr + " | timeout 45 fido2-assert -G -h "
    + shellQuote(target.device) + " 2>/dev/null)\" || exit " + FIDO_EXIT.assert + "; "
    + "__hmac=\"$(printf '%s\\n' \"$__out\" | sed -n 5p)\"; unset __out; "
    + "[ -n \"$__hmac\" ] || exit " + FIDO_EXIT.noSecret + "; "
    + "export " + FIDO_HMAC_ENV + "=\"$__hmac\"; unset __hmac; "
}

function fidoNewSaltScript() {
  return "export " + FIDO_SALT_ENV + "=\"$(head -c 32 /dev/urandom | base64 -w0)\"; "
}

// Unlock through an existing FIDO wrap, using its salt.
function fidoUnlockCommand(tool, account, target) {
  if (!envelopeArgsOk(tool, account) || !fidoTargetOk(target)
      || !ENVELOPE_BASE64_RE.test(String(target.salt || ""))) return envelopeRefused()
  var script = fidoAssertScript(target, shellQuote(target.salt))
    + nestedScript(unlockEnvelopeOpenCommand(tool, account, { kind: "fido", cred: target.cred }))
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Adds a FIDO wrap: the typed master password authorizes, one touch gives the
// hmac-secret for a fresh salt. Exit 10: no envelope yet.
function fidoEnrollCommand(tool, account, target) {
  if (!envelopeArgsOk(tool, account) || !fidoTargetOk(target)) return envelopeRefused()
  var script = fidoNewSaltScript() + fidoAssertScript(target, "\"$" + FIDO_SALT_ENV + "\"")
    + nestedScript(unlockEnvelopeUpdateCommand(tool, account,
      { kind: "add-fido", cred: target.cred, rp: target.rp, saltFromEnv: true }))
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// First unlock after upgrading: one touch migrates the legacy plaintext entry
// into a new FIDO wrap and opens through it. If that fails, the legacy
// password is printed anyway with exit 40, and the entry stays.
function fidoLegacyUnlockCommand(tool, account, target) {
  if (!envelopeArgsOk(tool, account) || !fidoTargetOk(target)) return envelopeRefused()
  var migrate = legacyMigrationCommand(tool, account, KEYRING_FIDO,
    { kind: "add-fido", cred: target.cred, rp: target.rp, saltFromEnv: true }, false)
  var script = "__pw=\"$(" + keyringReadScript(keyringEntryName(KEYRING_FIDO, account.slot)) + ")\"; "
    + "[ -n \"$__pw\" ] || exit " + LEGACY_MIGRATION_EXIT.none + "; "
    + fidoNewSaltScript() + fidoAssertScript(target, "\"$" + FIDO_SALT_ENV + "\"")
    + "export " + KEYRING_SECRET_ENV + "=\"$__pw\"; "
    + "if " + nestedScript(migrate) + " >/dev/null; then "
    + nestedScript(unlockEnvelopeOpenCommand(tool, account, { kind: "fido", cred: target.cred }))
    + " && exit 0; fi; "
    + "printf '%s' \"$__pw\"; exit " + FIDO_EXIT.legacyUsed
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// -------------------------------------------------------------------------
// Clear everything on logout
// -------------------------------------------------------------------------
//
// Every entry the plugin has ever written for the account's slot, legacy ones
// included, is cleared regardless of the panel's flags (which reflect
// settings, not the keyring). Other accounts' entries are left alone.
// `secret-tool clear` skips locked matches and exits 1 on absence, so each
// account is searched, unlocked, cleared and searched again; logout succeeds
// only if nothing remains.
var KEYRING_ALL_ACCOUNTS = [KEYRING_ACCOUNT, KEYRING_ENVELOPE, KEYRING_MASTER, KEYRING_FIDO, KEYRING_PIN]

function keyringSearchStateScript(account, resultVar) {
  // Count the output with wc rather than capture it: it contains the secret.
  var attrs = keyringAttributes(account)
  return resultVar + "=$(secret-tool search --all" + attrs
    + " 2>/dev/null | wc -c | tr -d '[:space:]'; "
    + "__keyring_pipe=(\"${PIPESTATUS[@]}\"); "
    + "printf ':%s' \"${__keyring_pipe[0]}\"); "
}

function keyringClearAllCommand(slot) {
  var script = "rc=0; "
  for (var i = 0; i < KEYRING_ALL_ACCOUNTS.length; i++) {
    var entry = keyringEntryName(KEYRING_ALL_ACCOUNTS[i], slot)
    var attrs = keyringAttributes(entry)
    script += keyringSearchStateScript(entry, "__keyring_before")
    script += "__keyring_count=${__keyring_before%%:*}; "
      + "__keyring_search_rc=${__keyring_before##*:}; "
      + "if [ \"$__keyring_search_rc\" -ne 0 ]; then rc=1; "
      + "elif [ \"$__keyring_count\" -gt 0 ]; then "
      + "secret-tool search --all --unlock" + attrs + " >/dev/null 2>&1 || true; "
      + "secret-tool clear" + attrs + " >/dev/null 2>&1 || true; "
    script += keyringSearchStateScript(entry, "__keyring_after")
    script += "__keyring_count=${__keyring_after%%:*}; "
      + "__keyring_search_rc=${__keyring_after##*:}; "
      + "if [ \"$__keyring_search_rc\" -ne 0 ] || [ \"$__keyring_count\" -ne 0 ]; then rc=1; fi; fi; "
  }
  script += "exit \"$rc\""
  return ["bash", "-c", script]
}

// -------------------------------------------------------------------------
// Parsing
// -------------------------------------------------------------------------

function parseStatus(raw) {
  var st = parseJsonObject(raw)
  if (!st) return null
  return {
    authenticated: st.status !== "unauthenticated",
    locked: st.status === "locked",
    unlocked: st.status === "unlocked",
    userEmail: String(st.userEmail || ""),
    userId: String(st.userId || ""),
    lastSync: String(st.lastSync || ""),
    serverUrl: String(st.serverUrl || "")
  }
}

function parseOrganizations(raw) {
  var arr = parseJsonArray(raw)
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var o = arr[i]
    if (!o || typeof o !== "object") continue
    out.push({
      id: String(o.id || ""),
      name: String(o.name || "Organization"),
      status: Number(o.status || 0)
    })
  }
  return out
}

function parseFolders(raw) {
  var arr = parseJsonArray(raw)
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var f = arr[i]
    if (!f || typeof f !== "object") continue
    // Some bw versions list "no folder" as an entry with a null id.
    if (!f.id) continue
    out.push({ id: String(f.id), name: String(f.name || "Folder") })
  }

  out.sort(compareNames)
  return out
}

function folderName(folders, folderId) {
  return nameById(folders, folderId)
}

var ITEM_TYPES = {
  "1": "login",
  "2": "secureNote",
  "3": "card",
  "4": "identity",
  "5": "sshKey"
}

function itemTypeName(type) {
  return ITEM_TYPES[String(type)] || "login"
}

// The same glyphs as the type filter chips.
function itemTypeGlyph(type) {
  var t = itemTypeName(type)
  switch (t) {
    case "login": return "󰌋"      // md-key_variant
    case "secureNote": return "󰈙" // md-file_document
    case "card": return "󰿯"       // md-credit_card
    case "identity": return ""   // fa-user
    case "sshKey": return "󰣀"     // md-ssh
    default: return "󰞀"           // md-shield_half_full
  }
}

var ITEM_TYPE_LABELS = { login: "Login", secureNote: "Secure Note", card: "Card", identity: "Identity", sshKey: "SSH Key" }

function itemTypeLabel(type) {
  var t = itemTypeName(type)
  return ITEM_TYPE_LABELS.hasOwnProperty(t) ? ITEM_TYPE_LABELS[t] : "Item"
}

// -------------------------------------------------------------------------
// Item icons
// -------------------------------------------------------------------------
//
// What Bitwarden's own clients draw beside an item (buildCipherIcon() in
// bitwarden/clients, libs/common/src/vault/icon/build-cipher-icon.ts): a
// login's website icon from the server's icon service, an Android or Apple
// mark for an app URI, a card's brand mark, and the type glyph otherwise.
// Website icons and brand marks follow "Show website icons"; app marks do not.

// Nerd Font Awesome card marks, for the brands Bitwarden draws a mark for and
// the font has one. Maestro, UnionPay and RuPay keep the card glyph.
var CARD_BRAND_GLYPHS = {
  "visa": "",
  "mastercard": "",
  "discover": "",
  "amex": "",
  "jcb": "",
  "diners club": ""
}

function firstItemUri(item) {
  var uris = item && item.uris
  if (!uris || !(uris.length > 0)) return ""
  var first = uris[0]
  if (first && typeof first === "object") first = first.uri
  return first === undefined || first === null ? "" : String(first).trim()
}

// The glyph drawn for an item: under a website icon while it loads, and in its
// place when there is none.
function itemIconGlyph(item, showWebsiteIcons) {
  if (!item) return itemTypeGlyph(1)
  var type = itemTypeName(item.typeCode)
  if (type === "login") {
    var uri = firstItemUri(item).toLowerCase()
    if (uri.indexOf("androidapp://") === 0) return "\u{F0032}" // md-android
    if (uri.indexOf("iosapp://") === 0) return "\u{F0035}"     // md-apple
  } else if (type === "card" && showWebsiteIcons === true) {
    var brand = item.card ? String(item.card.brand || "").toLowerCase() : ""
    if (CARD_BRAND_GLYPHS.hasOwnProperty(brand)) return CARD_BRAND_GLYPHS[brand]
  }
  return itemTypeGlyph(item.typeCode)
}

// The host whose icon Bitwarden would fetch for a login URI, or "" for none.
// Bitwarden's rule: a URI with a dot and no scheme is a website, as is an
// http(s) one with a dot; .onion and .i2p never are. Narrower than its
// hostname parser on purpose: only a plain ASCII host name goes into the
// icon URL, so nothing in a vault entry can shape the request beyond naming
// a host. An address that is only reachable at home or at work is never
// named to the icon service: no IP literal (a last label of digits or 0x hex
// is one to a URL parser), no single-label name, no local-only suffix.
function websiteIconHost(uri) {
  var u = String(uri || "").trim()
  if (!u || u.length > 2048) return ""
  // URL parsers read `\` as `/` in an http(s) authority; this one would not.
  if (u.indexOf("\\") !== -1) return ""
  if (u.indexOf("://") === -1) {
    if (u.indexOf(".") === -1) return ""
    u = "http://" + u
  } else if (!/^https?:\/\//i.test(u) || u.indexOf(".") === -1) {
    return ""
  }
  var m = u.match(/^https?:\/\/(?:[^\/?#@\s]*@)?([^\/?#:\s\\]+)/i)
  if (!m) return ""
  var host = m[1].toLowerCase().replace(/\.$/, "")
  if (host.length > 253) return ""
  if (!/^[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,62}[a-z0-9])?)+$/.test(host)) return ""
  if (/\.(?:onion|i2p)$/.test(host)) return ""
  if (/(?:^|\.)(?:\d+|0x[0-9a-f]*)$/.test(host)) return ""
  if (/\.(?:local|lan|internal|home\.arpa|localhost|test)$/.test(host)) return ""
  return host
}

// The icon service for an account's server, as Bitwarden's environments set
// it: icons.bitwarden.net for the US cloud (and no server set),
// icons.bitwarden.eu for the EU cloud, `<server>/icons` when self-hosted.
// "" when the server address is not one an icon could safely be fetched from.
function iconServiceUrl(serverUrl) {
  var raw = String(serverUrl || "").trim()
  if (!raw) return "https://icons.bitwarden.net"
  if (raw.indexOf("://") === -1) raw = "https://" + raw
  var m = raw.match(/^(https?):\/\/([^\/?#\s\\@]+)([^?#\s\\]*)$/i)
  if (!m) return ""
  var scheme = m[1].toLowerCase()
  var authority = m[2].toLowerCase()
  var host = authority.replace(/:\d+$/, "")
  if (!/^[a-z0-9.-]+$/.test(host) && !/^\[[0-9a-f:.]+\]$/.test(host)) return ""
  if (host === "bitwarden.com" || /\.bitwarden\.com$/.test(host)) return "https://icons.bitwarden.net"
  if (host === "bitwarden.eu" || /\.bitwarden\.eu$/.test(host)) return "https://icons.bitwarden.eu"
  var path = m[3].replace(/\/+$/, "")
  if (!/^[A-Za-z0-9._~\/-]*$/.test(path)) return ""
  return scheme + "://" + authority + path + "/icons"
}

// The website icon to show for an item, or "" for none: logins only, and only
// with "Show website icons" on.
function websiteIconUrl(item, showWebsiteIcons, serverUrl) {
  if (showWebsiteIcons !== true || !isLoginItem(item)) return ""
  var host = websiteIconHost(firstItemUri(item))
  if (!host) return ""
  var base = iconServiceUrl(serverUrl)
  return base ? base + "/" + host + "/icon.png" : ""
}

// -------------------------------------------------------------------------
// Attachments
// -------------------------------------------------------------------------
//
// Attachment metadata comes with `bw list items`; only the bytes are fetched,
// on demand, by attachmentDownloadCommand().

// Arrays stored in a QML `var` and read back are array-like objects for which
// Array.isArray() is false, so lists are duck-typed by length. Capped, since
// the length is the server's claim ({"length": 2e8} would take down the shell).
var MAX_LIST_ENTRIES = 4096

function toList(value) {
  if (Array.isArray(value)) {
    return value.length > MAX_LIST_ENTRIES ? value.slice(0, MAX_LIST_ENTRIES) : value
  }
  if (!value || typeof value !== "object") return []
  var n = value.length
  if (typeof n !== "number" || n < 0 || n !== Math.floor(n)) return []
  if (n > MAX_LIST_ENTRIES) n = MAX_LIST_ENTRIES
  var out = []
  for (var i = 0; i < n; i++) out.push(value[i])
  return out
}

function parseAttachments(raw) {
  var out = []
  var list = toList(raw)
  for (var i = 0; i < list.length; i++) {
    var a = list[i]
    if (!a || !a.id) continue
    out.push({
      id: String(a.id),
      fileName: String(a.fileName || "") || "attachment",
      size: String(a.size || ""),
      sizeName: String(a.sizeName || "") || formatAttachmentSize(a.size)
    })
  }
  return out
}

var ATTACHMENT_UNITS = ["B", "KB", "MB", "GB", "TB"]

// Fallback for attachments without bw's `sizeName`.
function formatAttachmentSize(bytes) {
  // Nothing at all is no size text; zero bytes is a size, and a real one.
  if (bytes === null || bytes === undefined || String(bytes).trim() === "") return ""
  var n = Number(bytes)
  if (!isFinite(n) || n < 0) return ""
  var unit = 0
  while (n >= 1024 && unit < ATTACHMENT_UNITS.length - 1) {
    n = n / 1024
    unit++
  }
  var value = unit === 0
    ? String(Math.round(n))
    : (Math.round(n * 100) / 100).toFixed(2).replace(/\.?0+$/, "")
  return value + " " + ATTACHMENT_UNITS[unit]
}

// Vault file names are untrusted: reduce to an inert basename. Separators and
// control characters are replaced (not stripped, so nothing re-joins into a
// traversal) and leading dots/dashes removed.
function safeAttachmentFileName(raw) {
  var name = String(raw || "")
  name = name.replace(/^.*[\\/]/, "")               // best-effort basename
  name = name.replace(/[\x00-\x1f\x7f\\/]/g, "_")   // the part that guarantees it
  name = name.replace(/^[\s.\-]+/, "").replace(/\s+$/, "")
  if (name.length > 128) {
    var ext = ""
    var dot = name.lastIndexOf(".")
    if (dot > 0 && name.length - dot <= 12) ext = name.slice(dot)
    name = name.slice(0, 128 - ext.length) + ext
  }
  return name || "attachment"
}

function parentDirectory(path) {
  var p = String(path || "")
  var cut = p.lastIndexOf("/")
  if (cut < 0) return ""
  return cut === 0 ? "/" : p.slice(0, cut)
}

function baseName(path) {
  var p = String(path || "")
  var cut = p.lastIndexOf("/")
  return cut < 0 ? p : p.slice(cut + 1)
}

// The decrypted file name travels in the environment: argv is world-readable
// in /proc, and the vault helper passes argv through unchanged.
var ATTACHMENT_NAME_ENV = "QSBW_ATTACHMENT_NAME"

function attachmentDownloadEnv(fileName) {
  var env = {}
  env[ATTACHMENT_NAME_ENV] = safeAttachmentFileName(fileName)
  return env
}

// Claims a free name in argv[1] for the staged file argv[2], reading the name
// from the environment so it never reaches any argv. link() never follows a
// symlink and fails if the name exists, so there is no check-then-write race.
// Without hard links (some removable/FUSE filesystems) the bytes are copied
// into the descriptor that O_EXCL created: rename() could replace an entry
// raced in after the claim. A failed or canceled copy empties that
// descriptor rather than unlink the name, which by then may be another
// file, so it leaves an empty file. The signal handlers go in before the
// claim and act only between copy steps, so no write lands after the
// truncation.
var ATTACHMENT_CLAIM_SCRIPT = [
  "const fs = require(\"fs\");",
  "const dir = process.argv[1], tmp = process.argv[2];",
  "const name = process.env." + ATTACHMENT_NAME_ENV + " || \"\";",
  "const done = p => { process.stdout.write(p); process.exit(0); };",
  "const fail = m => { process.stderr.write(m + \"\\n\"); process.exit(1); };",
  "if (!name || /[\\/\\0]/.test(name) || name === \".\" || name === \"..\") fail(\"Invalid attachment name.\");",
  "const dot = name.lastIndexOf(\".\");",
  "const stem = dot >= 0 ? name.slice(0, dot) : name;",
  "const ext = dot >= 0 ? name.slice(dot) : \"\";",
  "let hardlink = true, cand = null, fd = null, busy = false, stopped = false;",
  "const abandon = code => {",
  "  let emptied = true;",
  "  try { fs.ftruncateSync(fd, 0); } catch (e) { emptied = false; }",
  "  const left = cand.slice(dir.length + 1);",
  "  if (code !== 143) process.stderr.write(\"Could not save into the download folder; \" + (emptied",
  "    ? \"an empty \" + left + \" was left there.\"",
  "    : left + \" there may still hold part of the attachment.\") + \"\\n\");",
  "  process.exit(code);",
  "};",
  // Node runs these from its event loop: never inside the synchronous claim,
  // and while a read or write is in flight only by flagging it.
  "for (const sig of [\"SIGTERM\", \"SIGHUP\", \"SIGINT\"]) process.on(sig, () => {",
  "  if (fd === null) process.exit(143);",
  "  stopped = true;",
  "  if (!busy) abandon(143);",
  "});",
  "for (let n = 0; n <= 999 && cand === null; n++) {",
  "  const c = dir + \"/\" + (n === 0 ? name : stem + \" (\" + n + \")\" + ext);",
  "  if (hardlink) {",
  "    try { fs.linkSync(tmp, c); done(c); }",
  "    catch (e) { if (e.code === \"EEXIST\") continue; hardlink = false; }",
  "  }",
  "  try { fd = fs.openSync(c, \"wx\"); cand = c; }",
  "  catch (e) { if (e.code !== \"EEXIST\") fail(\"Could not save into the download folder.\"); }",
  "}",
  "if (cand === null) fail(\"Could not find a free name in the download folder.\");",
  "let src;",
  "try { src = fs.openSync(tmp, \"r\"); } catch (e) { abandon(1); }",
  "const buf = Buffer.allocUnsafe(1 << 20);",
  "const pump = () => {",
  "  busy = true;",
  "  fs.read(src, buf, 0, buf.length, null, (e, got) => {",
  "    busy = false;",
  "    if (stopped) return abandon(143);",
  "    if (e) return abandon(1);",
  "    if (got === 0) return done(cand);",
  "    put(0, got);",
  "  });",
  "};",
  "const put = (off, got) => {",
  "  busy = true;",
  "  fs.write(fd, buf, off, got - off, null, (e, wrote) => {",
  "    busy = false;",
  "    if (stopped) return abandon(143);",
  "    if (e) return abandon(1);",
  "    if (off + wrote < got) put(off + wrote, got); else pump();",
  "  });",
  "};",
  "pump();"
].join("\n")

// Saves one attachment to the download dir without overwriting (" (1)", ...)
// and prints the final path. Vault ids are quoted; the name comes from
// attachmentDownloadEnv(). The file is staged in a private temp dir and
// claimed by ATTACHMENT_CLAIM_SCRIPT. The declared size is only the server's
// claim; RLIMIT_FSIZE, a timeout and a free-space check bound the transfer.
function attachmentDownloadCommand(attachmentId, itemId, declaredSize) {
  var maxBytes = MAX_ATTACHMENT_BYTES
  var maxMb = Math.round(maxBytes / (1024 * 1024))
  var maxBlocks = Math.ceil(maxBytes / 1024)          // ulimit -f counts 1 KB blocks

  // The declared size reaches the script unquoted, and JS prints huge numbers
  // as "1e+30", which `[ ]` errors on (silently skipping the checks). Clamp
  // anything over the limit to limit + 1 so it is refused.
  var numericSize = Number(declaredSize)
  var sizeKnown = declaredSize !== undefined && declaredSize !== null
    && String(declaredSize).trim() !== "" && isFinite(numericSize) && numericSize >= 0
  var want = sizeKnown ? Math.floor(numericSize) : 0
  if (want > maxBytes) want = maxBytes + 1

  // Unknown size: reserve for the largest allowed transfer.
  var reserveBytes = sizeKnown ? want : maxBytes
  var needKb = Math.ceil((reserveBytes + ATTACHMENT_FREE_SLACK_BYTES) / 1024)

  var script = [
    "set -e",
    // Decrypted bytes stay private, staged and final.
    "umask 077",
    "exec 2> >(head -c " + MAX_STDERR_BYTES + " >&2)",
    "max=" + maxBytes,
    "want=" + want,
    "dir=\"$(xdg-user-dir DOWNLOAD 2>/dev/null || true)\"",
    // xdg-user-dir falls back to $HOME, which is not a download dir.
    "if [ -z \"$dir\" ] || [ \"$dir\" = \"$HOME\" ]; then dir=\"$HOME/Downloads\"; fi",
    "mkdir -p -- \"$dir\"",

    "if [ \"$want\" -gt \"$max\" ]; then",
    "  echo 'Attachment is larger than the " + maxMb + " MB download limit.' >&2; exit 1",
    "fi",

    // A download that fits the limit can still be the one that fills the disk.
    "avail=$(df -Pk -- \"$dir\" 2>/dev/null | awk 'NR==2 {print $4}')",
    "case \"$avail\" in ''|*[!0-9]*) avail='' ;; esac",
    "if [ -n \"$avail\" ] && [ \"$avail\" -lt " + needKb + " ]; then",
    "  echo 'Not enough free space in the download folder.' >&2; exit 1",
    "fi",

    // Staged in the destination dir so link() stays on one filesystem.
    "work=$(mktemp -d -- \"$dir/.qsbw-XXXXXXXX\")",
    "trap 'rm -rf -- \"$work\"' EXIT HUP INT TERM",
    "tmp=\"$work/part\"",

    // RLIMIT_FSIZE stops an oversized write mid-transfer.
    "rc=0",
    "( ulimit -f " + maxBlocks + "; exec timeout " + ATTACHMENT_TIMEOUT_SECS + "s bw get attachment --itemid " + shellQuote(itemId)
      + " --output \"$tmp\" -- " + shellQuote(attachmentId) + " >/dev/null ) || rc=$?",
    "if [ \"$rc\" -ne 0 ]; then",
    "  case \"$rc\" in",
    "    124) echo 'Download timed out.' >&2 ;;",
    "    153) echo 'Attachment exceeded the " + maxMb + " MB download limit.' >&2 ;;",
    "  esac",
    "  exit 1",
    "fi",

    // Backstop in case the rlimit was not applied.
    "got=$(wc -c < \"$tmp\" 2>/dev/null || echo 0)",
    "if [ \"$got\" -gt \"$max\" ]; then",
    "  echo 'Attachment exceeded the " + maxMb + " MB download limit.' >&2; exit 1",
    "fi",

    "out=$(" + NODE_UNCACHED + " -e " + shellQuote(ATTACHMENT_CLAIM_SCRIPT) + " \"$dir\" \"$tmp\")",
    "printf %s \"$out\" | head -c 4096"
  ].join("\n")
  // Its own process group, so canceling on lock reaches bw, timeout and the
  // cleanup trap.
  return supervisedProcessCommand(script)
}

// Opening a saved attachment: the opener and the app it starts keep their
// arguments for the app's lifetime, and argv is world-readable in /proc. They
// get a neutral symlink in the private runtime dir instead, made from a path
// passed in the environment. The extension stays (it picks the app) only when
// it is short and plain. Links live until the runtime dir goes at logout, so
// an app that rereads its file keeps working.
//
// `gio open` detects the type in-process and launches with the link. Only
// without gio does xdg-open run, and its MIME query resolves the link and
// hands the real path to `file` for that moment.
var OPEN_PATH_ENV = "QSBW_OPEN_PATH"

function openPathEnvVar() {
  return OPEN_PATH_ENV
}

var OPEN_LINK_SCRIPT = [
  "const fs = require(\"fs\");",
  "const target = process.env." + OPEN_PATH_ENV + " || \"\";",
  "if (target.charAt(0) !== \"/\" || target.indexOf(\"\\0\") !== -1) process.exit(1);",
  "const base = target.slice(target.lastIndexOf(\"/\") + 1), dot = base.lastIndexOf(\".\");",
  "const ext = dot > 0 && /^\\.[A-Za-z0-9]{1,10}$/.test(base.slice(dot)) ? base.slice(dot) : \"\";",
  "const link = fs.mkdtempSync(process.argv[1] + \"/\") + \"/attachment\" + ext;",
  "fs.symlinkSync(target, link);",
  "process.stdout.write(link);"
].join("\n")

function attachmentOpenCommand() {
  var script = "set -e; umask 077; test -n \"${XDG_RUNTIME_DIR:-}\"; "
  script += "__dir=\"$XDG_RUNTIME_DIR/" + RUNTIME_SUBDIR + "\"; " + privateDirScript("__dir")
  script += "__open=\"$__dir/open\"; " + privateDirScript("__open")
  script += "__link=$(" + NODE_UNCACHED + " -e " + shellQuote(OPEN_LINK_SCRIPT) + " \"$__open\"); "
  script += "if command -v gio >/dev/null 2>&1; then exec env -u " + OPEN_PATH_ENV + " gio open \"$__link\"; fi; "
  script += "exec env -u " + OPEN_PATH_ENV + " xdg-open \"$__link\""
  return ["bash", "-c", script]
}

function loginUris(login) {
  var uris = []
  var rawUris = toList(login.uris)
  for (var i = 0; i < rawUris.length; i++) {
    if (rawUris[i] && rawUris[i].uri) uris.push(String(rawUris[i].uri))
  }
  return uris
}

// A stored match rule as Bitwarden reads it: an integer 0-5, else null.
function uriMatchValue(match) {
  if (match === null || match === undefined || match === "") return null
  var n = Number(match)
  return n === Math.floor(n) && n >= 0 && n <= 5 ? n : null
}

// Every website of a login with its match rule, in stored order. The edit
// form loads the first one's address exactly as stored, so an unchanged save
// matches it (editedUris()).
function loginUriEntries(login) {
  var out = []
  var rawUris = toList(login && login.uris)
  for (var i = 0; i < rawUris.length; i++) {
    var entry = rawUris[i]
    if (!entry || typeof entry !== "object") continue
    out.push({
      uri: entry.uri === undefined || entry.uri === null ? "" : String(entry.uri),
      match: uriMatchValue(entry.match),
      sourceIndex: i
    })
  }
  return out
}

// A card's and an identity's fields, in the order they are read and written.
var CARD_FIELDS = ["cardholderName", "brand", "number", "expMonth", "expYear", "code"]
var IDENTITY_FIELDS = ["title", "firstName", "middleName", "lastName", "username",
  "company", "email", "phone", "ssn", "passportNumber",
  "licenseNumber", "address1", "address2", "address3",
  "city", "state", "postalCode", "country"]

// `keys` of `source` as strings, "" for one it lacks; null without a source.
function stringFields(source, keys) {
  if (!source) return null
  var out = {}
  for (var i = 0; i < keys.length; i++) out[keys[i]] = String(source[keys[i]] || "")
  return out
}

function cardDetail(card) {
  return stringFields(card, CARD_FIELDS)
}

function identityDetail(identity) {
  return stringFields(identity, IDENTITY_FIELDS)
}

function identityFullName(identity) {
  if (!identity) return ""
  return nonEmptyParts([identity.title, identity.firstName, identity.middleName, identity.lastName]).join(" ")
}

function nonEmptyParts(parts) {
  return parts.map(function(part) { return String(part || "").trim() })
    .filter(function(part) { return part !== "" })
}

// Linked fields point at one of the cipher's own fields by Bitwarden's
// LinkedIdType id. Resolve the value for display; linkedId is kept for edits.
function linkedCustomFieldValue(item, linkedId) {
  var it = item || {}
  var login = it.login || {}
  var card = it.card || {}
  var identity = it.identity || {}
  var id = Number(linkedId)
  var values = {
    100: login.username, 101: login.password,
    300: card.cardholderName, 301: card.expMonth, 302: card.expYear,
    303: card.code, 304: card.brand, 305: card.number,
    400: identity.title, 401: identity.middleName,
    402: identity.address1, 403: identity.address2, 404: identity.address3,
    405: identity.city, 406: identity.state, 407: identity.postalCode,
    408: identity.country, 409: identity.company, 410: identity.email,
    411: identity.phone, 412: identity.ssn, 413: identity.username,
    414: identity.passportNumber, 415: identity.licenseNumber,
    416: identity.firstName, 417: identity.lastName,
    418: identityFullName(identity)
  }
  var value = values[id]
  return value === undefined || value === null ? "" : String(value)
}

function linkedCustomFieldIsSensitive(linkedId) {
  var id = Number(linkedId)
  return id === 101 || id === 303 || id === 305
    || id === 412 || id === 414 || id === 415
}

function itemCustomFields(fields, item) {
  var customFields = []
  var rawFields = toList(fields)
  for (var i = 0; i < rawFields.length; i++) {
    var field = rawFields[i]
    if (!field || !field.name) continue
    var type = Number(field.type || 0)
    var linkedId = field.linkedId === undefined || field.linkedId === null
      ? null : Number(field.linkedId)
    customFields.push({
      name: String(field.name || ""),
      // Its position in the item's own `fields`, which the helper's
      // `customField:<index>` names (nameless fields are skipped above).
      index: i,
      // Keep an explicit boolean false.
      value: type === 3
        ? linkedCustomFieldValue(item, linkedId)
        : (field.value === undefined || field.value === null ? "" : String(field.value)),
      type: type, // 0: text, 1: hidden, 2: boolean, 3: linked
      linkedId: linkedId,
      sensitive: type === 1 || (type === 3 && linkedCustomFieldIsSensitive(linkedId))
    })
  }
  return customFields
}

// Bitwarden's CipherRepromptType: 1 is "master password re-prompt", anything
// else none. A number, so views can compare it without coercion.
function repromptValue(value) {
  return Number(value) === 1 ? 1 : 0
}

// `raw` is the JSON text of an item array, or an array already parsed: the
// vault list is parsed once (readSanitizedVault()) and its items handed here
// as an array, not re-serialized to be parsed again on the GUI thread.
function parseItems(raw) {
  var arr = Array.isArray(raw) ? raw : parseJsonArray(raw)
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var it = arr[i]
    if (!it || typeof it !== "object") continue

    var login = it.login || {}
    var uris = loginUris(login)
    var attachments = parseAttachments(it.attachments)
    // From the vault helper: secrets removed, and which ones there were.
    var held = it.qsbwHeld && typeof it.qsbwHeld === "object" ? it.qsbwHeld : null

    var card = it.card || null
    var cardSubtitle = ""
    if (card) {
      var num = String(card.number || "")
      var last4 = num.length >= 4 ? num.slice(-4) : num
      cardSubtitle = (card.brand ? card.brand + " " : "") + (last4 ? "•••• " + last4 : "")
    }

    var identity = it.identity || null
    var identitySubtitle = ""
    if (identity) {
      identitySubtitle = identityFullName(identity) || String(identity.email || "")
    }

    var subtitle = ""
    if (login.username) {
      subtitle = String(login.username)
    } else if (uris.length > 0) {
      subtitle = uris[0].replace(/^https?:\/\//, "").replace(/\/.*$/, "")
    } else if (cardSubtitle) {
      subtitle = cardSubtitle
    } else if (identitySubtitle) {
      subtitle = identitySubtitle
    } else if (it.type === 2) {
      subtitle = "Secure Note"
    }

    out.push({
      id: String(it.id || ""),
      organizationId: it.organizationId ? String(it.organizationId) : null,
      folderId: it.folderId ? String(it.folderId) : null,
      name: String(it.name || "Untitled"),
      type: itemTypeName(it.type),
      typeCode: Number(it.type || 1),
      favorite: Boolean(it.favorite),
      username: String(login.username || ""),
      password: String(login.password || ""),
      hasPassword: Boolean(login.password) || Boolean(held && held.password),
      hasTotp: Boolean(login.totp) || Boolean(held && held.totp),
      totpKey: String(login.totp || ""),
      uris: uris,
      // Master password re-prompt: 1 asks for the master password before
      // anything secret of this item is shown, copied or edited
      // (withReprompt() in Service.qml).
      reprompt: repromptValue(it.reprompt),
      attachments: attachments,
      hasAttachments: attachments.length > 0,
      subtitle: subtitle,
      // So search can match what the subtitle shows (card brand/last four,
      // identity name/email).
      card: cardDetail(it.card),
      identity: identityDetail(it.identity),
      notes: String(it.notes || ""),
      hasNotes: Boolean(it.notes) || Boolean(held && held.notes),
      // Custom fields of an item the helper holds, hidden values already
      // gone: its detail is drawn from the row (publicItemDetail()).
      fields: held ? itemCustomFields(it.fields, it) : [],
      // Dates of the previous passwords the helper holds (the passwords stay
      // there); a row that carries its whole item has them in rawObject.
      historyDates: held && Array.isArray(held.passwordHistory) ? held.passwordHistory.map(String) : [],
      // Which other secrets the helper holds for it (card code, identity
      // numbers), so the detail draws a row for each without the value.
      heldFlags: held,
      // A stripped item is no base for the detail or edit views: they ask the
      // helper for the whole item.
      rawObject: held ? null : it,
      secretsHeld: Boolean(held)
    })
  }

  sortItems(out)

  return out
}

function parseSshKeys(keys) {
  var arr = Array.isArray(keys) ? keys : []
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var it = arr[i]
    if (!it || typeof it !== "object" || !it.id) continue
    var key = it.sshKey || {}
    var publicKey = String(key.publicKey || it.publicKey || "")
    var fingerprint = String(key.fingerprint || key.keyFingerprint || it.fingerprint || it.keyFingerprint || "")
    var raw = {
      id: String(it.id), name: String(it.name || "Untitled"), type: 5,
      organizationId: it.organizationId ? String(it.organizationId) : null,
      folderId: it.folderId ? String(it.folderId) : null,
      favorite: Boolean(it.favorite), reprompt: repromptValue(it.reprompt),
      sshKey: { publicKey: publicKey, fingerprint: fingerprint }
    }
    out.push({ id: String(it.id), organizationId: raw.organizationId, folderId: raw.folderId,
      name: raw.name, type: "sshKey", typeCode: 5, favorite: raw.favorite,
      username: "", password: "", hasPassword: false, hasTotp: false, totpKey: "",
      uris: [], reprompt: raw.reprompt, attachments: [], hasAttachments: false,
      subtitle: fingerprint || publicKey || "SSH Key", notes: "",
      publicKey: publicKey, fingerprint: fingerprint, rawObject: raw })
  }
  sortItems(out)
  return out
}

function parseSanitizedEnvelope(raw) {
  var envelope = null
  try { envelope = JSON.parse(raw) } catch (e) { return null }
  if (!envelope || typeof envelope !== "object" || !Array.isArray(envelope.items) || !Array.isArray(envelope.sshKeys)) return null
  // The capability flag is derived from the key list, so the envelope is read
  // without it. A flag that contradicts the list means the document was not
  // produced by this filter, and the whole read fails closed.
  var expectedCapability = envelope.sshKeys.length > 0 ? "confirmed" : "unconfirmed"
  if (envelope.sshCapability !== undefined && envelope.sshCapability !== expectedCapability) return null
  var sshKeys = parseSshKeys(envelope.sshKeys)
  var items = sortItems(parseItems(envelope.items).concat(sshKeys))
  return {
    items: items,
    sshKeys: sshKeys,
    sshCapability: expectedCapability
  }
}

// The row shown while a save is in flight, built from the payload through
// parseItems so it has the same shape as the real row that replaces it. A
// create gets a provisional id with this prefix (vault ids are UUIDs).
var PENDING_ID_PREFIX = "qsbw-pending:"

function pendingItemId(seed) { return PENDING_ID_PREFIX + String(seed) }
function isPendingItemId(id) { return String(id || "").indexOf(PENDING_ID_PREFIX) === 0 }

// The largest length a list can truthfully have (Number.MAX_SAFE_INTEGER):
// Infinity is its own floor, and would be walked forever.
var MAX_SAFE_LENGTH = 9007199254740991

// Scans the list it is given: toList() would copy it and stop at
// MAX_LIST_ENTRIES, and this is the panel's own list, not a server's claim.
function findItemById(items, id) {
  if (!items || typeof items !== "object") return null
  var n = items.length
  if (typeof n !== "number" || n < 0 || n > MAX_SAFE_LENGTH || n !== Math.floor(n)) return null
  for (var i = 0; i < n; i++) {
    var item = items[i]
    if (item && item.id === id) return item
  }
  return null
}

function optimisticItem(payload, itemId) {
  if (!payload) return null
  var draft = JSON.parse(JSON.stringify(payload))
  draft.id = String(itemId || "")
  draft.object = "item"
  var parsed = parseItems([draft])
  if (parsed.length !== 1) return null
  parsed[0].pending = true
  return parsed[0]
}

// Replace-or-insert by id (or remove, with no replacement), then sort.
function replaceItemById(items, id, replacement) {
  var out = []
  // Like findItemById(): the panel's own list, walked whole. toList() would
  // drop every row past MAX_LIST_ENTRIES from the list a save leaves behind.
  var n = (items && typeof items === "object") ? items.length : 0
  if (typeof n !== "number" || n < 0 || n > MAX_SAFE_LENGTH || n !== Math.floor(n)) n = 0
  var replaced = false
  for (var i = 0; i < n; i++) {
    var existing = items[i]
    if (existing && existing.id === id) {
      if (replacement) out.push(replacement)
      replaced = true
    } else if (existing && typeof existing === "object") {
      // Not a row: compareItems() would throw on it.
      out.push(existing)
    }
  }
  if (!replaced && replacement) out.push(replacement)
  return sortItems(out)
}

function savedUnsanitizedMarker() { return SAVED_UNSANITIZED_MARKER }

// The one item a save printed, as a list row; null if the output is not a
// sanitized envelope holding exactly one item with an id.
function savedItemOf(raw) {
  var envelope = parseSanitizedEnvelope(raw)
  if (!envelope) return null
  var saved = envelope.items.concat(envelope.sshKeys)
  if (saved.length !== 1) return null
  var one = saved[0]
  return one && one.id ? one : null
}

// Puts the item a save returned into the list, once: in place of the row
// under its own id (an edit, or a refresh that listed a new item before its
// save answered) and, on a create, of the provisional row `replacingId`.
// `saved` is the save's output or the row savedItemOf() read from it. null
// if there is no such item; the caller then reloads.
function spliceSavedItem(items, saved, replacingId) {
  var one = saved && typeof saved === "object" ? saved : savedItemOf(saved)
  if (!one || !one.id) return null
  var rest = replacingId && String(replacingId) !== one.id
    ? replaceItemById(items, String(replacingId), null) : items
  return replaceItemById(rest, one.id, one)
}

// The item list and the SSH capability from one parse of the sanitized vault
// read. The panel calls this once per load.
function readSanitizedVault(raw) {
  var envelope = parseSanitizedEnvelope(raw)
  return {
    items: envelope ? envelope.items : [],
    sshCapability: sshCapabilityOf(envelope)
  }
}

function parseItemDetail(raw) {
  return itemDetailFromObject(parseJsonObject(raw))
}

// The list already holds each full cipher as `rawObject`, so the detail view
// is built from it without a slow `bw get item`.
function itemDetailFromObject(it) {
  if (!it || typeof it !== "object") return null

  if (Number(it.type) === 5) {
    var sshKey = it.sshKey || {}
    return { id: String(it.id || ""), organizationId: it.organizationId ? String(it.organizationId) : null,
      folderId: it.folderId ? String(it.folderId) : null, name: String(it.name || "Untitled"),
      type: "sshKey", typeCode: 5, favorite: Boolean(it.favorite), notes: "",
      username: "", password: "", hasPassword: false, hasTotp: false, totpKey: "", uris: [],
      reprompt: repromptValue(it.reprompt), attachments: [],
      hasAttachments: false, card: null, identity: null, fields: [],
      publicKey: String(sshKey.publicKey || it.publicKey || ""),
      fingerprint: String(sshKey.fingerprint || sshKey.keyFingerprint || it.fingerprint || it.keyFingerprint || ""), rawObject: it }
  }

  var login = it.login || {}
  var uris = loginUris(login)
  var attachments = parseAttachments(it.attachments)

  return {
    id: String(it.id || ""),
    organizationId: it.organizationId ? String(it.organizationId) : null,
    folderId: it.folderId ? String(it.folderId) : null,
    name: String(it.name || "Untitled"),
    type: itemTypeName(it.type),
    typeCode: Number(it.type || 1),
    favorite: Boolean(it.favorite),
    notes: String(it.notes || ""),
    username: String(login.username || ""),
    password: String(login.password || ""),
    // The password row's `visible` binding reads this.
    hasPassword: Boolean(login.password),
    hasNotes: Boolean(it.notes),
    hasTotp: Boolean(login.totp),
    totpKey: String(login.totp || ""),
    uris: uris,
    reprompt: repromptValue(it.reprompt),
    attachments: attachments,
    hasAttachments: attachments.length > 0,
    card: cardDetail(it.card),
    identity: identityDetail(it.identity),
    fields: itemCustomFields(it.fields, it),
    passwordHistory: Number(it.type || 1) === 1 ? passwordHistoryEntries(it.passwordHistory, false) : [],
    rawObject: it
  }
}

// A login's previous passwords (Bitwarden's `passwordHistory`), newest first,
// as [{ index, date, password }]. `index` is the entry's position in the
// stored list, which is how the helper names it ("passwordHistory:<index>").
// `raw` is the stored array of { password, lastUsedDate }; with `withheld` it
// is the helper's list of dates alone (the passwords stay in the helper) and
// each password is the WITHHELD stand-in. Undated entries sort last.
function passwordHistoryEntries(raw, withheld) {
  var list = Array.isArray(raw) ? raw : []
  var out = []
  for (var i = 0; i < list.length; i++) {
    var entry = list[i]
    var date = withheld ? entry : (entry && typeof entry === "object" ? entry.lastUsedDate : "")
    var password = ""
    if (withheld) password = WITHHELD
    else if (entry && typeof entry === "object" && entry.password !== undefined && entry.password !== null) password = String(entry.password)
    if (!withheld && password === "") continue
    date = typeof date === "string" ? date : ""
    var ms = Date.parse(date)
    out.push({ index: i, date: date, time: isNaN(ms) ? -Infinity : ms, password: password })
  }
  out.sort(function(a, b) {
    if (a.time !== b.time) return a.time < b.time ? 1 : -1
    // Equal times (or none): the later one in the list is the more recent.
    return b.index - a.index
  })
  return out.map(function(e) { return { index: e.index, date: e.date, password: e.password } })
}

// "YYYY-MM-DD HH:MM" in local time for a history entry; "Unknown date" if the
// stored date does not parse.
function formatHistoryDate(iso) {
  var d = new Date(String(iso || ""))
  if (isNaN(d.getTime())) return "Unknown date"
  var two = function(n) { return (n < 10 ? "0" : "") + n }
  return d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate())
    + " " + two(d.getHours()) + ":" + two(d.getMinutes())
}

// Stands in for a secret in a row of publicItemDetail(): the row is drawn
// (masked) so its buttons can be used; it is never revealed or copied from
// the public view.
var WITHHELD = "\u2022"

// The detail of an item without its secrets: from a list row the helper
// stripped (secretsHeld) or from a loaded detail being closed again. Which
// secrets exist is kept (hasPassword, hasTotp, hasNotes, a row per card code,
// identity number and hidden custom field) so the view still offers them;
// each value is fetched when it is revealed or copied. A row from a helper
// that does not report the card code and identity numbers is drawn with all
// of them, as it cannot say.
function publicItemDetail(src) {
  if (!src || typeof src !== "object") return null
  var unknown = Boolean(src.secretsHeld)
  var flags = src.heldFlags && typeof src.heldFlags === "object" ? src.heldFlags : {}
  var has = function(flag, value) {
    return flags[flag] !== undefined ? Boolean(flags[flag]) : (unknown || value !== "")
  }
  var card = null
  if (src.card) {
    card = cardDetail(src.card)
    if (card.number !== "") card.number = WITHHELD
    card.code = has("cardCode", card.code) ? WITHHELD : ""
  }
  var identity = null
  if (src.identity) {
    identity = identityDetail(src.identity)
    var numbers = ["ssn", "passportNumber", "licenseNumber"]
    for (var n = 0; n < numbers.length; n++) {
      identity[numbers[n]] = has(numbers[n], identity[numbers[n]]) ? WITHHELD : ""
    }
  }
  var fields = toList(src.fields).map(function(f) {
    return { name: f.name, value: f.sensitive ? WITHHELD : f.value, type: f.type,
      linkedId: f.linkedId, sensitive: f.sensitive, index: f.index }
  })
  var attachments = toList(src.attachments)
  return {
    id: String(src.id || ""),
    organizationId: src.organizationId ? String(src.organizationId) : null,
    folderId: src.folderId ? String(src.folderId) : null,
    name: String(src.name || "Untitled"),
    type: src.type,
    typeCode: Number(src.typeCode || 1),
    favorite: Boolean(src.favorite),
    notes: "",
    username: String(src.username || ""),
    password: "",
    hasPassword: Boolean(src.hasPassword),
    hasNotes: Boolean(src.hasNotes) || Boolean(src.notes),
    hasTotp: Boolean(src.hasTotp),
    totpKey: "",
    uris: toList(src.uris),
    reprompt: repromptValue(src.reprompt),
    attachments: attachments,
    hasAttachments: attachments.length > 0,
    card: card,
    identity: identity,
    fields: fields,
    passwordHistory: passwordHistoryEntries(src.historyDates, true),
    rawObject: null,
    secretsWithheld: true
  }
}

// The value `key` names in a detail that holds its secrets (no helper, or an
// item loaded for editing): a field key as the helper names them ("password",
// "notes", "cardNumber", "cardCode", "ssn", "passportNumber", "licenseNumber",
// "customField:<index>"). null if there is none.
function detailSecretValue(detail, key) {
  if (!detail || typeof detail !== "object") return null
  var card = detail.card || {}
  var identity = detail.identity || {}
  var values = {
    password: detail.password, notes: detail.notes,
    cardNumber: card.number, cardCode: card.code,
    ssn: identity.ssn, passportNumber: identity.passportNumber, licenseNumber: identity.licenseNumber
  }
  var value = Object.prototype.hasOwnProperty.call(values, key) ? values[key] : undefined
  if (String(key).indexOf("passwordHistory:") === 0) {
    var at = Number(String(key).slice("passwordHistory:".length))
    var history = toList(detail.passwordHistory)
    for (var h = 0; h < history.length; h++) {
      if (history[h].index === at) value = history[h].password
    }
  }
  if (String(key).indexOf("customField:") === 0) {
    var index = Number(String(key).slice("customField:".length))
    var fields = toList(detail.fields)
    for (var i = 0; i < fields.length; i++) {
      if (fields[i].index === index) value = fields[i].value
    }
  }
  return value === undefined || value === null ? null : String(value)
}

// -------------------------------------------------------------------------
// Filtering and search
// -------------------------------------------------------------------------

function matchesQuery(item, query) {
  if (!query) return true
  var q = String(query).toLowerCase().trim()
  if (!q) return true

  var has = function(value) { return String(value || "").toLowerCase().indexOf(q) !== -1 }
  // Notes of an item that asks for the master password stay out of search;
  // otherwise guessing at them would read what the detail view hides.
  var notesSearchable = Number(item.reprompt) !== 1
  if (has(item.name) || has(item.username) || (notesSearchable && has(item.notes))
      || has(item.publicKey) || has(item.fingerprint)) return true

  // Match what card and identity rows display; for a card number, only the
  // last four digits.
  if (item.card) {
    if (has(item.card.brand) || has(item.card.cardholderName)) return true
    var digits = String(item.card.number || "").replace(/\D/g, "")
    if (digits.length >= 4 && digits.slice(-4).indexOf(q.replace(/\D/g, "")) !== -1
        && q.replace(/\D/g, "") !== "") return true
  }
  if (item.identity) {
    if (has(identityFullName(item.identity)) || has(item.identity.email)
        || has(item.identity.username) || has(item.identity.company)) return true
  }

  // toList: arrays read back from QML are not real arrays.
  var uris = toList(item.uris)
  for (var i = 0; i < uris.length; i++) {
    if (has(uris[i])) return true
  }
  return false
}

function matchesOrganizationFilter(item, organization) {
  if (organization === "personal") return !item.organizationId
  return organization === "all" || item.organizationId === organization
}

function matchesFolderFilter(item, folder) {
  if (folder === "none") return !item.folderId
  return folder === "all" || item.folderId === folder
}

function matchesCategoryFilter(item, category) {
  if (category === "favorite") return Boolean(item.favorite)
  return category === "all" || String(item.type || "").toLowerCase() === String(category || "").toLowerCase()
}

function filterItems(items, query, category, selectedOrg, selectedFolder) {
  if (!Array.isArray(items)) return []
  var q = String(query || "").toLowerCase().trim()
  var cat = String(category || "all").toLowerCase()
  var org = String(selectedOrg || "all")
  var folder = String(selectedFolder || "all")

  var out = []
  for (var i = 0; i < items.length; i++) {
    var it = items[i]
    if (!matchesOrganizationFilter(it, org)) continue
    if (!matchesFolderFilter(it, folder)) continue
    if (!matchesCategoryFilter(it, cat)) continue
    if (q && !matchesQuery(it, q)) continue
    out.push(it)
  }
  return out
}

// -------------------------------------------------------------------------
// Search filter tokens (type:, folder:, org:, has:, is:)
// -------------------------------------------------------------------------
//
// 1Password-style tokens typed into the search box beside free text:
// `type:login folder:"Client Work" has:totp bank`. A token whose key or value
// is not recognized stays in the free text verbatim, so a URL, an SSH
// fingerprint ("SHA256:...") or a folder name that does not exist is still
// searched for as typed. Folder and organization values are names (quoted
// when they hold spaces), matched without case, whole name first, then the
// one name they begin.

var SEARCH_TYPE_ALIASES = {
  login: "login", logins: "login", password: "login", passwords: "login",
  card: "card", cards: "card", creditcard: "card",
  note: "secureNote", notes: "secureNote", securenote: "secureNote", "secure-note": "secureNote",
  identity: "identity", identities: "identity", id: "identity",
  ssh: "sshKey", sshkey: "sshKey", "ssh-key": "sshKey", key: "sshKey", keys: "sshKey"
}

var SEARCH_TYPE_LABELS = {
  login: "Logins", card: "Cards", secureNote: "Notes", identity: "Identities", sshKey: "SSH keys"
}

var SEARCH_FAVORITE_WORDS = { fav: true, favs: true, favorite: true, favorites: true, favourite: true,
  favourites: true, starred: true }

// The query split at whitespace outside double quotes, each piece with where
// it starts and ends in the raw text.
function tokenizeSearchQuery(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw)
  var out = []
  var i = 0
  while (i < text.length) {
    while (i < text.length && /\s/.test(text[i])) i++
    if (i >= text.length) break
    var start = i
    var quoted = false
    while (i < text.length && (quoted || !/\s/.test(text[i]))) {
      if (text[i] === "\"") quoted = !quoted
      i++
    }
    out.push({ text: text.slice(start, i), start: start, end: i })
  }
  return out
}

function unquoteSearchValue(value) {
  var v = String(value || "")
  if (v.length >= 1 && v[0] === "\"") v = v.slice(1)
  if (v.length >= 1 && v[v.length - 1] === "\"") v = v.slice(0, -1)
  return v.trim()
}

// The entry of `entries` (folders or organizations) named `name`: the whole
// name without case, else the only one whose name begins with it.
function resolveSearchName(entries, name) {
  var want = String(name || "").toLowerCase()
  if (!want) return null
  var list = toList(entries)
  var prefixed = []
  for (var i = 0; i < list.length; i++) {
    var entry = list[i]
    if (!entry || !entry.id) continue
    var entryName = String(entry.name || "").toLowerCase()
    if (entryName === want) return entry
    if (entryName.indexOf(want) === 0) prefixed.push(entry)
  }
  return prefixed.length === 1 ? prefixed[0] : null
}

// One piece of the query as a token, or null when it is free text.
function searchToken(piece, folders, organizations) {
  var m = /^([A-Za-z]+):([\s\S]+)$/.exec(piece.text)
  if (!m) return null
  var key = m[1].toLowerCase()
  var value = unquoteSearchValue(m[2])
  var lower = value.toLowerCase()
  if (!lower) return null
  var token = function(kind, tokenValue, label) {
    return { raw: piece.text, kind: kind, value: tokenValue, label: label, start: piece.start, end: piece.end }
  }
  if (key === "type" || key === "is") {
    if (SEARCH_TYPE_ALIASES[lower]) {
      var type = SEARCH_TYPE_ALIASES[lower]
      return token("type", type, SEARCH_TYPE_LABELS[type])
    }
    if (key === "is" && SEARCH_FAVORITE_WORDS[lower]) return token("favorite", true, "Favorites")
    return null
  }
  if (key === "fav" || key === "favorite" || key === "favourite") {
    return lower === "true" || lower === "yes" || lower === "1" ? token("favorite", true, "Favorites") : null
  }
  if (key === "has") {
    if (lower === "totp" || lower === "otp" || lower === "2fa" || lower === "mfa") return token("hasTotp", true, "Has TOTP")
    if (lower === "attachment" || lower === "attachments" || lower === "file" || lower === "files") {
      return token("hasAttachment", true, "Has attachment")
    }
    if (lower === "history" || lower === "oldpassword" || lower === "oldpasswords") {
      return token("hasHistory", true, "Has password history")
    }
    return null
  }
  if (key === "folder") {
    if (lower === "none" || lower === "no" || lower === "unfiled") return token("folder", "none", "No folder")
    var folder = resolveSearchName(folders, value)
    return folder ? token("folder", String(folder.id), "Folder: " + String(folder.name)) : null
  }
  if (key === "org" || key === "organization" || key === "organisation") {
    if (lower === "personal" || lower === "mine" || lower === "me" || lower === "none") {
      return token("org", "personal", "Personal vault")
    }
    var org = resolveSearchName(organizations, value)
    return org ? token("org", String(org.id), "Org: " + String(org.name)) : null
  }
  return null
}

// { textQuery, tokens, filters } for the search box's text. textQuery is what
// is left once the tokens are taken out (the raw text, trimmed, when there
// are none); filters holds the last token of each kind, null where none.
function parseSearchQuery(rawQuery, folders, organizations) {
  var raw = String(rawQuery === undefined || rawQuery === null ? "" : rawQuery)
  var filters = { type: null, folder: null, org: null, hasTotp: false, hasAttachment: false, hasHistory: false,
    favoriteOnly: false }
  var tokens = []
  var pieces = tokenizeSearchQuery(raw)
  for (var i = 0; i < pieces.length; i++) {
    var token = searchToken(pieces[i], folders, organizations)
    if (!token) continue
    tokens.push(token)
    if (token.kind === "type") filters.type = token.value
    else if (token.kind === "folder") filters.folder = token.value
    else if (token.kind === "org") filters.org = token.value
    else if (token.kind === "hasTotp") filters.hasTotp = true
    else if (token.kind === "hasAttachment") filters.hasAttachment = true
    else if (token.kind === "hasHistory") filters.hasHistory = true
    else if (token.kind === "favorite") filters.favoriteOnly = true
  }
  if (tokens.length === 0) return { textQuery: raw.trim(), tokens: tokens, filters: filters }
  var text = ""
  var at = 0
  for (var t = 0; t < tokens.length; t++) {
    text += raw.slice(at, tokens[t].start) + " "
    at = tokens[t].end
  }
  text += raw.slice(at)
  return { textQuery: text.replace(/\s+/g, " ").trim(), tokens: tokens, filters: filters }
}

function searchFiltersActive(filters) {
  return Boolean(filters && (filters.type || filters.folder || filters.org
    || filters.hasTotp || filters.hasAttachment || filters.hasHistory || filters.favoriteOnly))
}

// Whether a list row is a login with previous passwords, as its detail's
// "Password history" counts them: the dates the helper holds, else the
// row's own item (entries without a password dropped).
function itemHasPasswordHistory(it) {
  if (!it || Number(it.typeCode) !== 1) return false
  if (toList(it.historyDates).length > 0) return true
  return Boolean(it.rawObject) && passwordHistoryEntries(it.rawObject.passwordHistory, false).length > 0
}

// The items the structured part of a parsed query lets through.
function applySearchFilters(items, filters) {
  var list = toList(items)
  if (!searchFiltersActive(filters)) return list
  var out = []
  for (var i = 0; i < list.length; i++) {
    var it = list[i]
    if (!it) continue
    if (filters.type && !matchesCategoryFilter(it, filters.type)) continue
    if (filters.folder && !matchesFolderFilter(it, filters.folder)) continue
    if (filters.org && !matchesOrganizationFilter(it, filters.org)) continue
    if (filters.hasTotp && !it.hasTotp) continue
    if (filters.hasAttachment && !(it.hasAttachments || toList(it.attachments).length > 0)) continue
    if (filters.hasHistory && !itemHasPasswordHistory(it)) continue
    if (filters.favoriteOnly && !it.favorite) continue
    out.push(it)
  }
  return out
}

// The query with its `index`th token taken out, by the token's place in the
// text (a string replace would take out an earlier copy of the same words).
function removeSearchToken(rawQuery, index, folders, organizations) {
  var raw = String(rawQuery === undefined || rawQuery === null ? "" : rawQuery)
  var tokens = parseSearchQuery(raw, folders, organizations).tokens
  var token = tokens[Number(index)]
  if (!token) return raw
  var before = raw.slice(0, token.start).replace(/\s+$/, "")
  var after = raw.slice(token.end).replace(/^\s+/, "")
  return before + (before !== "" && after !== "" ? " " : "") + after
}

// Filter assist: what the search box offers below it.

var SEARCH_SUGGESTION_LIMIT = 6
var SEARCH_FILTER_WORD = /^(type|is|has|folder|org):([\s\S]*)$/i

var SEARCH_TYPE_COMPLETIONS = ["login", "card", "note", "identity", "ssh"]

// A folder or organization name as the value of its token, quoted when it
// holds spaces; "" when typing it would not select exactly that entry (a
// quote in the name, a reserved word, a duplicate name).
function searchNameValue(key, entry, folders, organizations) {
  var name = String(entry.name || "")
  if (!name || name.indexOf("\"") !== -1) return ""
  var value = /\s/.test(name) ? "\"" + name + "\"" : name
  var token = searchToken({ text: key + ":" + value, start: 0, end: 0 }, folders, organizations)
  return token && token.value === String(entry.id) ? value : ""
}

function searchCompletionCandidates(key, folders, organizations) {
  var out = []
  function add(value, label, words) {
    out.push({ insert: key + ":" + value + " ", label: label, words: words })
  }
  if (key === "type" || key === "is") {
    if (key === "is") add("fav", "\u2605 Fav", ["fav", "favorite", "starred"])
    for (var t = 0; t < SEARCH_TYPE_COMPLETIONS.length; t++) {
      var word = SEARCH_TYPE_COMPLETIONS[t]
      add(word, SEARCH_TYPE_LABELS[SEARCH_TYPE_ALIASES[word]], [word, SEARCH_TYPE_ALIASES[word].toLowerCase()])
    }
  } else if (key === "has") {
    add("totp", "Has TOTP", ["totp", "otp", "2fa", "mfa"])
    add("attachment", "Has attachment", ["attachment", "file"])
    add("history", "Has password history", ["history", "oldpassword"])
  } else {
    var folderKey = key === "folder"
    if (folderKey) add("none", "No folder", ["none", "unfiled"])
    else add("personal", "Personal vault", ["personal", "mine"])
    var list = toList(folderKey ? folders : organizations)
    for (var i = 0; i < list.length; i++) {
      if (!list[i] || !list[i].id) continue
      var value = searchNameValue(key, list[i], folders, organizations)
      if (value) add(value, String(list[i].name), [String(list[i].name).toLowerCase()])
    }
  }
  return out
}

// The word being typed at the end of the query, or null after a space. An
// open quote keeps its spaces in the word.
function searchActiveWord(raw) {
  var pieces = tokenizeSearchQuery(raw)
  var last = pieces[pieces.length - 1]
  return last && last.end === raw.length ? last : null
}

// What to offer for the query: quick starters (`starter`) when no word is
// being typed, completions of a type:, is:, has:, folder: or org: word, else
// nothing. Each is { label, insert }; `keepTyping` leaves the word open.
function searchFilterSuggestions(rawQuery, folders, organizations) {
  var raw = String(rawQuery === undefined || rawQuery === null ? "" : rawQuery)
  var word = searchActiveWord(raw)
  if (!word) {
    var starters = [
      { label: "Logins", insert: "type:login " },
      { label: "SSH", insert: "type:ssh " },
      { label: "Cards", insert: "type:card " },
      { label: "2FA", insert: "has:totp " },
      { label: "\u2605 Fav", insert: "is:fav " }
    ]
    if (toList(folders).some(function(f) { return f && f.id })) {
      starters.push({ label: "Folder\u2026", insert: "folder:", keepTyping: true })
    }
    return starters.map(function(s) { s.starter = true; return s })
  }
  var m = SEARCH_FILTER_WORD.exec(word.text)
  if (!m) return []
  var typed = unquoteSearchValue(m[2]).toLowerCase()
  var candidates = searchCompletionCandidates(m[1].toLowerCase(), folders, organizations)
  var starts = []
  var holds = []
  for (var i = 0; i < candidates.length; i++) {
    var words = candidates[i].words
    var entry = { label: candidates[i].label, insert: candidates[i].insert }
    if (words.some(function(w) { return w.indexOf(typed) === 0 })) starts.push(entry)
    else if (words.some(function(w) { return w.indexOf(typed) !== -1 })) holds.push(entry)
  }
  return starts.concat(holds).slice(0, SEARCH_SUGGESTION_LIMIT)
}

// The query with the suggestion in place of the filter word being typed, or
// else added after what is there.
function applySearchFilterSuggestion(rawQuery, suggestion) {
  var raw = String(rawQuery === undefined || rawQuery === null ? "" : rawQuery)
  if (!suggestion || !suggestion.insert) return raw
  var active = searchActiveWord(raw)
  var word = active && SEARCH_FILTER_WORD.test(active.text) ? active : null
  var head = word ? raw.slice(0, word.start) : raw
  if (!word && head !== "" && !/\s$/.test(head)) head += " "
  return head + suggestion.insert
}

// -------------------------------------------------------------------------
// Recently used items and the Quick Access order
// -------------------------------------------------------------------------

function recentItemLimit() { return 8 }

// `ids` with `id` moved to the front, at most `max` long. Ids only: what an
// item is called is read from the list when the recents are shown.
function rememberRecentId(ids, id, max) {
  var want = String(id === undefined || id === null ? "" : id)
  var limit = Number(max) > 0 ? Math.floor(Number(max)) : recentItemLimit()
  var list = toList(ids)
  if (!want) return list.slice(0, limit)
  var out = [want]
  for (var i = 0; i < list.length && out.length < limit; i++) {
    if (String(list[i]) !== want) out.push(String(list[i]))
  }
  return out
}

// Quick Access with nothing typed: the window's suggestions, then the items
// used most recently, then the rest with favorites first. Each item once;
// suggested and recent rows are copies marked isSuggested / isRecent.
function quickAccessOrder(list, suggested, recentIds) {
  var base = toList(list)
  var seen = {}
  var out = []
  var sugg = toList(suggested)
  for (var s = 0; s < sugg.length; s++) {
    if (!sugg[s] || seen[sugg[s].id]) continue
    seen[sugg[s].id] = true
    out.push(Object.assign({}, sugg[s], { isSuggested: true }))
  }
  var byId = {}
  for (var b = 0; b < base.length; b++) if (base[b]) byId[base[b].id] = base[b]
  var recent = toList(recentIds)
  for (var r = 0; r < recent.length; r++) {
    var row = byId[String(recent[r])]
    if (!row || seen[row.id]) continue
    seen[row.id] = true
    out.push(Object.assign({}, row, { isRecent: true }))
  }
  var others = []
  for (var i = 0; i < base.length; i++) {
    var it = base[i]
    if (!it || seen[it.id]) continue
    if (it.favorite) out.push(it)
    else others.push(it)
  }
  return out.concat(others)
}

// Returns "" when the form is savable, or the reason it is not.
function validateItemForm(name, organizationId, collectionIds, customFields) {
  if (!String(name || "").trim()) return "Item title is required"
  var isOrg = organizationId && organizationId !== "personal" && organizationId !== "all"
  if (isOrg && (!Array.isArray(collectionIds) || collectionIds.length === 0)) {
    return "Pick at least one collection for an organization item"
  }
  var fields = toList(customFields)
  for (var i = 0; i < fields.length; i++) {
    if (!fields[i] || !String(fields[i].name || "").trim()) {
      return "Custom field " + (i + 1) + " needs a label"
    }
  }
  return ""
}

// A fixed-length mask: repeating a dot per character showed a hidden
// value's length (up to 16), which narrows a short password or a PIN.
var MASK = "••••••••"

function maskString(str) {
  if (!str) return ""
  return MASK
}

// No local password generator: Math.random() is not a CSPRNG. Passwords come
// from `bw generate` via generateCommand().

// -------------------------------------------------------------------------
// Create and edit payloads
// -------------------------------------------------------------------------

function selectedOrganizationId(organizationId) {
  if (!organizationId || organizationId === "personal" || organizationId === "all") return null
  return String(organizationId)
}

function selectedFolderId(folderId) {
  if (!folderId || folderId === "all" || folderId === "none") return null
  return String(folderId)
}

function selectedCollectionIds(collectionIds) {
  if (!Array.isArray(collectionIds) || collectionIds.length === 0) return null
  return collectionIds.slice()
}

// A form value written over a stored one. A value the form did not change is
// written back exactly as stored (an unchanged edit or a rename must not
// alter anything), including a stored null behind an empty box. A changed one
// is normalized by `clean`.
function formValue(stored, typed, clean) {
  var value = typed === undefined || typed === null ? "" : String(typed)
  var had = stored === undefined || stored === null ? "" : String(stored)
  if (value === had) return stored === undefined ? value : stored
  return clean ? clean(value) : value
}

function trimmedText(value) { return value.trim() }

function trimmedOrNull(value) {
  var t = value.trim()
  return t ? t : null
}

// The password is never trimmed: edge spaces can be part of it.
function updateLoginFields(login, username, password, totp) {
  login.username = formValue(login.username, username, trimmedText)
  login.password = formValue(login.password, password, null)
  login.totp = formValue(login.totp, totp, trimmedOrNull)
}

// The websites an edit writes. The form edits the first one as a single field
// (`typed`); every other website, and every match rule, is kept. Only clearing
// the field drops the first website, and a changed address keeps its match
// rule: a reset to the default would widen browser-extension autofill.
function editedUris(stored, typed) {
  var text = typed === undefined || typed === null ? "" : String(typed)
  var kept = toList(stored).filter(function(u) { return u && typeof u === "object" })
  if (kept.length === 0) {
    var t = text.trim()
    if (!t) return stored === undefined ? [] : stored
    return [{ match: null, uri: t }]
  }
  var first = kept[0]
  if (text === String(first.uri === undefined || first.uri === null ? "" : first.uri)) return kept
  if (!text.trim()) return kept.slice(1)
  var replaced = shallowCopy(first)
  replaced.match = first.match === undefined ? null : first.match
  replaced.uri = text.trim()
  return [replaced].concat(kept.slice(1))
}

// A card's or identity's form fields, for create and edit. Absent fields are
// written as "" (not left undefined) so a cleared box clears the value.
function writeTypeFields(target, fields, keys) {
  var f = fields || {}
  for (var i = 0; i < keys.length; i++) {
    target[keys[i]] = formValue(target[keys[i]], f[keys[i]], trimmedText)
  }
}

function updateCardFields(card, fields) {
  writeTypeFields(card, fields, CARD_FIELDS)
}

function updateIdentityFields(identity, fields) {
  writeTypeFields(identity, fields, IDENTITY_FIELDS)
}

// Drops form-only state and writes values as Bitwarden clients do: booleans as
// "true"/"false", linked fields as a linkedId with a null value.
function customFieldsPayload(fields) {
  var raw = toList(fields)
  var out = []
  for (var i = 0; i < raw.length; i++) {
    var field = raw[i]
    if (!field || !String(field.name || "").trim()) continue
    var type = Number(field.type)
    if (type < 0 || type > 3 || isNaN(type)) type = 0
    var clean = { name: String(field.name), type: type }
    if (type === 3) {
      clean.value = null
      if (field.linkedId !== undefined && field.linkedId !== null) {
        clean.linkedId = Number(field.linkedId)
      }
    } else if (type === 2) {
      clean.value = field.value === true || String(field.value).toLowerCase() === "true"
        ? "true" : "false"
    } else {
      clean.value = field.value === undefined || field.value === null ? "" : String(field.value)
    }
    out.push(clean)
  }
  return out
}

// `typeFields` holds the card or identity fields as one object.
function buildCreatePayload(typeCode, name, username, password, totp, uri, notes, favorite, organizationId, folderId, collectionIds, typeFields, customFields) {
  if (Number(typeCode) === 5) return null
  var payload = {
    type: Number(typeCode || 1),
    name: String(name || "Untitled").trim(),
    // Notes are kept as typed: trailing newlines are content.
    notes: String(notes === undefined || notes === null ? "" : notes),
    favorite: Boolean(favorite),
    organizationId: selectedOrganizationId(organizationId),
    folderId: selectedFolderId(folderId)
  }

  // Org items need at least one collection; omit the key when none are chosen.
  var collections = selectedCollectionIds(collectionIds)
  if (payload.organizationId && collections) payload.collectionIds = collections

  if (Number(typeCode) === 1) { // Login
    var login = {}
    updateLoginFields(login, username, password, totp)
    login.uris = editedUris(undefined, uri)
    payload.login = login
  } else if (Number(typeCode) === 2) { // Secure Note
    payload.secureNote = { type: 0 }
  } else if (Number(typeCode) === 3) { // Card
    payload.card = {}
    updateCardFields(payload.card, typeFields)
  } else if (Number(typeCode) === 4) { // Identity
    payload.identity = {}
    updateIdentityFields(payload.identity, typeFields)
  }

  if (customFields !== undefined) payload.fields = customFieldsPayload(customFields)

  return payload
}

// The payload is the stored item with the form written over it; anything the
// form did not change is written back exactly as stored (formValue()).
function buildEditPayload(existingItem, name, username, password, totp, uri, notes, favorite, organizationId, folderId, collectionIds, typeFields, customFields) {
  if (existingItem && (Number(existingItem.typeCode || existingItem.type) === 5
      || (existingItem.rawObject && Number(existingItem.rawObject.type) === 5))) return null
  var payload = existingItem && existingItem.rawObject ? JSON.parse(JSON.stringify(existingItem.rawObject)) : {}
  payload.name = formValue(payload.name, String(name || "Untitled"), trimmedText)
  // Never trimmed: a note's trailing newlines are content.
  payload.notes = formValue(payload.notes, notes, null)
  payload.favorite = Boolean(favorite)
  // Assign and clear: personal/none must move the item out.
  payload.organizationId = selectedOrganizationId(organizationId)
  payload.folderId = selectedFolderId(folderId)

  if (payload.organizationId) {
    payload.collectionIds = selectedCollectionIds(collectionIds) || payload.collectionIds || []
  } else {
    delete payload.collectionIds
  }

  // The payload is a clone of the stored item, so each branch writes only its
  // own type's fields. `&& typeFields` matters: the writers set every key, so
  // calling one without fields would blank a card or identity on rename.
  if (payload.type === 1 || !payload.type) {
    if (!payload.login) payload.login = {}
    updateLoginFields(payload.login, username, password, totp)
    payload.login.uris = editedUris(payload.login.uris, uri)
  } else if (payload.type === 3 && typeFields) {
    if (!payload.card) payload.card = {}
    updateCardFields(payload.card, typeFields)
  } else if (payload.type === 4 && typeFields) {
    if (!payload.identity) payload.identity = {}
    updateIdentityFields(payload.identity, typeFields)
  }

  // undefined leaves the cloned fields alone; any array (even empty) replaces them.
  if (customFields !== undefined) payload.fields = customFieldsPayload(customFields)

  return payload
}

// -------------------------------------------------------------------------
// Context matching
// -------------------------------------------------------------------------
//
// Hyprland exposes only a window's class and title (no tab URL), so the site
// is inferred from the title, refusing to guess when it says nothing useful.

// Labels that carry no identity; ignored in titles and item names.
var GENERIC_LABELS = {
  "www": 1, "www2": 1, "web": 1, "app": 1, "apps": 1, "mobile": 1, "my": 1,
  "secure": 1, "login": 1, "signin": 1, "sign": 1, "logon": 1, "auth": 1,
  "oauth": 1, "sso": 1, "idp": 1, "account": 1, "accounts": 1, "portal": 1,
  "admin": 1, "dash": 1, "dashboard": 1, "console": 1, "home": 1, "welcome": 1,
  "overview": 1, "page": 1, "site": 1, "online": 1, "cloud": 1, "server": 1,
  "service": 1, "services": 1, "api": 1, "cdn": 1, "static": 1, "assets": 1,
  "local": 1, "localhost": 1, "localdomain": 1, "internal": 1, "intranet": 1,
  "lan": 1, "dev": 1, "test": 1, "staging": 1, "prod": 1, "the": 1, "and": 1,
  "for": 1, "with": 1, "your": 1, "new": 1, "inbox": 1, "settings": 1
}

// Accepted hostname suffixes. A closed list, so "config.json" or "v1.2" is not
// read as a domain.
var TLDS = {
  "com": 1, "org": 1, "net": 1, "edu": 1, "gov": 1, "mil": 1, "int": 1,
  "io": 1, "co": 1, "ai": 1, "app": 1, "dev": 1, "me": 1, "tv": 1, "cc": 1,
  "info": 1, "biz": 1, "name": 1, "pro": 1, "xyz": 1, "online": 1, "site": 1,
  "shop": 1, "store": 1, "tech": 1, "cloud": 1, "page": 1, "blog": 1, "wiki": 1,
  "news": 1, "media": 1, "email": 1, "chat": 1, "social": 1, "games": 1,
  "software": 1, "systems": 1, "network": 1, "digital": 1, "finance": 1,
  "bank": 1, "money": 1, "health": 1, "life": 1, "world": 1, "space": 1,
  "link": 1, "click": 1, "one": 1, "run": 1, "sh": 1, "gg": 1, "fm": 1,
  "to": 1, "ly": 1, "us": 1, "uk": 1, "ca": 1, "au": 1, "nz": 1, "de": 1,
  "fr": 1, "es": 1, "it": 1, "nl": 1, "be": 1, "ch": 1, "at": 1, "se": 1,
  "no": 1, "dk": 1, "fi": 1, "pl": 1, "cz": 1, "pt": 1, "ie": 1, "gr": 1,
  "ru": 1, "ua": 1, "tr": 1, "il": 1, "in": 1, "jp": 1, "cn": 1, "kr": 1,
  "hk": 1, "tw": 1, "sg": 1, "my": 1, "id": 1, "th": 1, "vn": 1, "ph": 1,
  "br": 1, "mx": 1, "ar": 1, "cl": 1, "za": 1, "eu": 1,
  // Non-public suffixes that still appear on self-hosted LAN services.
  "local": 1, "lan": 1, "home": 1, "internal": 1, "arpa": 1, "localdomain": 1
}

// Second-level suffixes, only when a third label follows (bbc.co.uk -> bbc).
var MULTI_SLD = { "co": 1, "com": 1, "net": 1, "org": 1, "ac": 1, "gov": 1, "edu": 1, "or": 1, "ne": 1 }

// Title words that stand for a different registrable name.
var BRAND_ALIASES = {
  "gmail": "google", "googlemail": "google", "youtube": "google",
  "hotmail": "microsoft", "outlook": "microsoft", "live": "microsoft",
  "onedrive": "microsoft", "office": "microsoft", "microsoft365": "microsoft",
  "icloud": "apple", "appleid": "apple",
  "fb": "facebook", "messenger": "facebook", "instagram": "facebook"
}

var BROWSER_CLASS_RE = /chrome|chromium|firefox|brave|zen|vivaldi|edge|opera|epiphany|qutebrowser|librewolf|floorp|waterfox|thorium|helium/i
var TERMINAL_CLASS_RE = /foot|alacritty|kitty|ghostty|terminal|konsole|wezterm|xterm|rxvt|tilix|st-256color/i
var SHELL_CLASS_RE = /^(quickshell|omarchy|omarchy-shell|omarchy-menu)$/i
var REMOTE_SESSION_RE = /(?:^|\s)(?:ssh|mosh|sftp)\s+(?:-\S+\s+)*(?:[a-zA-Z0-9_.-]+@)?([a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+)/i

var BROWSER_BRAND_RE = /\s*[-—–|·•]\s*(Google Chrome|Chromium|Mozilla Firefox|Firefox Developer Edition|Firefox|Brave(?:\s*Browser)?|Zen(?:\s*Browser)?|Vivaldi|Microsoft.​Edge|Microsoft Edge|Edge|Opera(?:\s*GX)?|LibreWolf|Floorp|Waterfox|Thorium|Helium|Epiphany|GNOME Web|qutebrowser)\s*$/i

var TITLE_SEPARATOR_RE = /\s*[|·•—–]\s*|\s+[-]\s+|\s*::\s*/

// Only this much of a title is examined: matching runs over it per vault item,
// and a page controls its own title length.
var MAX_TITLE_CHARS = 512

// Strip browser chrome: brand suffixes, counters, media and private markers,
// leading sign-in verbs.
function stripTitleNoise(title) {
  var t = String(title || "").trim()
  t = t.replace(BROWSER_BRAND_RE, "").trim()
  t = t.replace(/\s*[-—–|]?\s*\((?:Private Browsing|Incognito|Private)\)\s*$/i, "").trim()
  t = t.replace(/\s*[-—–|]\s*(?:Audio playing|Muted|Playing|Paused)\s*$/i, "").trim()
  t = t.replace(/^[\s]*[\(\[]\s*\d+\+?\s*[\)\]]\s*/, "").trim()
  t = t.replace(/^\s*\d+\s*[-—–|·]\s*/, "").trim()
  t = t.replace(/^(?:Sign in to|Sign into|Sign in|Sign In|Log in to|Log into|Log in|Login to|Login|Welcome to|Welcome back to|Welcome|Authenticate to|Authenticate)\b[\s:·—–|-]*/i, "").trim()
  t = t.replace(/^[\s:·—–|-]+/, "").replace(/[\s:·—–|-]+$/, "").trim()
  return t
}

// Collapse to bare alphanumerics so "Home Assistant" and "homeassistant" compare equal.
function squash(str) {
  return String(str || "").toLowerCase().replace(/[^a-z0-9]/g, "")
}

function splitSegments(title) {
  var raw = String(title || "").split(TITLE_SEPARATOR_RE)
  var out = []
  for (var i = 0; i < raw.length; i++) {
    var s = raw[i].trim()
    if (s) out.push(s)
  }
  return out
}

function extractTokens(str) {
  if (!str) return []
  var clean = String(str).toLowerCase().replace(/[^a-z0-9]+/g, " ")
  var words = clean.split(/\s+/)
  var tokens = []
  var seen = {}
  for (var i = 0; i < words.length; i++) {
    var w = words[i].trim()
    if (w.length < 3) continue
    if (GENERIC_LABELS[w] || TLDS[w]) continue
    if (/^\d+$/.test(w)) continue
    if (seen[w]) continue
    seen[w] = 1
    tokens.push(w)
  }
  return tokens
}

// Names implied only through a brand alias ("Gmail" -> "google"), kept apart
// from literal title tokens.
function aliasesFor(tokens) {
  var out = []
  var seen = {}
  for (var i = 0; i < tokens.length; i++) {
    var alias = BRAND_ALIASES[tokens[i]]
    if (alias && tokens.indexOf(alias) === -1 && !seen[alias]) {
      seen[alias] = 1
      out.push(alias)
    }
  }
  return out
}

function isIpAddress(host) {
  return /^\d{1,3}(?:\.\d{1,3}){3}$/.test(host)
}

// Split a hostname into { host, baseDomain, rootName }. rootName is the
// registrable label -- the only part ever compared against a page title.
function parseHost(host) {
  var h = String(host || "").toLowerCase().replace(/:\d+$/, "").replace(/\.$/, "")
  if (!h) return null

  if (isIpAddress(h)) {
    return { host: h, baseDomain: h, rootName: null, isIp: true }
  }

  // A single label is its own root and base domain: rootIdx clamps to 0.
  var parts = h.split(".")
  var suffixCount = 1
  if (parts.length >= 3 && MULTI_SLD[parts[parts.length - 2]]) {
    suffixCount = 2
  }
  var rootIdx = parts.length - suffixCount - 1
  if (rootIdx < 0) rootIdx = 0

  return {
    host: h,
    baseDomain: parts.slice(rootIdx).join("."),
    rootName: parts[rootIdx],
    isIp: false
  }
}

function parseDomain(urlStr) {
  if (!urlStr) return null
  var clean = String(urlStr).trim().toLowerCase()
  var match = clean.match(/^(?:[a-z][a-z0-9+.-]*:\/\/)?(?:[^\/@\s]+@)?([a-z0-9._-]+(?::\d+)?)/i)
  if (!match) return null
  return parseHost(match[1])
}

// Pull a hostname out of free text (a page title). Requires a known public
// suffix so version numbers and filenames are not mistaken for domains.
//
// Split on non-host characters and walk the labels, one linear pass. A
// host-shaped regex backtracks quadratically on long dotless runs, and a page
// controls its own title (60 kB froze the shell for ~2.5 s).
function detectDomainInText(text) {
  var s = String(text || "").toLowerCase()
  var runs = s.split(/[^a-z0-9.\-]+/)
  for (var r = 0; r < runs.length; r++) {
    var labels = runs[r].split(".")
    var group = []
    // Run to one past the end so the final group is closed by the same branch.
    for (var i = 0; i <= labels.length; i++) {
      if (i < labels.length && labels[i]) {
        group.push(labels[i])
        continue
      }
      if (group.length >= 2) {
        var host = group.join(".")
        var tld = group[group.length - 1]
        group = []
        if (!TLDS[tld]) continue
        var parsed = parseHost(host)
        if (!parsed || !parsed.rootName) continue
        if (parsed.rootName.length < 2) continue
        if (GENERIC_LABELS[parsed.rootName]) continue
        return parsed
      }
      group = []
    }
  }
  return null
}

function itemDomains(item) {
  var out = []
  if (!item) return out
  // toList: see matchesQuery.
  var uris = toList(item.uris)
  for (var i = 0; i < uris.length; i++) {
    var d = parseDomain(uris[i])
    if (d) out.push(d)
  }
  return out
}

function escapeRegExp(text) {
  return String(text).replace(/[.*+?^${}()|[\]\\-]/g, "\\$&")
}

function hasWholeWord(haystack, word) {
  if (!haystack || !word) return false
  // Most items are not in the title, and a RegExp per item is most of a pass
  // over a large vault. A lowercase ASCII word can only match where it, or its
  // ASCII capitals, stand in the text, so its absence from the lowercased text
  // settles it. Only for two strings: the expression coerces the rest.
  if (typeof haystack === "string" && typeof word === "string" && /^[a-z0-9-]+$/.test(word)
      && haystack.toLowerCase().indexOf(word) === -1) return false
  var escaped = escapeRegExp(word)
  return new RegExp("(?:^|[^a-z0-9])" + escaped + "(?:$|[^a-z0-9])", "i").test(haystack)
}

// -------------------------------------------------------------------------

function getActiveWindowFromData(windowData) {
  if (!windowData) return null

  if (Array.isArray(windowData)) {
    // hyprctl clients -j: focusHistoryID 0 is the most recently focused window.
    var clients = windowData.slice().filter(function(c) {
      return c && c.mapped !== false && String(c.class || c.initialClass || "").trim() !== ""
    })
    clients.sort(function(a, b) {
      return (a.focusHistoryID === undefined ? 999 : a.focusHistoryID) - (b.focusHistoryID === undefined ? 999 : b.focusHistoryID)
    })
    for (var i = 0; i < clients.length; i++) {
      if (!SHELL_CLASS_RE.test(String(clients[i].class || clients[i].initialClass || ""))) {
        return clients[i]
      }
    }
    return clients[0] || null
  }

  if (!windowData.class && !windowData.initialClass && !windowData.title) return null
  if (SHELL_CLASS_RE.test(String(windowData.class || windowData.initialClass || ""))) return null
  return windowData
}

function windowIdentity(cls, title) {
  var isBrowser = BROWSER_CLASS_RE.test(cls)
  var isTerminal = TERMINAL_CLASS_RE.test(cls)
  function identity(cleanTitle, detectedDomain, displayName) {
    return { cleanTitle: cleanTitle, detectedDomain: detectedDomain, displayName: displayName,
      isBrowser: isBrowser, isTerminal: isTerminal }
  }

  if (isBrowser) {
    var browserTitle = stripTitleNoise(title)
    var browserDomain = detectDomainInText(browserTitle)
    return identity(browserTitle, browserDomain, browserDomain ? browserDomain.baseDomain : browserTitle)
  }

  if (isTerminal) {
    // Only remote sessions; a local shell title describes this machine.
    var remoteSession = title.match(REMOTE_SESSION_RE)
    if (!remoteSession) return null
    return identity(remoteSession[1], parseHost(remoteSession[1]), "SSH: " + remoteSession[1])
  }

  // Native desktop app: the leading segment is the app, the rest is document state.
  var segments = splitSegments(stripTitleNoise(title))
  var appTitle = segments.length > 0 ? segments[0] : ""
  return identity(appTitle, null, appTitle || cls)
}

function cleanWindowContext(windowData) {
  var w = getActiveWindowFromData(windowData)
  if (!w) return null

  var cls = String(w.class || w.initialClass || "").toLowerCase().trim().slice(0, MAX_TITLE_CHARS)
  var title = String(w.title || w.initialTitle || "").trim().slice(0, MAX_TITLE_CHARS)
  if (!cls && !title) return null

  var identity = windowIdentity(cls, title)
  if (!identity) return null
  var cleanTitle = identity.cleanTitle
  var detectedDomain = identity.detectedDomain
  var displayName = identity.displayName

  if (!cleanTitle && !cls) return null

  // Remove the title's hostname so its labels do not match as free words,
  // then add back its registrable name.
  var matchText = cleanTitle
  if (detectedDomain) {
    matchText = matchText.replace(new RegExp(escapeRegExp(detectedDomain.host), "gi"), " ").trim()
  }

  var rawTokens = extractTokens(matchText)
  if (detectedDomain && detectedDomain.rootName && !GENERIC_LABELS[detectedDomain.rootName]) {
    if (rawTokens.indexOf(detectedDomain.rootName) === -1) rawTokens.push(detectedDomain.rootName)
  }
  var aliasTokens = aliasesFor(rawTokens)
  var titleTokens = rawTokens.concat(aliasTokens)

  if (displayName.length > 40) {
    displayName = displayName.slice(0, 37) + "..."
  }

  return {
    cls: cls,
    clsSquashed: squash(cls),
    title: cleanTitle,
    rawTitle: title,
    matchText: matchText,
    squashedTitle: squash(cleanTitle),
    squashedMatchText: squash(matchText),
    segments: splitSegments(cleanTitle),
    titleTokens: titleTokens,
    aliasTokens: aliasTokens,
    displayName: displayName,
    detectedDomain: detectedDomain,
    isBrowser: identity.isBrowser,
    isTerminal: identity.isTerminal
  }
}

// Domain to domain. Only reachable when the title actually spelled a host.
function directDomainScore(domains, detectedDomain) {
  if (!detectedDomain) return 0
  var score = 0
  for (var i = 0; i < domains.length; i++) {
    var domain = domains[i]
    if (domain.host === detectedDomain.host) return 100
    if (domain.baseDomain && domain.baseDomain === detectedDomain.baseDomain) score = Math.max(score, 96)
  }
  return score
}

function domainTitleScore(domains, ctx) {
  var score = 0
  for (var i = 0; i < domains.length; i++) {
    var root = domains[i].rootName
    if (!root || root.length < 3 || GENERIC_LABELS[root] || TLDS[root]) continue

    if (hasWholeWord(ctx.matchText, root)) {
      score = Math.max(score, 90)
    } else if (root.length >= 5 && ctx.squashedMatchText.indexOf(root) !== -1) {
      // "Home Assistant" -> homeassistant.local
      score = Math.max(score, 88)
    } else if (ctx.aliasTokens.indexOf(root) !== -1) {
      // Reached only via a brand alias, e.g. a "Gmail" title -> google.com
      score = Math.max(score, 86)
    }
  }
  return score
}

function itemNameTitleScore(nameSquashed, ctx) {
  if (nameSquashed.length < 3) return 0
  var score = 0
  for (var i = 0; i < ctx.segments.length; i++) {
    if (squash(ctx.segments[i]) === nameSquashed) {
      score = 92
      break
    }
  }
  if (nameSquashed.length >= 5 && ctx.squashedTitle.indexOf(nameSquashed) !== -1) {
    score = Math.max(score, 84)
  }
  return score
}

function sharedTitleTokenScore(nameTokens, titleTokens) {
  var overlap = 0
  for (var i = 0; i < nameTokens.length; i++) {
    if (titleTokens.indexOf(nameTokens[i]) !== -1) overlap++
  }
  return overlap > 0 ? 78 + Math.min(overlap, 3) * 2 : 0
}

function nativeAppScore(domains, nameSquashed, ctx) {
  if (ctx.isBrowser || ctx.isTerminal || ctx.clsSquashed.length < 3) return 0
  var score = 0
  for (var i = 0; i < domains.length; i++) {
    var root = domains[i].rootName
    if (root && root.length >= 3 && !GENERIC_LABELS[root] && root === ctx.clsSquashed) {
      score = 92
    }
  }
  if (nameSquashed.length >= 3 && (nameSquashed === ctx.clsSquashed
      || nameSquashed.indexOf(ctx.clsSquashed) !== -1
      || ctx.clsSquashed.indexOf(nameSquashed) !== -1)) {
    score = Math.max(score, 88)
  }
  return score
}

// Score one item against the window; 0 is no match. Bands are spread so a
// domain hit always outranks a word hit.
function matchItem(item, ctx) {
  if (!ctx || !item) return 0
  if (ctx.isTerminal && !ctx.detectedDomain) return 0

  var domains = itemDomains(item)
  var nameSquashed = squash(item.name)
  var nameTokens = extractTokens(item.name)

  var score = directDomainScore(domains, ctx.detectedDomain)
  if (score === 100) return score
  score = Math.max(score, domainTitleScore(domains, ctx))
  score = Math.max(score, itemNameTitleScore(nameSquashed, ctx))
  score = Math.max(score, sharedTitleTokenScore(nameTokens, ctx.titleTokens))
  score = Math.max(score, nativeAppScore(domains, nameSquashed, ctx))

  return score
}

var MATCH_THRESHOLD = 80
var MAX_SUGGESTIONS = 6

function resolveLearnedMatches(items, associations, ctx) {
  // Learned picks come first and bypass the score bands.
  var byId = {}
  for (var i = 0; i < items.length; i++) {
    if (items[i] && items[i].id) byId[items[i].id] = items[i]
  }

  var matches = []
  var ids = {}
  var learnedRanked = learnedMatchIds(associations, ctx)
  for (var j = 0; j < learnedRanked.length; j++) {
    var hit = byId[learnedRanked[j].itemId]
    if (hit && isLoginItem(hit)) {
      matches.push(hit)
      ids[hit.id] = true
    }
  }
  return { matches: matches, ids: ids }
}

function scoreContextualMatches(items, ctx) {
  var scored = []
  for (var i = 0; i < items.length; i++) {
    if (!isLoginItem(items[i])) continue
    var score = matchItem(items[i], ctx)
    if (score >= MATCH_THRESHOLD) {
      scored.push({ item: items[i], score: score, index: i })
    }
  }
  return scored
}

function isLoginItem(item) {
  return Boolean(item && (Number(item.typeCode) === 1 || item.type === "login"
    || (item.typeCode === undefined && item.type === undefined)))
}

// -----------------------------------------------------------------------------
// Action palette (Ctrl+K)
// -----------------------------------------------------------------------------
//
// The commands the selected item supports, each with the letter that already
// runs it (`key`, "" where it has none). context.screen is "main" (the list's
// highlighted row, which has the letters of runShortcut() only) or "detail"
// (the open item, with the detail screen's letters); context.revealed says
// whether the item's primary secret is showing, which flips Reveal to Hide.
// The panel runs an action through the same function its letter does; the rest
// (no letter) through the same call as the field's copy button.
function itemActions(item, context) {
  var out = []
  if (!item || typeof item !== "object") return out
  var push = function(id, label, key) { out.push({ id: id, label: label, key: key || "" }) }
  var detail = Boolean(context && context.screen === "detail")
  var type = Number(item.typeCode || 1)
  var login = isLoginItem(item)
  var hasPassword = login && (item.hasPassword !== undefined ? Boolean(item.hasPassword) : Boolean(item.password))
  var uris = toList(item.uris)
  var openable = uris.length > 0 && normalizeOpenableUrl(uris[0]).ok
  var card = type === 3 ? (item.card || {}) : null
  var identity = type === 4 ? (item.identity || {}) : null

  if (hasPassword) push("copyPassword", "Copy password", "p")
  if (login && item.username) push("copyUsername", "Copy username", "u")
  var armLabel = "Open website & " + (context && context.autoType ? "arm auto-type" : "copy password")
  var starLabel = item.favorite ? "Remove from favorites" : "Add to favorites"
  var large = largeTypePrimary(item)
  var pushLarge = function() {
    if (large) {
      push(large.key === "password" ? "largePassword" : "largeCard",
        "Show " + large.label.toLowerCase() + " in large type")
    }
    if (login && item.hasTotp) push("largeTotp", "Show TOTP in large type")
  }
  if (!detail) {
    if (login && item.hasTotp) push("copyTotp", "Copy TOTP code", "m")
    pushLarge()
    if (openable) push("openWebsite", "Open website", "w")
    if (canOpenAndArm(item)) push("openAndArm", armLabel)
    if (type !== 5) push("toggleFavorite", starLabel, "*")
    push("openDetail", "Open details", "e")
    if (shareSendOptions(item).length > 0) push("share", "Share via Send")
    return out
  }

  var revealed = Boolean(context && context.revealed)
  if (identity && identity.username) push("copyUsername", "Copy username", "u")
  if (identity && identity.email) push("copyEmail", "Copy email", "c")
  if (login && item.hasTotp) push("copyTotp", "Copy TOTP code", "m")
  if (openable) push("openWebsite", "Open website")
  if (canOpenAndArm(item)) push("openAndArm", armLabel)
  if (type === 5 && item.publicKey) push("copyPublicKey", "Copy public key")
  if (type === 5 && item.fingerprint) push("copyFingerprint", "Copy fingerprint")
  if (card && card.number) push("copyCardNumber", "Copy card number", "n")
  if (card && card.code) push("copyCardCode", "Copy security code", "k")
  if (hasPassword) push("reveal", (revealed ? "Hide" : "Reveal") + " password", "v")
  else if (card && card.number) push("reveal", (revealed ? "Hide" : "Reveal") + " card number", "v")
  pushLarge()
  if (item.hasAttachments) push("saveAttachments", "Save attachments", "a")
  if (login && toList(item.passwordHistory).length > 0) push("passwordHistory", "Password history", "h")

  if (card) {
    if (card.cardholderName) push("copyCardholder", "Copy cardholder name")
    if (card.brand) push("copyCardBrand", "Copy card brand")
    if (card.expMonth || card.expYear) push("copyCardExpiry", "Copy card expiry")
  }
  if (identity) {
    if (identityFullName(identity)) push("copyIdentityName", "Copy name")
    if (identity.company) push("copyCompany", "Copy company")
    if (identity.phone) push("copyPhone", "Copy phone")
    if (identity.ssn) push("copySsn", "Copy social security number")
    if (identity.passportNumber) push("copyPassport", "Copy passport number")
    if (identity.licenseNumber) push("copyLicense", "Copy license number")
    if (nonEmptyParts([identity.address1, identity.address2, identity.address3, identity.city,
      identity.state, identity.postalCode, identity.country]).length > 0) push("copyAddress", "Copy address")
  }
  if (type !== 5 && (item.hasNotes || item.notes)) push("copyNotes", "Copy notes")
  var fields = toList(item.fields)
  for (var i = 0; i < fields.length; i++) {
    var f = fields[i]
    if (!f || !f.name) continue
    if (!f.sensitive && f.value === "") continue
    push("customField:" + f.index, "Copy field: " + f.name)
  }

  if (shareSendOptions(item).length > 0) push("share", "Share via Send")
  // An SSH key is read-only here.
  if (type !== 5) {
    push("toggleFavorite", starLabel, "*")
    push("edit", "Edit", "e")
    push("delete", "Delete", "x")
  }
  return out
}

// What Ctrl+L spells out: a login's password or a card's number, else null.
function largeTypePrimary(item) {
  if (!item) return null
  if (Number(item.typeCode) === 3) {
    return item.card && item.card.number ? { key: "cardNumber", label: "Card number" } : null
  }
  var has = item.hasPassword !== undefined ? Boolean(item.hasPassword) : Boolean(item.password)
  return isLoginItem(item) && has ? { key: "password", label: "Password" } : null
}

// One cell per code point of `text` for the large type view: what to draw,
// its class (which picks the color) and its 1-based position. Anything that
// would be invisible gets a visible stand-in: a mark for a space, tab or line
// break, the code point in hex for the rest (a no-break space is "U+A0"), so
// none passes for another. Plain ranges rather than \p{...}, which Qt's
// engine does not have.
function largeTypeCells(text) {
  // By hand: Array.from() on a string splits surrogate pairs in Qt's engine.
  var source = String(text === undefined || text === null ? "" : text)
  var chars = []
  for (var at = 0; at < source.length; at += chars[chars.length - 1].length) {
    chars.push(String.fromCodePoint(source.codePointAt(at)))
  }
  var marks = { 32: "\u2423", 9: "\u21e5", 10: "\u21b5", 13: "\u240d" }
  var hidden = /^[\u0000-\u001f\u007f-\u00a0\u00ad\u061c\u115f\u1160\u1680\u180e\u2000-\u200f\u2028-\u202f\u205f-\u206f\u2800\u3000\u3164\ufe00-\ufe0f\ufeff\uffa0\ufff9-\ufffb]$/
  var symbols = /^[\u00a1-\u00bf\u00d7\u00f7\u2010-\u2bff\u3001-\u303f]$/
  return chars.map(function(ch, i) {
    var code = ch.codePointAt(0)
    var display = ch
    var kind = "letter"
    if (marks[code] !== undefined) {
      display = marks[code]
      kind = "space"
    } else if (hidden.test(ch) || (code >= 0xe0000 && code <= 0xe0fff)) {
      display = "U+" + code.toString(16).toUpperCase()
      kind = "space"
    } else if (code >= 48 && code <= 57) {
      kind = "digit"
    } else if (code < 128 ? !/^[A-Za-z]$/.test(ch) : (symbols.test(ch) || code >= 0x1f000)) {
      kind = "symbol"
    } else if (code >= 0x300 && code <= 0x36f) {
      // A combining mark on its own, drawn on a dotted circle.
      display = "\u25cc" + ch
      kind = "symbol"
    }
    return { ch: ch, display: display, kind: kind, index: i + 1 }
  })
}

// What the palette's box leaves of `actions`: every word of the query within
// the label, label-start matches first, the list's order otherwise.
function filterActions(actions, query) {
  var list = toList(actions)
  var words = String(query || "").toLowerCase().split(/\s+/).filter(function(w) { return w !== "" })
  if (words.length === 0) return list.slice()
  var first = []
  var rest = []
  for (var i = 0; i < list.length; i++) {
    var label = String(list[i].label).toLowerCase()
    var all = words.every(function(w) { return label.indexOf(w) !== -1 })
    if (!all) continue
    if (label.indexOf(words[0]) === 0) first.push(list[i])
    else rest.push(list[i])
  }
  return first.concat(rest)
}

function compareContextualMatches(a, b) {
  if (b.score !== a.score) return b.score - a.score
  if (a.item.favorite !== b.item.favorite) return a.item.favorite ? -1 : 1
  return a.index - b.index
}

function findContextualMatches(items, windowData, associations) {
  var empty = { matches: [], context: null, learnedIds: {} }

  var ctx = cleanWindowContext(windowData)
  if (!ctx || !Array.isArray(items) || items.length === 0) return empty
  if (ctx.isTerminal && !ctx.detectedDomain) return empty
  if (!ctx.title && !ctx.detectedDomain && !ctx.clsSquashed) return empty

  var learned = resolveLearnedMatches(items, associations, ctx)
  var scored = scoreContextualMatches(items, ctx)
  if (scored.length === 0 && learned.matches.length === 0) return empty
  if (scored.length === 0) {
    return { matches: learned.matches.slice(0, MAX_SUGGESTIONS), context: ctx, learnedIds: learned.ids }
  }

  scored.sort(compareContextualMatches)

  // Keep only the strongest band: a domain hit drops word-only matches but
  // keeps other accounts on the same site.
  var best = scored[0].score
  var cutoff = best >= 96 ? 96 : Math.max(MATCH_THRESHOLD, best - 8)

  var matches = learned.matches.slice()
  for (var m = 0; m < scored.length && matches.length < MAX_SUGGESTIONS; m++) {
    if (scored[m].score >= cutoff && !learned.ids[scored[m].item.id]) {
      matches.push(scored[m].item)
    }
  }

  return { matches: matches.slice(0, MAX_SUGGESTIONS), context: ctx, learnedIds: learned.ids }
}

// What one findContextualMatches() answer was worked out from, as a string
// to compare: `inputsGen` stands for the list and the learned picks (the
// panel moves it whenever either is replaced), and the window's data is
// spelled out. "" for a window that cannot be spelled, which equals nothing.
function contextMatchKey(inputsGen, windowData) {
  var text
  // JSON writes a number that is not finite as null, and leaves out what it
  // cannot write at all: two windows the matcher tells apart would then
  // share a key. Such a window gets none, and is matched every time.
  var exact = true
  try {
    text = JSON.stringify(windowData, function(name, value) {
      var kind = typeof value
      if ((kind === "number" && !isFinite(value)) || kind === "undefined" || kind === "function"
          || kind === "symbol" || kind === "bigint") exact = false
      return value
    })
  } catch (e) { return "" }
  return exact && typeof text === "string" ? String(inputsGen) + "|" + text : ""
}

// -------------------------------------------------------------------------
// Learned associations
// -------------------------------------------------------------------------
//
// Some sites cannot be matched from their title at all, so picking an item
// records the window's keys against it and the next visit suggests it first.

var ASSOC_VERSION = 1
var ASSOC_DIR = "${XDG_STATE_HOME:-$HOME/.local/state}/qs-bitwarden-cli"

// One file per account slot: item ids mean nothing in another vault.
function associationsFileName(slot) {
  var s = accountSlot(slot)
  return s === DEFAULT_ACCOUNT_SLOT ? "associations.json" : "associations@" + s + ".json"
}

function associationsReadCommand(slot) {
  return privateFileReadCommand(ASSOC_DIR, associationsFileName(slot), MAX_ASSOC_BYTES, "printf '{}'")
}

// The payload arrives on stdin, which the panel closes after writing
// (stdinEnabled = false), not in an environment variable: Linux caps one at
// 128 KiB (MAX_ARG_STRLEN), and a store past that would fail to start. A
// payload over the read cap is refused rather than written truncated (which
// would read back as no store at all).
function associationsWriteCommand(slot) {
  return privateFileWriteCommand(ASSOC_DIR, associationsFileName(slot), "associations", MAX_ASSOC_BYTES)
}

// Cleared on logout: it records the sites the account has credentials for.
// The panel waits for any in-flight write first so it cannot recreate the file.
function associationsClearCommand(slot) {
  var script = "d=\"" + ASSOC_DIR + "\"; "
    + "if [ -d \"$d\" ] && [ ! -L \"$d\" ]; then rm -f -- \"$d/" + associationsFileName(slot) + "\" 2>/dev/null; fi; exit 0"
  return ["bash", "-c", script]
}

function emptyAssociations() {
  return { version: ASSOC_VERSION, keys: {} }
}

function associationKeyWeight(key) {
  var value = String(key || "")
  if (value.length > MAX_TITLE_CHARS + 16) return 0
  if (/^domain:[a-z0-9][a-z0-9.-]*$/.test(value)) return 3
  if (/^app:[a-z0-9]+$/.test(value)) return 2
  if (/^word:[a-z0-9]+$/.test(value)) return 1
  return 0
}

// A number field of the learned-picks file: a number, or digits in a string
// (as a hand-edited file might hold); NaN for anything else. Never coerced:
// Number() of an object calls its toString, which the file can set to null.
function associationNumber(value) {
  if (typeof value === "number") return value
  return typeof value === "string" && /^[0-9]{1,9}$/.test(value) ? Number(value) : NaN
}

function cleanAssociationEntry(key, entry) {
  var weight = associationKeyWeight(key)
  if (!weight || !entry || typeof entry !== "object" || Array.isArray(entry)) return null

  if (typeof entry.itemId !== "string"
      || entry.itemId.length === 0 || entry.itemId.length > 256
      || /[\x00-\x1f\x7f]/.test(entry.itemId)) return null

  var count = associationNumber(entry.count)
  if (!isFinite(count) || count < 1) count = 1
  count = Math.min(1000000, Math.floor(count))

  var updated = typeof entry.updated === "string" ? entry.updated : ""
  if (updated.length > 64 || /[\x00-\x1f\x7f]/.test(updated)) updated = ""

  var clean = { itemId: entry.itemId, weight: weight, count: count, updated: updated }
  // Set by "Suggest here"; see recordAssociation().
  if (entry.pinned === true) clean.pinned = true
  return clean
}

function parseAssociations(raw) {
  var parsed = null
  try {
    parsed = JSON.parse(String(raw || "").trim() || "{}")
  } catch (e) {
    return emptyAssociations()
  }
  // Before anything is read from it: `null` parses, and is not an object.
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return emptyAssociations()
  var version = parsed.version === undefined ? ASSOC_VERSION : associationNumber(parsed.version)
  if (version !== ASSOC_VERSION || !parsed.keys
      || typeof parsed.keys !== "object" || Array.isArray(parsed.keys)) {
    return emptyAssociations()
  }

  var clean = emptyAssociations()
  for (var key in parsed.keys) {
    if (!Object.prototype.hasOwnProperty.call(parsed.keys, key)) continue
    var entry = cleanAssociationEntry(key, parsed.keys[key])
    if (entry) clean.keys[key] = entry
  }
  return clean
}

function serializeAssociations(assoc) {
  return JSON.stringify(assoc && assoc.keys ? assoc : emptyAssociations())
}

// A window's keys, strongest first: domain, app class, then title words (the
// weak fallback for sites with no domain in the title). `withWords` false
// leaves the words out.
function contextKeys(ctx, withWords) {
  if (!ctx) return []
  var keys = []

  if (ctx.detectedDomain && ctx.detectedDomain.baseDomain && !ctx.detectedDomain.isIp) {
    keys.push({ key: "domain:" + ctx.detectedDomain.baseDomain, weight: 3 })
  }
  if (!ctx.isBrowser && !ctx.isTerminal && ctx.clsSquashed && ctx.clsSquashed.length >= 3) {
    keys.push({ key: "app:" + ctx.clsSquashed, weight: 2 })
  }
  if (withWords === false) return keys
  for (var i = 0; i < ctx.titleTokens.length; i++) {
    keys.push({ key: "word:" + ctx.titleTokens[i], weight: 1 })
  }
  return keys
}

function isWordKey(key) {
  return String(key).indexOf("word:") === 0
}

// Whether a stored entry counts for suggestions: a word key only when the
// user pinned it with "Suggest here". A learned match skips scoring, and a
// page chooses its own title, so a word learned from any pick let a page that
// merely shares a word with a real site's title (a lookalike) have that
// site's login suggested first. Stores written before this rule hold
// unpinned word keys; they stay on disk but no longer match.
function associationEntryCounts(key, entry) {
  return !!entry && (!isWordKey(key) || entry.pinned === true)
}

// Write budget, half the read cap: a store truncated by the read cap fails to
// parse and would be replaced by an empty one, and a page's title words can
// grow it.
var MAX_ASSOC_WRITE_BYTES = MAX_ASSOC_BYTES / 2

// Last pick wins, so a key learned from the wrong page corrects itself.
// `pinned` is the user's explicit "Suggest here": only then are the title's
// words recorded (see associationEntryCounts()); an ordinary pick learns the
// domain and app keys only.
function recordAssociation(assoc, ctx, itemId, timestamp, pinned) {
  var next = { version: ASSOC_VERSION, keys: shallowCopy(assoc.keys) }

  var keys = contextKeys(ctx, pinned === true)
  if (keys.length === 0 || !itemId) return next

  for (var i = 0; i < keys.length; i++) {
    var existing = next.keys[keys[i].key]
    var same = existing && existing.itemId === itemId
    var count = same ? Number(existing.count || 0) + 1 : 1
    var entry = {
      itemId: String(itemId),
      weight: keys[i].weight,
      count: count,
      updated: String(timestamp || "")
    }
    // A pin outlives later ordinary picks of the same item.
    if (pinned === true || (same && existing.pinned === true)) entry.pinned = true
    next.keys[keys[i].key] = entry
  }

  return trimAssociations(next)
}

// Keeps the newest entries within budget; entries without a timestamp go first.
function trimAssociations(assoc) {
  var all = []
  var k
  for (k in assoc.keys) all.push(k)

  all.sort(function(a, b) {
    var ua = String((assoc.keys[a] && assoc.keys[a].updated) || "")
    var ub = String((assoc.keys[b] && assoc.keys[b].updated) || "")
    if (ua !== ub) return ua < ub ? 1 : -1
    return a < b ? 1 : -1
  })

  var used = 0
  var kept = []
  for (var i = 0; i < all.length; i++) {
    used += all[i].length + String(JSON.stringify(assoc.keys[all[i]])).length + 4
    if (used > MAX_ASSOC_WRITE_BYTES) break
    kept.push(all[i])
  }
  if (kept.length === all.length) return assoc

  var trimmed = { version: assoc.version, keys: {} }
  for (var j = 0; j < kept.length; j++) trimmed.keys[kept[j]] = assoc.keys[kept[j]]
  return trimmed
}

function forgetAssociation(assoc, ctx, itemId) {
  var next = { version: ASSOC_VERSION, keys: {} }
  var keys = contextKeys(ctx)
  var drop = {}
  for (var i = 0; i < keys.length; i++) drop[keys[i].key] = 1

  for (var k in assoc.keys) {
    var entry = assoc.keys[k]
    if (drop[k] && (!itemId || entry.itemId === itemId)) continue
    next.keys[k] = entry
  }
  return next
}

function isAssociated(assoc, ctx, itemId) {
  if (!assoc || !ctx || !itemId) return false
  var keys = contextKeys(ctx)
  for (var i = 0; i < keys.length; i++) {
    var entry = assoc.keys[keys[i].key]
    if (associationEntryCounts(keys[i].key, entry) && entry.itemId === itemId) return true
  }
  return false
}

function learnedMatchIds(assoc, ctx) {
  if (!assoc || !assoc.keys || !ctx) return []
  var keys = contextKeys(ctx)
  var best = {}

  for (var i = 0; i < keys.length; i++) {
    var entry = assoc.keys[keys[i].key]
    if (!associationEntryCounts(keys[i].key, entry) || !entry.itemId) continue
    var rank = keys[i].weight * 1000 + Number(entry.count || 1)
    if (!best[entry.itemId] || best[entry.itemId] < rank) best[entry.itemId] = rank
  }

  var out = []
  for (var id in best) out.push({ itemId: id, rank: best[id] })
  out.sort(function(a, b) { return b.rank - a.rank })
  return out
}

// -------------------------------------------------------------------------
// Dependency checks (setup)
// -------------------------------------------------------------------------
//
// Only tools an Omarchy install can actually lack; the rest (wl-clipboard,
// libsecret, glib2, systemd, openssl...) ship with it. Probed in one process.
var DEPENDENCIES = [
  {
    key: "bw", label: "Bitwarden CLI", binary: "bw", pkg: "bitwarden-cli", aur: false,
    required: true,
    // Arch builds bitwarden-cli against one Node LTS package (nodejs-lts-jod),
    // which conflicts with whatever else provides `nodejs` -- the plain nodejs
    // package Zed pulls in, for one. `omarchy install app` answers pacman's
    // "Remove nodejs?" with its default N, so that install cannot succeed.
    provider: "nodejs",
    purpose: "Reads and writes your vault."
  },
  {
    key: "jq", label: "jq", binary: "jq", pkg: "jq", aur: false,
    required: true,
    purpose: "Safely strips SSH private keys before the panel reads your vault."
  },
  {
    key: "wtype", label: "wtype", binary: "wtype", pkg: "wtype", aur: false,
    required: false,
    // Listed, and installed with the rest, only while auto-type is on: a
    // tool that types into other windows is not something to add unasked.
    feature: "autoType",
    purpose: "Types the armed login into the focused window for auto-type."
  },
  {
    // Set up by `omarchy setup security fingerprint` (packages, enrollment,
    // PAM), not a package install: `ready` needs an enrolled finger too.
    key: "fprintd", label: "Fingerprint unlock", binary: "fprintd-list", pkg: "fprintd", aur: false,
    required: false, setup: true,
    // Only shown on a machine with a reader; see `applicable` below.
    purpose: "Unlock the vault with your finger. Omarchy sets up the reader and enrolls you."
  }
]

// One round trip: `key=1|0` per tool, the bw binary's identity and
// fingerprint state. It runs on every panel open, so it must stay cheap: the
// version (a ~1.2 s Node start) is bwVersionCommand(), asked again only when
// `bw_id` changes.
function dependencyCheckCommand() {
  var parts = []
  for (var i = 0; i < DEPENDENCIES.length; i++) {
    var d = DEPENDENCIES[i]
    parts.push("if command -v " + d.binary + " >/dev/null 2>&1; then echo "
      + shellQuote(d.key + "=1") + "; else echo " + shellQuote(d.key + "=0") + "; fi")
  }
  // Device, inode, size and mtime of the resolved file: an upgrade or a
  // different bw on PATH changes it.
  parts.push("if __qsbw_bw=$(command -v bw 2>/dev/null); then "
    + "printf 'bw_id=%s\\n' \"$(stat -L -c '%d:%i:%s:%Y' -- \"$__qsbw_bw\" 2>/dev/null | head -c 128)\"; "
    + "else echo bw_id=; fi")
  parts.push("if [ -f /etc/pam.d/omarchy-lock-fingerprint ] && command -v fprintd-list >/dev/null 2>&1 "
    + "&& fprintd-list \"$USER\" 2>/dev/null | grep -qi finger; then echo fingerprint_ready=1; else echo fingerprint_ready=0; fi")
  // Reader detection via sysfs, which works before anything is installed, so
  // machines without a reader are not offered fingerprint unlock.
  parts.push("if command -v omarchy-hw-fingerprint >/dev/null 2>&1 && omarchy-hw-fingerprint >/dev/null 2>&1; "
    + "then echo fingerprint_hw=1; else echo fingerprint_hw=0; fi")
  parts.push("if command -v omarchy >/dev/null 2>&1; then echo omarchy=1; else echo omarchy=0; fi")
  for (var p = 0; p < DEPENDENCIES.length; p++) {
    if (DEPENDENCIES[p].provider) parts.push(providerProbe(DEPENDENCIES[p]))
  }
  return ["bash", "-c", cappedScript("{ " + parts.join("; ") + "; } | head -c 4096")]
}

// Only while the tool is missing: which installed package provides the
// runtime (`pacman -Qq` resolves provides), and which one the repo package
// depends on. Read from the sync database, so a rebuild against another LTS
// is picked up without a plugin release.
function providerProbe(dep) {
  var have = dep.key + "_provider_have"
  var need = dep.key + "_provider_need"
  return "if ! command -v " + dep.binary + " >/dev/null 2>&1 && command -v pacman >/dev/null 2>&1; then "
    + "printf '" + have + "=%s\\n' \"$(pacman -Qq " + dep.provider + " 2>/dev/null | head -n 1)\"; "
    + "printf '" + need + "=%s\\n' \"$(LC_ALL=C pacman -Si " + dep.pkg + " 2>/dev/null "
    + "| sed -n 's/^Depends On *: //p' | head -n 1 | tr -s ' ' '\\n' | sed 's/[<>=].*//' "
    + "| grep -m 1 -x '" + dep.provider + "\\(-[a-z0-9-]*\\)\\?')\"; "
    + "else echo " + shellQuote(have + "=") + "; echo " + shellQuote(need + "=") + "; fi"
}

// The installed provider and the one the package needs, when installing the
// package would replace the first. Null when there is nothing to replace.
function providerSwap(found, dep) {
  if (!dep.provider) return null
  var have = String(found[dep.key + "_provider_have"] || "").trim()
  var need = String(found[dep.key + "_provider_need"] || "").trim()
  if (!isPlainPackageName(have) || !isPlainPackageName(need)) return null
  // `nodejs` itself as the dependency: any provider does.
  if (need === dep.provider || have === need) return null
  return { installed: have, required: need }
}

// Only a strict calendar-version token reaches QML.
function bwVersionCommand() {
  var script = "__qsbw_bw_version=$(bw -v 2>/dev/null | head -c 64); "
    + "if [[ \"$__qsbw_bw_version\" =~ ^v?[0-9]{4}\\.[0-9]{1,2}\\.[0-9]{1,6}$ ]]; then "
    + "printf 'bw_version=%s\\n' \"$__qsbw_bw_version\"; else echo bw_version=; fi"
  return ["bash", "-c", cappedScript("{ " + script + "; } | head -c 4096")]
}

function probeFields(raw) {
  var found = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    var cut = line.indexOf("=")
    if (cut <= 0) continue
    found[line.slice(0, cut)] = line.slice(cut + 1)
  }
  return found
}

// The bw binary's identity from dependencyCheckCommand(), or "" if unknown.
function dependencyBwId(raw) {
  var id = String(probeFields(raw)["bw_id"] || "").trim()
  return /^[0-9]{1,20}(:[0-9]{1,20}){3}$/.test(id) ? id : ""
}

function parseBwVersionProbe(raw) {
  return normalizeReleaseVersion(probeFields(raw)["bw_version"])
}

// `probedVersion` is the result of bwVersionCommand(); null while it has not
// answered for this binary, which leaves SSH support "checking". A
// `bw_version` line in `raw` itself takes precedence. `features` says which
// opt-in features are on ({ autoType: true }); a tool only one of them needs
// is not applicable while it is off.
function parseDependencies(raw, probedVersion, features) {
  var found = probeFields(raw)

  var inline = found["bw_version"] !== undefined
  var pending = !inline && (probedVersion === null || probedVersion === undefined)
  var bwVersionRaw = String(inline ? found["bw_version"] : (probedVersion || "")).trim()
  var bwVersion = normalizeReleaseVersion(bwVersionRaw)
  var sshCliStatus = "missing"
  if (found["bw"] === "1") sshCliStatus = pending ? "checking" : sshCliSupport(bwVersion)

  var out = []
  for (var d = 0; d < DEPENDENCIES.length; d++) {
    var dep = DEPENDENCIES[d]
    var installed = found[dep.key] === "1"
    var ready = dep.key === "fprintd" ? found["fingerprint_ready"] === "1" : installed
    var note = ""
    var swap = installed ? null : providerSwap(found, dep)
    if (swap) {
      note = dep.label + " needs " + swap.required + ", which replaces your " + swap.installed
        + " package. The installer opens a terminal where pacman asks before removing it. To keep "
        + swap.installed + ", install bw with npm or mise instead and put it on your PATH."
    }
    if (dep.key === "bw" && installed) {
      if (sshCliStatus === "unsupported") {
        note = "SSH keys need Bitwarden CLI " + SSH_CLI_MIN_VERSION + " or newer"
          + (bwVersion ? "; found " + bwVersion + "." : ".")
      } else if (sshCliStatus === "unknown") {
        note = "Could not read the Bitwarden CLI version. SSH support stays unconfirmed until that is fixed."
      }
    }
    out.push({
      key: dep.key,
      label: dep.label,
      binary: dep.binary,
      pkg: dep.pkg,
      required: dep.required,
      purpose: dep.purpose,
      // Offer Omarchy's setup command instead of a package install.
      setup: Boolean(dep.setup),
      // Missing hardware is not a missing dependency, nor is a tool for a
      // feature that is off.
      applicable: dep.key === "fprintd" ? found["fingerprint_hw"] === "1"
        : (dep.feature ? Boolean(features && features[dep.feature]) : true),
      installed: installed,
      // fprintd on PATH is not the same as a usable reader with an enrolled finger.
      ready: ready,
      version: dep.key === "bw" ? bwVersion : "",
      // Installing it replaces another package, which pacman must confirm.
      swap: swap,
      note: note
    })
  }
  return {
    items: out,
    hasOmarchy: found["omarchy"] === "1",
    hasFingerprintReader: found["fingerprint_hw"] === "1",
    bwVersion: bwVersion,
    bwId: dependencyBwId(raw),
    sshCliMinVersion: SSH_CLI_MIN_VERSION,
    sshCliStatus: sshCliStatus
  }
}

// The rows the setup screen draws; `items` keeps them all for lookups by key.
function applicableDependencies(deps) {
  var out = []
  if (!deps || !deps.items) return out
  for (var i = 0; i < deps.items.length; i++) {
    if (deps.items[i].applicable) out.push(deps.items[i])
  }
  return out
}

function missingRequired(deps) {
  var missing = []
  if (!deps || !deps.items) return missing
  for (var i = 0; i < deps.items.length; i++) {
    if (deps.items[i].required && !deps.items[i].installed) missing.push(deps.items[i])
  }
  return missing
}

function normalizeReleaseVersion(raw) {
  var match = String(raw || "").trim().match(/^v?(\d{4})\.(\d{1,2})\.(\d{1,6})$/)
  if (!match) return ""
  return Number(match[1]) + "." + Number(match[2]) + "." + Number(match[3])
}

function compareReleaseVersions(a, b) {
  var left = normalizeReleaseVersion(a)
  var right = normalizeReleaseVersion(b)
  // Normalized, each is three plain numbers, which compareSemver() orders.
  return left && right ? compareSemver(left, right) : null
}

function dependencyByKey(deps, key) {
  if (!deps || !Array.isArray(deps.items)) return null
  return findBy(deps.items, "key", key)
}

function dependencyInstalled(deps, key) {
  var dep = dependencyByKey(deps, key)
  return Boolean(dep && dep.installed)
}

function vaultListMode(deps) {
  return dependencyInstalled(deps, "bw") && dependencyInstalled(deps, "jq") ? "sanitized" : "blocked"
}

function vaultListBlockedMessage(deps) {
  if (!dependencyInstalled(deps, "bw")) return "Bitwarden CLI is not installed yet."
  if (!dependencyInstalled(deps, "jq")) {
    return "jq is required to safely read vault items. Finish setup to continue."
  }
  return "Could not determine how to safely read vault items."
}

// SSH UI shows only once the probe confirmed a supporting CLI; an unknown
// version counts as unsupported.
function sshUiAvailable(deps, checked) {
  return Boolean(checked) && Boolean(deps) && deps.sshCliStatus === "supported"
}

function defaultSshCapability() {
  return {
    state: "unknown",
    keyCount: 0,
    message: "SSH key availability has not been checked yet."
  }
}

// The SSH capability of an already-parsed sanitized envelope (null: unread).
function sshCapabilityOf(parsed) {
  if (!parsed) return defaultSshCapability()
  if (parsed.sshCapability === "confirmed") {
    return {
      state: "confirmed",
      keyCount: parsed.sshKeys.length,
      message: parsed.sshKeys.length === 1
        ? "1 SSH key found."
        : parsed.sshKeys.length + " SSH keys found."
    }
  }
  return {
    state: "unconfirmed",
    keyCount: 0,
    message: "No SSH keys were returned. Server support remains unconfirmed."
  }
}

// "supported" | "unsupported" | "unknown" for a probed `bw --version`.
function sshCliSupport(version) {
  var normalized = normalizeReleaseVersion(version)
  if (!normalized) return "unknown"
  return compareReleaseVersions(normalized, SSH_CLI_MIN_VERSION) < 0 ? "unsupported" : "supported"
}

function vaultListFailureMessage(stderrText, deps, mode) {
  if (mode === "blocked") return vaultListBlockedMessage(deps)
  // Never echo the failed read's output (it can quote decrypted values); only
  // the already-probed version adds detail.
  var version = deps && deps.bwVersion ? deps.bwVersion : ""
  if (version && compareReleaseVersions(version, SSH_MALFORMED_ITEM_FIX_VERSION) < 0) {
    return SANITIZED_LIST_ERROR + SANITIZED_LIST_SSH_FIX_HINT
  }
  return SANITIZED_LIST_ERROR
}

// -------------------------------------------------------------------------
// SSH companion supervision
// -------------------------------------------------------------------------
//
// The companion holds decrypted private keys, so the panel supervises it: a
// tracked Process with stdin held open, stdout parsed line by line, and an
// environment of just XDG_RUNTIME_DIR. Everything here is pure; the panel
// owns the Process, timers and clock. The signing gate opens only on a
// well-formed v1 `ready` answering `hello`, and closes on anything else.

// MAX_CONTROL_LINE in the companion, enforced on its output too.
var SSH_AGENT_CONTROL_VERSION = 1
var SSH_AGENT_MAX_LINE_BYTES = 64 * 1024

var SSH_AGENT_HANDSHAKE_TIMEOUT_MS = 5000
var SSH_AGENT_BACKOFF_BASE_MS = 500
var SSH_AGENT_BACKOFF_MAX_MS = 30000
var SSH_AGENT_MAX_RESTARTS = 5
// Cap on `sshAgentApprovalWindowSec`: a grant lets a program sign without
// asking, so this is a security bound.
var SSH_AGENT_APPROVAL_WINDOW_MAX_SEC = 900
// A run this long counts as healthy and resets the failure count, so only
// consecutive quick deaths reach the restart cap.
var SSH_AGENT_HEALTHY_MS = 60 * 1000

// Messages the companion may send; anything else is a version mismatch.
var SSH_AGENT_EVENT_TYPES = [
  "ready", "unlock_required", "approval_required", "request_cancelled",
  "keys_loaded", "public_key", "locked", "load_failed", "grants_changed", "state_changed", "error"
]

function sshAgentHandshakeTimeoutMs() { return SSH_AGENT_HANDSHAKE_TIMEOUT_MS }

// The plugin directory from QML's `file://` URL. It is the base of the only
// executable launched by path, so it must be absolute with no traversal
// segment (literal or percent-encoded); otherwise "" disables the helper.
function pluginDirFromUrl(url) {
  if (typeof url !== "string" || url === "") return ""
  var raw = url
  if (raw.indexOf("file://") === 0) {
    raw = raw.slice("file://".length)
  } else if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(raw)) {
    return ""
  }
  var decoded = raw
  try {
    decoded = decodeURIComponent(raw)
  } catch (e) {
    return ""
  }
  return cleanAbsoluteDir(decoded)
}

// `dir` without trailing slashes, or "" unless it is absolute with no "." or
// ".." segment.
function cleanAbsoluteDir(dir) {
  if (typeof dir !== "string" || dir.charAt(0) !== "/") return ""
  var base = dir
  while (base.length > 1 && base.charAt(base.length - 1) === "/") base = base.slice(0, -1)
  var parts = base.split("/")
  for (var i = 0; i < parts.length; i++) {
    if (parts[i] === "." || parts[i] === "..") return ""
  }
  return base
}

// Run directly, not via `bash -c`, so closing stdin and killing the Process
// reach the process holding the keys.
function sshAgentHelperCommand(pluginDir, source, arch) {
  var path = helperPath(pluginDir, SSH_AGENT_HELPER_SPEC, source, arch)
  return path ? [path] : []
}

// The helper's whole environment (with `clearEnvironment: true`): it only
// needs XDG_RUNTIME_DIR, and no credential can leak into it.
function sshAgentHelperEnv(runtimeDir) {
  if (typeof runtimeDir !== "string" || runtimeDir.charAt(0) !== "/") return null
  return { XDG_RUNTIME_DIR: runtimeDir }
}

// One control-protocol line to the companion: {v, type, ...fields}.
function agentControlLine(type, fields) {
  var message = { v: SSH_AGENT_CONTROL_VERSION, type: type }
  for (var k in fields) message[k] = fields[k]
  return JSON.stringify(message) + "\n"
}

function agentEpoch(epoch) { return Math.floor(Number(epoch)) || 0 }

function sshAgentHelloLine() {
  return agentControlLine("hello")
}

function sshAgentShutdownLine() {
  return agentControlLine("shutdown")
}

// Bytes, not UTF-16 units, to match the companion's cap.
function utf8ByteLength(text) {
  // Bytes >= UTF-16 units, so skip counting a line already over the cap.
  if (text.length > SSH_AGENT_MAX_LINE_BYTES) return text.length
  var bytes = 0
  for (var i = 0; i < text.length; i++) {
    var code = text.charCodeAt(i)
    if (code < 0x80) bytes += 1
    else if (code < 0x800) bytes += 2
    else if (code >= 0xd800 && code <= 0xdbff) { bytes += 4; i++ }
    else bytes += 3
  }
  return bytes
}

// One line of companion stdout: {ok:true, message} or {ok:false, code,
// fatal}. Only a blank line (SplitParser's remainder) is non-fatal; anything
// not a well-formed v1 known-type object closes the gate.
function parseAgentEvent(line) {
  function fatal(code) { return { ok: false, code: code, fatal: true } }
  var text = (line === undefined || line === null) ? "" : String(line)
  if (text.charAt(text.length - 1) === "\n") text = text.slice(0, text.length - 1)
  if (text.charAt(text.length - 1) === "\r") text = text.slice(0, text.length - 1)
  if (text === "") return { ok: false, code: "EMPTY", fatal: false }
  if (utf8ByteLength(text) > SSH_AGENT_MAX_LINE_BYTES) return fatal("LINE_TOO_LONG")
  var parsed
  try {
    parsed = JSON.parse(text)
  } catch (e) {
    return fatal("MALFORMED")
  }
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) return fatal("MALFORMED")
  if (parsed.v !== SSH_AGENT_CONTROL_VERSION) return fatal("VERSION_MISMATCH")
  if (typeof parsed.type !== "string" || SSH_AGENT_EVENT_TYPES.indexOf(parsed.type) < 0) {
    return fatal("UNKNOWN_TYPE")
  }
  if (parsed.type === "ready") {
    if (typeof parsed.socketPath !== "string" || parsed.socketPath === ""
        || typeof parsed.fifoPath !== "string" || parsed.fifoPath === ""
        || typeof parsed.agentVersion !== "string" || parsed.agentVersion === "") {
      return fatal("MALFORMED")
    }
  }
  return { ok: true, message: parsed }
}

// 500 ms doubling to 30 s: quick for a helper replaced under a running shell,
// bounded for a broken build.
function sshAgentRestartDelayMs(failures) {
  var n = Math.floor(Number(failures))
  if (!isFinite(n) || n < 1) return SSH_AGENT_BACKOFF_BASE_MS
  var delay = SSH_AGENT_BACKOFF_BASE_MS * Math.pow(2, n - 1)
  return Math.min(SSH_AGENT_BACKOFF_MAX_MS, delay)
}

// -------------------------------------------------------------------------
// Client routing: the managed UWSM fragment and SSH_AUTH_SOCK diagnostics
// -------------------------------------------------------------------------
//
// SSH_AUTH_SOCK is how clients find an agent; the companion ignores it.
// Routing is advisory: the panel sees only the graphical session's
// environment, not shell rc files, TTYs or SSH sessions.

// Retry interval while another process (usually another shell mid-restart)
// holds the agent's runtime lock. Not a failure, so no backoff.
var SSH_AGENT_ELSEWHERE_RETRY_MS = 30 * 1000

// Whether another process holds the helper's runtime lock (the helper exits 1
// for every startup failure). Tests the file first, since flock(1) would
// create it; never follows a symlink. Exit 75: held.
function sshAgentLockProbeCommand(runtimeDir) {
  var lock = runtimeFilePath(runtimeDir, "ssh-agent.lock")
  if (!lock) return null
  return ["bash", "-c",
    "[ -f \"$1\" ] && [ ! -L \"$1\" ] || exit 0; exec flock -n -E 75 \"$1\" true",
    "_", lock]
}

// Removes the helper's runtime files once nothing holds its lock, as its own
// shutdown would. For a helper killed with the shell objects (plugin disabled
// or removed), which cannot clean up after itself. Run detached; waits up to
// 5 s for the lock and deletes while holding it, so a helper starting
// meanwhile cannot lose a fresh socket. Never follows a symlink.
function sshAgentRuntimeCleanupCommand(runtimeDir) {
  var dir = runtimeFilePath(runtimeDir, "")
  if (!dir) return null
  return ["bash", "-c",
    "d=\"${1%/}\"; l=\"$d/ssh-agent.lock\"; "
    + "[ -d \"$d\" ] && [ ! -L \"$d\" ] && [ -f \"$l\" ] && [ ! -L \"$l\" ] || exit 0; "
    + "for _ in $(seq 50); do "
    + "flock -n -E 75 \"$l\" rm -f -- \"$d/ssh-agent.sock\" \"$d/ssh-keys.fifo\" \"$l\"; "
    + "[ $? -eq 75 ] || { rmdir -- \"$d\" 2>/dev/null; exit 0; }; sleep 0.1; done",
    "_", dir]
}

function sshAgentLockHeld(exitCode) {
  return Number(exitCode) === 75
}

// `name` in the plugin's runtime directory, or "" without an absolute runtimeDir.
function runtimeFilePath(runtimeDir, name) {
  if (typeof runtimeDir !== "string" || runtimeDir.charAt(0) !== "/") return ""
  return runtimeDir + "/" + RUNTIME_SUBDIR + "/" + name
}

function sshAgentSocketPath(runtimeDir) { return runtimeFilePath(runtimeDir, "ssh-agent.sock") }

// Per-load nonce, so no other same-UID process can inject keys into the FIFO.
// Sent to the companion on stdin and to jq in the environment, never argv.
var LOAD_ID_ENV = "QSBW_LOAD_ID"
var LOAD_ID_RE = /^[0-9a-f]{32}$/

function loadIdEnvVar() { return LOAD_ID_ENV }

function isValidLoadId(value) {
  return typeof value === "string" && LOAD_ID_RE.test(value)
}

// 128 bits from the kernel CSPRNG.
function loadIdCommand() {
  var script = "LC_ALL=C od -An -tx1 -N16 /dev/urandom 2>/dev/null | tr -d ' \n'"
  return ["bash", "-c", script]
}

function sshAgentLoadBeginLine(epoch, loadId) {
  if (!isValidLoadId(loadId)) return ""
  return agentControlLine("key_load_begin", { epoch: agentEpoch(epoch), loadId: loadId })
}

function sshAgentLoadEndLine(epoch, ok) {
  return agentControlLine("key_load_end", { epoch: agentEpoch(epoch), status: ok ? "ok" : "failed" })
}

function sshAgentVaultLockedLine(epoch) {
  return agentControlLine("vault_locked", { epoch: agentEpoch(epoch) })
}

function sshAgentLoggedOutLine() {
  return agentControlLine("vault_logged_out")
}

// UWSM reads env.d fragments at login. The plugin owns one file, recognized by
// its exact contents, never by name alone.
var UWSM_FRAGMENT_REL = ".config/uwsm/env.d/50-qs-bitwarden-ssh-agent"

function uwsmFragmentDisplayPath() {
  return "~/" + UWSM_FRAGMENT_REL
}

// ${XDG_RUNTIME_DIR} is expanded at login, not now.
function uwsmFragmentContent() {
  return "# Managed by the qs-bitwarden-cli Quickshell plugin.\n"
    + "# Routes SSH clients to the Bitwarden agent. Delete this file to stop.\n"
    + "export SSH_AUTH_SOCK=\"${XDG_RUNTIME_DIR}/" + RUNTIME_SUBDIR + "/ssh-agent.sock\"\n"
}

// Exit codes of the write and remove scripts, read by parseUwsmActionResult().
var UWSM_EXIT_NO_HOME = 3
var UWSM_EXIT_PARENT = 4
var UWSM_EXIT_SYMLINK = 5
var UWSM_EXIT_FOREIGN = 6
var UWSM_EXIT_WRITE = 7

// `$(cat)` strips trailing newlines, so the expected content is compared
// stripped too.
function uwsmExpectedShell() {
  var expected = uwsmFragmentContent().replace(/\n+$/, "")
  return "__want=" + shellQuote(expected) + "; "
    + "__frag=\"$HOME/" + UWSM_FRAGMENT_REL + "\"; "
}

function uwsmForeignShell() {
  return "[ ! -f \"$__frag\" ] || [ \"$(cat \"$__frag\" 2>/dev/null)\" != \"$__want\" ]"
}

function uwsmInspectCommand() {
  var script = "test -n \"${HOME:-}\" || { echo no-home; exit 0; }; "
    + uwsmExpectedShell()
    // -L first, and lstat throughout: a symlink here must be reported as one
    // rather than resolved into whatever it points at.
    + "if [ -L \"$__frag\" ]; then echo symlink; exit 0; fi; "
    + "if [ ! -e \"$__frag\" ]; then echo absent; exit 0; fi; "
    + "if [ ! -f \"$__frag\" ]; then echo foreign; exit 0; fi; "
    + "if [ ! -r \"$__frag\" ]; then echo unreadable; exit 0; fi; "
    + "if [ \"$(cat \"$__frag\")\" = \"$__want\" ]; then echo managed; else echo foreign; fi"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function uwsmWriteCommand() {
  var script = "test -n \"${HOME:-}\" || exit " + UWSM_EXIT_NO_HOME + "; "
    + uwsmExpectedShell()
    + "__dir=\"$(dirname \"$__frag\")\"; "
    // -m applies only to directories this actually creates, so an existing
    // ~/.config keeps whatever mode the user gave it.
    + "mkdir -p -m 700 \"$__dir\" || exit " + UWSM_EXIT_PARENT + "; "
    + "if [ -L \"$__frag\" ]; then exit " + UWSM_EXIT_SYMLINK + "; fi; "
    // Anything already there that is not byte-for-byte ours is somebody
    // else's file. Rewriting our own content is allowed and is a no-op.
    + "if [ -e \"$__frag\" ]; then "
    + "  if " + uwsmForeignShell() + "; then exit " + UWSM_EXIT_FOREIGN + "; fi; "
    + "fi; "
    // Same directory, so the rename is atomic: a reader at login time sees
    // either the old file or the complete new one, never a half-written
    // fragment that would break the session's environment.
    + "__tmp=\"$(mktemp \"$__dir/.50-qs-bitwarden-ssh-agent.XXXXXX\")\" || exit " + UWSM_EXIT_WRITE + "; "
    + "{ printf '%s\\n' \"$__want\" > \"$__tmp\" && chmod 644 \"$__tmp\" && mv -f \"$__tmp\" \"$__frag\"; } "
    + "|| { rm -f \"$__tmp\"; exit " + UWSM_EXIT_WRITE + "; }; "
    + "echo written"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Removes everything the plugin stores outside its folder (keyring, state,
// data), since `omarchy plugin remove` has no uninstall hook. Leaves bw's own
// sign-in (the default account) and shell.json alone; the other accounts'
// sign-ins live in the plugin's data and go with it.
function pluginDataRemoveCommand() {
  var script = "test -n \"${HOME:-}\" || exit " + PLUGIN_DATA_EXIT_NO_HOME + "; "
    + "__state=\"${XDG_STATE_HOME:-$HOME/.local/state}/qs-bitwarden-cli\"; "
    + "__data=\"${XDG_DATA_HOME:-$HOME/.local/share}/qs-bitwarden-cli\"; "
    // Each step reports independently; one failing does not stop the rest.
    + "__done=''; "
    + "if secret-tool clear service qs-bitwarden-cli 2>/dev/null; then __done=\"$__done keyring\"; fi; "
    + "if [ -e \"$__state\" ]; then rm -rf -- \"$__state\" && __done=\"$__done state\"; fi; "
    + "if [ -d \"$__data/accounts\" ] && [ ! -L \"$__data/accounts\" ] "
    + "&& find \"$__data/accounts\" -mindepth 1 -maxdepth 1 -type d -name '????????????????' | grep -q .; "
    + "then __done=\"$__done accounts\"; fi; "
    + "if [ -e \"$__data\" ]; then rm -rf -- \"$__data\" && __done=\"$__done data\"; fi; "
    + "printf 'removed%s\\n' \"$__done\""
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

var PLUGIN_DATA_EXIT_NO_HOME = 3

function parsePluginDataRemoval(exitCode, stdout) {
  var code = Math.floor(Number(exitCode))
  if (code === PLUGIN_DATA_EXIT_NO_HOME) {
    return { ok: false, message: "No HOME is set, so there is nothing to clear." }
  }
  if (code !== 0) {
    return { ok: false, message: "Could not remove the plugin's stored data." }
  }
  var line = String(stdout === undefined || stdout === null ? "" : stdout).trim()
  var cleared = []
  if (line.indexOf("keyring") >= 0) cleared.push("keyring entries")
  if (line.indexOf("state") >= 0) cleared.push("learned suggestions")
  if (line.indexOf("data") >= 0) cleared.push("exported public keys")
  if (line.indexOf("accounts") >= 0) cleared.push("the sign-ins of accounts added in the panel")
  if (cleared.length === 0) {
    return { ok: true, message: "Nothing was left to remove." }
  }
  return { ok: true,
    message: "Removed " + cleared.join(", ")
      + ". Your vault is untouched; run `bw logout` separately if you want that too." }
}

function uwsmRemoveCommand() {
  var script = "test -n \"${HOME:-}\" || exit " + UWSM_EXIT_NO_HOME + "; "
    + uwsmExpectedShell()
    + "if [ -L \"$__frag\" ]; then exit " + UWSM_EXIT_SYMLINK + "; fi; "
    + "if [ ! -e \"$__frag\" ]; then echo absent; exit 0; fi; "
    + "if " + uwsmForeignShell() + "; then exit " + UWSM_EXIT_FOREIGN + "; fi; "
    + "rm -f \"$__frag\" || exit " + UWSM_EXIT_WRITE + "; "
    + "echo removed"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

var UWSM_LOGIN_NOTE = "UWSM applies this at your next graphical login, so log out and log back in. "
  + "Restarting the shell is not enough: it cannot change the environment of programs that are already running."

function parseExitCodeResult(exitCode, stdout, parseSuccess, failureMap, defaultFailureMessage) {
  var code = Math.floor(Number(exitCode))
  var out = String(stdout === undefined || stdout === null ? "" : stdout).trim()
  if (code === 0) {
    var success = parseSuccess(out)
    if (success) return success
  }
  if (failureMap && failureMap[code] !== undefined) {
    return { ok: false, code: failureMap[code].code, message: failureMap[code].message }
  }
  return { ok: false, code: "FAILED", message: defaultFailureMessage || "" }
}

function parseUwsmInspection(raw) {
  var where = uwsmFragmentDisplayPath()
  var messages = {
    "managed": "Routing is set up. " + where + " is the file this plugin wrote, "
      + "and turning the agent off removes it.",
    "absent": "No routing file. SSH clients will keep using whatever agent your session already has.",
    "symlink": where + " is a symlink, so this plugin will not write to it or "
      + "remove it. Replace it with a regular file yourself if you want it managed here.",
    "unreadable": where + " exists but cannot be read, so it is left alone.",
    "no-home": "No HOME is set, so there is nowhere to put a routing file.",
    "foreign": where + " already exists and is not the file this plugin writes, "
      + "so it is left untouched. Remove or edit it yourself to change routing."
  }
  var verdict = String(raw === undefined || raw === null ? "" : raw).trim()
  // An unrecognized verdict reads as a file that is not this plugin's.
  var state = messages.hasOwnProperty(verdict) ? verdict : "foreign"
  return { state: state, removable: state === "managed", message: messages[state] }
}

// The status line about routing, judged by the fragment file (what the next
// login will get), not by this session's SSH_AUTH_SOCK (fixed at login).
function sshAgentRoutingNotice(fragment, routing) {
  var fragmentState = fragment && fragment.state ? String(fragment.state) : "unknown"
  var routingState = routing && routing.state ? String(routing.state) : "unknown"
  // Those states are explained in full in the routing section.
  if (fragmentState === "unknown" || fragmentState === "no-home") {
    return { text: "", urgent: false }
  }
  if (fragmentState !== "managed") {
    return { text: "SSH clients are not routed here, and will not be at your next login.",
      urgent: true }
  }
  if (routingState !== "matches") {
    return { text: "Routing is written. It takes effect at your next login.", urgent: false }
  }
  return { text: "", urgent: false }
}

function parseUwsmActionResult(exitCode, stdout) {
  var failures = {}
  failures[UWSM_EXIT_NO_HOME] = { code: "NO_HOME",
    message: "No HOME is set, so there is nowhere to put a routing file." }
  failures[UWSM_EXIT_PARENT] = { code: "PARENT",
    message: "Could not create " + uwsmFragmentDisplayPath() + "'s parent directory." }
  failures[UWSM_EXIT_SYMLINK] = { code: "SYMLINK",
    message: uwsmFragmentDisplayPath() + " is a symlink. This plugin will not write through it "
      + "or delete it; sort that path out yourself first." }
  failures[UWSM_EXIT_FOREIGN] = { code: "FOREIGN",
    message: uwsmFragmentDisplayPath() + " already exists and is not this plugin's file, so it was "
      + "left untouched. Remove or edit it yourself to change routing." }

  return parseExitCodeResult(exitCode, stdout, function(out) {
    if (out === "written") {
      return { ok: true, code: "WRITTEN",
        message: "Routing file written to " + uwsmFragmentDisplayPath() + ". " + UWSM_LOGIN_NOTE }
    }
    if (out === "removed" || out === "absent") {
      return { ok: true, code: out === "removed" ? "REMOVED" : "ABSENT",
        message: out === "removed"
          ? "Routing file removed. Programs already running keep the old value until you log out and back in."
          : "There was no routing file to remove." }
    }
    return null
  }, failures, "Could not update " + uwsmFragmentDisplayPath() + ".")
}

// Most specific first: this plugin's socket also contains "bitwarden".
var SSH_AUTH_SOCK_OWNERS = [
  { re: /\/gcr\/|\/keyring\//i, name: "GNOME Keyring" },
  { re: /1password/i, name: "1Password" },
  { re: /gpg-agent/i, name: "GPG Agent" },
  { re: /bitwarden/i, name: "Bitwarden Desktop" },
  { re: /^\/tmp\/ssh-[^/]+\/agent\./, name: "OpenSSH ssh-agent" }
]

function sshAuthSockTerminalCheck() {
  return "echo \"$SSH_AUTH_SOCK\"; ssh-add -L"
}

// Descriptive only; never a prerequisite.
function sshAuthSockDiagnostic(sock, runtimeDir) {
  var value = (sock === undefined || sock === null) ? "" : String(sock)
  var ours = sshAgentSocketPath(runtimeDir)
  var check = sshAuthSockTerminalCheck()
  if (!ours) {
    return { state: "unknown", owner: "", terminalCheck: check,
      message: "Without a runtime directory there is no socket path to compare against." }
  }
  if (value === "") {
    return { state: "unset", owner: "", terminalCheck: check,
      message: "This session has no SSH_AUTH_SOCK, so SSH clients started from it have no agent yet." }
  }
  if (value === ours) {
    return { state: "matches", owner: "", terminalCheck: check,
      message: "This session points at the Bitwarden agent. Terminals you opened earlier may not; check with:" }
  }
  var owner = ""
  for (var i = 0; i < SSH_AUTH_SOCK_OWNERS.length; i++) {
    if (SSH_AUTH_SOCK_OWNERS[i].re.test(value)) { owner = SSH_AUTH_SOCK_OWNERS[i].name; break }
  }
  return { state: "elsewhere", owner: owner, terminalCheck: check,
    message: "This session points at " + (owner ? owner : "another agent")
      + " instead of the Bitwarden agent. Changing that is your choice; check any terminal with:" }
}

// -------------------------------------------------------------------------
// The bundled helper
// -------------------------------------------------------------------------
//
// Shipped helpers are checked before use: present, executable, right
// architecture, matching checksum, passing self-test, matching protocol.
// SHA256SUMS sits beside the binary, so it catches stale or incomplete files,
// not tampering; provenance is covered by the release attestation.
//
// Every architecture a release ships, by its `uname -m` name: the bin/
// directory its helpers are in, and the ELF e_machine byte they carry.
// scripts/build-agent.sh (SUPPORTED_ARCHES) builds exactly these.
var HELPER_ARCHITECTURES = {
  "x86_64": { dir: "x86_64-linux", elfMachine: "3e" },
  "aarch64": { dir: "aarch64-linux", elfMachine: "b7" }
}
// Other `uname -m` spellings of the same machines.
var HELPER_ARCHITECTURE_ALIASES = { "amd64": "x86_64", "arm64": "aarch64" }
var SSH_AGENT_SUMS_RELATIVE = "bin/SHA256SUMS"
// Cargo's debug build, used when the shipped binary is absent or unusable;
// the settings screen names which one is running.
var SSH_AGENT_DEVELOPMENT_RELATIVE = "agent/target/debug/qs-bitwarden-ssh-agent"

// A shipped architecture's name for a `uname -m` value, or "".
function helperArchitecture(machine) {
  var name = String(machine === undefined || machine === null ? "" : machine).trim()
  if (Object.prototype.hasOwnProperty.call(HELPER_ARCHITECTURE_ALIASES, name)) {
    name = HELPER_ARCHITECTURE_ALIASES[name]
  }
  return Object.prototype.hasOwnProperty.call(HELPER_ARCHITECTURES, name) ? name : ""
}

// The shipped helper's path relative to the plugin for an architecture, or ""
// for one no release ships.
function helperBundledRelative(spec, arch) {
  var name = helperArchitecture(arch)
  return name ? "bin/" + HELPER_ARCHITECTURES[name].dir + "/" + spec.name : ""
}

// In preference order: shipped artifact (for a shipped architecture), then
// local build.
function helperCandidates(pluginDir, spec, arch) {
  var root = cleanAbsoluteDir(pluginDir)
  if (!root) return []
  var out = []
  var bundled = helperBundledRelative(spec, arch)
  if (bundled) out.push({ source: "bundled", path: root + "/" + bundled })
  out.push({ source: "development", path: root + "/" + spec.development })
  return out
}

// The absolute path of the candidate the inspection accepted, or "". Never a
// guess: an unaccepted source launches nothing, and the shipped one needs the
// architecture the inspection reported.
function helperPath(pluginDir, spec, source, arch) {
  var accepted = findBy(helperCandidates(pluginDir, spec, arch), "source", source)
  return accepted ? accepted.path : ""
}

// Banner text when a local build serves SSH keys: it has no digest or
// provenance. Says whether the shipped one was rejected or just absent; the
// fix is to reinstall the plugin.
function sshAgentDevelopmentHelperWarning(helper) {
  var checksum = helper && helper.checksum ? helper.checksum : "unchecked"
  var why = checksum === "mismatch"
    ? "The shipped helper failed its checksum, so a locally built one is serving your SSH keys."
    : "A locally built helper is serving your SSH keys, not the shipped one."
  return why + " It carries no recorded digest and no build provenance. "
    + "Reinstall the plugin to restore the shipped helper before trusting a signature from it."
}

function sshAgentHelperSourceLabel(source) {
  if (source === "bundled") return "the helper shipped with this plugin"
  if (source === "development") return "a locally built development helper, not the shipped artifact"
  return ""
}

// The shell `case` arms that read this machine's architecture: the shipped
// helper's path, its SHA256SUMS line (its path relative to bin/, exactly) and
// the ELF machine byte. An architecture no release ships leaves them empty.
function helperArchitectureCases(spec) {
  var arms = ""
  for (var arch in HELPER_ARCHITECTURES) {
    var spellings = [arch]
    for (var alias in HELPER_ARCHITECTURE_ALIASES) {
      if (HELPER_ARCHITECTURE_ALIASES[alias] === arch) spellings.push(alias)
    }
    var rel = helperBundledRelative(spec, arch)
    var sumsLine = "^[0-9a-f]{64}  " + rel.replace(/^bin\//, "").replace(/[.]/g, "\\.") + "$"
    arms += spellings.join("|") + ") __arch=" + shellQuote(arch)
      + "; __bundled=" + shellQuote(rel)
      + "; __sums_line=" + shellQuote(sumsLine)
      + "; __elf=" + shellQuote(HELPER_ARCHITECTURES[arch].elfMachine) + ";; "
  }
  return "case \"$(uname -m 2>/dev/null)\" in " + arms
    + "*) __arch=''; __bundled=''; __sums_line=''; __elf='';; esac; "
}

// Checks both candidates in one shell and reports the first usable one as
// `key=value` lines; none of the helper's own output reaches a message.
// `spec` gives the binary name, development path and the sed expression that
// reads its protocol version from `--version`. The shipped helper is the one
// for this machine's architecture (`uname -m`), reported as `arch=`.
function helperInspectCommand(pluginDir, spec) {
  var root = cleanAbsoluteDir(pluginDir)
  if (!root) return ["bash", "-c", "echo state=missing"]

  var script = "__root=" + shellQuote(root) + "; "
    + helperArchitectureCases(spec)
    + "__report() { printf '%s\\n' \"$@\" \"arch=$__arch\"; exit 0; }; "
    + "__found=''; "
    // Shipped first; a local build only if that is absent or unusable.
    + "for __pair in \"bundled:$__bundled\" " + shellQuote("development:" + spec.development) + "; do "
    + "  __source=\"${__pair%%:*}\"; __rel=\"${__pair#*:}\"; "
    // No release ships this architecture: say so, and try a local build.
    + "  if [ -z \"$__rel\" ]; then __found=\"$__source\"; __state=unsupported-architecture; continue; fi; "
    + "  __bin=\"$__root/$__rel\"; "
    + "  [ -e \"$__bin\" ] || continue; "
    + "  __found=\"$__source\"; "
    + "  [ -f \"$__bin\" ] || { __state=not-a-file; continue; }; "
    + "  [ -x \"$__bin\" ] || { __state=not-executable; continue; }; "
    // ELF magic first, so LFS placeholders and truncated files fail clearly.
    + "  __magic=\"$(head -c 4 -- \"$__bin\" 2>/dev/null | od -An -tx1 | tr -d ' \\n')\"; "
    + "  [ \"$__magic\" = \"7f454c46\" ] || { __state=not-elf; continue; }; "
    + "  __machine=\"$(od -An -tx1 -j 18 -N 1 -- \"$__bin\" 2>/dev/null | tr -d ' \\n')\"; "
    + "  [ -z \"$__elf\" ] || [ \"$__machine\" = \"$__elf\" ] || { __state=wrong-architecture; continue; }; "
    // Shipped artifact only, and only its own SHA256SUMS line, so one stale
    // helper cannot disable the other. A missing line is a mismatch, and so
    // is a missing SHA256SUMS: shipped bytes are never run unchecked.
    + "  __checksum=unchecked; "
    + "  if [ \"$__source\" = bundled ]; then "
    + "    __line=\"$(grep -E \"$__sums_line\" \"$__root/" + SSH_AGENT_SUMS_RELATIVE + "\" 2>/dev/null | head -1)\"; "
    + "    if [ -n \"$__line\" ] && ( cd \"$__root/bin\" && printf '%s\\n' \"$__line\" | sha256sum -c --status ) 2>/dev/null; then "
    + "      __checksum=match; "
    + "    else __checksum=mismatch; __state=checksum-mismatch; continue; fi; "
    + "  fi; "
    // Bounded, so a hung helper cannot stall startup.
    + "  __version=\"$(timeout 5 \"$__bin\" --version 2>/dev/null | head -c 200)\"; "
    + "  case \"$__version\" in *" + shellQuote(spec.name + " ") + "*) ;; *) __state=no-version; continue;; esac; "
    + "  __semver=\"$(printf '%s' \"$__version\" | sed -n " + shellQuote("s/.*" + spec.name + " \\([0-9.]*\\).*/\\1/p") + ")\"; "
    + "  __proto=\"$(printf '%s' \"$__version\" | sed -n " + shellQuote(spec.protocolSed) + ")\"; "
    // What the helper says after its protocol (spec.capability), if this
    // helper has one to say: one from before it reports 0.
    + (spec.capability
      ? "  __cap=0; case \"$__version\" in *" + shellQuote(") " + spec.capability) + ") __cap=1;; esac; "
      : "")
    // The audit (vault/src/main.rs AUDIT), said before the protocol.
    + (spec.audit
      ? "  __audit=0; case \"$__version\" in *" + shellQuote(" " + spec.audit + " (protocol ") + "*) __audit=1;; esac; "
      : "")
    + "  if timeout 20 \"$__bin\" --self-test >/dev/null 2>&1; then __self=pass; "
    + "  else __self=fail; __state=self-test-failed; continue; fi; "
    + "  __report state=ok \"source=$__source\" \"version=$__semver\" \"protocol=$__proto\" "
    + "\"checksum=$__checksum\" \"selfTest=$__self\"" + (spec.capability ? " \"capability=$__cap\"" : "")
    + (spec.audit ? " \"audit=$__audit\"" : "") + "; "
    + "done; "
    + "if [ -z \"$__found\" ]; then __report state=missing; fi; "
    // Keep the checksum verdict in failures, so "mismatch" is not "unchecked".
    + "__report \"state=${__state:-unusable}\" \"source=$__found\" "
    + "\"checksum=${__checksum:-unchecked}\" \"selfTest=${__self:-}\""
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

var SSH_AGENT_HELPER_SPEC = {
  name: "qs-bitwarden-ssh-agent",
  development: SSH_AGENT_DEVELOPMENT_RELATIVE,
  protocolSed: "s/.*protocol \\([0-9]*\\).*/\\1/p"
}

function sshAgentHelperInspectCommand(pluginDir) {
  return helperInspectCommand(pluginDir, SSH_AGENT_HELPER_SPEC)
}

function uninspectedHelper() {
  return { state: "unknown", source: "", arch: "", version: "", protocol: 0,
    checksum: "unchecked", selfTest: "", message: "" }
}

// Parses the inspection lines; the panel, not the script, judges the protocol.
function parseHelperInspection(raw, expectedProtocol, messages) {
  var fields = { state: "missing", source: "", arch: "", version: "", protocol: 0,
    checksum: "unchecked", selfTest: "" }
  var lines = String(raw === undefined || raw === null ? "" : raw).split("\n")
  for (var i = 0; i < lines.length; i++) {
    var cut = lines[i].indexOf("=")
    if (cut <= 0) continue
    var key = lines[i].slice(0, cut)
    var value = lines[i].slice(cut + 1)
    if (key === "protocol") fields.protocol = Math.floor(Number(value)) || 0
    else if (fields[key] !== undefined) fields[key] = value
  }
  // Only a shipped architecture's name; it picks the bin/ directory.
  fields.arch = helperArchitecture(fields.arch)
  if (fields.state === "ok" && fields.source === "bundled" && !fields.arch) fields.state = "unusable"
  if (fields.state === "ok" && fields.protocol !== expectedProtocol) {
    fields.state = "protocol-mismatch"
  }
  fields.message = fields.state === "ok" ? "" : (messages[fields.state] || messages.unusable)
  return fields
}

function helperMessages(noun, manifest, protocolMismatch) {
  var the = "The " + noun
  return {
    "missing": the + " was not found. A release ships one; a source checkout needs "
      + "`cargo build --manifest-path " + manifest + " --locked`.",
    "not-a-file": the + " path is not a file.",
    "not-executable": the + " is not executable. A clone from an archive can drop "
      + "file modes; `chmod +x` on it is enough.",
    "not-elf": the + " is not a program. A partial clone, or Git LFS leaving a "
      + "placeholder, both look like this.",
    "wrong-architecture": the + " was built for a different processor than this "
      + "machine's. A copy mixed up between architectures looks like this; reinstall the plugin.",
    "unsupported-architecture": the + " is not shipped for this machine's processor; "
      + "releases ship x86_64 and aarch64 Linux builds. Elsewhere, build it with "
      + "`cargo build --manifest-path " + manifest + " --locked`.",
    "checksum-mismatch": the + " does not match its recorded checksum. That usually "
      + "means a stale binary after an update, or an incomplete clone.",
    "no-version": the + " did not report a usable version.",
    "self-test-failed": the + " failed its own self-test on this machine.",
    "protocol-mismatch": the + " " + protocolMismatch + " than this version of the plugin. "
      + "Reinstall the plugin so both come from the same release.",
    "unusable": the + " could not be used."
  }
}

var SSH_AGENT_HELPER_MESSAGES = helperMessages("SSH agent helper", "agent/Cargo.toml",
  "speaks a different control protocol")

function parseSshAgentHelperInspection(raw) {
  return parseHelperInspection(raw, SSH_AGENT_CONTROL_VERSION, SSH_AGENT_HELPER_MESSAGES)
}

// Whether a helper passed inspection. A failure disables only its feature.
function helperReady(inspection) {
  return Boolean(inspection) && inspection.state === "ok"
}

// -------------------------------------------------------------------------
// The quick-unlock tool
// -------------------------------------------------------------------------
//
// `qs-bitwarden-unlock-key` encrypts the master password under keys from
// argon2, fido2-assert and systemd-creds. Shipped and inspected like the SSH
// helper. If it fails, only quick unlock is disabled.
var UNLOCK_KEY_ENVELOPE_VERSION = 1
// The command-line contract the builders above speak. v2 reads the account from
// QSBW_ACCOUNT_ID and QSBW_SERVER instead of --account-id and --server, so a
// v1 binary (which would refuse the missing flags) is turned away up front.
var UNLOCK_KEY_CLI_VERSION = 2
var UNLOCK_KEY_DEVELOPMENT_RELATIVE = "unlock-key/target/debug/qs-bitwarden-unlock-key"

var UNLOCK_KEY_SPEC = {
  name: "qs-bitwarden-unlock-key",
  development: UNLOCK_KEY_DEVELOPMENT_RELATIVE,
  protocolSed: "s/.*cli v\\([0-9]*\\).*/\\1/p"
}

function unlockKeyInspectCommand(pluginDir) {
  return helperInspectCommand(pluginDir, UNLOCK_KEY_SPEC)
}

var UNLOCK_KEY_MESSAGES = helperMessages("quick-unlock tool", "unlock-key/Cargo.toml",
  "uses a different command interface")

function parseUnlockKeyInspection(raw) {
  return parseHelperInspection(raw, UNLOCK_KEY_CLI_VERSION, UNLOCK_KEY_MESSAGES)
}

// -------------------------------------------------------------------------
// The vault helper
// -------------------------------------------------------------------------
//
// `qs-bitwarden-vault` holds the unlocked vault outside the shell, so a shell
// crash cannot put the session key or the decrypted items in a core dump
// (docs/vault-helper.md). The panel talks to it only on its stdin/stdout, one
// JSON object per line. It runs the panel's `bw` commands with the session
// added to their environment, and keeps every item's secrets: the list the
// panel gets has none, and a password copy never passes through here.
//
// Shipped and inspected like the other helpers. If it is missing or fails,
// the panel works as before (the session and secrets in the shell) and says
// crash protection is off.
var VAULT_HELPER_PROTOCOL = 1
// What `session` holds while the helper has the key: the helper prints this
// in the key's place, shaped like a key so the panel's parsing is unchanged.
var VAULT_HELD_SESSION = "HELD-BY-QS-BITWARDEN-VAULT-HELPER-SESSION"

function vaultHeldSession() { return VAULT_HELD_SESSION }

// A password the helper holds, as the panel passes it around: a reference by
// name, never the value. Put one in a VaultProcess's environment and the
// helper (or, falling back, the panel) fills in the value for that run only.
// The NUL cannot occur in a real environment value.
var HELD_SECRET_PREFIX = "\u0000qsbw-held:"

function heldSecretRef(name) { return HELD_SECRET_PREFIX + String(name) }

function heldSecretName(value) {
  var text = typeof value === "string" ? value : ""
  return text.indexOf(HELD_SECRET_PREFIX) === 0 ? text.slice(HELD_SECRET_PREFIX.length) : ""
}
var VAULT_HELPER_DEVELOPMENT_RELATIVE = "vault/target/debug/qs-bitwarden-vault"

// `capability`: what a helper that stages list reads says after its protocol
// in `--version` (vault/src/main.rs STAGED_LISTS). The protocol number is the
// same with and without it, so each works with the other's panel.
var VAULT_HELPER_SPEC = {
  name: "qs-bitwarden-vault",
  development: VAULT_HELPER_DEVELOPMENT_RELATIVE,
  protocolSed: "s/.*protocol \\([0-9]*\\).*/\\1/p",
  capability: "staged-lists",
  audit: "audit"
}

function vaultHelperInspectCommand(pluginDir) {
  return helperInspectCommand(pluginDir, VAULT_HELPER_SPEC)
}

var VAULT_HELPER_MESSAGES = helperMessages("vault helper", "vault/Cargo.toml",
  "speaks a different protocol")

// `staging`: the helper inspected stages a list read until the panel commits
// it. Only the inspection's own `capability=1` says so; a helper from before
// staging prints no such line and is asked the old way.
function parseVaultHelperInspection(raw) {
  var fields = parseHelperInspection(raw, VAULT_HELPER_PROTOCOL, VAULT_HELPER_MESSAGES)
  fields.staging = fields.state === "ok" && String(raw || "").split("\n").indexOf("capability=1") !== -1
  // And whether it answers the audit (Watchtower): one that does not is
  // never asked, since its error could not be tied to the question.
  fields.audit = fields.state === "ok" && String(raw || "").split("\n").indexOf("audit=1") !== -1
  return fields
}

function vaultHelperPath(pluginDir, source, arch) {
  return helperPath(pluginDir, VAULT_HELPER_SPEC, source, arch)
}

// The banner while the vault is held in the shell instead.
function vaultHelperWarning(reason) {
  return "Crash protection is off: " + (String(reason || "").trim() || "the vault helper is unavailable.")
    + " The vault is held in the shell, so a shell crash could write it to a core dump."
}

// The banner while the helper cannot be used and the vault stays locked
// (`allowVaultWithoutHelper` not set).
function vaultHelperUnavailableWarning(reason) {
  return "The vault stays locked: " + (String(reason || "").trim() || "the vault helper is unavailable.")
    + " Click here to check again. To hold the vault in the shell instead, without crash protection,"
    + " set allowVaultWithoutHelper in shell.json."
}

// One request line. `fields` must not carry `type` or `v`.
function vaultHelperLine(type, fields) {
  var message = { type: type, v: VAULT_HELPER_PROTOCOL }
  for (var k in fields) message[k] = fields[k]
  return JSON.stringify(message) + "\n"
}

// A run's request: `env` values are strings, or null to unset; `inject`
// names a held value per variable ("session" or "secret:<name>").
function vaultExecLine(id, argv, env, inject, capture, stdin) {
  var fields = { id: id, argv: argv, env: vaultEnv(env || {}), inject: inject || {}, capture: capture || "plain" }
  if (stdin !== undefined && stdin !== null && stdin !== "") fields.stdin = String(stdin)
  return vaultHelperLine("exec", fields)
}

// The helper's longest request (vault/src/control.rs MAX_LINE), in bytes
// without the newline. It reads a longer one to its end and drops it without
// a word, so a run sent that way never exits.
var VAULT_HELPER_MAX_LINE_BYTES = 4 * 1024 * 1024

function vaultHelperLineTooLong(line) {
  var text = String(line || "").replace(/\n$/, "")
  // A UTF-16 unit is one to three bytes (a surrogate pair four for two).
  if (text.length > VAULT_HELPER_MAX_LINE_BYTES) return true
  if (text.length * 3 <= VAULT_HELPER_MAX_LINE_BYTES) return false
  var bytes = 0
  for (var i = 0; i < text.length; i++) {
    var code = text.charCodeAt(i)
    bytes += code < 0x80 ? 1 : (code < 0x800 || (code >= 0xd800 && code <= 0xdfff) ? 2 : 3)
  }
  return bytes > VAULT_HELPER_MAX_LINE_BYTES
}

// A reply line, or null if it is not one.
function parseVaultHelperLine(line) {
  try {
    var message = JSON.parse(String(line || ""))
    return message && typeof message === "object" && typeof message.type === "string" ? message : null
  } catch (e) {
    return null
  }
}

// Only strings (or null) reach the helper's environment map.
function vaultEnv(env) {
  var out = {}
  for (var k in env) {
    var value = env[k]
    out[k] = value === null || value === undefined ? null : String(value)
  }
  return out
}

// The settings that go through the quick-unlock tool.
var QUICK_UNLOCK_SETTINGS = ["fingerprintUnlock", "pinUnlock", "fidoUnlock"]

function isQuickUnlockSetting(key) {
  return QUICK_UNLOCK_SETTINGS.indexOf(String(key)) !== -1
}

// The absolute path of the unlock tool the inspection chose, or "".
function unlockKeyPath(pluginDir, source, arch) {
  return helperPath(pluginDir, UNLOCK_KEY_SPEC, source, arch)
}

// -------------------------------------------------------------------------
// Secret injection
// -------------------------------------------------------------------------
//
// `qs-bitwarden-run` (secret-run/) asks the vault helper's secret socket for
// `bw://<item>/<field>` values for a terminal command, a printed value or a
// filled template (docs/secret-injection.md). The helper opens that socket
// only while the panel asks it to: the setting is on and the user signed in.
// A request on a locked vault waits for an unlock (protocol 2's "waiting"
// line). Every request is a card here, and the decision goes back to the
// helper, which alone holds the values: the card names items and fields,
// never a value.
var SECRET_RUN_PROTOCOL = 2
var SECRET_RUN_DEVELOPMENT_RELATIVE = "secret-run/target/debug/qs-bitwarden-run"

var SECRET_RUN_SPEC = {
  name: "qs-bitwarden-run",
  development: SECRET_RUN_DEVELOPMENT_RELATIVE,
  protocolSed: "s/.*protocol \\([0-9]*\\).*/\\1/p"
}

function secretRunInspectCommand(pluginDir) {
  return helperInspectCommand(pluginDir, SECRET_RUN_SPEC)
}

var SECRET_RUN_MESSAGES = helperMessages("qs-bitwarden-run command", "secret-run/Cargo.toml",
  "speaks a different protocol")

function parseSecretRunInspection(raw) {
  return parseHelperInspection(raw, SECRET_RUN_PROTOCOL, SECRET_RUN_MESSAGES)
}

// The absolute path of the command the inspection accepted, or "".
function secretRunPath(pluginDir, source, arch) {
  return helperPath(pluginDir, SECRET_RUN_SPEC, source, arch)
}

// "Install on PATH": a symlink ~/.local/bin/qs-bitwarden-run to the command.
// It is this plugin's only while it points inside the plugin's directory;
// anything else at that path is the user's and is never replaced or removed.
var SECRET_LINK_REL = ".local/bin/qs-bitwarden-run"
var SECRET_LINK_EXIT_NO_HOME = 3
var SECRET_LINK_EXIT_PARENT = 4
var SECRET_LINK_EXIT_FOREIGN = 6
var SECRET_LINK_EXIT_WRITE = 7
var SECRET_LINK_EXIT_TARGET = 8

function secretRunLinkDisplayPath() {
  return "~/" + SECRET_LINK_REL
}

// $1 is the plugin's directory and $2 the command: positional arguments,
// never part of the script. A target with "." or ".." in it could leave the
// directory it appears to be in, so it is not ours.
function secretRunLinkCommand(body, pluginDir, target) {
  var script = "test -n \"${HOME:-}\" || exit " + SECRET_LINK_EXIT_NO_HOME + "; "
    + "__link=\"$HOME/" + SECRET_LINK_REL + "\"; "
    + "__owned() { local __to; [ -n \"$1\" ] || return 1; __to=\"$(readlink -- \"$__link\")\" || return 1; "
    + "case \"$__to\" in */../*|*/..|*/./*) return 1;; \"$1\"/*) return 0;; *) return 1;; esac; }; "
    + body
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES), "bash",
    cleanAbsoluteDir(pluginDir), String(target || "")]
}

function secretRunLinkInspectCommand(pluginDir, target) {
  return secretRunLinkCommand("if [ -L \"$__link\" ]; then "
    + "  if ! __owned \"$1\"; then echo foreign-link; "
    + "  elif [ \"$(readlink -- \"$__link\")\" = \"$2\" ]; then echo installed; else echo stale; fi; "
    + "elif [ -e \"$__link\" ]; then echo not-a-link; else echo missing; fi", pluginDir, target)
}

// -T never writes into a directory that appeared at the path; without -f, a
// path that something else took meanwhile is left to it.
function secretRunLinkInstallCommand(pluginDir, target) {
  var refuse = "exit " + SECRET_LINK_EXIT_TARGET
  return secretRunLinkCommand("[ -n \"$1\" ] && [ -x \"$2\" ] || " + refuse + "; "
    + "case \"$2\" in */../*) " + refuse + ";; \"$1\"/*) ;; *) " + refuse + ";; esac; "
    + "mkdir -p -- \"$HOME/.local/bin\" || exit " + SECRET_LINK_EXIT_PARENT + "; "
    + "if [ -L \"$__link\" ]; then "
    + "  __owned \"$1\" || exit " + SECRET_LINK_EXIT_FOREIGN + "; "
    + "  ln -sfnT -- \"$2\" \"$__link\" || exit " + SECRET_LINK_EXIT_WRITE + "; "
    + "elif [ -e \"$__link\" ]; then exit " + SECRET_LINK_EXIT_FOREIGN + "; "
    + "else ln -sT -- \"$2\" \"$__link\" || exit " + SECRET_LINK_EXIT_WRITE + "; fi; "
    + "echo installed", pluginDir, target)
}

function secretRunLinkRemoveCommand(pluginDir) {
  return secretRunLinkCommand("if [ ! -L \"$__link\" ]; then "
    + "  [ ! -e \"$__link\" ] || exit " + SECRET_LINK_EXIT_FOREIGN + "; echo absent; exit 0; fi; "
    + "__owned \"$1\" || exit " + SECRET_LINK_EXIT_FOREIGN + "; "
    + "rm -f -- \"$__link\" || exit " + SECRET_LINK_EXIT_WRITE + "; "
    + "echo removed", pluginDir, "")
}

function uninspectedSecretRunLink() {
  return { state: "unknown", installable: false, removable: false, message: "" }
}

function parseSecretRunLinkInspection(raw) {
  var where = secretRunLinkDisplayPath()
  var verdicts = {
    "installed": ["installed", "Linked: " + where + " points at this command."],
    "stale": ["stale", where + " points at another path inside this plugin. Update it to use this command."],
    "missing": ["missing", "Not linked: there is no " + where + "."],
    "foreign-link": ["conflict", where + " is a symlink to something outside this plugin, so it is "
      + "left alone. Remove it yourself to install this command there."],
    "not-a-link": ["conflict", where + " already exists and is not a symlink, so it is left alone. "
      + "Move or remove it yourself to install this command there."]
  }
  var verdict = String(raw === undefined || raw === null ? "" : raw).trim()
  if (!verdicts.hasOwnProperty(verdict)) return uninspectedSecretRunLink()
  var state = verdicts[verdict][0]
  return {
    state: state,
    installable: state === "missing" || state === "stale",
    removable: state === "installed" || state === "stale",
    message: verdicts[verdict][1]
  }
}

function parseSecretRunLinkResult(exitCode, stdout) {
  var where = secretRunLinkDisplayPath()
  var failures = {}
  failures[SECRET_LINK_EXIT_NO_HOME] = { code: "NO_HOME", message: "No HOME is set, so there is no " + where + "." }
  failures[SECRET_LINK_EXIT_PARENT] = { code: "PARENT", message: "Could not create ~/.local/bin." }
  failures[SECRET_LINK_EXIT_FOREIGN] = { code: "FOREIGN",
    message: where + " is not this plugin's link, so it was left untouched." }
  failures[SECRET_LINK_EXIT_TARGET] = { code: "TARGET", message: "The command is not there to link to." }
  return parseExitCodeResult(exitCode, stdout, function(out) {
    if (out === "installed") return { ok: true, code: "INSTALLED", message: "Linked " + where + "." }
    if (out === "removed") return { ok: true, code: "REMOVED", message: "Removed " + where + "." }
    if (out === "absent") return { ok: true, code: "ABSENT", message: "There was no " + where + " to remove." }
    return null
  }, failures, "Could not update " + where + ".")
}

// bw:// references (secret-run/src/reference.rs, vault/src/store.rs). The
// item is everything up to the last "/", so a name may hold slashes and a
// field may not. Limits are in characters.
var SECRET_REF_MAX_ITEM = 256
var SECRET_REF_MAX_CUSTOM = 128
// The linked ids the helper resolves (store.rs reference_in()).
var SECRET_REF_LINKED_IDS = [100, 101, 303, 305, 412, 414, 415]

// A name fit to paste: within the parser's rules, and nothing that quoting,
// an env file (" #", trimmed ends) or a template ("}}") would change.
function secretRefSafeName(text, max) {
  var value = String(text || "")
  if (value === "" || value !== value.trim()) return false
  if (value.replace(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g, "_").length > max) return false
  if (/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/.test(value)) return false
  return !/["'`\\$]|\{\{|\}\}|\s#/.test(value)
}

// The item by name where that finds only this one, else by id. The helper
// tries ids first (store.rs Store::find), so a name that is another item's id
// would find that item. "Untitled" stands in here for an item with no name.
function secretRefItem(item, items) {
  var id = String((item && item.id) || "")
  if (!id) return ""
  var name = String(item.name || "")
  if (name === "Untitled" || !secretRefSafeName(name, SECRET_REF_MAX_ITEM)) return id
  var list = items || []
  var listed = false
  for (var i = 0; i < list.length; i++) {
    var other = list[i]
    if (!other) continue
    if (String(other.id) === id) listed = String(other.name) === name
    else if (String(other.name) === name || String(other.id) === name) return id
  }
  return listed ? name : id
}

// The fields of `item` (a list row or the open detail) a reference can give,
// as [{ field, label }]. Presence only: no value is returned.
function secretRefFields(item) {
  var out = []
  if (!item) return out
  var push = function(field, label) { out.push({ field: field, label: label }) }
  var type = Number(item.typeCode || 1)
  if (type === 5) return out
  if (type === 1) {
    if (item.hasPassword !== undefined ? item.hasPassword : item.password) push("password", "password")
    if (item.username) push("username", "username")
    if (item.hasTotp) push("totp", "TOTP")
  }
  if (type === 3 && item.card) {
    var flags = item.heldFlags || {}
    if (item.card.number) push("number", "card number")
    if (flags.cardCode !== undefined ? flags.cardCode : (item.card.code || item.secretsHeld)) {
      push("code", "security code")
    }
  }
  if (item.hasNotes || item.notes) push("notes", "notes")
  var fields = toList(item.fields)
  if (fields.length === 0 && item.rawObject) fields = itemCustomFields(item.rawObject.fields, item.rawObject)
  var count = {}
  for (var i = 0; i < fields.length; i++) {
    if (fields[i]) count["$" + fields[i].name] = (count["$" + fields[i].name] || 0) + 1
  }
  for (var j = 0; j < fields.length; j++) {
    var f = fields[j]
    // The helper refuses a name two fields share.
    if (!f || count["$" + f.name] !== 1) continue
    if (!secretRefSafeName(f.name, SECRET_REF_MAX_CUSTOM) || String(f.name).indexOf("/") >= 0) continue
    if (!f.sensitive && f.value === "") continue
    if (f.type === 3 && SECRET_REF_LINKED_IDS.indexOf(f.linkedId) === -1) continue
    push("custom:" + f.name, "field: " + f.name)
  }
  return out
}

// bw://<item>/<field>, or "" when `item` has no such field to give.
function secretReferenceUri(item, field, items) {
  var known = secretRefFields(item).some(function(entry) { return entry.field === field })
  var name = known ? secretRefItem(item, items) : ""
  return name ? "bw://" + name + "/" + field : ""
}

// The field a reference gives when none is chosen: a login's password, a
// card's number, a note's notes, else the first the item has. "" for none.
function secretRefPrimaryField(item) {
  var fields = secretRefFields(item).map(function(entry) { return entry.field })
  var type = Number((item && item.typeCode) || 1)
  var want = type === 3 ? "number" : (type === 2 ? "notes" : "password")
  return fields.indexOf(want) >= 0 ? want : (fields[0] || "")
}

// The palette's one "Copy bw:// reference" action for `item`, and with
// `envLine` (Quick Access) its "Copy .env line".
function secretReferenceActions(item, items, envLine) {
  var field = secretRefItem(item, items) ? secretRefPrimaryField(item) : ""
  if (!field) return []
  var out = [{ id: "secretRef:" + field, label: "Copy bw:// reference", key: "" }]
  if (envLine) out.push({ id: "secretEnv:" + field, label: "Copy .env line", key: "" })
  return out
}

// --- .env, MCP and CLI tool snippets -------------------------------------

// Variables a well-known item name stands for; the first match wins.
var SECRET_ENV_KNOWN = [
  { match: /\bgithub\b|\bgh\b/i, password: "GITHUB_TOKEN" },
  { match: /\baws\b|\bamazon web services\b/i, password: "AWS_SECRET_ACCESS_KEY", username: "AWS_ACCESS_KEY_ID" },
  { match: /\bstripe\b/i, password: "STRIPE_API_KEY" },
  { match: /\bpostgres(ql)?\b|\bpsql\b/i, password: "PGPASSWORD" },
  { match: /\bcloudflare\b|\bwrangler\b/i, password: "CLOUDFLARE_API_TOKEN" },
  { match: /\bhome assistant\b|\bhass\b|\bhomeassistant\b/i, password: "HASS_TOKEN" }
]

function secretEnvIdent(text) {
  return String(text || "").toUpperCase().replace(/[^A-Z0-9]+/g, "_").replace(/^_+|_+$/g, "")
}

// An environment variable name for `field` of `item`.
function secretEnvVarName(item, field) {
  var name = String((item && item.name) || "")
  var chosen = String(field || "")
  var custom = chosen.indexOf("custom:") === 0 ? secretEnvIdent(chosen.slice(7)) : ""
  for (var i = 0; !custom && i < SECRET_ENV_KNOWN.length; i++) {
    var known = SECRET_ENV_KNOWN[i]
    if (known.match.test(name) && known.hasOwnProperty(chosen)) return known[chosen]
  }
  var out = custom
  if (!out) out = (secretEnvIdent(name) || "SECRET") + "_" + (secretEnvIdent(chosen) || "VALUE")
  if (/^[0-9]/.test(out)) out = "_" + out
  out = out.slice(0, 64)
  return shellPluginValidVar(out) ? out : "SECRET_VALUE"
}

// KEY='bw://item/field' for an env file or a shell, or "". The reference
// rules leave no quote in it (secretRefSafeName()).
function secretEnvLine(item, field, items) {
  var uri = secretReferenceUri(item, field, items)
  return uri ? secretEnvVarName(item, field) + "='" + uri + "'" : ""
}

// An MCP client's server entry with the reference where the key would be.
function secretMcpSnippet(item, field, items) {
  var uri = secretReferenceUri(item, field, items)
  if (!uri) return ""
  var env = {}
  env[secretEnvVarName(item, field)] = uri
  return JSON.stringify({ mcpServers: { example: { command: "qs-bitwarden-run",
    args: ["run", "--no-masking", "--", "<server>"], env: env } } }, null, 2)
}

// CLI tool bindings: a shell function per tool that runs it through
// `qs-bitwarden-run run` with bw:// references in its environment. Only
// names are stored or written, never a value. shell-plugins.json is read back
// as untrusted: everything in it is checked again before it becomes shell.
var SHELL_PLUGIN_PRESETS = [
  { id: "gh", command: "gh", label: "GitHub CLI", match: /\bgithub\b|\bgh\b/i,
    envs: [{ varName: "GH_TOKEN", field: "password" }] },
  { id: "aws", command: "aws", label: "AWS CLI", match: /\baws\b|\bamazon web services\b/i,
    envs: [{ varName: "AWS_ACCESS_KEY_ID", field: "username" },
           { varName: "AWS_SECRET_ACCESS_KEY", field: "password" }] },
  { id: "stripe", command: "stripe", label: "Stripe CLI", match: /\bstripe\b/i,
    envs: [{ varName: "STRIPE_API_KEY", field: "password" }] },
  { id: "psql", command: "psql", label: "PostgreSQL", match: /\bpostgres(ql)?\b|\bpsql\b/i,
    envs: [{ varName: "PGPASSWORD", field: "password" }] },
  { id: "wrangler", command: "wrangler", label: "Cloudflare Wrangler", match: /\bcloudflare\b|\bwrangler\b/i,
    envs: [{ varName: "CLOUDFLARE_API_TOKEN", field: "password" }] },
  // The server's URL is not a secret or a field: HASS_SERVER is exported as usual.
  { id: "hass-cli", command: "hass-cli", label: "Home Assistant CLI",
    match: /\bhome assistant\b|\bhass\b|\bhomeassistant\b/i,
    envs: [{ varName: "HASS_TOKEN", field: "password" }] }
]
var SHELL_PLUGIN_CUSTOM = "custom"
var SHELL_PLUGIN_MAX = 64
// Shells, builtins and keywords (bash, zsh, fish), privilege tools, and what
// the generated file itself runs.
var SHELL_PLUGIN_REFUSED = ("alias and argparse autoload begin bg bind bindkey block break builtin bw-run "
  + "caller case cd command commandline compgen complete compopt contains continue coproc count declare "
  + "dirs disown do doas done echo elif else emit emulate enable end esac eval exec exit export false fc fg "
  + "fi fish float for funced funcsave function functions getopts hash help history if in integer jobs "
  + "kill let local logout mapfile math nocorrect noglob not or popd printf pushd pwd qs-bitwarden-run "
  + "random read readarray readonly repeat return run0 select set set_color setopt sh bash zsh dash ksh "
  + "shift shopt source status string su sudo suspend switch test then time times trap true type "
  + "typeset ulimit umask unalias unfunction unset unsetopt until wait whence where which while zle "
  + "zmodload zstyle abbr env pkexec").split(" ")
// Variables that change what a shell or the loader does.
var SHELL_PLUGIN_REFUSED_VARS = ("PATH HOME IFS ENV BASH_ENV SHELL SHELLOPTS BASHOPTS PWD USER PS4 "
  + "PROMPT_COMMAND ZDOTDIR CDPATH").split(" ")

function shellPluginValidCommand(command) {
  return typeof command === "string" && /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,31}$/.test(command)
    && SHELL_PLUGIN_REFUSED.indexOf(command) === -1
}

function shellPluginValidVar(name) {
  return typeof name === "string" && /^[A-Z_][A-Z0-9_]{0,63}$/.test(name)
    && SHELL_PLUGIN_REFUSED_VARS.indexOf(name) === -1 && !/^(LD_|DYLD_|BASH_FUNC)/.test(name) && name !== "_"
}

function shellPluginValidField(field) {
  if (typeof field !== "string") return false
  if (/^(password|username|totp|notes|number|code)$/.test(field)) return true
  var name = field.indexOf("custom:") === 0 ? field.slice(7) : ""
  return name.indexOf("/") === -1 && secretRefSafeName(name, SECRET_REF_MAX_CUSTOM)
}

// Item ids only: stable across renames, and nothing in one needs quoting.
function shellPluginValidItemId(id) {
  return typeof id === "string" && /^[A-Za-z0-9][A-Za-z0-9-]{0,63}$/.test(id)
}

function shellPluginPreset(id) {
  return findBy(SHELL_PLUGIN_PRESETS, "id", id)
}

// The preset an item's name or website suggests, or "".
function shellPluginSuggest(item) {
  if (!item) return ""
  var text = String(item.name || "")
  var uris = toList(item.uris)
  for (var u = 0; u < uris.length; u++) text += " " + String((uris[u] && uris[u].uri) || uris[u] || "")
  for (var i = 0; i < SHELL_PLUGIN_PRESETS.length; i++) {
    if (SHELL_PLUGIN_PRESETS[i].match.test(text)) return SHELL_PLUGIN_PRESETS[i].id
  }
  return ""
}

// A binding of `toolId` to `item`, or why not. `custom` is { command,
// varName }; `field` overrides the field of a tool with one variable.
function shellPluginBinding(toolId, item, custom, field) {
  var refuse = function(message) { return { ok: false, message: message, binding: null } }
  var preset = shellPluginPreset(toolId)
  if (!preset && toolId !== SHELL_PLUGIN_CUSTOM) return refuse("Pick a tool.")
  var id = String((item && item.id) || "")
  if (!shellPluginValidItemId(id)) return refuse("Pick an item.")
  var command = preset ? preset.command : String((custom && custom.command) || "")
  var envs = preset ? preset.envs : [{ varName: String((custom && custom.varName) || ""), field: "password" }]
  if (!shellPluginValidCommand(command)) {
    return refuse("Use a command name of letters, digits, . _ - that is not a shell word.")
  }
  var have = secretRefFields(item).map(function(entry) { return entry.field })
  var out = []
  for (var i = 0; i < envs.length; i++) {
    if (!shellPluginValidVar(envs[i].varName)) {
      return refuse("Use a variable name in capitals, digits and _ that the shell does not depend on.")
    }
    var use = envs.length === 1 && field ? String(field) : envs[i].field
    // A token kept as a custom field or a note, where there is no password.
    if (envs.length === 1 && !field && have.indexOf(use) === -1) {
      use = have.filter(function(f) { return f.indexOf("custom:") === 0 || f === "notes" })[0] || use
    }
    if (have.indexOf(use) === -1 || !shellPluginValidField(use)) return refuse("This item has no " + use + " to give.")
    out.push({ varName: envs[i].varName, itemId: id, itemName: shellPluginItemName(item.name), field: use })
  }
  return { ok: true, message: "", binding: { tool: preset ? preset.id : SHELL_PLUGIN_CUSTOM, command: command, env: out } }
}

// For display only; never written into a script.
function shellPluginItemName(name) {
  return String(name || "").replace(/[\u0000-\u001f\u007f-\u009f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/g, " ")
    .slice(0, SECRET_REF_MAX_ITEM)
}

// The valid entries of `list`, one per command, a later one winning.
function shellPluginClean(list) {
  var byCommand = []
  var entries = toList(list)
  for (var i = 0; i < entries.length; i++) {
    var b = entries[i]
    if (!b || !shellPluginValidCommand(b.command)) continue
    var envs = toList(b.env)
    var env = []
    for (var j = 0; j < envs.length && j < 8; j++) {
      var e = envs[j]
      if (!e || !shellPluginValidVar(e.varName) || !shellPluginValidItemId(e.itemId)
          || !shellPluginValidField(e.field)) break
      env.push({ varName: e.varName, itemId: e.itemId, itemName: shellPluginItemName(e.itemName), field: e.field })
    }
    if (env.length === 0 || env.length !== envs.length) continue
    byCommand = byCommand.filter(function(other) { return other.command !== b.command })
    byCommand.push({ tool: shellPluginPreset(b.tool) ? b.tool : SHELL_PLUGIN_CUSTOM, command: b.command, env: env })
  }
  return byCommand.slice(0, SHELL_PLUGIN_MAX)
}

function shellPluginAdd(bindings, binding) {
  return shellPluginClean(toList(bindings).concat([binding]))
}

function shellPluginRemove(bindings, command) {
  return toList(bindings).filter(function(b) { return b.command !== command })
}

function shellPluginJson(bindings) {
  return JSON.stringify({ version: 1, bindings: shellPluginClean(bindings) }, null, 2)
}

// "gh  ←  GitHub (password)". `items` gives the item's current name.
function shellPluginSummary(binding, items) {
  var parts = toList(binding && binding.env).map(function(e) {
    var item = findItemById(items || [], e.itemId)
    return ((item && item.name) || e.itemName || e.itemId) + " (" + e.field.replace(/^custom:/, "") + ")"
  })
  var unique = parts.filter(function(p, i) { return parts.indexOf(p) === i })
  return binding.command + "  ←  " + unique.join(", ")
}

// The commands bound to this item.
function shellPluginCommandsFor(bindings, itemId) {
  return toList(bindings).filter(function(b) {
    return toList(b.env).some(function(e) { return e.itemId === String(itemId) })
  }).map(function(b) { return b.command })
}

var SHELL_PLUGIN_HEADER = "# Managed by qs-bitwarden-cli"
var SHELL_PLUGIN_DIR_REL = ".config/qs-bitwarden"
var SHELL_PLUGIN_FISH_REL = ".config/fish/conf.d/qs-bitwarden-plugins.fish"
var SHELL_PLUGIN_MARKER = "# qs-bitwarden-cli shell plugins"
var SHELL_PLUGIN_SOURCE_LINE = "[ -f \"$HOME/.config/qs-bitwarden/shell-plugins.sh\" ] "
  + "&& source \"$HOME/.config/qs-bitwarden/shell-plugins.sh\""

function shellPluginSourceLine() { return SHELL_PLUGIN_SOURCE_LINE }

function shellPluginAssignments(binding) {
  return binding.env.map(function(e) {
    return e.varName + "=" + shellQuote("bw://" + e.itemId + "/" + e.field)
  }).join(" ")
}

// For bash and zsh. `function name` is not alias-expanded, so an alias of the
// same name is no syntax error. qs-bitwarden-run executes the tool from PATH,
// where a shell function does not exist, so a wrapper never calls itself.
function shellPluginsShText(bindings) {
  var lines = [SHELL_PLUGIN_HEADER,
    "# Rewritten on every change in Settings -> Secret Injection; edits are lost.",
    "# References only: no secret is stored here.", ""]
  shellPluginClean(bindings).forEach(function(b) {
    lines.push("function " + b.command + " { " + shellPluginAssignments(b)
      + " command qs-bitwarden-run run --no-masking -- " + b.command + " \"$@\"; }")
  })
  lines.push("",
    "# bw-run <command>: with ./.env.secrets if the directory has one.",
    "function bw-run {",
    "  if [ -f .env.secrets ]; then command qs-bitwarden-run run --env-file .env.secrets -- \"$@\"",
    "  else command qs-bitwarden-run run -- \"$@\"; fi",
    "}")
  return lines.join("\n") + "\n"
}

// fish's autoloaded file, "" with nothing bound (the file is then removed).
function shellPluginsFishText(bindings) {
  var clean = shellPluginClean(bindings)
  if (clean.length === 0) return ""
  var lines = [SHELL_PLUGIN_HEADER, "# References only: no secret is stored here.", ""]
  clean.forEach(function(b) {
    lines.push("function " + b.command + " --wraps=" + b.command,
      "    " + shellPluginAssignments(b) + " command qs-bitwarden-run run --no-masking -- " + b.command + " $argv",
      "end")
  })
  lines.push("function bw-run",
    "    if test -f .env.secrets",
    "        command qs-bitwarden-run run --env-file .env.secrets -- $argv",
    "    else",
    "        command qs-bitwarden-run run -- $argv",
    "    end",
    "end")
  return lines.join("\n") + "\n"
}

var SHELL_PLUGIN_EXIT_NO_HOME = 3
var SHELL_PLUGIN_EXIT_DIR = 4
var SHELL_PLUGIN_EXIT_FOREIGN = 6
var SHELL_PLUGIN_EXIT_WRITE = 7
var SHELL_PLUGIN_EXIT_SYMLINK = 8
var SHELL_PLUGIN_JSON_BYTES = 262144

// The contents travel in the environment, not the argument list. An empty
// QSBW_PLUGINS_SH or _FISH removes that file; an empty _JSON leaves the
// bindings as they are. A file without our header is never touched.
function shellPluginsEnvironment(bindings, enabled, saveBindings) {
  return {
    QSBW_PLUGINS_JSON: saveBindings ? shellPluginJson(bindings) : "",
    QSBW_PLUGINS_SH: enabled ? shellPluginsShText(bindings) : "",
    QSBW_PLUGINS_FISH: enabled ? shellPluginsFishText(bindings) : ""
  }
}

function shellPluginsWriteCommand() {
  var script = "test -n \"${HOME:-}\" || exit " + SHELL_PLUGIN_EXIT_NO_HOME + "; umask 077; __rc=0; "
    + "__d=\"$HOME/" + SHELL_PLUGIN_DIR_REL + "\"; __fish=\"$HOME/" + SHELL_PLUGIN_FISH_REL + "\"; "
    + "__ours() { [ ! -L \"$1\" ] && [ -f \"$1\" ] && [ \"$(head -n 1 -- \"$1\")\" = "
    + shellQuote(SHELL_PLUGIN_HEADER) + " ]; }; "
    + "__put() { local t; t=$(mktemp -- \"$(dirname -- \"$1\")/.qsbw.XXXXXXXX\") || return 1; "
    + "{ printf '%s' \"$2\" > \"$t\" && mv -fT -- \"$t\" \"$1\"; } || { rm -f -- \"$t\"; return 1; }; }; "
    // $1 path, $2 content ("" removes), for a file that carries our header.
    + "__managed() { if [ -e \"$1\" ] || [ -L \"$1\" ]; then __ours \"$1\" || return " + SHELL_PLUGIN_EXIT_FOREIGN + "; fi; "
    + "if [ -z \"$2\" ]; then rm -f -- \"$1\" || return " + SHELL_PLUGIN_EXIT_WRITE + "; "
    + "else __put \"$1\" \"$2\" || return " + SHELL_PLUGIN_EXIT_WRITE + "; fi; }; "
    + "if [ -n \"${QSBW_PLUGINS_JSON:-}${QSBW_PLUGINS_SH:-}\" ]; then "
    + "mkdir -p -m 700 -- \"$__d\" && [ -O \"$__d\" ] || exit " + SHELL_PLUGIN_EXIT_DIR + "; "
    + "[ -L \"$__d\" ] || chmod 700 -- \"$__d\" || exit " + SHELL_PLUGIN_EXIT_DIR + "; fi; "
    + "if [ -n \"${QSBW_PLUGINS_JSON:-}\" ]; then __j=\"$__d/shell-plugins.json\"; "
    + "[ ! -L \"$__j\" ] && { [ ! -e \"$__j\" ] || [ -f \"$__j\" ]; } || exit " + SHELL_PLUGIN_EXIT_FOREIGN + "; "
    + "__put \"$__j\" \"$QSBW_PLUGINS_JSON\" || exit " + SHELL_PLUGIN_EXIT_WRITE + "; fi; "
    + "__managed \"$__d/shell-plugins.sh\" \"${QSBW_PLUGINS_SH:-}\" || __rc=$?; "
    + "if [ -z \"${QSBW_PLUGINS_FISH:-}\" ]; then if __ours \"$__fish\"; then rm -f -- \"$__fish\" || __rc="
    + SHELL_PLUGIN_EXIT_WRITE + "; fi; "
    + "elif [ -d \"$HOME/.config/fish\" ]; then "
    + "{ mkdir -p -- \"$(dirname -- \"$__fish\")\" && __managed \"$__fish\" \"$QSBW_PLUGINS_FISH\"; } || __rc=$?; fi; "
    + "[ \"$__rc\" -eq 0 ] || exit \"$__rc\"; echo written"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function parseShellPluginsWrite(exitCode, stdout) {
  var failures = {}
  failures[SHELL_PLUGIN_EXIT_NO_HOME] = { code: "NO_HOME", message: "No HOME is set." }
  failures[SHELL_PLUGIN_EXIT_DIR] = { code: "DIR", message: "Could not create ~/.config/qs-bitwarden." }
  failures[SHELL_PLUGIN_EXIT_FOREIGN] = { code: "FOREIGN",
    message: "A shell plugin file there is not this plugin's, so it was left alone." }
  failures[SHELL_PLUGIN_EXIT_WRITE] = { code: "WRITE", message: "Could not write the shell plugin files." }
  return parseExitCodeResult(exitCode, stdout, function(out) {
    return out === "written" ? { ok: true, code: "WRITTEN", message: "" } : null
  }, failures, "Could not write the shell plugin files.")
}

// Read-only: each rc file's state, then shell-plugins.json after a `---` line.
// A symlinked rc file (GNU Stow and the like) is reported, never written.
function shellPluginsInspectCommand() {
  var script = "test -n \"${HOME:-}\" || { echo home=0; exit 0; }; echo home=1; "
    + "__rc() { local f=\"$HOME/$1\" n; "
    + "if grep -v '^[[:space:]]*#' -- \"$f\" 2>/dev/null | grep -Fq 'qs-bitwarden/shell-plugins.sh'; then "
    + "n=$(grep -Fxc -- " + shellQuote(SHELL_PLUGIN_SOURCE_LINE) + " \"$f\"); "
    + "if [ ! -L \"$f\" ] && [ -w \"$f\" ] && [ \"$n\" = 1 ] && grep -Fxq -- " + shellQuote(SHELL_PLUGIN_MARKER)
    + " \"$f\"; then echo ours; else echo connected; fi; "
    + "elif [ -L \"$f\" ]; then echo symlink; elif [ ! -e \"$f\" ]; then echo absent; "
    + "elif [ -f \"$f\" ] && [ -r \"$f\" ] && [ -w \"$f\" ]; then echo available; else echo unusable; fi; }; "
    + "echo \"bash=$(__rc .bashrc)\"; echo \"zsh=$(__rc .zshrc)\"; "
    + "[ -d \"$HOME/.config/fish\" ] && echo fish=1 || echo fish=0; "
    + "__j=\"$HOME/" + SHELL_PLUGIN_DIR_REL + "/shell-plugins.json\"; "
    + "if [ ! -e \"$__j\" ] && [ ! -L \"$__j\" ]; then echo json=absent; "
    + "elif [ -L \"$__j\" ] || [ ! -f \"$__j\" ] || [ ! -r \"$__j\" ]; then echo json=unusable; "
    + "else echo json=present; echo ---; head -c " + SHELL_PLUGIN_JSON_BYTES + " -- \"$__j\"; fi"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function uninspectedShellPlugins() {
  return { checked: false, usable: false, bindings: [], bash: "", zsh: "", fish: false, message: "" }
}

// `usable` is false where the saved bindings could not be read, so that they
// are not written over.
function parseShellPluginsInspection(raw) {
  var text = String(raw === undefined || raw === null ? "" : raw)
  var cut = text.indexOf("\n---\n")
  var found = probeFields(cut >= 0 ? text.slice(0, cut) : text)
  if (found["home"] !== "1") return uninspectedShellPlugins()
  var state = { checked: true, usable: found["json"] === "absent", bindings: [], bash: String(found["bash"] || ""),
    zsh: String(found["zsh"] || ""), fish: found["fish"] === "1", message: "" }
  if (found["json"] === "present" && cut >= 0) {
    try {
      var data = JSON.parse(text.slice(cut + 5))
      if (data && data.version === 1) {
        state.bindings = shellPluginClean(data.bindings)
        state.usable = true
      }
    } catch (e) {}
  }
  if (!state.usable) {
    state.message = "~/" + SHELL_PLUGIN_DIR_REL + "/shell-plugins.json could not be read, so it is left alone. "
      + "Move it aside to start again."
  }
  return state
}

// Connect appends the marker and the source line to ~/.bashrc or ~/.zshrc;
// disconnect removes only that exact pair, found exactly once. Neither
// writes through a symlink.
function shellRcCommand(file, connect) {
  if (file !== ".bashrc" && file !== ".zshrc") return []
  var script = "test -n \"${HOME:-}\" || exit " + SHELL_PLUGIN_EXIT_NO_HOME + "; __f=\"$HOME/$1\"; "
    + "[ ! -L \"$__f\" ] || exit " + SHELL_PLUGIN_EXIT_SYMLINK + "; "
    + "[ -f \"$__f\" ] && [ -r \"$__f\" ] && [ -w \"$__f\" ] || exit " + SHELL_PLUGIN_EXIT_DIR + "; "
  if (connect) {
    script += "if grep -v '^[[:space:]]*#' -- \"$__f\" | grep -Fq 'qs-bitwarden/shell-plugins.sh'; then "
      + "echo connected; exit 0; fi; "
      + "__sep=''; if [ -s \"$__f\" ]; then __sep='\\n'; [ -z \"$(tail -c 1 -- \"$__f\")\" ] || __sep='\\n\\n'; fi; "
      + "printf '%b%s\\n%s\\n' \"$__sep\" \"$2\" \"$3\" >> \"$__f\" || exit " + SHELL_PLUGIN_EXIT_WRITE + "; "
      + "echo connected"
  } else {
    script += "__tmp=$(mktemp -- \"$HOME/.qsbw-rc.XXXXXXXX\") || exit " + SHELL_PLUGIN_EXIT_WRITE + "; "
      + "QSBW_NOTE=\"$2\" QSBW_LINE=\"$3\" QSBW_OLD_NOTE= awk " + shellQuote(REMOVE_PAIR_AWK) + " \"$__f\" > \"$__tmp\" "
      + "|| { rm -f -- \"$__tmp\"; exit " + SHELL_PLUGIN_EXIT_FOREIGN + "; }; "
      + "chmod --reference=\"$__f\" -- \"$__tmp\" && mv -fT -- \"$__tmp\" \"$__f\" "
      + "|| { rm -f -- \"$__tmp\"; exit " + SHELL_PLUGIN_EXIT_WRITE + "; }; "
      + "echo disconnected"
  }
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES), "qsbw-shell", file,
    SHELL_PLUGIN_MARKER, SHELL_PLUGIN_SOURCE_LINE]
}

function parseShellRcResult(exitCode, stdout) {
  var failures = {}
  failures[SHELL_PLUGIN_EXIT_NO_HOME] = { code: "NO_HOME", message: "No HOME is set." }
  failures[SHELL_PLUGIN_EXIT_SYMLINK] = { code: "SYMLINK",
    message: "That file is a symlink, so it was left alone. Copy the source line and add it yourself." }
  failures[SHELL_PLUGIN_EXIT_DIR] = { code: "FILE",
    message: "That file is not a regular file this plugin can write, so it was left alone." }
  failures[SHELL_PLUGIN_EXIT_FOREIGN] = { code: "NOT_OURS",
    message: "The lines this plugin added are not there exactly as written, so nothing was removed." }
  failures[SHELL_PLUGIN_EXIT_WRITE] = { code: "WRITE", message: "Could not write that file." }
  return parseExitCodeResult(exitCode, stdout, function(out) {
    if (out === "connected") return { ok: true, code: "CONNECTED", message: "Connected. New shells have the commands." }
    if (out === "disconnected") return { ok: true, code: "DISCONNECTED", message: "Disconnected. New shells will not have the commands." }
    return null
  }, failures, "Could not update that file.")
}

// The helper's limits (vault/src/secret_socket.rs).
var SECRET_INJECTION_WINDOW_MAX_SEC = 900
var SECRET_INJECTION_MAX_PENDING = 4
var SECRET_INJECTION_MAX_REFS = 32
var SECRET_REQUEST_DEADLINE_MS = 120000
var SECRET_MAX_NAME_CHARS = 256
// The most items sharing a name the helper offers to pick from
// (vault/src/secret_socket.rs MAX_CANDIDATES).
var SECRET_MAX_CANDIDATES = 20
var SECRET_MAX_PATH_CHARS = 4096
var SECRET_PROVENANCE_NOTE = "Reported by the system, not verified"
var SECRET_REPROMPT_NOTE = "An item here asks for your master password again in Bitwarden. "
  + "This card does not ask for it: approving here is the only check, so it is offered once only, "
  + "never for a while."

function secretWindowSec(value) {
  return Math.max(0, Math.min(SECRET_INJECTION_WINDOW_MAX_SEC, Math.floor(Number(value)) || 0))
}

// Opens or closes the helper's socket; `windowSec` bounds every grant.
// `vault` is "locked" until the vault is unlocked and the first list of that
// unlock is the helper's (so a request held for the unlock finds its items);
// the helper holds requests until then. Unlocked is left out, as the helper
// reads a line without it (one from before unlock on request).
// `terminal`: { pin } while unlocking and approving from a terminal is on
// (pin: PIN unlock is ready through the envelope); left out otherwise, and
// the helper then refuses a terminal's unlock and approve.
function secretSocketLine(enabled, windowSec, vault, terminal) {
  var fields = { enabled: enabled === true, approvalWindowSec: secretWindowSec(windowSec) }
  if (enabled === true && vault === "locked") fields.vault = "locked"
  if (enabled === true && terminal && typeof terminal === "object") fields.terminal = { pin: terminal.pin === true }
  return vaultHelperLine("secretSocket", fields)
}

// The desktop cannot answer request `id` (the screen is locked); the helper
// keeps it for a terminal's approval.
function secretUnavailableLine(id) {
  return isRequestId(id) ? vaultHelperLine("secretUnavailable", { id: id }) : ""
}

var SECRET_TERMINAL_OUTCOMES = ["ok", "wrong", "failed"]

// How the panel took the PIN or password a terminal sent as `auth`; a wrong
// PIN carries the shared attempt count.
function secretTerminalResultLine(auth, outcome, attempts, max) {
  if (!isRequestId(auth) || SECRET_TERMINAL_OUTCOMES.indexOf(outcome) === -1) return ""
  var fields = { auth: auth, outcome: outcome }
  if (isRequestId(attempts) && isRequestId(max)) {
    fields.attempts = attempts
    fields.max = max
  }
  return vaultHelperLine("secretTerminalResult", fields)
}

// The notify-send argv saying a request was given without a card: the
// program and the items, as the card would have named them, with `how`
// after. The text comes from the requesting process, so it is escaped and
// kept after "--". Critical, so it stays until seen.
function secretNoticeCommand(message, how) {
  var view = secretPromptView(message)
  var program = view.processName || view.processPath || "A program"
  var items = view.items.map(function(entry) { return entry.label }).join(", ") || "no items"
  return ["notify-send", "--app-name=Bitwarden", "--icon=dialog-password", "--urgency=critical", "--",
    "Secret injection", notifyEscape(how(program, items))]
}

// For a request approved without a card because the vault was unlocked
// from a terminal under a locked screen.
function secretAutoApprovedNoticeCommand(message) {
  return secretNoticeCommand(message, function(program, items) {
    return program + " got " + items + " (approved because the vault was unlocked from a terminal)"
  })
}

// For a request approved from a terminal.
function secretTerminalApprovedNoticeCommand(message) {
  return secretNoticeCommand(message, function(program, items) {
    return program + " was approved from a terminal: " + items
  })
}

var SECRET_DECISIONS = ["deny", "allowOnce", "allowWindow"]

// "" for anything but a request id and one of SECRET_DECISIONS. `picks`
// ({ "<reference index>": "<item id>" }, from the card) goes with an
// approval only; the helper checks each against what it offered.
function secretDecisionLine(id, decision, picks) {
  if (!isRequestId(id) || SECRET_DECISIONS.indexOf(decision) === -1) return ""
  var fields = { id: id, decision: decision }
  var chosen = {}
  var any = false
  if (decision !== "deny" && picks && typeof picks === "object") {
    for (var key in picks) {
      if (!picks.hasOwnProperty(key) || !/^[0-9]{1,2}$/.test(key) || Number(key) >= SECRET_INJECTION_MAX_REFS) continue
      if (typeof picks[key] !== "string" || picks[key] === "") continue
      chosen[String(Number(key))] = picks[key]
      any = true
    }
  }
  if (any) fields.picks = chosen
  return vaultHelperLine("secretDecision", fields)
}

// One grant, or every grant when `grantId` is not one.
function secretRevokeLine(grantId) {
  return vaultHelperLine("secretRevoke", isRequestId(grantId) ? { grant: grantId } : {})
}

function secretMode(value) {
  return value === "run" || value === "read" || value === "inject" ? value : ""
}

function secretModeLabel(mode) {
  if (mode === "run") return "Run a command with these values in its environment"
  if (mode === "read") return "Print a value in the terminal"
  if (mode === "inject") return "Fill a template with these values"
  return ""
}

// The items and fields a request names, bounded; never a value.
function secretItemsView(items) {
  var list = Array.isArray(items) ? items.slice(0, SECRET_INJECTION_MAX_REFS) : []
  var out = []
  for (var i = 0; i < list.length; i++) {
    var entry = list[i] || {}
    var item = boundedText(entry.item, SECRET_MAX_NAME_CHARS)
    var field = boundedText(entry.field, SECRET_MAX_NAME_CHARS)
    // Ids the helper sends for the panel to draw the items from its own
    // list: the item's, or those a name several items share (pick one).
    var candidates = []
    var offered = Array.isArray(entry.candidates) ? entry.candidates.slice(0, SECRET_MAX_CANDIDATES) : []
    for (var c = 0; c < offered.length; c++) {
      if (typeof offered[c] === "string" && offered[c] !== "" && offered[c].length <= SECRET_MAX_NAME_CHARS
          && candidates.indexOf(offered[c]) === -1) candidates.push(offered[c])
    }
    var found = entry.found === true
    out.push({
      item: item,
      field: field,
      found: found,
      id: found && typeof entry.id === "string" && entry.id.length <= SECRET_MAX_NAME_CHARS ? entry.id : "",
      candidates: found ? [] : candidates,
      ambiguous: !found && candidates.length > 1,
      reprompt: entry.reprompt === true,
      problem: boundedText(entry.problem, 120),
      label: item + " · " + field
    })
  }
  return out
}

// The card's items drawn from the panel's own list (`items`): each found
// item's row, and for a name several items share, a choice per candidate
// with its name, subtitle and folder or organization. A candidate missing
// from the list is still offered, by its id.
function secretPromptRows(view, items, folders, organizations) {
  if (!view || !Array.isArray(view.items)) return view
  var drawn = view.items.map(function(entry) {
    var choices = (entry.ambiguous ? entry.candidates : []).map(function(id) {
      var row = findItemById(items, id)
      var place = []
      if (row && row.folderId) place.push("\u{F024B} " + folderName(folders, row.folderId))
      if (row && row.organizationId) place.push("\u{F04F9} " + (nameById(organizations, row.organizationId) || "Organization"))
      return {
        id: id,
        row: row,
        name: row ? boundedText(row.name, SECRET_MAX_NAME_CHARS) : id,
        subtitle: row ? boundedText(row.subtitle || itemTypeLabel(row.typeCode), SECRET_MAX_NAME_CHARS) : "Not in the list",
        place: place.join(" · ")
      }
    })
    return Object.assign({}, entry, { row: entry.id ? findItemById(items, entry.id) : null, choices: choices })
  })
  return Object.assign({}, view, { items: drawn })
}

// Whether every name several items share on the card has a pick, one of
// those offered (`picks`: { "<reference index>": "<item id>" }).
function secretPicksComplete(view, picks) {
  if (!view || !Array.isArray(view.items)) return false
  var chosen = picks || {}
  for (var i = 0; i < view.items.length; i++) {
    var entry = view.items[i]
    if (entry.ambiguous && entry.candidates.indexOf(chosen[String(i)]) === -1) return false
  }
  return true
}

// A secretRequest event reduced to what the card draws.
function secretPromptView(message) {
  var request = message || {}
  var window = secretWindowSec(request.windowSec)
  var reprompt = request.reprompt === true
  var items = secretItemsView(request.items)
  // A grant only if the helper offered one; never for a re-prompt item.
  var grantOffered = request.grantOffered === true && window > 0 && !reprompt
  var mode = secretMode(request.mode)
  var command = typeof request.command === "string" ? boundedPath(request.command, SECRET_MAX_PATH_CHARS) : ""
  var deadline = Math.floor(Number(request.deadlineMs))
  return {
    id: isRequestId(request.id) ? request.id : -1,
    pid: Math.floor(Number(request.pid)) || 0,
    processPath: boundedPath(request.processPath, SECRET_MAX_PATH_CHARS),
    processName: processNameFromPath(request.processPath),
    command: command,
    commandName: command ? processNameFromPath(request.command) : "",
    mode: mode,
    modeLabel: secretModeLabel(mode),
    items: items,
    missingCount: items.filter(function(entry) { return !entry.found }).length,
    ambiguousCount: items.filter(function(entry) { return entry.ambiguous }).length,
    reprompt: reprompt,
    repromptNote: reprompt ? SECRET_REPROMPT_NOTE : "",
    grantOffered: grantOffered,
    grantSeconds: grantOffered ? window : 0,
    grantLabel: grantOffered ? "Approve for this program · " + formatDuration(window) : "",
    grantShortLabel: grantOffered ? "Approve " + formatDuration(window) : "",
    deadlineMs: deadline > 0 && deadline <= SECRET_REQUEST_DEADLINE_MS ? deadline : SECRET_REQUEST_DEADLINE_MS,
    provenanceNote: SECRET_PROVENANCE_NOTE
  }
}

// A secretUnlockRequest event (a request held until the vault is unlocked)
// reduced to what the unlock step draws: who asks and for what, as typed.
function secretUnlockView(message) {
  var request = message || {}
  var view = secretPromptView({
    id: request.id, processPath: request.processPath, command: request.command, mode: request.mode,
    items: Array.isArray(request.refs) ? request.refs.map(function(ref) {
      return { item: ref && ref.item, field: ref && ref.field, found: true }
    }) : [],
    deadlineMs: request.deadlineMs
  })
  return {
    id: view.id,
    processPath: view.processPath,
    processName: view.processName,
    command: view.command,
    commandName: view.commandName,
    mode: view.mode,
    modeLabel: view.modeLabel,
    items: view.items,
    deadlineMs: view.deadlineMs
  }
}

// How many requests wait on one unlock (the helper's `held`), at least one.
function secretHeldCount(value) {
  return Math.max(1, Math.min(SECRET_INJECTION_MAX_PENDING * 16, Math.floor(Number(value)) || 1))
}

// FIFO of secretRequest events, capped at the helper's MAX_PENDING.
function secretEnqueue(queue, message) {
  var list = Array.isArray(queue) ? queue.slice() : []
  if (!message || !isRequestId(message.id)) return list
  for (var i = 0; i < list.length; i++) {
    if (list[i] && list[i].id === message.id) return list
  }
  if (list.length >= SECRET_INJECTION_MAX_PENDING) return list
  list.push(message)
  return list
}

function secretRemove(queue, id) {
  if (!Array.isArray(queue)) return []
  return queue.filter(function(entry) { return entry && entry.id !== id })
}

// A secretGrants event as the settings screen lists it, with an absolute
// expiry so sshAgentGrantsAt() can tick it down.
function secretGrantViews(grants, nowMs) {
  if (!Array.isArray(grants)) return []
  var now = Number(nowMs) || 0
  var out = []
  for (var i = 0; i < grants.length && out.length < 64; i++) {
    var grant = grants[i] || {}
    if (!isRequestId(grant.id)) continue
    var remaining = Math.max(0, Math.floor(Number(grant.expiresInSec)) || 0)
    if (remaining <= 0) continue
    var items = secretItemsView(grant.items)
    var command = typeof grant.command === "string" ? grant.command : ""
    out.push({
      grantId: grant.id,
      processPath: boundedPath(grant.processPath, SECRET_MAX_PATH_CHARS),
      processName: processNameFromPath(grant.processPath),
      commandName: command ? processNameFromPath(command) : "",
      modeLabel: secretModeLabel(secretMode(grant.mode)),
      itemsLabel: items.map(function(entry) { return entry.label }).join(", "),
      expiresAtMs: now + remaining * 1000,
      remainingSec: remaining,
      remainingLabel: formatDuration(remaining) + " left"
    })
  }
  return out
}

function secretGrantsAt(views, nowMs) {
  return sshAgentGrantsAt(views, nowMs)
}

// The settings screen's line about the socket: `socket` is the helper's last
// secretSocket event ({ enabled, path, error }).
function secretSocketStatus(enabled, socket, signedIn, helperActive) {
  var state = socket || {}
  if (!enabled) return { tone: "idle", text: "Off. No socket is open, and qs-bitwarden-run is refused." }
  if (!helperActive) {
    return { tone: "error", text: "Needs the vault helper, which is not running, so no socket is open." }
  }
  if (!signedIn) return { tone: "idle", text: "The socket opens while you are signed in." }
  if (state.enabled === true && typeof state.path === "string" && state.path !== "") {
    return { tone: "ok", text: "Socket open for approved requests" }
  }
  if (typeof state.error === "string" && state.error !== "") {
    return { tone: "error", text: "The socket could not be opened: " + boundedText(state.error, 300) }
  }
  return { tone: "idle", text: "Opening the socket..." }
}

// -------------------------------------------------------------------------
// Public-key file projection
// -------------------------------------------------------------------------
//
// Git SSH signing needs key files, so the companion's validated public keys
// are written 0600 into a 0700 dir under XDG_DATA_HOME (not ~/.ssh, which the
// plugin must not manage). Private material never goes here.
var SSH_EXPORT_SUBDIR = "qs-bitwarden-cli/ssh"

// Vault item names are untrusted: sanitized like attachment names, then
// ".pub" added. Duplicate names get the item id instead of overwriting.
function sshExportFileName(name, itemId, taken) {
  var used = taken || {}
  var base = safeAttachmentFileName(name)
  if (base === "attachment") base = "ssh-key"
  var candidate = base + ".pub"
  if (used[candidate] !== undefined && used[candidate] !== itemId) {
    var suffix = safeAttachmentFileName(String(itemId || "")).slice(0, 64)
    candidate = base + "." + (suffix || "key") + ".pub"
  }
  used[candidate] = itemId
  return candidate
}

// OpenSSH one-line public form only: the last check before disk.
var SSH_PUBLIC_KEY_RE = /^(ssh-ed25519|ssh-rsa) [A-Za-z0-9+/=]+(\s|$)/

function sshExportIdentities(identities) {
  if (!identities || !Array.isArray(identities)) return []
  var out = []
  for (var i = 0; i < identities.length; i++) {
    var identity = identities[i] || {}
    var publicKey = String(identity.publicKey || "").trim()
    if (!SSH_PUBLIC_KEY_RE.test(publicKey)) continue
    if (publicKey.indexOf("PRIVATE") >= 0) continue
    var itemId = String(identity.itemId || "")
    if (itemId === "") continue
    out.push({
      itemId: itemId,
      name: String(identity.name || ""),
      fingerprint: String(identity.fingerprint || ""),
      publicKey: publicKey
    })
  }
  return out
}

// The files one export writes, in its order: a duplicate name's suffix
// depends on it, so everything that names a projected file goes through here.
function sshExportEntries(identities) {
  var taken = {}
  var entries = []
  var validated = sshExportIdentities(identities)
  for (var i = 0; i < validated.length; i++) {
    entries.push({
      itemId: validated[i].itemId,
      fingerprint: validated[i].fingerprint,
      fileName: sshExportFileName(validated[i].name, validated[i].itemId, taken),
      publicKey: validated[i].publicKey
    })
  }
  return entries
}

// Sent on stdin: argv has size limits and is world-readable.
function sshExportPayload(identities) {
  return JSON.stringify(sshExportEntries(identities).map(function(e) {
    return { fileName: e.fileName, publicKey: e.publicKey }
  }))
}

// What the key detail needs of an export, by item id.
function sshProjectedKeys(identities) {
  var out = {}
  var entries = sshExportEntries(identities)
  for (var i = 0; i < entries.length; i++) {
    out[entries[i].itemId] = { fileName: entries[i].fileName, fingerprint: entries[i].fingerprint }
  }
  return out
}

// -------------------------------------------------------------------------
// Developer setup snippets
// -------------------------------------------------------------------------
//
// Pasted into a shell or ssh_config, and built from a file name that came
// from a vault item's name. Anything that could end a line, drive a terminal
// or reorder what is shown refuses the snippet ("") instead of being edited:
// an edited path would name no file.
var SNIPPET_UNSAFE_RE = /[\x00-\x1f\x7f-\x9f\u200b-\u200f\u2028-\u202e\u2066-\u2069\ufeff]/

// The absolute path the export wrote (sshExportDirPrelude()), or "".
function sshProjectedKeyPath(xdgDataHome, home, fileName) {
  var name = String(fileName || "")
  if (name === "" || name.charAt(0) === "." || name.indexOf("/") >= 0) return ""
  var base = String(xdgDataHome || "")
  if (base === "") base = home ? String(home) + "/.local/share" : ""
  if (base.charAt(0) !== "/") return ""
  var path = base + "/" + SSH_EXPORT_SUBDIR + "/" + name
  return SNIPPET_UNSAFE_RE.test(path) ? "" : path
}

function gitSigningSnippet(pubPath) {
  var path = String(pubPath || "")
  if (path.charAt(0) !== "/" || SNIPPET_UNSAFE_RE.test(path)) return ""
  return "git config --global gpg.format ssh\n"
    + "git config --global user.signingkey " + shellQuote(path) + "\n"
    + "git config --global commit.gpgsign true"
}

// ssh_config has no escape for `"` or `${` inside IdentityFile, and expands
// % tokens, so the first two refuse and % is doubled.
function sshConfigSnippet(pubPath, host) {
  var path = String(pubPath || "")
  if (path.charAt(0) !== "/" || SNIPPET_UNSAFE_RE.test(path)) return ""
  if (path.indexOf("\"") >= 0 || path.indexOf("\\") >= 0 || path.indexOf("${") >= 0) return ""
  var pattern = String(host || "").replace(/[^A-Za-z0-9._*?-]/g, "") || "<host>"
  return "Host " + pattern + "\n"
    + "  IdentityFile \"" + path.replace(/%/g, "%%") + "\"\n"
    + "  IdentitiesOnly yes"
}

// The grants signing with one key, by either fingerprint known for it (the
// vault item's and the companion's).
function sshGrantsForKey(grants, fingerprints) {
  var wanted = (fingerprints || []).filter(function(f) { return !!f })
  return (grants || []).filter(function(g) { return wanted.indexOf(g.fingerprint) >= 0 })
}

// -------------------------------------------------------------------------
// Live status indicators
// -------------------------------------------------------------------------

// Whole seconds until `deadlineMs`; 0 once passed or never set.
function secondsUntil(deadlineMs, nowMs) {
  var left = Math.ceil((Number(deadlineMs) - Number(nowMs)) / 1000)
  return deadlineMs > 0 && left > 0 ? left : 0
}

// "1 approval · 4m left", or the shortest and longest of several.
function sshGrantsSummary(grants) {
  return grantsSummary(grants, "SSH approval")
}

function secretGrantsSummary(grants) {
  return grantsSummary(grants, "secret injection approval")
}

function grantsSummary(grants, noun) {
  var list = grants || []
  if (list.length === 0) return ""
  var left = list.map(function(g) { return g.remainingSec })
  var low = Math.min.apply(null, left)
  var high = Math.max.apply(null, left)
  return list.length + " " + noun + (list.length === 1 ? " · " : "s · ")
    + (low === high ? formatDuration(low) : formatDuration(low) + " to " + formatDuration(high)) + " left"
}

// The bar tooltip's line. No countdown: nothing ticks while the panel is shut.
function liveStatusSummary(armed, clipboard, grantCount, secretGrantCount) {
  var parts = []
  if (armed) parts.push("auto-type armed")
  if (clipboard) parts.push("secret on clipboard")
  if (grantCount > 0) parts.push(grantCount + (grantCount === 1 ? " SSH approval" : " SSH approvals"))
  if (secretGrantCount > 0) {
    parts.push(secretGrantCount + (secretGrantCount === 1 ? " secret approval" : " secret approvals"))
  }
  return parts.join(", ")
}

var SSH_EXPORT_EXIT_NO_HOME = 3
var SSH_EXPORT_EXIT_UNSAFE_DIR = 5
var SSH_EXPORT_EXIT_WRITE = 7

// Resolves and checks the export dir; shared by export and clear.
function sshExportDirPrelude() {
  return "__base=\"${XDG_DATA_HOME:-}\"; "
    + "if [ -z \"$__base\" ]; then "
    + "  [ -n \"${HOME:-}\" ] || exit " + SSH_EXPORT_EXIT_NO_HOME + "; "
    + "  __base=\"$HOME/.local/share\"; "
    + "fi; "
    + "case \"$__base\" in /*) ;; *) exit " + SSH_EXPORT_EXIT_NO_HOME + ";; esac; "
    + "__dir=\"$__base/" + SSH_EXPORT_SUBDIR + "\"; "
    // Both components the plugin owns, not just the last: through a symlinked
    // parent, export and clear would write and prune *.pub files elsewhere.
    + "for __own in \"$(dirname \"$__dir\")\" \"$__dir\"; do "
    + "  if [ -L \"$__own\" ]; then exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; fi; "
    + "done; "
}

// Writes the payload's files into argv[1] and prunes stale *.pub files. File
// names come from vault item names, which are encrypted vault content, so
// they arrive on stdin and every rename and unlink happens in-process: as
// mv, basename or rm arguments they would be readable by every local user
// from /proc. The whole payload is checked before anything is written.
var SSH_EXPORT_WRITE_SCRIPT = [
  "const fs = require(\"fs\"), crypto = require(\"crypto\");",
  "const dir = process.argv[1];",
  "let entries;",
  "try { entries = JSON.parse(fs.readFileSync(0, \"utf8\")); } catch (e) { process.exit(1); }",
  "if (!Array.isArray(entries)) process.exit(1);",
  "for (const e of entries) {",
  "  const f = e && e.fileName, k = e && e.publicKey;",
  "  if (typeof f !== \"string\" || typeof k !== \"string\") process.exit(1);",
  "  if (f === \"\" || f === \".\" || f === \"..\" || /[\\/\\0]/.test(f)) process.exit(1);",
  "}",
  "const keep = new Set();",
  "for (const e of entries) {",
  // Write by rename: no partial files, and symlinks are replaced.
  "  const tmp = dir + \"/.export.\" + crypto.randomBytes(9).toString(\"hex\");",
  "  try {",
  "    const fd = fs.openSync(tmp, \"wx\", 0o600);",
  "    try { fs.fchmodSync(fd, 0o600); fs.writeFileSync(fd, e.publicKey + \"\\n\"); }",
  "    finally { fs.closeSync(fd); }",
  "    fs.renameSync(tmp, dir + \"/\" + e.fileName);",
  "  } catch (err) { try { fs.unlinkSync(tmp); } catch (ignored) {} process.exit(1); }",
  "  keep.add(e.fileName);",
  "}",
  // Remove stale *.pub files from earlier loads; other files, hidden ones
  // included (export never writes those), are left alone.
  "for (const name of fs.readdirSync(dir)) {",
  "  const stale = name.charAt(0) !== \".\" && name.endsWith(\".pub\") && !keep.has(name);",
  "  if (stale || name.startsWith(\".export.\")) {",
  "    try { fs.unlinkSync(dir + \"/\" + name); } catch (ignored) {}",
  "  }",
  "}"
].join("\n")

function sshExportCommand() {
  var script = sshExportDirPrelude()
    // A symlinked export dir or parent was already refused by the prelude.
    + "mkdir -p -m 700 \"$(dirname \"$__dir\")\" || exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; "
    // mkdir -p accepts an existing directory of any kind; recheck the parent
    // it may have just created or found, before anything is written under it.
    + "[ -d \"$(dirname \"$__dir\")\" ] && [ ! -L \"$(dirname \"$__dir\")\" ] || exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; "
    + "if [ -e \"$__dir\" ]; then "
    + "  [ -d \"$__dir\" ] || exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; "
    + "else (umask 077 && mkdir -- \"$__dir\") || exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; fi; "
    + "chmod 700 -- \"$__dir\" || exit " + SSH_EXPORT_EXIT_UNSAFE_DIR + "; "
    + NODE_UNCACHED + " -e " + shellQuote(SSH_EXPORT_WRITE_SCRIPT) + " \"$__dir\" || exit "
    + SSH_EXPORT_EXIT_WRITE + "; "
    + "echo exported"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Run on logout, account change and disable, not on lock (public keys stay
// advertised while locked).
function sshExportClearCommand() {
  var script = sshExportDirPrelude()
    + "[ -d \"$__dir\" ] || { echo cleared; exit 0; }; "
    // find matches in-process: an rm glob would put the vault-derived names
    // in argv. Unlike the glob, find's * matches a leading dot, so hidden
    // *.pub files are excluded by name.
    + "find \"$__dir\" -mindepth 1 -maxdepth 1 \\( -name '[!.]*.pub' -o -name '.export.*' \\) "
    // A file that could not be removed is a failure, not "cleared". A
    // directory left because something else is in it is not.
    + "! -type d -delete 2>/dev/null || exit " + SSH_EXPORT_EXIT_WRITE + "; "
    + "rmdir -- \"$__dir\" 2>/dev/null; "
    + "echo cleared"
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// The messages name no path: the scripts resolve the directory from their
// own environment, which is not this one's to restate.
function parseSshExportResult(exitCode, stdout) {
  var failures = {}
  failures[SSH_EXPORT_EXIT_NO_HOME] = { code: "NO_HOME",
    message: "No data directory is set, so public key files cannot be written." }
  failures[SSH_EXPORT_EXIT_UNSAFE_DIR] = { code: "UNSAFE_DIR",
    message: "The public key directory, or a folder above it, is not a plain directory "
      + "owned by you. Check that path." }

  return parseExitCodeResult(exitCode, stdout, function(out) {
    if (out === "exported" || out === "cleared" || out === "") {
      return { ok: true, code: "OK", message: "" }
    }
    return null
  }, failures, "Could not write or remove files in the public key directory.")
}

// -------------------------------------------------------------------------
// Signing authorization UX
// -------------------------------------------------------------------------
//
// The companion verifies only the peer's UID. PID, path and process name are
// shown as unverified context.

// REQUEST_LIFETIME_MS in the companion, which enforces it. Two minutes, since
// a person is reading a fingerprint; expiries count toward the cooldown.
var SSH_AGENT_REQUEST_DEADLINE_MS = 120 * 1000

// Bounds on text from vault items and other processes.
var SSH_AGENT_MAX_NAME_CHARS = 256
var SSH_AGENT_MAX_PATH_CHARS = 512

function sshAgentRequestDeadlineMs() { return SSH_AGENT_REQUEST_DEADLINE_MS }

// Characters that draw as nothing or change how their neighbors are drawn: C0
// and C1 controls, line and paragraph separators, zero-width and direction
// marks, bidi embeddings and isolates, the byte order mark, and the other
// default-ignorable code points (soft hyphen, combining grapheme joiner,
// Hangul and Khmer fillers, variation selectors, invisible operators, the
// specials before U+FFF9, and beyond the first plane -- surrogate pairs here
// -- the shorthand format controls, the musical symbol controls and plane 14's
// tags and selectors). A process path or a key's name containing one can pass
// for something else on a prompt. tests/ssh-agent-ux.test.js checks it against
// the engine's own Default_Ignorable_Code_Point.
var SSH_AGENT_INVISIBLE_SOURCE = "[\\u0000-\\u001f\\u007f-\\u009f\\u00ad\\u034f\\u061c\\u115f\\u1160\\u17b4\\u17b5\\u180b-\\u180f\\u200b-\\u200f\\u2028-\\u202e\\u2060-\\u206f\\u3164\\ufe00-\\ufe0f\\ufeff\\uffa0\\ufff0-\\ufff8]"
  + "|\\ud82f[\\udca0-\\udca3]|\\ud834[\\udd73-\\udd7a]|[\\udb40-\\udb43][\\udc00-\\udfff]"
// One step of the text: an invisible character (group 1), what may be an
// escape already written out (the SSH agent writes control characters as
// \uXXXX before the text gets here, and this file's own output can be bounded
// again; isWrittenOutEscape() decides), or any other whole code point.
var SSH_AGENT_TOKEN_RE = new RegExp("(" + SSH_AGENT_INVISIBLE_SOURCE + ")"
  + "|\\\\u[0-9a-fA-F]{4}|\\\\u\\{[0-9a-fA-F]{1,6}\\}|[\\ud800-\\udbff][\\udc00-\\udfff]|[\\s\\S]", "g")
// The longest step, in UTF-16 code units: \u{10ffff}.
var SSH_AGENT_MAX_PIECE = 10
var SSH_AGENT_INVISIBLE_ONE_RE = new RegExp("^(?:" + SSH_AGENT_INVISIBLE_SOURCE + ")$")

// Whether `escape` (\uXXXX or \u{X...}) is spelled as the agent or this file
// writes an invisible character out: lowercase hex, four digits in the first
// plane and braces with no leading zero beyond it, naming a character that is
// written out. Only those are kept whole at a cut. Anything else that merely
// looks like an escape (a literal \u0041 in a file name) is ordinary text.
function isWrittenOutEscape(escape) {
  var braced = escape.charAt(2) === "{"
  var hex = braced ? escape.slice(3, -1) : escape.slice(2)
  if (hex !== hex.toLowerCase()) return false
  var point = parseInt(hex, 16)
  if (braced !== (point > 0xffff) || point > 0x10ffff || (braced && hex.charAt(0) === "0")) return false
  var c = point > 0xffff
    ? String.fromCharCode(0xd800 + ((point - 0x10000) >> 10), 0xdc00 + ((point - 0x10000) & 0x3ff))
    : String.fromCharCode(point)
  return SSH_AGENT_INVISIBLE_ONE_RE.test(c)
}

// The pieces a prompt draws of `text` from index `from` on, one call of
// `each` per piece until it returns false: each invisible character written
// out as \uXXXX (\u{XXXXX} beyond the first plane), every other code point
// and every escape already written out as it is. A piece is never cut, so a
// limit cannot leave half an escape or half a surrogate pair. Stopping early
// stops the scan: the cost is what was asked for, not the length of `text`.
function eachVisiblePiece(text, from, each) {
  SSH_AGENT_TOKEN_RE.lastIndex = from
  var m
  while ((m = SSH_AGENT_TOKEN_RE.exec(text)) !== null) {
    var c = m[0]
    var piece = c
    if (m[1] !== undefined && m[1] !== "") {
      if (c.length === 2) {
        var point = (c.charCodeAt(0) - 0xd800) * 0x400 + (c.charCodeAt(1) - 0xdc00) + 0x10000
        piece = "\\u{" + point.toString(16) + "}"
      } else {
        piece = "\\u" + ("0000" + c.charCodeAt(0).toString(16)).slice(-4)
      }
    } else if (c.length > 2 && c.charCodeAt(0) === 92 && !isWrittenOutEscape(c)) {
      // Not an escape either formatter writes: its backslash is one character.
      piece = "\\"
      SSH_AGENT_TOKEN_RE.lastIndex = m.index + 1
    }
    if (each(piece) === false) break
  }
  SSH_AGENT_TOKEN_RE.lastIndex = 0
}

function textOf(value) {
  return (value === undefined || value === null) ? "" : String(value)
}

// `value` as text, with each invisible character written out so the prompt
// shows it. Escaped and cut in one pass, so the limit bounds what is drawn (in UTF-16
// code units of the escaped text) and the cut falls between pieces. The scan
// stops at the first piece that does not fit.
function boundedText(value, limit) {
  var out = ""
  eachVisiblePiece(textOf(value), 0, function(piece) {
    if (out.length + piece.length > limit) return false
    out += piece
  })
  return out
}

// A path cut from the left, so the end of it -- the executable -- is what
// remains. The limit is on the escaped text, one unit of it for the "…", and
// the cut falls between pieces. Only the last `limit` units are read (every
// unit of the text is at least one unit escaped), plus a longest piece before
// them, since the window may open in the middle of a pair or an escape; the
// pieces realign within that margin.
function boundedPath(value, limit) {
  var text = textOf(value)
  var span = limit + SSH_AGENT_MAX_PIECE + 1
  var from = text.length > span ? text.length - span : 0
  var pieces = []
  var total = 0
  eachVisiblePiece(text, from, function(piece) {
    pieces.push(piece)
    total += piece.length
  })
  if (from === 0 && total <= limit) return pieces.join("")
  var kept = ""
  for (var i = pieces.length - 1; i >= 0; i--) {
    if (kept.length + pieces[i].length > limit - 1) break
    kept = pieces[i] + kept
  }
  return "…" + kept
}

function isRequestId(value) {
  return typeof value === "number" && isFinite(value) && Math.floor(value) === value && value >= 0
}

function sshAgentApproveLine(requestId, grantSeconds) {
  if (!isRequestId(requestId)) return ""
  var seconds = Math.floor(Number(grantSeconds))
  if (!isFinite(seconds) || seconds < 0) seconds = 0
  seconds = Math.min(seconds, SSH_AGENT_APPROVAL_WINDOW_MAX_SEC)
  return agentControlLine("approve", { requestId: requestId, grantSeconds: seconds })
}

function sshAgentDenyLine(requestId) {
  if (!isRequestId(requestId)) return ""
  return agentControlLine("deny", { requestId: requestId })
}

// Tells the companion the unlock was dismissed, so the request ends now.
function sshAgentUnlockCancelledLine(requestId) {
  if (!isRequestId(requestId)) return ""
  return agentControlLine("unlock_cancelled", { requestId: requestId, reason: "user-cancelled" })
}

function sshAgentRevokeGrantLine(grantId) {
  if (!isRequestId(grantId)) return ""
  return agentControlLine("revoke_grant", { grantId: grantId })
}

// "/usr/bin/ssh" -> "ssh", for display beside the full path only.
// The name is taken from the text as it came (escaping neither adds nor
// removes a "/"), then escaped and cut in one step. The lastIndexOf and the
// slice are the only work not bounded by the limit; the text itself is at most
// one line of the agent's protocol.
function processNameFromPath(processPath) {
  var text = textOf(processPath)
  return boundedText(text.slice(text.lastIndexOf("/") + 1), SSH_AGENT_MAX_NAME_CHARS)
}

function formatDuration(seconds) {
  var total = Math.max(0, Math.floor(Number(seconds)) || 0)
  var minutes = Math.floor(total / 60)
  var rest = total % 60
  if (minutes > 0 && rest > 0) return minutes + "m " + rest + "s"
  if (minutes > 0) return minutes + "m"
  return rest + "s"
}

var SSH_AGENT_PROVENANCE_NOTE =
  "Reported by the system, not verified. Only the requesting user was checked."
var SSH_AGENT_FORWARDED_WARNING =
  "Forwarded from a remote host. The program shown is the local ssh relaying it, "
  + "not the one that will use the signature, so it can only be approved once."

// Label for what a request would sign. The detail comes from the client, so
// it is bounded.
var SSH_AGENT_MAX_DETAIL_CHARS = 256

function sshAgentOperationLabel(operation, detail) {
  var text = boundedText(detail, SSH_AGENT_MAX_DETAIL_CHARS)
  if (operation === "sshsig") {
    // Git signs commits and tags in the "git" namespace.
    if (text === "git") return "Git commit or tag signature"
    return "Signature for \"" + text + "\""
  }
  if (operation === "ssh-auth") return "SSH login as " + text
  if (operation === "ssh-sign") return "Unrecognized data -- approve only if you expect it"
  return ""
}

function sshAgentOperation(value) {
  return value === "sshsig" || value === "ssh-auth" || value === "ssh-sign" ? value : ""
}

// The server a login goes to, as the SSH client bound its session: a host key
// fingerprint in `ssh-keygen -l` form, or "" if absent or any other shape.
var SSH_HOST_KEY_RE = /^SHA256:[A-Za-z0-9+/]{43}$/

function sshAgentHostKey(operation, hostKey) {
  if (operation !== "ssh-auth" || typeof hostKey !== "string") return ""
  return SSH_HOST_KEY_RE.test(hostKey) ? hostKey : ""
}

// Whether a login's host key is only what the remote host of a forwarded
// connection said (the helper's `hostKeyClaimed`): after the forwarding bind
// everything on the connection is the remote host's, a further bind naming
// any server it likes included. A helper from before the field says nothing,
// and then every forwarded login's host key is taken for a claim; `false` is
// believed only as the boolean. Nothing to claim without a host key.
function sshAgentHostKeyClaimed(request, hostKey) {
  if (!hostKey || !request) return false
  if (request.hostKeyClaimed === true) return true
  return request.forwarded === true && request.hostKeyClaimed !== false
}

// Where a login goes. A login grant covers that one server, so the prompt
// names it, or says the client did not (older OpenSSH, other clients). A
// claimed one is shown as that: checking it against known_hosts proves
// nothing. The text is fixed but for the fingerprint, which
// sshAgentHostKey() has already held to its one shape.
function sshAgentDestinationLabel(operation, hostKey, claimed) {
  if (operation !== "ssh-auth") return ""
  if (!hostKey) return "Server not reported by the SSH client"
  return claimed === true
    ? "Server claimed by the remote host, not verified: " + hostKey
    : "Server host key " + hostKey
}

// An approval_required message reduced to what the prompt draws, with every
// client-supplied field bounded.
function sshAgentPromptView(message, approvalWindowSec) {
  var request = message || {}
  var window = Math.max(0, Math.min(SSH_AGENT_APPROVAL_WINDOW_MAX_SEC,
    Math.floor(Number(approvalWindowSec)) || 0))
  var forwarded = request.forwarded === true
  // Offer a grant only if the companion did, a window is set, and the request
  // is not forwarded.
  var grantOffered = request.grantOffered === true && window > 0 && !forwarded
  var operation = sshAgentOperation(request.operation)
  var hostKey = sshAgentHostKey(operation, request.hostKey)
  var hostKeyClaimed = sshAgentHostKeyClaimed(request, hostKey)
  return {
    requestId: isRequestId(request.requestId) ? request.requestId : -1,
    keyId: boundedText(request.keyId, SSH_AGENT_MAX_NAME_CHARS),
    keyName: boundedText(request.keyName, SSH_AGENT_MAX_NAME_CHARS),
    fingerprint: boundedText(request.fingerprint, SSH_AGENT_MAX_NAME_CHARS),
    pid: Math.floor(Number(request.pid)) || 0,
    processPath: boundedPath(request.processPath, SSH_AGENT_MAX_PATH_CHARS),
    processName: processNameFromPath(request.processPath),
    operation: operation,
    operationLabel: sshAgentOperationLabel(operation, request.operationDetail),
    hostKey: hostKey,
    hostKeyClaimed: hostKeyClaimed,
    destinationLabel: sshAgentDestinationLabel(operation, hostKey, hostKeyClaimed),
    grantOffered: grantOffered,
    grantSeconds: grantOffered ? window : 0,
    // A grant covers the program (path + key + kind of signature, and for a
    // login the server), so each new ssh-keygen that Git spawns rides it.
    grantLabel: grantOffered ? "Approve for this program · " + formatDuration(window) : "",
    // The same, short enough for its tile in the decision row.
    grantShortLabel: grantOffered ? "Approve " + formatDuration(window) : "",
    forwardedWarning: forwarded ? SSH_AGENT_FORWARDED_WARNING : "",
    provenanceNote: SSH_AGENT_PROVENANCE_NOTE
  }
}

// -------------------------------------------------------------------------
// Desktop-notification fallback and terminal replies for approvals
// -------------------------------------------------------------------------

// How long a prompt sits unanswered before a desktop notification repeats it.
var SSH_AGENT_NOTIFY_DELAY_MS = 8000

function sshAgentNotifyDelayMs() { return SSH_AGENT_NOTIFY_DELAY_MS }

// Notification bodies are markup on most daemons; the text is already stripped
// of invisible characters (boundedText), so only the markup characters remain.
function notifyEscape(text) {
  return String(text === undefined || text === null ? "" : text)
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;")
}

// The notify-send argv for one signing prompt: what the card shows (key,
// fingerprint, program name and path with the "not verified" note,
// operation), nothing else. No secret exists at this point and none is added.
// Everything after "--" is data, never an option. It offers Deny and no way
// to approve: a notification daemon lets any program running as you press an
// action, so approving stays on the card. "default" is the action a daemon
// runs when the notification itself is activated (a click on its body, Dunst's
// middle click); without one, a daemon may run the only action there is, which
// would be Deny. It decides nothing (see sshAgentNotifyDecision()).
function sshAgentNotifyCommand(view, remainingSec) {
  if (!view || !isRequestId(view.requestId)) return []
  var lines = []
  var key = view.keyName || "Unnamed key"
  lines.push(notifyEscape(key) + (view.fingerprint ? " (" + notifyEscape(view.fingerprint) + ")" : ""))
  var program = view.processName || view.processPath || "unknown program"
  lines.push("Program: " + notifyEscape(program))
  if (view.processPath) lines.push(notifyEscape(view.processPath))
  if (view.provenanceNote) lines.push(notifyEscape(view.provenanceNote))
  if (view.operationLabel) lines.push(notifyEscape(view.operationLabel))
  if (view.destinationLabel) lines.push(notifyEscape(view.destinationLabel))
  if (view.forwardedWarning) lines.push(notifyEscape(view.forwardedWarning))
  lines.push("To approve, answer on the Bitwarden card.")
  var seconds = Math.floor(Number(remainingSec))
  if (!isFinite(seconds) || seconds < 5) seconds = 5
  return ["notify-send", "--app-name=Bitwarden", "--urgency=normal", "--icon=dialog-password",
    "--expire-time=" + (seconds * 1000),
    "--action=default=Answer on the card", "--action=deny=Deny", "--wait",
    "--", "SSH signing request", lines.join("\n")]
}

// What a finished notify-send means: "deny" for the Deny action, and "none"
// for everything else. A dismissal, an expiry, a suppressed notification
// (empty output, exit 0), any other output and a failed notify-send (no
// daemon, no libnotify) decide nothing; the request stays on the card until
// its own deadline. Nothing a notification returns approves.
function sshAgentNotifyDecision(exitCode, stdout) {
  if (exitCode !== 0) return "none"
  return String(stdout || "").trim() === "deny" ? "deny" : "none"
}

// The requests a terminal may list, from the raw companion messages. Signing
// prompts can be allowed (once, never as a grant) or denied; unlock prompts
// only denied.
function sshAgentPendingRequests(prompt, queue, unlockRequest, unlockQueue) {
  var out = []
  function add(kind, request) {
    if (!request || !isRequestId(request.requestId)) return
    var view = sshAgentPromptView(request, 0)
    out.push({
      id: view.requestId,
      kind: kind,
      key: view.keyName,
      fingerprint: view.fingerprint,
      program: view.processPath,
      pid: view.pid,
      operation: view.operationLabel,
      destination: view.destinationLabel,
      forwarded: request.forwarded === true
    })
  }
  add("sign", prompt)
  var q = Array.isArray(queue) ? queue : []
  for (var i = 0; i < q.length; i++) add("sign", q[i])
  add("unlock", unlockRequest)
  var u = Array.isArray(unlockQueue) ? unlockQueue : []
  for (var j = 0; j < u.length; j++) add("unlock", u[j])
  return out
}

// Whether an approval_required is the release of the request an unlock_required
// held: the same program, key and kind of signature. Request ids differ (the
// release issues a new one), so they are not compared.
function sshAgentSameRequest(unlockMessage, approvalMessage) {
  var a = unlockMessage
  var b = approvalMessage
  if (!a || !b) return false
  var fields = ["fingerprint", "pid", "processPath", "operation", "operationDetail",
    "hostKey", "hostKeyClaimed", "forwarded", "grantOffered"]
  for (var i = 0; i < fields.length; i++) {
    if (a[fields[i]] !== b[fields[i]]) return false
  }
  return typeof a.fingerprint === "string" && a.fingerprint !== ""
}

// FIFO queue of prompts, capped at the companion's MAX_PENDING.
function sshAgentEnqueuePrompt(queue, message, maxQueue) {
  var cap = typeof maxQueue === "number" && maxQueue > 0 ? maxQueue : 4
  var list = Array.isArray(queue) ? queue.slice() : []
  if (!message || !isRequestId(message.requestId)) return list
  for (var i = 0; i < list.length; i++) {
    if (list[i] && list[i].requestId === message.requestId) return list
  }
  if (list.length >= cap) return list
  list.push(message)
  return list
}

function sshAgentDequeuePrompt(queue) {
  if (!Array.isArray(queue) || queue.length === 0) {
    return { next: null, remaining: [] }
  }
  return { next: queue[0], remaining: queue.slice(1) }
}

function sshAgentRemovePrompt(queue, requestId) {
  if (!Array.isArray(queue)) return []
  return queue.filter(function(item) {
    return item && item.requestId !== requestId
  })
}

function sshAgentPendingCount(activePrompt, queue) {
  var active = activePrompt ? 1 : 0
  var queued = Array.isArray(queue) ? queue.length : 0
  return active + queued
}

// Grant views for the settings screen (public metadata only).
function sshAgentGrantViews(grants, nowMs) {
  if (!grants || !Array.isArray(grants)) return []
  var now = Number(nowMs) || 0
  var out = []
  for (var i = 0; i < grants.length; i++) {
    var grant = grants[i] || {}
    if (!isRequestId(grant.grantId)) continue
    var remaining = Math.max(0, Math.floor(Number(grant.expiresInSec)) || 0)
    var operation = sshAgentOperation(grant.operation)
    var hostKey = sshAgentHostKey(operation, grant.hostKey)
    out.push({
      grantId: grant.grantId,
      keyName: boundedText(grant.keyName, SSH_AGENT_MAX_NAME_CHARS),
      fingerprint: boundedText(grant.fingerprint, SSH_AGENT_MAX_NAME_CHARS),
      pid: Math.floor(Number(grant.pid)) || 0,
      processPath: boundedPath(grant.processPath, SSH_AGENT_MAX_PATH_CHARS),
      processName: processNameFromPath(grant.processPath),
      operationLabel: sshAgentOperationLabel(operation, grant.operationDetail),
      hostKey: hostKey,
      // Absolute expiry, so the countdown can be recomputed each tick.
      expiresAtMs: now + remaining * 1000,
      remainingSec: remaining,
      remainingLabel: remaining > 0 ? formatDuration(remaining) + " left" : "expiring"
    })
  }
  return out
}

// Grant views recomputed for `nowMs`: the companion announces each grant only
// once, so this makes the countdown tick and drops lapsed grants.
function sshAgentGrantsAt(views, nowMs) {
  if (!views || !Array.isArray(views)) return []
  var now = Number(nowMs) || 0
  var out = []
  for (var i = 0; i < views.length; i++) {
    var view = views[i] || {}
    // No expiry stamp or no clock yet: show as announced.
    if (typeof view.expiresAtMs !== "number" || now <= 0) {
      out.push(view)
      continue
    }
    var remaining = Math.max(0, Math.ceil((view.expiresAtMs - now) / 1000))
    if (remaining <= 0) continue
    var copy = shallowCopy(view)
    copy.remainingSec = remaining
    copy.remainingLabel = formatDuration(remaining) + " left"
    out.push(copy)
  }
  return out
}

// Shown while an SSH request waits on the (slow, full-vault) read an unlock
// runs; bw cannot read only SSH items.
function sshAgentLoadingNote() {
  return "Loading your SSH keys from the vault. The signing request is still waiting."
}

// Never prompt over the lock screen; an unknown screen state counts as locked.
function sshAgentShouldPrompt(context) {
  if (!context || typeof context !== "object") return false
  return context.screenLocked !== true
}

// After two consecutive refusals the panel stops raising prompts for a while,
// so an unattended process cannot keep reopening it.
var SSH_AGENT_COOLDOWN_AFTER = 2
var SSH_AGENT_COOLDOWN_MS = 5 * 60 * 1000

function sshAgentCooldownInitial() {
  return { refusals: 0, untilMs: 0 }
}

function sshAgentCooldownAfter(state, outcome, nowMs) {
  var current = state || sshAgentCooldownInitial()
  var now = Number(nowMs) || 0
  // Approving or explicitly resuming resets it (while cooling down there are
  // no prompts to approve).
  if (outcome === "approved" || outcome === "resumed") return { refusals: 0, untilMs: 0 }
  if (outcome !== "denied" && outcome !== "timeout") {
    return { refusals: current.refusals, untilMs: current.untilMs }
  }
  var refusals = current.refusals + 1
  return {
    refusals: refusals,
    untilMs: refusals >= SSH_AGENT_COOLDOWN_AFTER ? now + SSH_AGENT_COOLDOWN_MS : current.untilMs
  }
}

function sshAgentCooldownActive(state, nowMs) {
  var current = state || sshAgentCooldownInitial()
  return (Number(nowMs) || 0) < current.untilMs
}

// Tells the user signing is paused and until when, without naming the key or
// process.
function sshAgentCooldownStatus(state, nowMs) {
  var current = state || sshAgentCooldownInitial()
  var now = Number(nowMs) || 0
  if (now >= current.untilMs) return { active: false, remainingSec: 0, message: "" }
  var remaining = Math.ceil((current.untilMs - now) / 1000)
  return {
    active: true,
    remainingSec: remaining,
    message: "SSH signing requests are being refused after repeated unanswered prompts. "
      + "Normal service resumes in " + formatDuration(remaining) + "."
  }
}

// -------------------------------------------------------------------------
// Vault lifecycle
// -------------------------------------------------------------------------
//
// The companion's state is derived explicitly from the vault's: the state
// table below, and sshAgentLifecycleTransition() for each vault event.

// How long to wait for the companion's `locked` ack before killing it. The ack
// only lets the panel report "keys cleared"; locking never waits on it.
var SSH_AGENT_LOCK_ACK_TIMEOUT_MS = 2000

function sshAgentLockAckTimeoutMs() { return SSH_AGENT_LOCK_ACK_TIMEOUT_MS }

// Settings the companion acts on; sent after the handshake and on change.
function sshAgentOptionsLine(unlockOnDemand) {
  return agentControlLine("options", { unlockOnDemand: unlockOnDemand === true })
}

function sshAgentRevokeGrantsLine() {
  return agentControlLine("revoke_grants")
}

// Most restrictive first, so a cached key set never outranks a logout.
function sshAgentVaultState(context) {
  var ctx = context || {}
  if (!ctx.enabled || !ctx.helperReady) return "disabled"
  if (!ctx.loggedIn) return "logged-out"
  if (ctx.loading) return "loading"
  if (ctx.unlocked) return "unlocked"
  return ctx.hasPublicCache ? "locked-cached" : "locked-empty"
}

// Events that end the current private key set.
var SSH_AGENT_LOCK_EVENTS = ["lock", "screen-lock", "suspend"]
// Events that end the account itself, taking the public projection with it.
var SSH_AGENT_LOGOUT_EVENTS = ["logout", "account-change"]
// Events that load keys. Only `startup` needs a caller; unlock and sync
// already run loadItems() with the agent branch. Listed for completeness.
var SSH_AGENT_LOAD_EVENTS = ["unlock", "sync", "startup"]

function sshAgentLifecycleTransition(event, context) {
  var ctx = context || {}
  var action = {
    controlLines: [],
    cancelLoad: false,
    startLoad: false,
    awaitLockAck: false,
    stopHelper: false,
    clearPublic: false,
    advanceEpoch: false
  }
  var live = Boolean(ctx.enabled) && Boolean(ctx.helperReady)

  if (event === "disable" || event === "shutdown") {
    action.stopHelper = true
    action.cancelLoad = true
    // Nothing of this account survives disabling.
    action.clearPublic = true
    return action
  }

  if (SSH_AGENT_LOCK_EVENTS.indexOf(event) >= 0) {
    // The load is the panel's own process, so cancel it either way.
    action.cancelLoad = true
    if (live) {
      action.controlLines.push(sshAgentVaultLockedLine(ctx.epoch))
      action.awaitLockAck = true
    }
    return action
  }

  if (SSH_AGENT_LOGOUT_EVENTS.indexOf(event) >= 0) {
    action.cancelLoad = true
    action.clearPublic = true
    // No ack needed: logout drops the public cache too.
    if (live) action.controlLines.push(sshAgentLoggedOutLine())
    // The companion moves its epoch past the last one on logout, so the next
    // load must start beyond that or it is refused as stale.
    action.advanceEpoch = live
    return action
  }

  if (SSH_AGENT_LOAD_EVENTS.indexOf(event) >= 0) {
    // A remembered session can start unlocked while the companion has no keys.
    action.startLoad = live && Boolean(ctx.unlocked)
  }
  return action
}

// Setup state for the settings screen:
//
//   disabled  nothing runs; no socket, no FIFO, no agent branch
//   enabled   running or starting (`busy`)
//   error     stopped or backing off; the vault is unaffected
//
// Routing (SSH_AUTH_SOCK) does not affect it; see sshAuthSockDiagnostic().
// `exportError` (parseSshExportResult()'s message: the public key files
// could not be written or removed) is added to whichever message it is; the
// export runs unattended and this line is the only place it is drawn.
function sshAgentSetupState(opts) {
  var setup = sshAgentSetupOf(opts || {})
  var exportError = String((opts && opts.exportError) || "")
  if (exportError) setup.message += " " + exportError
  return setup
}

function sshAgentSetupOf(o) {
  if (!o.enabled) {
    return {
      state: "disabled", busy: false,
      message: "The SSH agent is off. Your vault works normally; SSH keys stay read-only records."
    }
  }
  // Never fall back to a guessable socket path.
  if (!o.supervisable) {
    return {
      state: "error", busy: false,
      message: "The SSH agent needs a per-login runtime directory and could not find one. "
        + "Without XDG_RUNTIME_DIR it refuses to start rather than use a path it cannot trust."
    }
  }
  if (o.phase === "ready") {
    return { state: "enabled", busy: false, message: "The SSH agent is running and serving its socket." }
  }
  if (o.phase === "starting" || o.phase === "handshaking") {
    return { state: "enabled", busy: true, message: "Starting the SSH agent helper..." }
  }
  return {
    state: "error", busy: false,
    message: o.errorCode ? sshAgentErrorMessage(o.errorCode) : sshAgentErrorMessage("EXITED")
  }
}

// phase:
//   "disabled"    nothing runs or is scheduled
//   "starting"    process launched, waiting for onStarted
//   "handshaking" hello sent, waiting for `ready`
//   "ready"       the only phase with an open gate
//   "restarting"  failure seen mid-run; waiting for the child to exit
//   "backoff"     restart timer armed
//   "elsewhere"   runtime lock held by another process; slow retry, no failure
//   "failed"      restart cap reached; off until re-enabled
function sshAgentInitialState() {
  return {
    phase: "disabled",
    gateOpen: false,
    socketPath: "",
    fifoPath: "",
    agentVersion: "",
    failures: 0,
    readyAtMs: 0,
    errorCode: "",
    errorMessage: ""
  }
}

function sshAgentNoAction() {
  return { start: false, stop: false, writeHello: false, cancelRestart: false, restartInMs: -1, message: null }
}

function sshAgentCopyState(state) {
  var src = state || sshAgentInitialState()
  return {
    phase: src.phase, gateOpen: src.gateOpen,
    socketPath: src.socketPath, fifoPath: src.fifoPath, agentVersion: src.agentVersion,
    failures: src.failures, readyAtMs: src.readyAtMs,
    errorCode: src.errorCode, errorMessage: src.errorMessage
  }
}

var SSH_AGENT_ERROR_MESSAGES = {
  MALFORMED: "The SSH agent helper sent something the panel could not read.",
  LINE_TOO_LONG: "The SSH agent helper sent an oversized message.",
  VERSION_MISMATCH: "The SSH agent helper does not match this version of the plugin.",
  UNKNOWN_TYPE: "The SSH agent helper does not match this version of the plugin.",
  PROTOCOL: "The SSH agent helper broke its side of the control protocol.",
  HANDSHAKE_TIMEOUT: "The SSH agent helper did not finish starting up.",
  EXITED: "The SSH agent helper stopped unexpectedly.",
  CRASH_LOOP: "The SSH agent helper keeps failing to start, so it has been left off.",
  ELSEWHERE: "Another process is already serving the SSH agent on this machine -- another "
    + "Omarchy shell, most likely. This one is standing by and will take over when it stops."
}

// Every message the user can see is a fixed string chosen by a stable code.
// Nothing the helper wrote reaches the UI: its stdout is the one input here
// that could be shaped by a vault item's name or a parser error.
function sshAgentErrorMessage(code) {
  return SSH_AGENT_ERROR_MESSAGES[code] || SSH_AGENT_ERROR_MESSAGES.EXITED
}

// A failure noticed while the child is still alive. The gate shuts now; the
// restart is decided when the exit actually arrives, so the backoff always
// counts real runs.
function sshAgentFailMidRun(next, action, code) {
  next.gateOpen = false
  next.phase = "restarting"
  next.errorCode = code
  next.errorMessage = sshAgentErrorMessage(code)
  action.stop = true
  action.cancelRestart = true
}

// A run has ended. A run that lasted counts as healthy and clears the history
// behind it; anything else advances the backoff, and passing the cap turns the
// feature off rather than restarting forever.
function sshAgentFailOnExit(state, next, action, nowMs) {
  next.gateOpen = false
  next.socketPath = ""
  next.fifoPath = ""
  next.agentVersion = ""
  if (!next.errorCode) {
    next.errorCode = "EXITED"
    next.errorMessage = sshAgentErrorMessage("EXITED")
  }
  var wasHealthy = state.readyAtMs > 0 && (Number(nowMs) - state.readyAtMs) >= SSH_AGENT_HEALTHY_MS
  next.readyAtMs = 0
  next.failures = (wasHealthy ? 0 : state.failures) + 1
  if (next.failures > SSH_AGENT_MAX_RESTARTS) {
    next.phase = "failed"
    next.errorCode = "CRASH_LOOP"
    next.errorMessage = sshAgentErrorMessage("CRASH_LOOP")
    action.restartInMs = -1
    return
  }
  next.phase = "backoff"
  action.restartInMs = sshAgentRestartDelayMs(next.failures)
}

// The whole supervisor, as one pure transition: an event and the current clock
// in, the next state and the side effects to perform out.
function sshAgentReduce(state, event) {
  var current = state || sshAgentInitialState()
  var result = { state: sshAgentCopyState(current), action: sshAgentNoAction() }
  var ev = event || {}
  if (ev.kind === "enabled") {
    sshAgentSetEnabled(current, result, ev.value)
  } else if (current.phase !== "disabled" && current.phase !== "failed") {
    sshAgentStep(current, result.state, result.action, ev)
  }
  return result
}

function sshAgentSetEnabled(current, result, on) {
  if (!on) {
    if (current.phase === "disabled") return
    result.state = sshAgentInitialState()
    result.action.stop = true
    result.action.cancelRestart = true
    return
  }
  // Re-enabling is the deliberate reset: it clears a crash-loop verdict and
  // the failure history that produced it. Nothing else does, so a broken
  // helper stays off until the user says otherwise.
  if (current.phase !== "disabled" && current.phase !== "failed") return
  result.state = sshAgentInitialState()
  result.state.phase = "starting"
  result.action.start = true
}

// One event of a supervisor that is on, written into `next` and `action`.
function sshAgentStep(current, next, action, ev) {
  switch (ev.kind) {
    case "started":
      if (current.phase !== "starting") return
      next.phase = "handshaking"
      action.writeHello = true
      return

    case "handshakeTimeout":
      if (current.phase !== "starting" && current.phase !== "handshaking") return
      sshAgentFailMidRun(next, action, "HANDSHAKE_TIMEOUT")
      return

    case "line": {
      if (current.phase !== "handshaking" && current.phase !== "ready") return
      var parsed = parseAgentEvent(ev.line)
      if (!parsed.ok) {
        if (parsed.fatal) sshAgentFailMidRun(next, action, parsed.code)
        return
      }
      var isReady = parsed.message.type === "ready"
      // `ready` answers `hello` exactly once; anything out of order fails.
      if (isReady !== (current.phase === "handshaking")) {
        sshAgentFailMidRun(next, action, "PROTOCOL")
        return
      }
      if (!isReady) {
        action.message = parsed.message
        return
      }
      next.phase = "ready"
      next.gateOpen = true
      next.socketPath = parsed.message.socketPath
      next.fifoPath = parsed.message.fifoPath
      next.agentVersion = parsed.message.agentVersion
      next.readyAtMs = Number(ev.nowMs) || 0
      // `failures` is not reset here: only a run that lasts
      // SSH_AGENT_HEALTHY_MS clears it, at exit.
      next.errorCode = ""
      next.errorMessage = ""
      return
    }

    case "exited":
      // An exit before `ready` with the runtime lock held elsewhere is a wait,
      // not a crash, and must not count toward CRASH_LOOP.
      if (ev.lockHeld === true && current.readyAtMs === 0) {
        next.gateOpen = false
        next.socketPath = ""
        next.fifoPath = ""
        next.agentVersion = ""
        next.phase = "elsewhere"
        next.errorCode = "ELSEWHERE"
        next.errorMessage = sshAgentErrorMessage("ELSEWHERE")
        action.restartInMs = SSH_AGENT_ELSEWHERE_RETRY_MS
        return
      }
      sshAgentFailOnExit(current, next, action, Number(ev.nowMs) || 0)
      return

    case "restartTimer":
      if (current.phase !== "backoff" && current.phase !== "elsewhere") return
      next.phase = "starting"
      action.start = true
      return
  }
}

// Whether to show the setup screen instead of talking to `bw`: a fresh install
// may lack the CLI (`omarchy plugin add` installs nothing else). Only after the
// probe ran (`checked`), only while a required tool is missing, and never once
// the user skipped it (`dismissed`).
function setupGateActive(deps, checked, dismissed) {
  if (!checked || dismissed) return false
  return missingRequired(deps).length > 0
}

// What a finished dependency probe should do next:
//
//   "setup" -- a required tool is missing and setup was not skipped
//   "probe" -- all required tools present, and the vault was never probed or
//              an install just completed (`wasGated`)
//   "idle"  -- nothing to do
//
// `wasGated` is how an install in a terminal we do not own is noticed.
function dependencyProbeOutcome(deps, dismissed, probeStarted, wasGated) {
  if (missingRequired(deps).length > 0) return dismissed ? "idle" : "setup"
  if (!probeStarted || wasGated) return "probe"
  return "idle"
}

// Every missing package, required or not, so one install enables everything.
function missingPackages(deps) {
  var pkgs = []
  if (!deps || !deps.items) return pkgs
  for (var i = 0; i < deps.items.length; i++) {
    var d = deps.items[i]
    // Skip rows this machine cannot use and ones Omarchy sets up itself.
    if (!d.applicable || d.setup || d.installed) continue
    if (pkgs.indexOf(d.pkg) === -1) pkgs.push(d.pkg)
  }
  return pkgs
}

// Package names are word-split unquoted by the installer; they come from
// DEPENDENCIES, and this keeps it that way.
function isPlainPackageName(name) {
  return typeof name === "string" && /^[A-Za-z0-9][A-Za-z0-9._+-]*$/.test(name)
}

// Omarchy's own installer window, which also handles the sudo prompt.
function installPackagesCommand(pkgs, displayName) {
  if (!pkgs || pkgs.length === 0) return null
  for (var i = 0; i < pkgs.length; i++) {
    if (!isPlainPackageName(pkgs[i])) return null
  }
  var name = displayName || (pkgs.length === 1 ? pkgs[0] : "Bitwarden plugin dependencies")
  return ["omarchy", "install", "app", name, pkgs.join(" ")]
}

// pacman itself, without --noconfirm, so it can ask before replacing a
// conflicting package -- the one question omarchy-pkg-add cannot put to the
// user. Same floating terminal as `omarchy install app`, and the same red
// line as omarchy-pkg-add when nothing went in, since the terminal's "Done!"
// follows either way.
function confirmedInstallCommand(pkgs, displayName) {
  if (!pkgs || pkgs.length === 0) return null
  for (var i = 0; i < pkgs.length; i++) {
    if (!isPlainPackageName(pkgs[i])) return null
  }
  var name = displayName || (pkgs.length === 1 ? pkgs[0] : "Bitwarden plugin dependencies")
  return ["omarchy", "launch", "floating", "terminal", "with", "presentation",
    "echo " + shellQuote("Installing " + name + "...") + "; sudo pacman -S --needed " + pkgs.join(" ")
      + " || printf '\\033[31mError: %s did not install\\033[0m\\n' " + shellQuote(name) + " >&2"]
}

// Whether installing `pkgs` replaces a package, so pacman has to ask.
function installNeedsConfirmation(deps, pkgs) {
  if (!deps || !deps.items || !pkgs) return false
  for (var i = 0; i < deps.items.length; i++) {
    var d = deps.items[i]
    if (d.swap && !d.installed && pkgs.indexOf(d.pkg) !== -1) return true
  }
  return false
}

// Omarchy's installer, unless a package swap needs pacman to ask. One
// transaction either way, so a single terminal opens.
function dependencyInstallCommand(deps, pkgs, displayName) {
  return installNeedsConfirmation(deps, pkgs)
    ? confirmedInstallCommand(pkgs, displayName)
    : installPackagesCommand(pkgs, displayName)
}

// What the Install button runs, for its tooltip.
function dependencyInstallHint(deps, pkgs) {
  if (!pkgs || pkgs.length === 0) return ""
  return (installNeedsConfirmation(deps, pkgs) ? "sudo pacman -S --needed " : "omarchy install app ")
    + pkgs.join(" ")
}

// Omarchy's interactive fingerprint setup (packages, enrollment, PAM stack),
// in a floating terminal.
function fingerprintSetupCommand() {
  return ["omarchy", "launch", "floating", "terminal", "with", "presentation",
    "omarchy setup security fingerprint"]
}

// The button a blocked setting row offers for its dependency: "Set up" while
// its setup step is still to do, "" when there is nothing to offer (no such
// row, no reader).
function settingSetupLabel(deps, requires) {
  var d = requires ? dependencyByKey(deps, requires) : null
  if (!d || !d.applicable || d.ready) return ""
  return "Set up"
}

// -------------------------------------------------------------------------
// Settings
// -------------------------------------------------------------------------
//
// Stored in the widget's entry in ~/.config/omarchy/shell.json and written
// with `omarchy bar set`, which the shell hot-reloads.

// The settings screen's categories, in screen order. The screen opens on this
// list; each entry opens a page holding its settings, in schema order, and any
// block the panel draws for it (status, keybindings, version).
var SETTINGS_GROUPS = [
  { id: "unlock", label: "Unlock", icon: "\u{F033E}",
    summary: "PIN, fingerprint, FIDO2 key, unlock prompt" },
  { id: "locking", label: "Lock & clipboard", icon: "\u{F097F}",
    summary: "Auto-lock, lock triggers, clipboard clearing" },
  { id: "panel", label: "Panel", icon: "\u{F062E}",
    summary: "Suggestions, copying, layout and icons" },
  { id: "keys", label: "Quick Access & auto-type", icon: "\u{F030C}",
    summary: "Keys that reach the vault from any window" },
  { id: "sync", label: "Sync", icon: "\u{F04E6}",
    summary: "Background sync, and how bw starts" },
  { id: "sshAgent", label: "SSH Agent", icon: "\u{F030B}",
    summary: "Serve vault SSH keys to ssh, Git and signing" },
  { id: "secretInjection", label: "Secret Injection", icon: "\u{F018D}",
    summary: "Vault values for commands, via qs-bitwarden-run" },
  { id: "passkeys", label: "Passkeys", icon: "\u{F0306}",
    summary: "Sign in to sites with your vault's passkeys" },
  { id: "about", label: "About", icon: "\u{F02FD}",
    summary: "Version, updates, dependencies, plugin data" }
]

// `description` is the one line a row shows; `details`, when there is more to
// know (what it costs, what it needs), is behind the row's info icon.
var SETTINGS_SCHEMA = [
  { key: "autoLockMinutes", group: "locking", type: "int", label: "Auto-lock after", unit: "minutes",
    min: 0, max: 1440, step: 5, zeroLabel: "Never", defaultValue: 15,
    description: "Lock the vault after this long without activity." },
  { key: "clearClipboardSec", group: "locking", type: "int", label: "Clear clipboard after", unit: "seconds",
    min: 0, max: 300, step: 5, zeroLabel: "Never", defaultValue: 30,
    description: "Wipe a copied password or code from the clipboard." },
  { key: "lockOnScreenLock", group: "locking", type: "bool", label: "Lock when the screen locks", defaultValue: true,
    description: "Lock with the screen instead of waiting for auto-lock." },
  { key: "lockOnSuspend", group: "locking", type: "bool", label: "Lock when the machine suspends", defaultValue: true,
    description: "Lock before sleep, so no session key stays in memory." },
  { key: "rememberSession", group: "locking", type: "bool", label: "Remember session in keyring", defaultValue: true,
    description: "Stay unlocked across a shell restart.",
    details: "The session key is kept in the OS keyring's memory-only session collection, so a reboot always comes back locked." },
  { key: "fingerprintUnlock", group: "unlock", type: "bool", label: "Unlock with fingerprint", defaultValue: false,
    requires: "fprintd", action: "fingerprint",
    description: "Unlock with an enrolled fingerprint.",
    details: "Your master password is stored once, encrypted and sealed to this machine; a verified fingerprint opens it. A fingerprint releases no secret, so a program running as you could open it too. Turning this off deletes the stored password, so PIN and security-key unlock need setting up again." },
  { key: "fidoUnlock", group: "unlock", type: "bool", label: "Unlock with FIDO2 key", defaultValue: false,
    action: "fido",
    description: "Unlock with a touch of a FIDO2 security key.",
    details: "Your master password is stored once, encrypted and sealed to this machine; a key touch opens it. Requires 'omarchy setup security fido2'; the same registration also serves the system's own authentication prompts." },
  { key: "pinUnlock", group: "unlock", type: "bool", label: "Unlock with PIN", defaultValue: false,
    action: "pin",
    description: "Unlock with a PIN of 6 digits or more.",
    details: "Your master password is stored once, encrypted and sealed to this machine; the PIN opens it. A program running as you can copy it and try every 6-digit PIN in about 16 hours, so use 8 or more (about 2 months)." },
  { key: "usePinentry", group: "unlock", type: "bool", label: "Type secrets in a separate prompt", defaultValue: true,
    description: "Type your password and PIN in a card outside the panel.",
    details: "The master password and PIN go into the plugin's own unlock prompt, a card over the focused monitor, so they never enter the shell. It is a separate, short-lived process under the vault helper and needs quickshell, node and a Wayland display. While the helper is not running, the panel waits for it instead of offering its own field." },

  { key: "sshAgentEnabled", group: "sshAgent", type: "bool", label: "Act as your SSH agent", defaultValue: false,
    description: "Serve vault SSH keys to ssh, Git and signing while unlocked.",
    details: "Private keys stay in a separate helper process and are never written to disk." },
  { key: "sshAgentUnlockOnDemand", group: "sshAgent", type: "bool", label: "Unlock on demand", defaultValue: false,
    description: "Let an SSH client open the unlock prompt when locked.",
    details: "Off by default because every ssh connection asks for identities, including ones with nothing to do with your vault." },
  { key: "sshAgentApprovalPopup", group: "sshAgent", type: "bool", label: "Use centered approval popup", defaultValue: true,
    description: "Show SSH requests on a centered card, not in the panel." },
  { key: "sshAgentNotifyFallback", group: "sshAgent", type: "bool", label: "Notify when a prompt goes unanswered", defaultValue: true,
    description: "Repeat an unanswered signing request as a notification.",
    details: "Sent when a request is still waiting a few seconds after its card appeared, with a Deny button. Approving is done on the card; dismissing or ignoring the notification leaves the request waiting there. Needs notify-send." },
  { key: "sshAgentTerminalApproval", group: "sshAgent", type: "bool", label: "Allow approving from a terminal", defaultValue: false,
    description: "Let the sshReply command approve a signing request.",
    details: "Run as 'sshReply <id> allow' (omarchy-shell IPC). Off by default: any program running as you could then approve its own request. Listing requests and denying them is always allowed." },
  { key: "sshAgentApprovalWindowSec", group: "sshAgent", type: "int", label: "Approve for this long", unit: "seconds",
    min: 0, max: SSH_AGENT_APPROVAL_WINDOW_MAX_SEC, step: 30, zeroLabel: "Always ask", defaultValue: 120,
    description: "How long one approval covers the same process.",
    details: "Covers further signatures from the same process. Grants live only in the helper's memory and never survive a restart." },

  { key: "secretInjectionEnabled", group: "secretInjection", type: "bool", label: "Answer qs-bitwarden-run in terminals", defaultValue: false,
    description: "Give approved vault values to qs-bitwarden-run commands.",
    details: "'qs-bitwarden-run run', 'read' and 'inject' ask for bw://item/field values while you are signed in; on a locked vault the request waits for you to unlock it. Each request shows a card naming the program, the command and every item and field, and nothing is given until you approve it. A check, not a wall: the values then sit in that command's environment, output or file, where any program running as you can read them. See docs/secret-injection.md." },
  // `shownWith`: drawn only while that setting is on (Service settingsEntries).
  { key: "secretInjectionHeadlessUnlock", group: "secretInjection", type: "bool", shownWith: "secretInjectionEnabled",
    label: "Unlock and approve from a terminal", defaultValue: false,
    description: "Unlock and approve with nobody at the desktop, as over SSH.",
    details: "Lets 'qs-bitwarden-run unlock' and 'qs-bitwarden-run approve' unlock the vault and approve a waiting request from a terminal in this signed-in session. Anyone who has seen your PIN can then unlock and approve. A PIN may come from a pipe; the master password only when typed at a terminal. After a terminal unlock under a locked screen, any program running as you gets any value it asks for, without a card, until the vault locks (never an item that asks for the master password again). Every approval made without a card is reported as a desktop notification (notify-send)." },
  { key: "secretInjectionApprovalWindowSec", group: "secretInjection", type: "int", label: "Approve for this long", unit: "seconds",
    min: 0, max: SECRET_INJECTION_WINDOW_MAX_SEC, step: 30, zeroLabel: "Always ask", defaultValue: 120,
    description: "How long one approval covers the same request again.",
    details: "Covers the same request from the same program and command. Grants live only in the vault helper's memory and end on lock, sync or exit." },

  { key: "passkeysEnabled", group: "passkeys", type: "bool", label: "Act as a security key", defaultValue: false,
    description: "Let browsers sign in with your vault's passkeys.",
    details: "A virtual FIDO2 security key that works without the browser extension; in the browser's dialog, pick the security key. Every sign-in asks on a card first, and the unlocked vault counts as user verification. Sign-in only: new passkeys are not saved. Turning it on installs the passkey broker, a small root service, and turning it off removes it; both ask for your password. See docs/passkeys.md." },

  { key: "autoSyncMinutes", group: "sync", type: "int", label: "Automatically sync every", unit: "minutes",
    min: 0, max: 1440, step: 5, zeroLabel: "Off", defaultValue: 15,
    description: "Sync while unlocked and idle; also the offline retry interval." },
  { key: "suggestOnOpen", group: "panel", type: "bool", label: "Suggest for active window", defaultValue: true,
    description: "Match the focused window or browser tab against your vault." },
  { key: "closeOnCopy", group: "panel", type: "bool", label: "Close panel on copy", defaultValue: true,
    description: "Return focus to your app as soon as Enter copies a credential." },
  { key: "autoCopyTotpSec", group: "panel", type: "int", label: "Auto-copy TOTP after", unit: "seconds",
    min: 0, max: 30, step: 1, zeroLabel: "Off", defaultValue: 3,
    description: "Copy the 2FA code this long after the password." },
  // Asks once more before it goes on (`confirm`, toggleBoolSetting()).
  { key: "autoTypeEnabled", group: "keys", type: "bool", label: "Auto-type logins", defaultValue: false,
    confirm: "Auto-type types your password into whatever window has focus, and any program running as you can trigger it while an entry is armed. Press again to turn it on.",
    description: "Type an armed login into the focused window with a key.",
    details: "Off by default: whatever window has focus when it types gets your password, and while an entry is armed any program running as you can make it type. Ctrl+C in the panel copies the highlighted login's password and arms it for 30 seconds; the autoType command, bound to a key, then types its username, Tab and password, once. Needs wtype." },
  { key: "showWebsiteIcons", group: "panel", type: "bool", label: "Show website icons", defaultValue: false,
    description: "Show website icons and card brand marks, as Bitwarden does.",
    details: "Sends each login's first website host name to the icon service when its icon is shown or this is turned on: icons.bitwarden.net or icons.bitwarden.eu for your region, or your own server when self-hosted. The service so learns which sites you have saved, and a site whose icon is missing or unreadable is named in the system journal by Qt. Bitwarden's service looks icons up at Google by default, so the host name can reach Google as well; a self-hosted server has this off by default. Never sent: .onion, .i2p and non-ASCII names, IP addresses, single-label names and .local, .lan, .internal, .home.arpa, .localhost or .test. Android and Apple app marks are built in and show either way." },
  { key: "sideBySide", group: "panel", type: "bool", label: "Show details beside the list", defaultValue: true,
    description: "Open items in a pane beside the list; off replaces the list." },
  { key: "colorizeIcon", group: "panel", type: "bool", label: "Colorize menu-bar icon", defaultValue: false,
    description: "Use the active Omarchy theme accent for the primary menu-bar icon." },
  { key: "checkForUpdates", group: "about", type: "bool", label: "Check for updates", defaultValue: true,
    description: "Ask GitHub once a day for a newer release.",
    details: "A newer release is announced in Settings. GitHub sees your IP address and that you asked. Off makes no request at all." },
  { key: "bwCompileCache", group: "sync", type: "bool", label: "Start bw faster (compile cache)", defaultValue: false,
    description: "Keep bw's compiled code on disk so it starts faster.",
    details: "Off by default. Node keeps the compiled form of bw's code in ~/.cache/qs-bitwarden-cli/node-compile-cache (under XDG_CACHE_HOME if that is set), so most bw starts take about a sixth less time. It holds compiled code, nothing of your vault. A program running as you that can write there can run code inside bw, as it already can by editing the plugin's own files; the directory is used only after a check that it is yours alone, and never by a bw that is given your master password (unlock and login). Turning this off leaves the directory: docs/uninstall.md says where it is." }
]

// Whether a category is offered: SSH agent only once the CLI is known to
// decrypt SSH keys, the gate the SSH type filter uses.
function settingsGroupShown(id, deps, checked) {
  return id !== "sshAgent" || sshUiAvailable(deps, checked)
}

// The settings screen's top level: the categories it offers, in order.
function settingsCategories(deps, checked) {
  return SETTINGS_GROUPS.filter(function(group) {
    return settingsGroupShown(group.id, deps, checked)
  })
}

function settingsGroup(id) {
  return findBy(SETTINGS_GROUPS, "id", id)
}

// The rows of one category page, in schema order: none for the top level ("")
// or a category not offered.
// `on`, when given, holds the current values of the settings rows name as
// `shownWith`: a row whose setting is off there is left out. Without it,
// every row of the page.
function pageSettings(page, deps, checked, on) {
  if (!settingsGroup(page) || !settingsGroupShown(page, deps, checked)) return []
  return SETTINGS_SCHEMA.filter(function(entry) {
    return entry.group === page && (!on || !entry.shownWith || on[entry.shownWith] === true)
  })
}

// The short state shown beside a category on the top level, so the common
// questions (what unlocks it, when it locks, is the agent on) need no page.
// `value(key)` reads a setting as its toggle shows it.
function settingsCategoryStatus(id, value, updateVersion) {
  switch (id) {
    case "unlock": {
      var methods = [["pinUnlock", "PIN"], ["fingerprintUnlock", "fingerprint"],
        ["fidoUnlock", "FIDO2"]]
      var on = methods.filter(function(m) { return value(m[0]) }).map(function(m) { return m[1] })
      if (on.length > 2) return on.length + " methods"
      return on.length ? on.join(", ") : "Password only"
    }
    case "locking": {
      var lock = Number(value("autoLockMinutes"))
      return lock > 0 ? "After " + lock + " min" : "Never auto-locks"
    }
    case "keys":
      return value("autoTypeEnabled") ? "Auto-type on" : ""
    case "sync": {
      var sync = Number(value("autoSyncMinutes"))
      return sync > 0 ? "Every " + sync + " min" : "Off"
    }
    case "sshAgent":
      return value("sshAgentEnabled") ? "On" : "Off"
    case "secretInjection":
      return value("secretInjectionEnabled") ? "On" : "Off"
    case "passkeys":
      return value("passkeysEnabled") ? "On" : "Off"
    case "about":
      return updateVersion ? "Update available" : ""
  }
  return ""
}

function settingSchemaEntry(key) {
  return findBy(SETTINGS_SCHEMA, "key", key)
}

// Integer settings read from shell.json, which nothing validates. Unreadable
// values fall back to the default, never to 0: in QML NaN becomes 0 ("never
// lock"), and an oversized minute count overflows Timer.interval so it never
// fires.
function intSetting(key, raw) {
  // Only a number or a decimal string counts; Number() reads null, "" and
  // false as 0.
  var n = (typeof raw === "number" || (typeof raw === "string" && String(raw).trim() !== ""))
    ? Math.floor(Number(raw))
    : NaN
  var entry = settingSchemaEntry(key)
  if (!entry || entry.type !== "int") return isFinite(n) ? n : 0
  // Below the floor falls back to the default rather than clamping up, since
  // the floor means "off". Above the ceiling clamps down.
  if (!isFinite(n) || n < entry.min) n = Math.floor(Number(entry.defaultValue))
  if (!isFinite(n)) n = entry.min
  return Math.max(entry.min, Math.min(entry.max, n))
}

// Only a JSON boolean counts; "false" is truthy.
function boolSetting(key, raw) {
  if (typeof raw === "boolean") return raw
  var entry = settingSchemaEntry(key)
  if (!entry || entry.type !== "bool") return false
  return entry.defaultValue === true
}

function settingWriteCommand(key, value, type) {
  var raw
  if (type === "bool") raw = value ? "true" : "false"
  // For per-account maps. Settings never hold secrets.
  else if (type === "json") raw = JSON.stringify(value === undefined ? null : value)
  else raw = String(Number(value) || 0)
  var script = "omarchy bar set io.github.elevate08.qs-bitwarden-cli "
    + shellQuote(String(key)) + " " + shellQuote(raw) + " --json | head -c " + MAX_MISC_BYTES
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// -------------------------------------------------------------------------
// Version and update notice
// -------------------------------------------------------------------------
//
// The plugin is a git clone (`omarchy plugin add`), so its own directory says
// where the running copy came from. The release check is one curl a day, and
// only while "Check for updates" is on.
var PLUGIN_ID = "io.github.elevate08.qs-bitwarden-cli"
var UPDATE_CHECK_URL = "https://api.github.com/repos/Elevate08/qs-bitwarden-cli/releases/latest"
var UPDATE_CHECK_INTERVAL_MS = 24 * 60 * 60 * 1000
var UPDATE_CHECK_TIMEOUT_SECS = 10
var UPDATE_CHECK_MAX_BYTES = 256 * 1024
var RELEASE_BRANCHES = ["master"]

// Semantic version -> { major, minor, patch, pre: [identifier...] }, or null.
// A leading "v" and +build metadata are accepted; numbers are capped at 9
// digits so they compare exactly.
function parseSemver(raw) {
  if (typeof raw !== "string" || raw.length > 64) return null
  var m = raw.trim().match(/^v?(\d{1,9})\.(\d{1,9})\.(\d{1,9})(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$/)
  if (!m) return null
  // No leading zeros in the numbers (SemVer 2.0.0), as in the identifiers.
  for (var n = 1; n <= 3; n++) if (m[n].length > 1 && m[n][0] === "0") return null
  var pre = m[4] ? m[4].split(".") : []
  for (var i = 0; i < pre.length; i++) {
    if (/^\d+$/.test(pre[i]) && pre[i].length > 1 && pre[i][0] === "0") return null
    if (/^\d+$/.test(pre[i]) && pre[i].length > 9) return null
  }
  return { major: Number(m[1]), minor: Number(m[2]), patch: Number(m[3]), pre: pre }
}

function semverString(v) {
  if (!v) return ""
  return v.major + "." + v.minor + "." + v.patch + (v.pre.length ? "-" + v.pre.join(".") : "")
}

// -1, 0 or 1; null when either side is malformed. A prerelease sorts before
// its release, and identifiers compare as SemVer 2.0.0 says (numbers below
// words, a longer list above its prefix).
function compareSemver(a, b) {
  var x = parseSemver(a)
  var y = parseSemver(b)
  if (!x || !y) return null
  var nx = [x.major, x.minor, x.patch]
  var ny = [y.major, y.minor, y.patch]
  for (var i = 0; i < 3; i++) {
    if (nx[i] !== ny[i]) return nx[i] < ny[i] ? -1 : 1
  }
  if (!x.pre.length && !y.pre.length) return 0
  if (!x.pre.length) return 1
  if (!y.pre.length) return -1
  for (var j = 0; j < Math.min(x.pre.length, y.pre.length); j++) {
    var p = x.pre[j]
    var q = y.pre[j]
    var pn = /^\d+$/.test(p)
    var qn = /^\d+$/.test(q)
    if (pn && qn) {
      if (Number(p) !== Number(q)) return Number(p) < Number(q) ? -1 : 1
    } else if (pn !== qn) {
      return pn ? -1 : 1
    } else if (p !== q) {
      return p < q ? -1 : 1
    }
  }
  if (x.pre.length === y.pre.length) return 0
  return x.pre.length < y.pre.length ? -1 : 1
}

// Argv (the plugin directory is a positional parameter, never spliced into the
// script) that prints key=value lines: version, branch, commit, dirty, terminal.
function pluginVersionProbeCommand(dir) {
  var script = "d=$1; [ -d \"$d\" ] || exit 0; export GIT_OPTIONAL_LOCKS=0; "
    + "v=$(sed -n 's/^ *\"version\": *\"\\([^\"]*\\)\".*/\\1/p' \"$d/manifest.json\" 2>/dev/null | head -n 1 | head -c 64); "
    + "echo \"version=$v\"; "
    + "if command -v omarchy-launch-floating-terminal-with-presentation >/dev/null 2>&1; then echo terminal=1; fi; "
    // Only when the plugin directory is itself the repository, not a clone
    // that happens to enclose it (a dotfiles repo over ~/.config).
    + "top=$(git -C \"$d\" rev-parse --show-toplevel 2>/dev/null) || exit 0; "
    + "[ \"$top\" = \"$(cd \"$d\" && pwd -P)\" ] || exit 0; "
    + "echo \"branch=$(git -C \"$d\" symbolic-ref --short -q HEAD || echo HEAD)\"; "
    + "echo \"commit=$(git -C \"$d\" rev-parse --short=7 HEAD 2>/dev/null)\"; "
    + "if [ -n \"$(git -C \"$d\" status --porcelain --untracked-files=no 2>/dev/null | head -c 1)\" ]; then echo dirty=1; else echo dirty=0; fi"
  return ["bash", "-c", cappedScript("{ " + script + "; } | head -c 4096", MAX_STDERR_BYTES), "bash", String(dir)]
}

// Untrusted text in, a small record out. `git` is false when the directory is
// not a clone, `version` is "" when the manifest could not be read.
function parsePluginVersionProbe(raw) {
  var out = { version: "", git: false, branch: "", commit: "", dirty: false, terminal: false }
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].trim()
    var cut = line.indexOf("=")
    if (cut < 0) continue
    var key = line.slice(0, cut)
    var value = line.slice(cut + 1)
    if (key === "version") {
      var v = parseSemver(value)
      out.version = v ? semverString(v) : ""
    } else if (key === "branch" && /^[A-Za-z0-9._\/-]{1,100}$/.test(value)) {
      out.branch = value
      out.git = true
    } else if (key === "commit" && /^[0-9a-f]{7,40}$/.test(value)) {
      out.commit = value
    } else if (key === "dirty") {
      out.dirty = value === "1"
    } else if (key === "terminal") {
      out.terminal = value === "1"
    }
  }
  if (!out.commit) out.git = false
  return out
}

// A release is a clean checkout of the release branch.
function isReleaseBuild(info) {
  return Boolean(info && info.git && !info.dirty && RELEASE_BRANCHES.indexOf(info.branch) >= 0)
}

// "1.13.0 (master @ abc1234)", "dev build (branch feat/x @ abc1234, uncommitted
// changes)", or just the version when git cannot say.
function versionLabel(info) {
  if (!info) return ""
  var version = info.version || "unknown version"
  if (!info.git) return version
  if (isReleaseBuild(info)) return version + " (" + info.branch + " @ " + info.commit + ")"
  var where = info.branch === "HEAD" ? "detached HEAD" : "branch " + info.branch
  return "dev build (" + where + " @ " + info.commit + (info.dirty ? ", uncommitted changes" : "") + ")"
}

function updateCheckCommand() {
  // -q first: ignore ~/.curlrc. HTTPS only, also across redirects.
  return ["curl", "-q", "-sS", "--proto", "=https", "--proto-redir", "=https", "--location", "--max-redirs", "3",
    "--max-time", String(UPDATE_CHECK_TIMEOUT_SECS), "--connect-timeout", String(UPDATE_CHECK_TIMEOUT_SECS),
    "--max-filesize", String(UPDATE_CHECK_MAX_BYTES),
    "-H", "Accept: application/vnd.github+json", "-A", "qs-bitwarden-cli-update-check",
    UPDATE_CHECK_URL]
}

// The release's version ("1.14.0"), from the API's JSON; "" for anything else,
// a draft or a prerelease included.
function parseLatestRelease(raw) {
  var text = String(raw || "")
  if (text.length === 0 || text.length > UPDATE_CHECK_MAX_BYTES) return ""
  var data
  try { data = JSON.parse(text) } catch (e) { return "" }
  if (!data || typeof data !== "object" || data.draft === true || data.prerelease === true) return ""
  var tag = data.tag_name
  if (typeof tag !== "string" || tag.charAt(0) !== "v") return ""
  var v = parseSemver(tag)
  return v && !v.pre.length ? semverString(v) : ""
}

// Due when on and never checked, a day on, or the stored time is in the
// future (a clock that was wrong).
function updateCheckDue(enabled, state, nowMs) {
  if (enabled !== true) return false
  var at = state && typeof state === "object" ? Number(state.checkedAt) : 0
  if (!isFinite(at) || at <= 0) return true
  var now = Number(nowMs)
  if (!isFinite(now)) return false
  return at > now || now - at >= UPDATE_CHECK_INTERVAL_MS
}

// What a finished check stores: the time always (so a failure waits a day too),
// the release only when one was read (else the previous one stays).
function updateCheckRecord(previous, latest, nowMs) {
  var prev = previous && typeof previous === "object" ? parseSemver(String(previous.latest || "")) : null
  return { checkedAt: Number(nowMs) || 0, latest: latest || (prev ? semverString(prev) : "") }
}

// The newer release's version, or "". Never for a dev build, and never when
// the installed version is the same, newer or unreadable.
function updateAvailable(info, state, enabled) {
  if (enabled !== true || !isReleaseBuild(info) || !state || typeof state !== "object") return ""
  var latest = parseSemver(String(state.latest || ""))
  if (!latest || latest.pre.length) return ""
  return compareSemver(info.version, semverString(latest)) === -1 ? semverString(latest) : ""
}

// The last check lives in a small file beside the other plugin state, not in
// shell.json: writing a setting reloads the shell, which would redraw the
// panel under the user once a day.
var UPDATE_CHECK_FILE = "update-check.json"
var MAX_UPDATE_STATE_BYTES = 1024

function updateCheckReadCommand() {
  return privateFileReadCommand(ASSOC_DIR, UPDATE_CHECK_FILE, MAX_UPDATE_STATE_BYTES, "")
}

// The record arrives on stdin (see updateCheckRecord()), never in the script.
function updateCheckWriteCommand() {
  return privateFileWriteCommand(ASSOC_DIR, UPDATE_CHECK_FILE, "update-check", MAX_UPDATE_STATE_BYTES)
}

// Stored text in, { checkedAt, latest } out; null for anything unusable.
function parseUpdateCheckState(raw) {
  var text = String(raw || "")
  if (text === "" || text.length > MAX_UPDATE_STATE_BYTES) return null
  var data
  try { data = JSON.parse(text) } catch (e) { return null }
  if (!data || typeof data !== "object" || Array.isArray(data)) return null
  var at = Number(data.checkedAt)
  if (!isFinite(at) || at <= 0) return null
  var v = parseSemver(typeof data.latest === "string" ? data.latest : "")
  return { checkedAt: at, latest: v && !v.pre.length ? semverString(v) : "" }
}

function pluginUpdateCommandText() {
  return "omarchy plugin update " + PLUGIN_ID
}

// The command, in Omarchy's floating terminal.
function pluginUpdateLaunchCommand() {
  return ["omarchy-launch-floating-terminal-with-presentation", pluginUpdateCommandText()]
}

// -------------------------------------------------------------------------
// Auto-lock
// -------------------------------------------------------------------------
//
// Qt Timers use CLOCK_MONOTONIC, which stops during suspend, so the deadline
// is also tracked on the wall clock and polled. Whichever notices first locks.
var AUTO_LOCK_POLL_MS = 30000

// Poll at most every 30 s (and at least every second), never longer than the
// window itself.
function autoLockPollMs(minutes) {
  var m = Math.floor(Number(minutes))
  if (!isFinite(m) || m <= 0) return AUTO_LOCK_POLL_MS
  return Math.max(1000, Math.min(m * 60 * 1000, AUTO_LOCK_POLL_MS))
}

// Times are Date.now(). Zero minutes (off) or an unarmed timer never expires.
function autoLockExpired(armedAt, minutes, now) {
  var m = Math.floor(Number(minutes))
  if (!isFinite(m) || m <= 0) return false
  var start = Number(armedAt)
  var at = Number(now)
  if (!isFinite(start) || start <= 0 || !isFinite(at)) return false
  return (at - start) >= m * 60 * 1000
}

// -------------------------------------------------------------------------
// Password generator
// -------------------------------------------------------------------------
//
// The browser extension's options; generation is done by `bw`.

var GENERATOR_DEFAULTS = {
  type: "password",       // "password" | "passphrase"
  length: 14,
  uppercase: true,
  lowercase: true,
  numbers: true,
  special: false,
  minNumber: 1,
  minSpecial: 1,
  ambiguous: false,       // true = avoid ambiguous characters
  words: 3,
  separator: "-",
  capitalize: false,
  includeNumber: false
}

var GENERATOR_LIMITS = {
  length: { min: 5, max: 128 },
  words: { min: 3, max: 20 },
  minNumber: { min: 0, max: 9 },
  minSpecial: { min: 0, max: 9 }
}

function generatorDefaults() {
  return shallowCopy(GENERATOR_DEFAULTS)
}

function clampInt(value, limit) {
  var n = Math.floor(Number(value))
  if (isNaN(n)) n = limit.min
  return Math.max(limit.min, Math.min(limit.max, n))
}

// At least one character set must be on, or `bw generate` fails.
function normalizeGeneratorOptions(opts) {
  var o = generatorDefaults()
  for (var k in opts) if (opts[k] !== undefined) o[k] = opts[k]

  o.length = clampInt(o.length, GENERATOR_LIMITS.length)
  o.words = clampInt(o.words, GENERATOR_LIMITS.words)
  o.minNumber = clampInt(o.minNumber, GENERATOR_LIMITS.minNumber)
  o.minSpecial = clampInt(o.minSpecial, GENERATOR_LIMITS.minSpecial)

  if (!o.uppercase && !o.lowercase && !o.numbers && !o.special) o.lowercase = true
  if (!o.numbers) o.minNumber = 0
  if (!o.special) o.minSpecial = 0

  // Asking for more required characters than there is room for cannot be met.
  var required = (o.numbers ? o.minNumber : 0) + (o.special ? o.minSpecial : 0)
  if (required > o.length) o.length = Math.min(GENERATOR_LIMITS.length.max, required)

  if (!o.separator) o.separator = "-"
  return o
}

// The options as saved to shell.json (`generatorOptions`): the option keys
// only, so nothing else (a generated value above all) can ride along.
function generatorOptionsToStore(opts) {
  var o = normalizeGeneratorOptions(opts || {})
  var out = {}
  for (var k in GENERATOR_DEFAULTS) out[k] = o[k]
  return out
}

// Whether a value read back from shell.json, which nothing validates, can
// stand for this option. Anything else keeps the default.
function generatorOptionValid(key, value) {
  var limit = GENERATOR_LIMITS[key]
  if (limit) {
    return typeof value === "number" && Math.floor(value) === value
      && value >= limit.min && value <= limit.max
  }
  if (key === "type") return value === "password" || value === "passphrase"
  // One printable character, as the separator field takes: no C0 or C1
  // control, half a surrogate pair, line or paragraph separator, or bidi
  // control, which draw nothing or reorder the passphrase around them.
  if (key === "separator") {
    return typeof value === "string" && value.length === 1
      && !/[\x00-\x1f\x7f-\x9f\ud800-\udfff\u2028\u2029\u202a-\u202e\u2066-\u2069\u200e\u200f]/.test(value)
  }
  return typeof value === "boolean"
}

// The saved options, or the defaults for anything missing or unreadable.
function restoreGeneratorOptions(raw) {
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return generatorDefaults()
  var o = generatorDefaults()
  // No option name is inherited from Object.prototype, and nothing inherited
  // would pass the check anyway.
  for (var k in GENERATOR_DEFAULTS) {
    if (generatorOptionValid(k, raw[k])) o[k] = raw[k]
  }
  return normalizeGeneratorOptions(o)
}

// -------------------------------------------------------------------------
// Generator over `bw serve`
// -------------------------------------------------------------------------
//
// `bw generate` costs ~2.9 s of CLI startup per call; `bw serve` pays it once
// and answers in ~2 ms. It runs with no session, so it holds a locked vault.
//
// It listens on a Unix socket in the private runtime directory (0700), not on
// a loopback port: a port is open to every local user, who could POST /unlock
// to guess the master password (no second factor, no lockout) and read /status
// (the account email and user id). bw 2026.2.0 refuses to serve logged out on
// an empty data directory ("You are not logged in."), so it runs in the
// account's own data directory and the socket's directory is what keeps other
// users out. `unix://` hostnames are handled by bw's serve command (2026.2.0);
// a bw that cannot bind one exits, and the panel falls back to `bw generate`
// (generatorServeExitAction()).
var GENERATE_SOCKET_NAME = "generator.sock"
// The request line's host; the socket is what is connected to.
var GENERATE_HOST = "localhost"

// The socket's directory and path, in shell variables __gen_dir/__gen_sock.
function generatorSocketPrelude(missingExit) {
  return "test -n \"${XDG_RUNTIME_DIR:-}\" || exit " + missingExit + "; "
    + "__gen_dir=\"$XDG_RUNTIME_DIR/" + RUNTIME_SUBDIR + "\"; "
    + "__gen_sock=\"$__gen_dir/" + GENERATE_SOCKET_NAME + "\"; "
}

// A managed child, so it dies with the shell. The caller clears BW_SESSION
// (generatorServeEnv() in Service.qml). The port probe has already found no
// server on the socket, so a file still there is a dead server's and is
// removed (a stale socket file makes the bind fail). `exec` so stopping the
// Process stops bw itself.
function generateServeCommand() {
  var script = generatorSocketPrelude(1) + privateDirScript("__gen_dir")
    + "rm -f -- \"$__gen_sock\" || exit 1; "
    + "exec bw serve --hostname \"unix://$__gen_sock\""
  return ["bash", "-c", script]
}

// -------------------------------------------------------------------------
// Generator request bounds
// -------------------------------------------------------------------------
//
// Whatever answers on the socket could stall or stream forever. Requests go
// through curl with a timeout and a `head -c` cap, keeping the response out
// of the shell's memory until it is bounded.
var GENERATE_RESPONSE_CAP = 64 * 1024
var GENERATE_REQUEST_TIMEOUT_MS = 2000

// No socket (or no runtime directory yet) is reported as curl's own "could
// not connect" (7), which the probe reads as free. A directory that is not a
// real one is not free: the server will refuse to start there too.
function generateServeRequestCommand(opts) {
  var url = generateServeUrl(opts)
  var timeoutSecs = Math.max(1, Math.round(GENERATE_REQUEST_TIMEOUT_MS / 1000))
  var script = generatorSocketPrelude(7)
    + "if [ -L \"$__gen_dir\" ]; then exit 2; fi; "
    + "[ -d \"$__gen_dir\" ] && [ -S \"$__gen_sock\" ] || exit 7; "
    // -q (first) ignores ~/.curlrc; --noproxy so no proxy variable reroutes it.
    + "curl -q -s -S --noproxy '*' --unix-socket \"$__gen_sock\" --max-time " + timeoutSecs
    + " --connect-timeout " + timeoutSecs
    + " " + shellQuote(url) + " | head -c " + Number(GENERATE_RESPONSE_CAP)
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

// Whether a curl probe of the socket found a server already there. Only a
// refused connection (exit 7, no output) leaves it free for ours: an answer, a
// timeout or a truncated stream all mean something else is serving, and a
// password from a server that is not ours is not one to use.
function generatorProbeIsForeign(exitCode, stdout) {
  return !(Number(exitCode) === 7 && String(stdout || "").trim() === "")
}

// What to do when our `bw serve` exits. An exit we did not ask for means it
// never bound, so the port was squatted and any value already shown may not
// be ours: drop it.
function generatorServeExitAction(state) {
  var st = state || {}
  if (st.stopping) return { giveUp: false, dropValue: false, useCli: false }
  var strandedValue = !!st.wasReady
  return {
    giveUp: true,
    dropValue: strandedValue,
    useCli: (strandedValue || !!st.busy) && !!st.onGeneratorScreen
  }
}

// The options as [name, value] pairs, where `true` is a bare flag. `bw
// generate` takes them as --name flags and `bw serve` as query parameters.
function generatorParams(opts) {
  var o = normalizeGeneratorOptions(opts)
  var p = []
  var flag = function(name, on) { if (on) p.push([name, true]) }
  if (o.type === "passphrase") {
    p.push(["passphrase", true], ["words", o.words], ["separator", o.separator])
    flag("capitalize", o.capitalize)
    flag("includeNumber", o.includeNumber)
  } else {
    flag("uppercase", o.uppercase)
    flag("lowercase", o.lowercase)
    flag("number", o.numbers)
    flag("special", o.special)
    p.push(["length", o.length])
    if (o.numbers) p.push(["minNumber", o.minNumber])
    if (o.special) p.push(["minSpecial", o.minSpecial])
    flag("ambiguous", o.ambiguous)
  }
  return p
}

function generateServeUrl(opts) {
  var q = generatorParams(opts).map(function(p) {
    return p[0] + "=" + (p[1] === true ? "true" : encodeURIComponent(String(p[1])))
  })
  return "http://" + GENERATE_HOST + "/generate?" + q.join("&")
}

// { success: true, data: { data: "<password>" } } on the way out.
function parseServeGenerated(raw) {
  var parsed = parseJsonObject(raw)
  if (!parsed || parsed.success !== true || !parsed.data) return ""
  return String(parsed.data.data || "")
}

function generateCommand(opts) {
  var args = ["generate"]
  generatorParams(opts).forEach(function(p) {
    args.push("--" + p[0])
    if (p[1] !== true) args.push(String(p[1]))
  })
  return buildCappedCommand(args, MAX_TOKEN_BYTES)
}

function generatorEntropyBits(options) {
  if (options.type === "passphrase") {
    // EFF-style wordlist, ~12.9 bits per word.
    return options.words * 12.9 + (options.includeNumber ? 3.3 : 0)
  }

  var pool = 0
  if (options.uppercase) pool += 26
  if (options.lowercase) pool += 26
  if (options.numbers) pool += 10
  if (options.special) pool += 26
  if (options.ambiguous) pool -= 6
  return options.length * (Math.log(Math.max(pool, 2)) / Math.log(2))
}

function generatorStrengthLabel(bits) {
  if (bits >= 120) return "Excellent"
  if (bits >= 90) return "Strong"
  if (bits >= 60) return "Good"
  if (bits >= 40) return "Fair"
  return "Weak"
}

// Strength of the search space the options imply, for the meter.
function generatorStrength(opts) {
  var bits = generatorEntropyBits(normalizeGeneratorOptions(opts))
  return {
    bits: Math.round(bits),
    label: generatorStrengthLabel(bits),
    fraction: Math.max(0, Math.min(1, bits / 128))
  }
}

// -------------------------------------------------------------------------
// Bitwarden Send
// -------------------------------------------------------------------------
//
// Field names from a real `bw send --fullObject`; type 0 is text, 1 file.

var SEND_TYPE_TEXT = 0
var SEND_TYPE_FILE = 1

function listSendsCommand() {
  return buildCappedCommand(["send", "list"], MAX_SENDS_BYTES)
}

function deleteSendCommand(sendId) {
  return buildCappedCommand(["send", "delete", "--", String(sendId)], MAX_MISC_BYTES)
}

// The payload (which may hold the Send password) travels in the environment.
var SEND_ENV = "QSBW_SEND"

function sendEnvVar() {
  return SEND_ENV
}

function createSendCommand() {
  var script = "printf '%s' \"$" + SEND_ENV + "\" | " + ENCODE_CMD + " | bw send create | head -c " + MAX_MISC_BYTES
  return ["bash", "-c", cappedScript(script, MAX_STDERR_BYTES)]
}

function buildSendPayload(name, text, hidden, deleteInDays, maxAccessCount, password, notes) {
  var days = Math.max(1, Math.min(31, Number(deleteInDays) || 7))
  var deletion = new Date(Date.now() + days * 24 * 60 * 60 * 1000).toISOString()

  var max = Number(maxAccessCount)
  return {
    object: "send",
    name: String(name || "").trim() || "Untitled Send",
    notes: notes && String(notes).trim() ? String(notes).trim() : null,
    type: SEND_TYPE_TEXT,
    text: { text: String(text || ""), hidden: Boolean(hidden) },
    file: null,
    maxAccessCount: (max > 0) ? max : null,
    deletionDate: deletion,
    expirationDate: null,
    password: password && String(password).length ? String(password) : null,
    emails: null,
    disabled: false,
    hideEmail: false
  }
}

// "Share via Send": a text Send made from a vault item.
//
// One table drives the confirmation's wording, the secrets read and the draft,
// so the question cannot under-describe what is pulled. `keys` are the secret
// field names (detailSecretValue()) the draft needs; everything else in it is
// public. TOTP keys, custom fields, a login's notes, an identity's government
// numbers and an SSH private key are never offered.
function shareSendOptions(item) {
  if (!item || typeof item !== "object" || isPendingItemId(item.id)) return []
  var type = Number(item.typeCode || 1)
  var hasNotes = Boolean(item.hasNotes) || Boolean(item.notes)
  var out = []
  var option = function(id, label, includes, keys) {
    out.push({ id: id, label: label, includes: includes, keys: keys })
  }
  if (type === 1) {
    var hasPassword = item.hasPassword !== undefined ? Boolean(item.hasPassword) : Boolean(item.password)
    var parts = []
    if (item.username) parts.push("username")
    if (hasPassword) parts.push("password")
    if (toList(item.uris).length > 0) parts.push("website")
    if (hasPassword) option("password", "Password only", "the password", ["password"])
    if (parts.length > (hasPassword ? 1 : 0)) {
      option("login", "Login details", parts.join(", "), hasPassword ? ["password"] : [])
    }
  } else if (type === 2) {
    if (hasNotes) option("note", "Confirm Share", "the note text", ["notes"])
  } else if (type === 3 && item.card) {
    var cardKeys = []
    if (item.card.number) cardKeys.push("cardNumber")
    if (item.card.code) cardKeys.push("cardCode")
    option("card", "Confirm Share", "cardholder, brand, number, expiry and security code", cardKeys)
  } else if (type === 4 && item.identity) {
    option("identity", "Confirm Share",
      "name, username, company, email, phone and address (no SSN, passport or license number)", [])
  } else if (type === 5) {
    if (item.publicKey || item.fingerprint) {
      option("sshPublic", "Confirm Share", "the public key and fingerprint only", [])
    }
  }
  return out
}

// { name, text } for the Send form, or null if there is nothing to send or a
// secret the scope needs is missing. Secret values come only from `secrets`
// (by field name): `item` may hold stand-ins for them.
function buildItemSendDraft(item, secrets, scope) {
  var chosen = findBy(shareSendOptions(item), "id", scope)
  if (!chosen) return null
  var held = secrets || {}
  for (var k = 0; k < chosen.keys.length; k++) {
    if (!held[chosen.keys[k]]) return null
  }
  var secret = function(key) { return chosen.keys.indexOf(key) >= 0 ? String(held[key]) : "" }
  var lines = []
  var line = function(label, value) { if (value) lines.push(label + ": " + value) }
  var text = ""
  if (scope === "password") {
    text = secret("password")
  } else if (scope === "note") {
    text = secret("notes")
  } else if (scope === "login") {
    line("Username", item.username)
    line("Password", secret("password"))
    var uris = toList(item.uris)
    for (var u = 0; u < uris.length; u++) line("Website", uris[u])
  } else if (scope === "card") {
    var card = item.card
    line("Cardholder", card.cardholderName)
    line("Brand", card.brand)
    line("Number", secret("cardNumber"))
    line("Expiry", nonEmptyParts([card.expMonth, card.expYear]).join("/"))
    line("Security code", secret("cardCode"))
  } else if (scope === "identity") {
    var id = item.identity
    line("Name", identityFullName(id))
    line("Username", id.username)
    line("Company", id.company)
    line("Email", id.email)
    line("Phone", id.phone)
    line("Address", nonEmptyParts([id.address1, id.address2, id.address3, id.city,
      id.state, id.postalCode, id.country]).join(", "))
  } else if (scope === "sshPublic") {
    line("Public key", item.publicKey)
    line("Fingerprint", item.fingerprint)
  }
  if (!text) text = lines.join("\n")
  if (!text) return null
  return { name: String(item.name || "").trim() || "Shared item", text: text }
}

// A shared secret expires quickly unless the user raises these in the form.
function shareSendDefaults() {
  return { hidden: true, days: 1, maxAccess: 1 }
}

function parseSends(raw) {
  var arr = parseJsonArray(raw)
  var out = []
  for (var i = 0; i < arr.length; i++) {
    var s = arr[i]
    if (!s || typeof s !== "object") continue
    out.push({
      id: String(s.id || ""),
      name: String(s.name || "Untitled Send"),
      type: Number(s.type || 0),
      isFile: Number(s.type) === SEND_TYPE_FILE,
      accessUrl: String(s.accessUrl || ""),
      accessCount: Number(s.accessCount || 0),
      maxAccessCount: (s.maxAccessCount === null || s.maxAccessCount === undefined) ? null : Number(s.maxAccessCount),
      deletionDate: String(s.deletionDate || ""),
      expirationDate: s.expirationDate ? String(s.expirationDate) : "",
      passwordSet: Boolean(s.passwordSet),
      disabled: Boolean(s.disabled),
      notes: s.notes ? String(s.notes) : "",
      textPreview: (s.text && s.text.text) ? String(s.text.text) : "",
      textHidden: Boolean(s.text && s.text.hidden),
      fileName: (s.file && s.file.fileName) ? String(s.file.fileName) : ""
    })
  }

  out.sort(function(a, b) {
    return String(a.deletionDate).localeCompare(String(b.deletionDate))
  })
  return out
}

// "in 3 days" / "in 5 hours" / "expired" -- a Send's whole point is that it
// goes away, so the countdown matters more than the timestamp.
function sendExpiryLabel(send, now) {
  if (!send || !send.deletionDate) return ""
  var target = Date.parse(send.deletionDate)
  if (isNaN(target)) return ""

  var ms = target - (now || Date.now())
  if (ms <= 0) return "expired"

  var mins = Math.floor(ms / 60000)
  if (mins < 60) return "in " + mins + (mins === 1 ? " minute" : " minutes")
  var hours = Math.floor(mins / 60)
  if (hours < 24) return "in " + hours + (hours === 1 ? " hour" : " hours")
  var days = Math.floor(hours / 24)
  return "in " + days + (days === 1 ? " day" : " days")
}

function sendAccessLabel(send) {
  if (!send) return ""
  if (send.maxAccessCount === null) return send.accessCount + " views"
  return send.accessCount + " of " + send.maxAccessCount + " views"
}

// ---------------------------------------------------------------------------
// Rendering vault text safely
// ---------------------------------------------------------------------------

// The text a kit control (Ui.Button, its tooltip) is handed for vault data.
// Omarchy 4.0.4's kit draws those labels with Text.PlainText, so the value is
// passed unchanged: an HTML-escaped <span> would be drawn literally. The
// plugin's own Text elements pin PlainText too; rich-text.test.js checks both.
function plainLabel(value) {
  return (value === undefined || value === null) ? "" : String(value)
}

// Ui.Button sizes to its label without eliding, so vault text is clipped to
// `max` characters (the font is monospace; the "..." counts).
function clipLabel(value, max) {
  var text = (value === undefined || value === null) ? "" : String(value)
  var limit = Math.max(1, Math.floor(Number(max) || 0))
  if (text.length <= limit) return text
  if (limit <= 3) return text.slice(0, limit)
  return text.slice(0, limit - 3) + "..."
}

// -------------------------------------------------------------------------
// Vault host
// -------------------------------------------------------------------------
//
// The bar (and this widget) exists once per monitor; the vault lives in
// Service.qml, loaded once per shell and reached via `bar.shell.serviceFor()`.
// A widget that cannot reach it (no shell facade, standalone tests) hosts a
// private Service. The shared service can appear shortly after the widget is
// created, so "not found" waits up to the timeout before going private.
var VAULT_HOST_TIMEOUT_MS = 3000

function vaultHostTimeoutMs() {
  return VAULT_HOST_TIMEOUT_MS
}

// "shared" | "private" | "wait", given whether the shared service was found
// and how long this view has been asking.
function vaultHostDecision(found, elapsedMs, timeoutMs) {
  if (found) return "shared"
  var limit = Number(timeoutMs)
  if (!(limit >= 0)) limit = VAULT_HOST_TIMEOUT_MS
  return Number(elapsedMs) >= limit ? "private" : "wait"
}

// Gone private, the view keeps asking for the shared service, slowly: a
// serviceFor() call is cheap, and a shell that was merely slow publishes it
// soon after.
var VAULT_HAND_OVER_POLL_MS = 1000

function vaultHandOverPollMs() {
  return VAULT_HAND_OVER_POLL_MS
}

// What a private view does on one such poll, given whether the shared service
// was found and its private vault's state: "none" | "wait" | "lock" | "adopt".
// `busy` (a pinentry up, an authentication running) waits rather than cut a
// prompt or a bw run short; `held` (a session, items, an unlock under way) is
// locked first, so nothing stays unlocked in a vault no view reaches; and
// `locking` (that lock still running) waits for it, since retiring the vault
// would kill the run.
function vaultHandOverStep(found, state) {
  if (!found) return "none"
  var s = state || {}
  if (s.busy === true) return "wait"
  if (s.held === true) return "lock"
  if (s.locking === true) return "wait"
  return "adopt"
}

// Which view acts when the vault needs the screen (raise the popout, show an
// SSH prompt). `views` is `{ opened, screen }` per view in attach order:
// prefer an open popout, then the focused monitor, then the first view.
// -1 only when there is no view.
function presenterIndex(views, focusedScreen) {
  var list = Array.isArray(views) ? views : []
  if (list.length === 0) return -1
  for (var i = 0; i < list.length; i++) {
    if (list[i] && list[i].opened === true) return i
  }
  var focused = String(focusedScreen || "")
  if (focused) {
    for (var j = 0; j < list.length; j++) {
      if (list[j] && String(list[j].screen || "") === focused) return j
    }
  }
  return 0
}

// Filter cycling
//
// The option after (delta 1) or before (delta -1) the active one in a filter
// drawer's list (Service.filterOptions(): { id, active }), wrapping at the
// ends. Same walk as cycleCategory() for Tab: an unmatched active option
// counts as the first. Returns the option's id, or "" for an empty list.
function nextFilterOptionId(options, delta) {
  var list = options || []
  if (list.length === 0) return ""
  var current = 0
  for (var i = 0; i < list.length; i++) {
    if (list[i] && list[i].active) { current = i; break }
  }
  var step = delta < 0 ? -1 : 1
  var next = (current + step + list.length) % list.length
  return list[next].id
}

// -------------------------------------------------------------------------
// Watchtower: vault health audit and breach check
// -------------------------------------------------------------------------
//
// With the vault helper up the audit runs there (vault/src/audit.rs) and the
// panel gets ids and findings only. A vault held in the shell (no helper,
// allowVaultWithoutHelper) is audited here by auditItems(), which mirrors the
// helper line for line: ASCII-only lowercasing, code-point lengths, integer
// thresholds and UTC dates, so both give the same report
// (tests/watchtower.test.js runs them side by side).

// vault/src/audit.rs COMMON_PASSWORDS, the same list in the same order.
var COMMON_PASSWORDS = [
  "123456", "123456789", "12345678", "1234567890", "12345", "1234567", "1234", "111111",
  "000000", "123123", "654321", "666666", "121212", "112233", "123321", "7777777", "555555",
  "987654321", "159753", "1q2w3e4r", "1qaz2wsx", "qazwsx", "123qwe", "abc123", "password",
  "qwerty", "qwertyuiop", "asdfgh", "zxcvbnm", "letmein", "welcome", "admin", "login",
  "master", "dragon", "monkey", "shadow", "sunshine", "princess", "football", "baseball",
  "soccer", "hockey", "iloveyou", "superman", "batman", "trustno1", "starwars", "freedom",
  "whatever", "secret", "hunter", "hunter2", "killer", "jordan", "michael", "charlie",
  "jessica", "ashley", "thomas", "daniel", "andrew", "robert", "george", "pepper", "ginger",
  "cheese", "cookie", "flower", "banana", "orange", "purple", "summer", "winter", "spring",
  "autumn", "computer", "internet", "matrix", "access", "changeme", "default", "guest",
  "mustang", "harley", "tigger", "buster", "maggie", "biteme", "yankees", "thunder",
  "taylor", "austin", "dallas", "chelsea", "nicole", "amanda", "joshua", "matthew",
  "jennifer", "michelle", "ranger", "passw0rd", "bitwarden", "love", "pass", "test"
]
var AUDIT_KEYBOARD_ROWS = ["qwertyuiop", "asdfghjkl", "zxcvbnm", "1234567890"]
var AUDIT_EXPIRY_WARNING_DAYS = 60
var AUDIT_POOL_MILLIBITS = { 10: 3322, 26: 4700, 33: 5044, 36: 5170, 43: 5426, 52: 5700, 59: 5883,
  62: 5954, 69: 6109, 85: 6409, 95: 6570 }

function auditLower(c) { return c >= "A" && c <= "Z" ? c.toLowerCase() : c }

function auditUnleet(c) {
  switch (c) {
    case "0": return "o"
    case "1": case "!": return "i"
    case "3": return "e"
    case "4": case "@": return "a"
    case "5": case "$": return "s"
    case "7": return "t"
  }
  return c
}

function auditIsAlnum(c) { return /^[A-Za-z0-9]$/.test(c) }

function auditMarkWord(hay, needle, covered) {
  if (needle.length === 0 || needle.length > hay.length) return false
  var found = false
  for (var start = 0; start + needle.length <= hay.length; start++) {
    var same = true
    for (var k = 0; k < needle.length && same; k++) same = hay[start + k] === needle[k]
    if (!same) continue
    for (k = 0; k < needle.length; k++) covered[start + k] = true
    found = true
  }
  return found
}

// audit.rs mark_runs(): each run of at least `min` whose every step is the same.
function auditMarkRuns(hay, min, covered, step) {
  var found = false
  var start = 0
  while (start < hay.length) {
    var end = start + 1
    var direction = null
    while (end < hay.length) {
      var d = step(hay[end - 1], hay[end])
      if (d === null || (direction !== null && d !== direction)) break
      direction = d
      end++
    }
    if (end - start >= min) {
      for (var k = start; k < end; k++) covered[k] = true
      found = true
      start = end
    } else {
      start++
    }
  }
  return found
}

function auditAlphabetStep(a, b) {
  if (!auditIsAlnum(a) || !auditIsAlnum(b)) return null
  var d = b.charCodeAt(0) - a.charCodeAt(0)
  return d === 1 || d === -1 ? d : null
}

function auditKeyboardStep(a, b) {
  for (var r = 0; r < AUDIT_KEYBOARD_ROWS.length; r++) {
    var i = AUDIT_KEYBOARD_ROWS[r].indexOf(a)
    var j = AUDIT_KEYBOARD_ROWS[r].indexOf(b)
    if (i === -1 || j === -1) continue
    if (j - i === 1 || j - i === -1) return j - i
  }
  return null
}

function auditRepeatStep(a, b) { return a === b ? 0 : null }

function auditMarkYears(hay, covered) {
  var found = false
  for (var start = 0; start + 3 < hay.length; start++) {
    var w = hay.slice(start, start + 4)
    if (w.every(function(c) { return c >= "0" && c <= "9" })
        && ((w[0] === "1" && w[1] === "9") || (w[0] === "2" && w[1] === "0"))) {
      for (var k = 0; k < 4; k++) covered[start + k] = true
      found = true
    }
  }
  return found
}

// audit.rs uri_host(): no scheme, user, port or path; ASCII-lowercased.
function auditUriHost(uri) {
  var rest = String(uri || "").trim()
  var at = rest.indexOf("://")
  if (at !== -1) rest = rest.slice(at + 3)
  var end = rest.search(/[\/?#]/)
  var authority = end === -1 ? rest : rest.slice(0, end)
  var user = authority.lastIndexOf("@")
  if (user !== -1) authority = authority.slice(user + 1)
  var host
  if (authority.charAt(0) === "[") {
    var close = authority.indexOf("]")
    host = close === -1 ? authority : authority.slice(0, close + 1)
  } else {
    host = authority.split(":")[0]
  }
  return host.replace(/[A-Z]/g, function(c) { return c.toLowerCase() })
}

function auditSiteLabel(host) {
  var labels = String(host).split(".").filter(function(l) { return l !== "" })
  if (labels.length === 0) return ""
  return labels.length === 1 ? labels[0] : labels[labels.length - 2]
}

// A website over plain HTTP, other than this machine.
function isInsecureUri(uri) {
  var trimmed = String(uri || "").trim()
  if (trimmed.length < 7 || trimmed.slice(0, 7).toLowerCase() !== "http://") return false
  var host = auditUriHost(trimmed)
  return !(host === "" || host === "localhost" || /\.localhost$/.test(host)
    || host.indexOf("127.") === 0 || host === "[::1]")
}

function auditTier(score) {
  return score <= 1 ? "weak" : score === 2 ? "fair" : score === 3 ? "good" : "strong"
}

// audit.rs strength(): { score 0-4, reasons }.
function passwordStrength(password, username, hosts) {
  var original = Array.from(String(password || ""))
  var low = original.map(auditLower)
  var plain = low.map(auditUnleet)
  var len = original.length
  var lowers = false, uppers = false, digits = false, others = false
  original.forEach(function(c) {
    if (c >= "a" && c <= "z") lowers = true
    else if (c >= "A" && c <= "Z") uppers = true
    else if (c >= "0" && c <= "9") digits = true
    else others = true
  })
  var pool = (lowers ? 26 : 0) + (uppers ? 26 : 0) + (digits ? 10 : 0) + (others ? 33 : 0)
  var classes = [lowers, uppers, digits, others].filter(Boolean).length

  var trimmedLen = 0
  for (var i = low.length - 1; i >= 0; i--) {
    if (/^[a-z]$/.test(low[i])) { trimmedLen = i + 1; break }
  }
  var lowText = low.join(""), plainText = plain.join(""), trimmedText = plain.slice(0, trimmedLen).join("")
  var common = COMMON_PASSWORDS.some(function(w) {
    return w === lowText || w === plainText || (trimmedLen > 0 && w === trimmedText)
  })

  var covered = original.map(function() { return false })
  var words = false
  COMMON_PASSWORDS.forEach(function(w) {
    if (w.length >= 4 && /^[a-z]+$/i.test(w) && auditMarkWord(plain, Array.from(w), covered)) words = true
  })

  var name = Array.from(String(username || "")).map(auditLower)
  var localLen = name.indexOf("@") === -1 ? name.length : name.indexOf("@")
  var named = false
  ;[name, name.slice(0, localLen)].forEach(function(token) {
    if (token.length < 3) return
    if (auditMarkWord(low, token, covered)) named = true
    if (auditMarkWord(plain, token, covered)) named = true
  })

  var sited = false
  ;(hosts || []).forEach(function(host) {
    var label = Array.from(auditSiteLabel(host))
    if (label.length < 3) return
    if (auditMarkWord(low, label, covered)) sited = true
    if (auditMarkWord(plain, label, covered)) sited = true
  })

  var patterned = auditMarkRuns(low, 4, covered, auditAlphabetStep)
  patterned = auditMarkRuns(low, 4, covered, auditKeyboardStep) || patterned
  patterned = auditMarkRuns(low, 3, covered, auditRepeatStep) || patterned
  patterned = auditMarkYears(low, covered) || patterned

  var effective = 0
  for (i = 0; i < len; i++) {
    if (!covered[i] || i === 0 || !covered[i - 1]) effective++
  }
  var bits = effective * (AUDIT_POOL_MILLIBITS[pool] || 0)
  var score = bits < 28000 ? 0 : bits < 36000 ? 1 : bits < 50000 ? 2 : bits < 64000 ? 3 : 4

  var reasons = []
  if (len < 8) { reasons.push("Too short"); score = Math.min(score, 1) }
  if (common) { reasons.push("Common password"); score = 0 }
  else if (words) reasons.push("Common word")
  if (named) { reasons.push("Contains username"); score = Math.min(score, 2) }
  if (sited) { reasons.push("Contains site name"); score = Math.min(score, 2) }
  if (patterned) reasons.push("Common pattern")
  if (classes === 1) {
    reasons.push("Single character class")
    if (len < 16) score = Math.min(score, 2)
  }
  return { score: score, tier: auditTier(score), reasons: reasons }
}

function auditDaysFromCivil(year, month, day) {
  var y = month <= 2 ? year - 1 : year
  var era = Math.floor(y / 400)
  var yoe = y - era * 400
  var doy = Math.floor((153 * (month > 2 ? month - 3 : month + 9) + 2) / 5) + day - 1
  var doe = yoe * 365 + Math.floor(yoe / 4) - Math.floor(yoe / 100) + doy
  return era * 146097 + doe - 719468
}

function auditDaysInMonth(year, month) {
  if (month === 2) return (year % 4 === 0 && (year % 100 !== 0 || year % 400 === 0)) ? 29 : 28
  return [4, 6, 9, 11].indexOf(month) !== -1 ? 30 : 31
}

// Today in UTC, as the helper reads it: { year, month, day }.
function auditToday(nowMs) {
  var d = new Date(nowMs)
  return { year: d.getUTCFullYear(), month: d.getUTCMonth() + 1, day: d.getUTCDate() }
}

function auditNumber(value) {
  if (typeof value === "number") return Number.isInteger(value) ? value : null
  if (typeof value !== "string") return null
  var s = value.trim()
  return s !== "" && s.length <= 4 && /^[0-9]+$/.test(s) ? Number(s) : null
}

function auditCardExpiry(card, today) {
  if (!card || typeof card !== "object") return null
  var month = auditNumber(card.expMonth)
  var year = auditNumber(card.expYear)
  if (month === null || year === null || month < 1 || month > 12) return null
  if (year < 100) year += 2000
  var left = auditDaysFromCivil(year, month, auditDaysInMonth(year, month))
    - auditDaysFromCivil(today.year, today.month, today.day)
  var state = left < 0 ? "expired" : left <= AUDIT_EXPIRY_WARNING_DAYS ? "expiring" : ""
  if (!state) return null
  return { state: state, expiry: (month < 10 ? "0" : "") + month + "/" + year }
}

function auditText(item, path) {
  var node = item
  for (var i = 0; i < path.length; i++) {
    if (!node || typeof node !== "object") return ""
    node = node[path[i]]
  }
  return typeof node === "string" ? node : ""
}

function auditKind(item) {
  return typeof item.type === "number" && Number.isInteger(item.type) && item.type >= 0 ? item.type : 0
}

function auditUris(item) {
  var list = item.login && Array.isArray(item.login.uris) ? item.login.uris : []
  return list.filter(function(e) { return e && typeof e.uri === "string" }).map(function(e) { return e.uri })
}

function auditLogins(items) {
  var out = []
  items.forEach(function(item, at) {
    if (!item || typeof item !== "object" || auditKind(item) !== 1) return
    var password = auditText(item, ["login", "password"])
    if (password !== "") out.push({ at: at, password: password })
  })
  return out
}

// audit.rs audit(): the same report from whole items (rawObject) held here.
function auditItems(items, today) {
  var list = Array.isArray(items) ? items : []
  var logins = auditLogins(list)
  var byPassword = {}
  var groups = []
  logins.forEach(function(login) {
    var key = "\u0000" + login.password
    if (!byPassword[key]) { byPassword[key] = []; groups.push(byPassword[key]) }
    byPassword[key].push(login.at)
  })
  byPassword = null
  var reuse = {}
  groups.filter(function(g) { return g.length > 1 })
    .sort(function(a, b) { return a[0] - b[0] })
    .forEach(function(members, n) {
      members.forEach(function(at) { reuse[at] = { group: n + 1, count: members.length } })
    })

  var counts = { expired: 0, expiring: 0, insecure: 0, no2fa: 0, reused: 0, weak: 0 }
  var found = []
  list.forEach(function(item, at) {
    if (!item || typeof item !== "object" || typeof item.id !== "string") return
    var issues = []
    var entry = {}
    var kind = auditKind(item)
    if (kind === 1) {
      var password = auditText(item, ["login", "password"])
      var links = auditUris(item)
      if (password !== "") {
        var rated = passwordStrength(password, auditText(item, ["login", "username"]), links.map(auditUriHost))
        if (reuse[at]) {
          issues.push("reused")
          entry.reuseGroup = reuse[at].group
          entry.reuseCount = reuse[at].count
        }
        if (rated.score <= 1) issues.push("weak")
        entry.strength = rated
        if (auditText(item, ["login", "totp"]) === "") issues.push("no2fa")
      }
      var insecure = links.filter(isInsecureUri).length
      if (insecure > 0) {
        issues.push("insecure")
        entry.insecureUris = insecure
      }
    } else if (kind === 3) {
      var expiry = auditCardExpiry(item.card, today)
      if (expiry) {
        issues.push(expiry.state)
        entry.expiry = expiry.expiry
      }
    }
    if (issues.length === 0) return
    issues.forEach(function(issue) { counts[issue] += 1 })
    entry.id = item.id
    entry.issues = issues
    found.push(entry)
  })
  return { scanned: list.length, counts: counts, items: found }
}

// A report as either side gave it, or null if it is not one: the panel keeps
// only what it draws.
function parseAuditReport(value) {
  if (!value || typeof value !== "object" || !Array.isArray(value.items)) return null
  var items = []
  value.items.forEach(function(entry) {
    if (!entry || typeof entry.id !== "string" || !Array.isArray(entry.issues)) return
    var strength = entry.strength && typeof entry.strength === "object" ? entry.strength : null
    items.push({
      id: entry.id,
      issues: entry.issues.filter(function(i) { return typeof i === "string" }),
      reuseGroup: Number(entry.reuseGroup) || 0,
      reuseCount: Number(entry.reuseCount) || 0,
      tier: strength ? String(strength.tier || "") : "",
      reasons: strength && Array.isArray(strength.reasons) ? strength.reasons.map(String) : [],
      insecureUris: Number(entry.insecureUris) || 0,
      expiry: typeof entry.expiry === "string" ? entry.expiry : ""
    })
  })
  return { scanned: Number(value.scanned) || 0, items: items }
}

// --- the breach check -------------------------------------------------------
//
// Have I Been Pwned's range API, by k-anonymity: only the first five hex
// digits of a password's SHA-1 are sent, with padding asked for so the
// answer's size says nothing either, and the full hash is compared locally
// (in the helper when it is up). Run only when the user asks.

var BREACH_RANGE_URL = "https://api.pwnedpasswords.com/range/"
var BREACH_PREFIXES_ENV = "QSBW_HIBP_PREFIXES"
// Prefixes per fetch (one curl, one connection), and per breachMatch: each
// padded answer is ~40 KiB, capped at BREACH_RANGE_MAX_BYTES, so a batch's
// breachMatch line stays well inside the helper's 4 MiB.
var BREACH_FETCH = 64
var BREACH_BATCH = 16
var BREACH_RANGE_MAX_BYTES = 131072
var BREACH_TIMEOUT_SECS = 15
// Lookups in flight at once within a fetch.
var BREACH_PARALLEL = 16
// How long every lookup may find the service unreachable before the check
// stops as incomplete: two fetches on a dead link (2 x 15 s).
var BREACH_GIVE_UP_MS = 25000

function breachFetchSize() { return BREACH_FETCH }
function breachBatchSize() { return BREACH_BATCH }
function breachGiveUpMs() { return BREACH_GIVE_UP_MS }
function breachPrefixesEnvVar() { return BREACH_PREFIXES_ENV }

function isBreachPrefix(text) { return typeof text === "string" && /^[0-9A-F]{5}$/.test(text) }

// One fetch group's lookups. The prefixes come in the environment and reach
// curl on its stdin as config lines, so neither the shell's nor curl's argv
// holds one. Each answer is headed `#PREFIX`; a failed lookup is `!PREFIX`,
// or `?PREFIX` when the service could not be reached (no DNS, no connection,
// a timeout) -- only those count toward giving up.
//
// One curl fetches the group with --parallel, 16 lookups at a time: over
// HTTP/2 on one connection, over HTTP/1.1 on at most 16 reused ones. Each answer goes to
// its own pipe (output /dev/fd/N), read whole by a subshell that prints it
// under a one-byte pipe token, so answers never interleave and nothing touches
// disk. curl's -w line per transfer says which succeeded; 429 and 5xx are
// retried up to three times after Retry-After (capped) or a backoff. A curl
// before 7.84 (no -w %header) fetches one prefix at a time instead.
//
// setsid gives the script its own process group; the watcher holds the only
// read end of a pipe the main shell alone writes, so when that shell ends --
// done, stopped (TERM) or killed with the panel -- the group goes with it,
// as it does within a second of the panel's process dying unannounced.
function breachRangeCommand() {
  var max = BREACH_RANGE_MAX_BYTES
  var opts = "--proto =https --proto-redir =https --max-redirs 0 --noproxy '' "
    + "--connect-timeout " + BREACH_TIMEOUT_SECS + " "
    + "--max-filesize " + max + " -H 'Add-Padding: true' -A qs-bitwarden-cli-breach-check"
  // In parallel the lookups share the link, so each gets the time a whole
  // serial batch had (16 x 15 s); a minute without a byte ends one sooner
  // (on a slow, deeply buffered link a stream can wait 15 s for its first).
  var parallel = "--parallel --parallel-max " + BREACH_PARALLEL + " --max-time " + BREACH_TIMEOUT_SECS * BREACH_PARALLEL
    + " --speed-limit 1 --speed-time 60 " + opts
  opts = "--max-time " + BREACH_TIMEOUT_SECS + " " + opts
  var url = BREACH_RANGE_URL
  var script = [
    "exec {alive}> >(exec >/dev/null 2>&1; while read -r -t 1 _ || [ $? -gt 128 ]; do [ -e /proc/$PPID ] || break; done; kill -KILL -- -$$)",
    "{",
    "set -o pipefail; P=()",
    "for p in $" + BREACH_PREFIXES_ENV + "; do case \"$p\" in [0-9A-F][0-9A-F][0-9A-F][0-9A-F][0-9A-F]) P+=(\"$p\");; esac; done",
    "read -r _ v _ < <(curl -V 2>/dev/null); IFS=. read -r a b _ <<< \"$v\"",
    "if ! (( a > 7 || (a == 7 && b >= 84) )); then",
    "  for p in \"${P[@]}\"; do",
    "    if out=\"$(printf 'url = \"" + url + "%s\"\\n' \"$p\" | curl -q -sS --fail -K - " + opts + " | head -c " + (max + 1) + ")\" && [ \"${#out}\" -le " + max + " ]; "
      + "then printf '#%s\\n%s\\n' \"$p\" \"$out\"; else printf '!%s\\n' \"$p\"; fi",
    "  done; exit 0",
    "fi",
    "exec {tok}<> <(:); printf x >&$tok; exec {done}<> <(:)",
    "declare -A ok net; todo=(\"${P[@]}\"); n=0; try=0",
    "while [ ${#todo[@]} -gt 0 ]; do",
    "  cfg=\"\"; ds=()",
    "  for p in \"${todo[@]}\"; do",
    "    exec {d}> >(for x in \"${ds[@]}\"; do exec {x}>&-; done; b=\"$(head -c " + (max + 1) + ")\"; read -r -n 1 -u $tok _",
    "      if [ \"${#b}\" -gt " + max + " ]; then printf '!%s\\n' \"$p\"; elif [ -n \"$b\" ]; then printf '#%s\\n%s\\n' \"$p\" \"$b\"; fi",
    "      printf x >&$tok; printf x >&$done)",
    "    ds+=(\"$d\"); n=$((n + 1)); cfg+=\"url = \\\"" + url + "$p\\\"\"$'\\n'\"output = \\\"/dev/fd/$d\\\"\"$'\\n'",
    "  done",
    "  exec {w}< <(printf '%s' \"$cfg\" | curl -q -sS --fail -K - " + parallel
      + " -w '%{exitcode} %{http_code} %{url} %header{retry-after}\\n')",
    "  for d in \"${ds[@]}\"; do exec {d}>&-; done",
    "  again=(); wait_s=0",
    "  while read -r -u $w ec hc u ra; do",
    "    p=\"${u##*/}\"",
    "    if [ \"$ec\" = 0 ] && [ \"$hc\" = 200 ]; then ok[$p]=1",
    "    elif [ \"$hc\" = 000 ]; then case \"$ec\" in 6|7|28|35|55|56) net[$p]=1;; esac",
    "    elif [ \"$try\" -lt 3 ] && { [ \"$hc\" = 429 ] || [ \"$hc\" -ge 500 ] 2>/dev/null; }; then again+=(\"$p\")",
    "      [[ \"$ra\" =~ ^[0-9]+$ ]] && [ \"$ra\" -gt \"$wait_s\" ] && wait_s=$ra; fi",
    "  done; exec {w}<&-",
    "  todo=(\"${again[@]}\"); [ ${#todo[@]} -gt 0 ] || break",
    "  try=$((try + 1)); [ \"$wait_s\" -gt 0 ] || wait_s=$((1 << try)); [ \"$wait_s\" -le 30 ] || wait_s=30; sleep \"$wait_s\"",
    "done",
    "[ \"$n\" -gt 0 ] && read -r -N \"$n\" -u $done _",
    "for p in \"${P[@]}\"; do [ -n \"${ok[$p]}\" ] || { [ -n \"${net[$p]}\" ] && printf '?%s\\n' \"$p\" || printf '!%s\\n' \"$p\"; }; done",
    "} {alive}>&- & wait $!"
  ].join("\n")
  return ["setsid", "bash", "-c", script]
}

// { ranges: { PREFIX: body }, failed: [PREFIX], unreachable: [PREFIX] } for
// the prefixes asked. A failure line overrides an answer for the same prefix,
// in either order; `?` failures are also unreachable.
function parseBreachRanges(text, asked) {
  var wanted = {}
  ;(asked || []).forEach(function(p) { if (isBreachPrefix(p)) wanted[p] = true })
  var ranges = {}
  var bad = {}
  var current = ""
  String(text || "").split("\n").forEach(function(line) {
    var head = line.replace(/\r$/, "")
    if (/^[#!?][0-9A-F]{5}$/.test(head)) {
      var p = head.slice(1)
      current = head.charAt(0) === "#" && wanted[p] ? p : ""
      if (current) ranges[current] = ""
      else if (wanted[p]) bad[p] = bad[p] || head.charAt(0)
      return
    }
    if (current) ranges[current] += line + "\n"
  })
  var failed = []
  var unreachable = []
  Object.keys(wanted).forEach(function(p) {
    if (bad[p]) delete ranges[p]
    if (ranges[p] === undefined) failed.push(p)
    if (bad[p] === "?") unreachable.push(p)
  })
  return { ranges: ranges, failed: failed, unreachable: unreachable }
}

// SHA-1 (FIPS 180-4) of a string's UTF-8, as 40 uppercase hex digits: for a
// vault held in the shell, where there is no helper to hash in.
function sha1Hex(text) {
  var bytes = []
  var s = String(text)
  for (var i = 0; i < s.length; i++) {
    var c = s.codePointAt(i)
    if (c > 0xffff) i++
    if (c < 0x80) bytes.push(c)
    else if (c < 0x800) bytes.push(0xc0 | c >> 6, 0x80 | c & 63)
    else if (c < 0x10000) bytes.push(0xe0 | c >> 12, 0x80 | c >> 6 & 63, 0x80 | c & 63)
    else bytes.push(0xf0 | c >> 18, 0x80 | c >> 12 & 63, 0x80 | c >> 6 & 63, 0x80 | c & 63)
  }
  var bitLen = bytes.length * 8
  bytes.push(0x80)
  while (bytes.length % 64 !== 56) bytes.push(0)
  for (i = 7; i >= 0; i--) bytes.push(i >= 4 ? 0 : (bitLen >>> (i * 8)) & 0xff)
  var h = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]
  var w = new Array(80)
  for (var block = 0; block < bytes.length; block += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = (bytes[block + 4 * t] << 24) | (bytes[block + 4 * t + 1] << 16)
        | (bytes[block + 4 * t + 2] << 8) | bytes[block + 4 * t + 3]
    }
    for (t = 16; t < 80; t++) {
      var x = w[t - 3] ^ w[t - 8] ^ w[t - 14] ^ w[t - 16]
      w[t] = (x << 1) | (x >>> 31)
    }
    var a = h[0], b = h[1], c2 = h[2], d = h[3], e = h[4]
    for (t = 0; t < 80; t++) {
      var f = t < 20 ? (b & c2) | (~b & d) : t < 40 ? b ^ c2 ^ d : t < 60 ? (b & c2) | (b & d) | (c2 & d) : b ^ c2 ^ d
      var k = t < 20 ? 0x5a827999 : t < 40 ? 0x6ed9eba1 : t < 60 ? 0x8f1bbcdc : 0xca62c1d6
      var tmp = (((a << 5) | (a >>> 27)) + f + e + k + w[t]) | 0
      e = d; d = c2; c2 = (b << 30) | (b >>> 2); b = a; a = tmp
    }
    h[0] = (h[0] + a) | 0; h[1] = (h[1] + b) | 0; h[2] = (h[2] + c2) | 0
    h[3] = (h[3] + d) | 0; h[4] = (h[4] + e) | 0
  }
  bytes.fill(0)
  return h.map(function(v) { return ("00000000" + (v >>> 0).toString(16)).slice(-8) }).join("").toUpperCase()
}

// audit.rs breach_prefixes(), for a vault held in the shell.
function breachPrefixesOf(items) {
  var seen = {}
  auditLogins(Array.isArray(items) ? items : []).forEach(function(login) {
    seen[sha1Hex(login.password).slice(0, 5)] = true
  })
  return Object.keys(seen).sort()
}

// audit.rs parse_range(): `SUFFIX:COUNT` lines, or null.
function parseBreachRange(body) {
  var entries = []
  var lines = String(body || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i].replace(/\r$/, "")
    if (line === "") continue
    var m = /^([0-9A-Fa-f]{35}):([0-9]{1,19})$/.exec(line)
    if (!m) return null
    entries.push({ suffix: m[1].toUpperCase(), count: Number(m[2]) })
  }
  return entries.length > 0 ? entries : null
}

// audit.rs breach_match(), for a vault held in the shell.
function breachMatchItems(items, ranges) {
  var list = Array.isArray(items) ? items : []
  var parsed = {}
  Object.keys(ranges || {}).sort().forEach(function(prefix) {
    var entries = isBreachPrefix(prefix) ? parseBreachRange(ranges[prefix]) : null
    if (entries) parsed[prefix] = entries
  })
  var breached = []
  auditLogins(list).forEach(function(login) {
    var hash = sha1Hex(login.password)
    var entries = parsed[hash.slice(0, 5)]
    if (!entries) return
    var count = 0
    entries.forEach(function(e) { if (e.count > 0 && e.suffix === hash.slice(5)) count = Math.max(count, e.count) })
    if (count > 0) breached.push({ id: list[login.at].id, count: count })
  })
  return { checked: Object.keys(parsed), breached: breached }
}

// --- the screen -------------------------------------------------------------

// The tabs, in order. "all" is every critical finding; a missing second
// factor is advice, so it has a tab of its own and is not counted there.
var WATCHTOWER_FILTERS = [
  { id: "all", label: "All issues" },
  { id: "breached", label: "Breached" },
  { id: "reused", label: "Reused" },
  { id: "weak", label: "Weak" },
  { id: "cards", label: "Expiring cards" },
  { id: "insecure", label: "Unsecured HTTP" },
  { id: "no2fa", label: "Missing 2FA" }
]
var WATCHTOWER_ORDER = ["breached", "reused", "weak", "expired", "insecure", "expiring", "no2fa"]

function watchtowerFilters() { return WATCHTOWER_FILTERS }

function watchtowerMatches(issues, filter) {
  if (filter === "all") return issues.some(function(i) { return i !== "no2fa" })
  if (filter === "cards") return issues.indexOf("expired") !== -1 || issues.indexOf("expiring") !== -1
  return issues.indexOf(filter) !== -1
}

function formatThousands(n) {
  var digits = String(Math.floor(Number(n) || 0))
  var out = ""
  for (var i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 === 0) out += ","
    out += digits.charAt(i)
  }
  return out
}

function watchtowerBadge(issue, entry, breachCount) {
  switch (issue) {
    case "breached": return "Breached" + (breachCount > 0 ? " (" + formatThousands(breachCount) + " times)" : "")
    case "reused": return "Reused on " + entry.reuseCount + " items"
    case "weak": return "Weak" + (entry.reasons.length ? ": " + entry.reasons.join(", ") : "")
    case "expired": return "Card expired " + entry.expiry
    case "expiring": return "Card expires " + entry.expiry
    case "insecure": return entry.insecureUris > 1 ? entry.insecureUris + " HTTP websites" : "HTTP website"
    case "no2fa": return "No 2FA code"
  }
  return issue
}

// The rows a tab lists: each flagged item still in `items`, most severe
// first, then by name. `breached` is { id: count } from the breach check.
function watchtowerRows(report, items, breached, filter) {
  var byId = {}
  ;(items || []).forEach(function(item) { byId[String(item.id)] = item })
  var hits = breached || {}
  var entries = {}
  ;((report && report.items) || []).forEach(function(entry) { entries[entry.id] = entry })
  Object.keys(hits).forEach(function(id) {
    if (!entries[id]) entries[id] = { id: id, issues: [], reuseGroup: 0, reuseCount: 0, tier: "", reasons: [], insecureUris: 0, expiry: "" }
  })
  var rows = []
  Object.keys(entries).forEach(function(id) {
    var item = byId[id]
    if (!item) return
    var entry = entries[id]
    var issues = (hits[id] ? ["breached"] : []).concat(entry.issues)
    if (!watchtowerMatches(issues, filter || "all")) return
    issues.sort(function(a, b) { return WATCHTOWER_ORDER.indexOf(a) - WATCHTOWER_ORDER.indexOf(b) })
    rows.push({
      id: id,
      item: item,
      name: String(item.name || "Untitled"),
      issues: issues,
      badges: issues.map(function(issue) { return watchtowerBadge(issue, entry, Number(hits[id]) || 0) }),
      tier: entry.tier,
      rank: WATCHTOWER_ORDER.indexOf(issues[0]),
      // A new password fixes these; the generator is offered for them.
      rotatable: Number(item.typeCode) === 1
        && issues.some(function(i) { return i === "breached" || i === "reused" || i === "weak" })
    })
  })
  sortItems(rows, function(a, b) { return a.rank - b.rank || a.name.localeCompare(b.name) })
  return rows
}

// { filterId: count } over the same rows the tabs list, in one pass: no
// rows built or sorted, as this reruns on every change to the items.
function watchtowerCounts(report, items, breached) {
  var present = {}
  ;(items || []).forEach(function(item) { present[String(item.id)] = true })
  var hits = breached || {}
  var issuesById = {}
  ;((report && report.items) || []).forEach(function(entry) { issuesById[entry.id] = entry.issues })
  Object.keys(hits).forEach(function(id) { if (!issuesById[id]) issuesById[id] = [] })
  var counts = {}
  WATCHTOWER_FILTERS.forEach(function(f) { counts[f.id] = 0 })
  Object.keys(issuesById).forEach(function(id) {
    if (!present[id]) return
    var issues = (hits[id] ? ["breached"] : []).concat(issuesById[id])
    WATCHTOWER_FILTERS.forEach(function(f) { if (watchtowerMatches(issues, f.id)) counts[f.id]++ })
  })
  return counts
}

// --- guided rotation ----------------------------------------------------------

var ROTATION_PASSWORD_ENV = "QSBW_ROTATED_PASSWORD"

function rotationPasswordEnvVar() { return ROTATION_PASSWORD_ENV }

// `bw edit item` for a rotation: the item as the vault has it now (`bw get
// item`), its password set from ROTATION_PASSWORD_ENV, which the helper fills
// from the held secret, then the save every edit takes. Neither the item nor
// the new password passes through the panel. `bw edit` moves the old
// password into the history, as for any edit. Anything but a login, or no
// password, fails before the save.
function rotationSaveCommand(itemId) {
  var prelude = ITEM_ENV + "=$(bw get item -- " + shellQuote(itemId) + " | head -c " + (MAX_DETAIL_BYTES + 1)
    + " | jq -c " + shellQuote("if .type == 1 and (env." + ROTATION_PASSWORD_ENV + " | length) > 0"
      + " then .login.password = env." + ROTATION_PASSWORD_ENV + " else error(\"not a login, or no new password\") end")
    + ") || exit 1\n"
    + "if [ \"${#" + ITEM_ENV + "}\" -gt " + MAX_DETAIL_BYTES + " ]; then exit 1; fi\n"
  return savePipelineScript("bw edit item -- " + shellQuote(itemId), prelude)
}

// What "Copy, Save & Open Site" opens: the first website that can be opened, or "".
function rotationSiteUrl(item) {
  var uris = item && Array.isArray(item.uris) ? item.uris : []
  for (var i = 0; i < uris.length; i++) {
    var resolved = normalizeOpenableUrl(uris[i])
    if (resolved.ok) return resolved.url
  }
  return ""
}

// ---- Passkeys (vault/src/fido/server.rs, docs/passkeys.md) ----

function passkeyLine(enabled) {
  return vaultHelperLine("passkeys", { enabled: enabled === true })
}

// `choice` is the account picked on the card, or null for a refusal. "" for
// anything that is not an answer to a card.
function passkeyDecisionLine(id, choice) {
  if (!isRequestId(id)) return ""
  var fields = { id: id }
  if (choice !== null) {
    if (!(choice >= 0 && choice === Math.floor(choice))) return ""
    fields.choice = choice
  }
  return vaultHelperLine("passkeyDecision", fields)
}

// A site's ID as a browser sends it: a host name. null for anything else,
// which is never put on a card or a notification.
function passkeyRpId(value) {
  return typeof value === "string" && /^[A-Za-z0-9.-]{1,253}$/.test(value) ? value : null
}

// The card for a `passkeyRequest` event, or null if it is not one.
function passkeyPromptView(message) {
  var rpId = passkeyRpId(message && message.rpId)
  if (rpId === null || !isRequestId(message.id) || !Array.isArray(message.accounts)
      || message.accounts.length === 0) return null
  return {
    id: message.id,
    rpId: rpId,
    accounts: message.accounts.map(function(account) {
      return { user: String((account && account.user) || "No user name"),
        item: String((account && account.item) || "") }
    })
  }
}

var PASSKEY_BROKER_UNIT = "qs-bitwarden-fido.socket"

// Installs (`on`) or removes the root broker, asking through polkit. Does
// nothing, and asks nothing, when it is already as wanted.
function passkeyBrokerCommand(on, pluginDir) {
  var script = String(pluginDir) + "/passkey-broker/" + (on ? "install.sh" : "uninstall.sh")
  return ["bash", "-c", (on ? "" : "! ") + "systemctl is-active --quiet \"$1\""
    + " || exec pkexec /usr/bin/bash \"$2\"", "bash", PASSKEY_BROKER_UNIT, script]
}

// What the settings page says after that command ended with `code`.
function passkeyBrokerNote(on, code) {
  if (code === 0) return ""
  var left = on ? "The broker was not installed" : "The broker is still installed"
  // 126: the password dialog was dismissed.
  return left + (code === 126 ? ": the password dialog was dismissed." : " (exit " + code + ").")
}
