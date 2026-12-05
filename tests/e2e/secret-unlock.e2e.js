#!/usr/bin/env node
// End to end: qs-bitwarden-run on a locked vault waits for an unlock instead
// of failing. A headless shell (shell.js) with secret injection on signs in,
// locks, and then:
//
// - a `read` is held: the panel shows the unlock step for it, the vault is
//   unlocked, the same request (same helper id) becomes the card, and once
//   approved the value is printed;
// - a second `read` on the locked vault is dismissed from the unlock step
//   ("Not now"), and the command is refused;
// - with "Unlock and approve from a terminal" on and a PIN set,
//   `qs-bitwarden-run unlock --stdin` refuses a wrong PIN (counted toward the
//   panel's limit) and, under a locked screen, unlocks with the right one;
//   "Lock when the screen locks" leaves that unlock alone, and a `read` is
//   then approved without a card, with a notification;
// - a `read` by a name two items share shows both on the card, and approve
//   waits until one is picked; the picked one's value is printed;
// - an unlock at the desktop, or from a terminal at an unlocked screen, is
//   locked again by the next screen lock.
//
// Uses the vault helper and qs-bitwarden-run built from the checkout when
// present (cargo build --manifest-path vault/Cargo.toml --locked, and the
// same for secret-run/), else the committed bin/ copies; and what shell.js
// needs.
//
//   node tests/e2e/secret-unlock.e2e.js

const { createSuite, repoRoot } = require("../harness")
const { createShell, sleep, waitFor, pluginWithBuiltHelper } = require("./shell")
const fs = require("fs")
const os = require("os")
const path = require("path")
const { spawnSync } = require("child_process")

const { check, done } = createSuite("e2e-secret-unlock")

// The checkout's build when there is one, else the committed helper (CI
// rebuilds bin/ from the same source).
const built = path.join(repoRoot, "secret-run", "target", "debug", "qs-bitwarden-run")
const cli = fs.existsSync(built) ? built : path.join(repoRoot, "bin", "x86_64-linux", "qs-bitwarden-run")
if (!fs.existsSync(cli)) {
  console.error("e2e-secret-unlock: no qs-bitwarden-run: cargo build --manifest-path secret-run/Cargo.toml --locked")
  process.exit(1)
}

const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-secret-unlock-e2e-"))
const shell = createShell("e2e-secret-unlock", check, {
  plugin: pluginWithBuiltHelper(path.join(scratch, "plugin")),
  env: { QSBW_E2E_SECRET_INJECTION: "1", QSBW_E2E_HEADLESS_UNLOCK: "1", QSBW_E2E_LOCK_ON_SCREEN_LOCK: "1" }
})
const data = path.join(shell.home, ".config", "Bitwarden CLI")
const PASSWORD = "s3cret-value-long"

// A `read` in the background; returns a poll for { code, out, err } once it exits.
let reads = 0
function read(reference) {
  reads += 1
  const base = path.join(shell.root, `read-${reads}`)
  spawnSync("bash", ["-c", '("$1" read "$2" </dev/null >"$3.out" 2>"$3.err"; echo $? >"$3.rc") &', "_", cli, reference, base],
    // No pipes: the background job would hold them, and this would wait for it.
    { env: shell.env, stdio: "ignore" })
  return () => {
    if (!fs.existsSync(base + ".rc") || fs.readFileSync(base + ".rc", "utf8").trim() === "") return null
    return { code: Number(fs.readFileSync(base + ".rc", "utf8")), out: fs.readFileSync(base + ".out", "utf8"),
      err: fs.readFileSync(base + ".err", "utf8") }
  }
}

try {
  fs.mkdirSync(data, { recursive: true })
  fs.writeFileSync(path.join(data, "fake-item-password"), PASSWORD)
  shell.start()
  shell.expect("starts signed out", s => s.status === "unauthenticated")
  shell.q("login", "a@x", "pw-a@x")
  shell.expect("unlocks, with the socket open", s => s.status === "unlocked" && s.items.length === 1 && s.secret.socket)
  shell.q("lock")
  // A request needs a fresh screen-lock reading, or it is refused.
  shell.expect("locks, and the socket stays open while signed in",
    s => s.status === "locked" && s.secret.socket && /^1:120:locked:t/.test(s.secret.sent) && s.ssh.screenChecked)

  const held = read("bw://Login of a@x/password")
  const asked = shell.expect("a read on the locked vault raises the unlock step",
    s => s.secret.unlock !== null && s.secret.prompt === null)
  check("and the command is still waiting", held() === null, JSON.stringify(held()))
  shell.q("unlock", "pw-a@x")
  shell.expect("after the unlock and the list, the same request is the card",
    s => s.status === "unlocked" && s.secret.unlock === null && asked && s.secret.prompt === asked.secret.unlock)
  shell.q("approveSecret")
  const answered = waitFor(held, 20000)
  check("approved, the value is printed", answered && answered.code === 0 && answered.out === PASSWORD,
    JSON.stringify(answered))

  // --- a name two items share: picked on the card ---
  const twin = n => `{"object":"item","id":"twin-${n}","organizationId":null,"folderId":null,"type":1,"name":"Twin","notes":null,"favorite":false,"reprompt":0,"login":{"username":"${n}","password":"twin-pw-${n}","totp":null,"uris":[]},"collectionIds":[],"revisionDate":"2026-01-01T00:00:00.000Z"}`
  fs.writeFileSync(path.join(data, "fake-extra-items"), [twin(1), twin(2)].join(","))
  shell.q("reload")
  shell.expect("two more items, both named Twin", s => s.items.length === 3)
  const twinRead = read("bw://Twin/password")
  shell.expect("the card offers both to pick from",
    s => s.secret.prompt !== null && JSON.stringify(s.secret.candidates) === '[["twin-1","twin-2"]]')
  shell.q("approveSecret")
  sleep(500)
  check("approve waits for a pick", twinRead() === null, JSON.stringify(twinRead()))
  shell.q("pickSecret", "0", "twin-2")
  shell.q("approveSecret")
  const twinAnswered = waitFor(twinRead, 20000)
  check("the picked item's value is printed", twinAnswered && twinAnswered.code === 0 && twinAnswered.out === "twin-pw-2",
    JSON.stringify(twinAnswered))
  fs.rmSync(path.join(data, "fake-extra-items"))
  shell.q("reload")
  shell.expect("back to the one item", s => s.items.length === 1)

  shell.q("lock")
  shell.expect("locks again", s => s.status === "locked" && /^1:120:locked:t/.test(s.secret.sent))
  const dismissed = read("bw://Login of a@x/password")
  shell.expect("another read raises the unlock step again", s => s.secret.unlock !== null)
  shell.q("dismissSecretUnlock")
  const refused = waitFor(dismissed, 20000)
  check("Not now refuses the command", refused && refused.code === 1 && refused.out === "", JSON.stringify(refused))
  shell.expect("and takes the step down", s => s.secret.unlock === null && s.status === "locked")

  // --- a PIN from a pipe, as T3 Code relays it ---
  shell.q("open")
  shell.q("unlock", "pw-a@x")
  shell.expect("unlocks from the panel", s => s.status === "unlocked")
  shell.q("setPin", "111111", "pw-a@x")
  shell.expect("with a PIN in the envelope, a terminal is offered the PIN",
    s => s.pinReady && s.envelope && s.envelope.pin && /:tp$/.test(s.secret.sent))
  // Closed: the terminal's unlock needs no panel.
  shell.q("close")
  shell.q("lock")
  shell.expect("locks", s => s.status === "locked" && s.secret.sent === "1:120:locked:tp")
  const unlockWith = pin => {
    const file = path.join(shell.root, "pin")
    fs.writeFileSync(file, pin + "\n", { mode: 0o600 })
    const fd = fs.openSync(file, "r")
    try {
      return spawnSync(cli, ["unlock", "--stdin"], { env: shell.env, stdio: [fd, "pipe", "pipe"], timeout: 60000,
        encoding: "utf8" })
    } finally {
      fs.closeSync(fd)
      fs.rmSync(file, { force: true })
    }
  }
  const wrong = unlockWith("999999")
  check("a wrong PIN from stdin is refused with the shared count",
    wrong.status === 1 && /incorrect PIN \(1 of 5\)/.test(wrong.stderr), JSON.stringify([wrong.status, wrong.stderr]))
  shell.expect("and counts toward the panel's limit", s => s.status === "locked" && s.legacyPin.attempts === 1)
  // The fake omarchy-shell reports a locked screen while this file exists.
  const screenLocked = shell.bwLog + ".screen-locked"
  fs.writeFileSync(screenLocked, "")
  shell.expect("the screen is read as locked", s => s.secret.screenLocked === true)
  // A read that was already waiting, as the agent's would be: the desktop
  // cannot answer it, so the panel raises no unlock step.
  const waiting = read("bw://Login of a@x/password")
  sleep(1500)
  check("a read under the locked screen waits", waiting() === null, JSON.stringify(waiting()))
  shell.expect("with no unlock step at the desktop", s => s.secret.unlock === null && s.status === "locked")
  // The helper refuses the next terminal attempt for a second after a wrong one,
  // which the sleep above covers.
  const right = unlockWith("111111")
  check("the right PIN from stdin unlocks under a locked screen", right.status === 0,
    JSON.stringify([right.status, right.stderr]))
  const unlockedAt = shell.expect("the vault is unlocked, and the count reset",
    s => s.status === "unlocked" && s.legacyPin.attempts === 0)
  shell.expect("a later reading of the locked screen leaves the terminal's unlock alone",
    s => unlockedAt && s.secret.screenCheckedAt > unlockedAt.secret.screenCheckedAt && s.secret.screenLocked
      && s.status === "unlocked")
  const woken = waitFor(waiting, 20000)
  check("the waiting read then gets its value without a card", woken && woken.code === 0 && woken.out === PASSWORD,
    JSON.stringify(woken))
  const auto = read("bw://Login of a@x/password")
  const given = waitFor(auto, 20000)
  check("and so does a new one", given && given.code === 0 && given.out === PASSWORD,
    JSON.stringify(given))
  check("and said in a notification", /approved because the vault was unlocked from a terminal/
    .test(fs.readFileSync(shell.bwLog + ".other", "utf8")), "")

  // --- a terminal unlock at an unlocked screen, then one at the desktop ---
  fs.rmSync(screenLocked)
  shell.expect("the screen is read as unlocked again", s => s.secret.screenLocked === false)
  shell.q("lock")
  shell.expect("locks", s => s.status === "locked")
  const plain = unlockWith("111111")
  check("the PIN from stdin unlocks at an unlocked screen", plain.status === 0, JSON.stringify([plain.status, plain.stderr]))
  shell.expect("unlocked from the terminal", s => s.status === "unlocked")
  fs.writeFileSync(screenLocked, "")
  shell.expect("the next screen lock locks it: no card was out of reach", s => s.status === "locked")
  fs.rmSync(screenLocked)
  shell.expect("the screen is read as unlocked once more", s => s.secret.screenLocked === false)
  shell.q("open")
  shell.q("unlock", "pw-a@x")
  shell.expect("unlocks at the desktop", s => s.status === "unlocked")
  shell.q("close")
  fs.writeFileSync(screenLocked, "")
  shell.expect("the next screen lock locks it", s => s.status === "locked")
  fs.rmSync(screenLocked)

  check("no script errors", shell.scriptErrors().length === 0, shell.scriptErrors().join("\n"))
} catch (e) {
  check("the run completes", false, (e && e.stack) + "\n" + shell.logTail())
} finally {
  shell.cleanup()
  fs.rmSync(scratch, { recursive: true, force: true })
}

done()
