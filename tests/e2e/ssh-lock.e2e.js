#!/usr/bin/env node
// End to end: a vault the panel locks stops the SSH agent signing. A headless
// shell (shell.js) with the agent on signs in to a fake account holding an SSH
// key, a client signs under a grant, and then the vault closes without the
// panel's lock button:
//
// - the vault helper dies (it held the session key) while a `bw status` is
//   running, whose failure once read as a sign-out, and
// - `bw` reports the vault locked (a `bw lock` in a terminal).
//
// Each time the panel says locked, and the same client, still inside its
// grant, must get no signature. Both once left the agent signing.
//
// A second shell, given a stand-in bar, locks the vault on the screen lock
// the bar reports, falls back to the poll when the bar is stuck at unlocked,
// and keeps a vault started under a locked screen locked.
//
// Needs the vault and agent helpers (shipped in bin/, or built in vault/ and
// agent/), `ssh-keygen`, and what shell.js needs.
//
//   node tests/e2e/ssh-lock.e2e.js

const { createSuite } = require("../harness")
const { createShell, waitFor, helperPid, sleep } = require("./shell")
const fs = require("fs")
const path = require("path")
const { spawnSync } = require("child_process")

const { check, done, failures } = createSuite("e2e-ssh-lock")

if (spawnSync("ssh-keygen", ["-?"]).error) {
  console.error("e2e-ssh-lock: needs ssh-keygen")
  process.exit(1)
}

const shell = createShell("e2e-ssh-lock", check, { env: { QSBW_E2E_SSH_AGENT: "1" } })
const data = path.join(shell.home, ".config", "Bitwarden CLI")
const keyDir = path.join(shell.root, "key")
const socket = path.join(shell.env.XDG_RUNTIME_DIR, "qs-bitwarden-cli", "ssh-agent.sock")
const message = path.join(shell.root, "message")

// A signature by the agent's key, by public key only, in the background so an
// approval can be given meanwhile. Returns a poll for its exit status.
let signs = 0
function sign(seconds = 10) {
  signs += 1
  const rc = path.join(shell.root, `sign-${signs}.rc`)
  spawnSync("bash", ["-c",
    '(timeout "$4" ssh-keygen -q -Y sign -n file -f "$1" "$2" </dev/null >/dev/null 2>"$3.err"; echo $? > "$3") &',
    "_", path.join(keyDir, "id.pub"), message, rc, String(seconds)],
  // No pipes: the background job would hold them, and this would wait for it.
  { env: Object.assign({}, shell.env, { SSH_AUTH_SOCK: socket }), stdio: "ignore" })
  return () => (fs.existsSync(rc) && fs.readFileSync(rc, "utf8").trim() !== "" ? Number(fs.readFileSync(rc, "utf8")) : null)
}

function cleanSigs() {
  for (const f of fs.readdirSync(shell.root)) if (f.endsWith(".sig")) fs.rmSync(path.join(shell.root, f))
}

const signed = (label, rc) => check(label, rc === 0, `exit ${rc}`)

// Signs under a fresh grant, then once more inside it without a prompt.
function signUnderGrant(label) {
  const first = sign()
  shell.expect(`${label}: the signature asks for approval`, s => s.ssh.prompt)
  shell.q("approveSsh", "300")
  signed(`${label}: approved, the agent signs`, waitFor(first, 15000))
  cleanSigs()
  signed(`${label}: inside the grant it signs again without asking`, waitFor(sign(), 15000))
  cleanSigs()
}

// A locked agent holds a request for a key it knows and asks for an unlock;
// one still unlocked would sign at once under the grant.
function refusedAfterLock(label) {
  cleanSigs()
  // Held for an unlock, so this client gives up after a few seconds.
  const poll = sign(3)
  shell.expect(`${label}: the agent asks for an unlock, not an approval`, s => s.ssh.unlock && !s.ssh.prompt)
  const rc = waitFor(poll, 15000)
  check(`${label}: the same client, inside its grant, gets no signature`, rc !== null && rc !== 0, `exit ${rc}`)
  // The client gave up, so the agent withdraws the request.
  shell.expect(`${label}: the unlock request goes with the client`, s => !s.ssh.unlock)
}

try {
  fs.mkdirSync(keyDir, { mode: 0o700 })
  spawnSync("ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-C", "e2e", "-f", path.join(keyDir, "id")])
  fs.writeFileSync(message, "sign me\n")
  const pub = fs.readFileSync(path.join(keyDir, "id.pub"), "utf8").trim()
  const fingerprint = spawnSync("ssh-keygen", ["-l", "-E", "sha256", "-f", path.join(keyDir, "id.pub")], { encoding: "utf8" })
    .stdout.split(" ")[1]
  fs.mkdirSync(data, { recursive: true })
  fs.writeFileSync(path.join(data, "fake-ssh-item"), JSON.stringify({
    object: "item", id: "ssh-1", organizationId: null, folderId: null, type: 5, reprompt: 0,
    name: "Deploy key", notes: null, favorite: false, collectionIds: [],
    revisionDate: "2026-01-01T00:00:00.000Z",
    sshKey: { privateKey: fs.readFileSync(path.join(keyDir, "id"), "utf8"), publicKey: pub, keyFingerprint: fingerprint }
  }))
  // Only the vault holds the key now: given just the public half, ssh-keygen
  // would otherwise sign with the file beside it when the agent cannot.
  fs.rmSync(path.join(keyDir, "id"))

  shell.start()
  shell.q("open")
  shell.q("login", "a@x", "pw-a@x")
  shell.expect("signed in", s => s.status === "unlocked")
  shell.expect("the vault helper is up", s => s.helper === "active")
  shell.expect("the agent serves the vault's key", s => s.ssh.phase === "ready" && s.ssh.keys === 1)
  // No prompt is raised without a reading that the screen is unlocked.
  shell.expect("the screen lock has been read", s => s.ssh.screenChecked)

  // --- the vault helper dies with a `bw status` in flight --------------------
  signUnderGrant("before the helper dies")
  const statusRuns = () => (fs.readFileSync(shell.bwLog, "utf8").match(/\tstatus\b/g) || []).length
  const before = statusRuns()
  fs.writeFileSync(path.join(data, "fake-status-delay"), "5")
  shell.q("refresh")
  check("a status check is running", waitFor(() => (statusRuns() > before ? true : null), 15000) === true, "")
  const helper = helperPid(shell.pid())
  check("the helper runs under the shell", helper > 0, "")
  if (helper) process.kill(helper, "SIGKILL")
  fs.rmSync(path.join(data, "fake-status-delay"))
  shell.expect("losing the helper locks the vault, and says why",
    s => s.status === "locked" && s.screen === "locked" && /vault helper stopped/.test(s.error))
  shell.q("refresh")
  check("a background refresh keeps the reason the vault locked",
    /vault helper stopped/.test(shell.state()?.error), "the helper-loss notice was cleared")
  shell.expect("the list went with it", s => s.items.length === 0)
  refusedAfterLock("after the helper died")
  check("still locked, not signed out by the failed check", shell.state().status === "locked", "")

  // --- unlocked again, then `bw lock` behind the panel's back ----------------
  shell.expect("the helper comes back", s => s.helper === "active")
  shell.q("unlock", "pw-a@x")
  shell.expect("the vault unlocks again, without the old lock reason",
    s => s.status === "unlocked" && !/vault helper stopped/.test(s.error))
  shell.expect("and the agent serves the key again", s => s.ssh.keys === 1)
  signUnderGrant("unlocked again")
  fs.rmSync(path.join(data, "fake-session"))
  // The panel finds out on a status check, as waking from sleep runs one.
  shell.q("refresh")
  shell.expect("the panel finds the vault locked", s => s.status === "locked")
  refusedAfterLock("after bw locked the vault")

  const errors = shell.scriptErrors()
  check("no script errors", errors.length === 0, errors.join("\n"))
} catch (e) {
  check("ran to the end", false, String(e && e.stack))
} finally {
  if (failures.length || process.exitCode || process.env.KEEP_E2E) console.error(shell.logTail())
  shell.cleanup()
}

// --- the screen lock, from the bar ---------------------------------------------
// The bar gives each widget the shell's lock state as `sessionLocked`. The
// stand-in omarchy-shell answers "locked" while a file exists; the real shell
// moves both at once. The bar is trusted (the 3 s poll slows) only once a
// poll answer agrees with it after it changed.
const barShell = createShell("e2e-ssh-lock-bar", check, { env: { QSBW_E2E_BAR: "1", QSBW_E2E_LOCK_ON_SCREEN_LOCK: "1" } })
const screenFile = barShell.bwLog + ".screen-locked"
const setBar = locked => barShell.q("setSessionLocked", String(locked))
// A fresh shell may still be checking the vault: wait for the unlock form.
function unlockVault(label) {
  barShell.q("open")
  barShell.expect(label + " (the unlock form is up)", s => s.status === "locked" && s.screen === "locked" && s.helper === "active")
  barShell.q("unlock", "pw-a@x")
  barShell.expect(label, s => s.status === "unlocked")
  barShell.q("close")
}
function lockedWithin(ms) {
  const t0 = Date.now()
  while (Date.now() - t0 < ms) { if (barShell.state()?.status === "locked") return Date.now() - t0; sleep(50) }
  return -1
}
try {
  barShell.start()
  barShell.q("open")
  barShell.q("login", "a@x", "pw-a@x")
  barShell.expect("with a bar: signed in, the bar read but not yet trusted",
    s => s.status === "unlocked" && s.screenLock.events && !s.screenLock.trusted)
  barShell.q("close")

  // The bar's lock, with the shell's own answer still unlocked: only the bar
  // can have locked it.
  setBar(true)
  check("the bar's lock locks the vault", lockedWithin(2000) >= 0, JSON.stringify(barShell.state()?.screenLock))
  // Its unlock, which the shell's answer confirms: the bar is trusted.
  setBar(false)
  barShell.expect("the bar's unlock, confirmed by the shell's answer, makes the bar trusted",
    s => !s.screenLock.locked && s.screenLock.trusted)
  unlockVault("the vault unlocks again")
  setBar(true)
  fs.writeFileSync(screenFile, "")
  check("trusted, the bar locks the vault at once", lockedWithin(1000) >= 0, JSON.stringify(barShell.state()?.screenLock))
  fs.rmSync(screenFile)
  setBar(false)

  // A bar stuck at unlocked: the 3 s poll, never trusted it, still locks.
  barShell.stop()
  barShell.start()
  unlockVault("after a restart, the vault unlocks")
  barShell.expect("the bar is read but not trusted after a restart", s => s.screenLock.events && !s.screenLock.trusted)
  fs.writeFileSync(screenFile, "")
  const stuck = lockedWithin(4500)
  check("a bar stuck at unlocked: the poll locks the vault within its 3 s", stuck >= 0, String(stuck))
  barShell.expect("and the bar is no longer read", s => !s.screenLock.events && s.screenLock.missed)
  fs.rmSync(screenFile)

  // Started under a locked screen: an unlock at the desktop does not last.
  barShell.stop()
  fs.writeFileSync(screenFile, "")
  barShell.env.QSBW_E2E_BAR_LOCKED = "1"
  barShell.start()
  barShell.q("open")
  barShell.expect("started under a locked screen, the unlock form is up",
    s => s.status === "locked" && s.screen === "locked" && s.helper === "active" && s.screenLock.locked)
  const unlocks = () => (fs.readFileSync(barShell.bwLog, "utf8").match(/\tunlock\b/g) || []).length
  const unlocksBefore = unlocks()
  barShell.q("unlock", "pw-a@x")
  check("the unlock is attempted", waitFor(() => (unlocks() > unlocksBefore ? true : null), 15000) === true, "")
  const relocked = lockedWithin(4500)
  sleep(1000)
  check("and the vault is locked again within the poll's 3 s", relocked >= 0 && barShell.state()?.status === "locked",
    String(relocked))
  // Untrusted, the bar's unlock does not end the lock the shell still reports.
  barShell.q("close")
  setBar(false)
  sleep(500)
  barShell.expect("an untrusted bar's unlock leaves the screen read as locked, and the bar is dropped",
    s => s.screenLock.locked && s.screenLock.missed)
  fs.rmSync(screenFile)

  const errors = barShell.scriptErrors()
  check("no script errors with a bar", errors.length === 0, errors.join("\n"))
} catch (e) {
  check("ran the bar's checks to the end", false, String(e && e.stack))
} finally {
  if (failures.length || process.env.KEEP_E2E) console.error(barShell.logTail())
  barShell.cleanup()
}
done()
