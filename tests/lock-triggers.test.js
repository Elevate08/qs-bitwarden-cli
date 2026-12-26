#!/usr/bin/env node
// Locking on screen lock and on suspend, and the window in which a terminal
// login's session key is accepted.
//
//   node tests/lock-triggers.test.js

const { createSuite, loadModule, read, functionBody } = require("./harness")
const fs = require("fs")
const path = require("path")
const { execFileSync } = require("child_process")

const Model = loadModule()

const { check, done } = createSuite("lock-triggers")

// -------------------------------------------------------------------------
// Screen lock
// -------------------------------------------------------------------------

// Only "true" is locked. A shell with the lock plugin disabled answers
// "Target not found." and exits non-zero; that is "no answer", and a vault
// that reads it as "locked" would relock itself every few seconds forever.
const LOCK_ANSWERS = [
  ["true", true],
  ["true\n", true],
  ["  true  ", true],
  ["false", false],
  ["", false],
  ["Target not found.", false],
  ["TRUE", false],
  ["truthy", false],
  [null, false],
  [undefined, false],
]

for (const [raw, want] of LOCK_ANSWERS) {
  check(`screenIsLocked(${JSON.stringify(raw)}) is ${want}`,
    Model.screenIsLocked(raw) === want, String(Model.screenIsLocked(raw)))
}

const lockCmd = Model.screenLockStateCommand()
check("screen lock state is asked of the shell's own lock plugin",
  lockCmd.join(" ").includes("omarchy-shell lock isLocked"), lockCmd.join(" "))

check("screen lock state bounds what it will read back",
  /head -c \d+/.test(lockCmd.join(" ")), lockCmd.join(" "))

// The bar's sessionLocked is the shell's own lock state, delivered as it
// changes: its lock locks the vault without a process. Until a poll answer
// has agreed with it after it changed, it may only add a lock, and the 3 s
// poll (about 1,200 processes an hour) runs on; trusted, the poll slows to a
// check. So a bar that never updates, or wrongly says unlocked, is no worse
// than the poll alone.
{
  const service = read("Service.qml")
  const v = { Model, Date, screenLockEvents: true, screenLockBar: { sessionLocked: false }, screenLockPolled: false,
    screenLockAskedAt: 0, screenLockBarChangedAt: 0, screenLockBarKnown: false, screenLockBarLast: false,
    screenLockBarMoved: false, screenLockBarProven: false, screenLockBarDoubts: 0, screenIsLocked: false,
    screenLockStateProc: { running: false }, lockOnScreenLock: true, status: "unlocked", vaultEpoch: 5,
    secretTerminalUnlockEpoch: -1, locks: 0, lockVault() { this.locks += 1 }, closeLargeType() {},
    get screenLockTrusted() { return this.screenLockEvents && this.screenLockBarProven && this.screenLockBarDoubts === 0 } }
  v.root = v
  const names = ["barSaysLocked", "onScreenLockEvent", "takeScreenLockAnswer", "onScreenLockState"]
  Object.assign(v, new Function("scope", "with (scope) {\n" + names.map(n => functionBody(service, n)).join("\n")
    + "\nreturn { " + names.join(", ") + " } }")(v))
  v.onScreenLockEvent()
  v.screenLockBar.sessionLocked = true
  v.onScreenLockEvent()
  const asked = v.screenLockStateProc.running
  v.screenLockBar.sessionLocked = false
  v.onScreenLockEvent()
  const heldLocked = v.screenIsLocked
  const beforeAnswer = v.screenLockBarProven
  v.screenLockAskedAt = Date.now() + 1
  v.onScreenLockState("false")
  check("the bar's lock locks the vault at once; untrusted, its unlock waits for the shell's answer, which proves it",
    v.locks >= 1 && asked && heldLocked && !beforeAnswer && v.screenLockBarProven && !v.screenIsLocked
      && Model.screenLockPollMs() <= 15000 && Model.screenLockPollMs(true) >= 30000,
    JSON.stringify({ locks: v.locks, asked, heldLocked, beforeAnswer, proven: v.screenLockBarProven, locked: v.screenIsLocked }))
}

// -------------------------------------------------------------------------
// Suspend
// -------------------------------------------------------------------------

const sleepScript = Model.sleepMonitorCommand().at(-1)

// Without a delay inhibitor logind announces the sleep and suspends without
// waiting, so the lock would be racing the freeze.
check("suspend is taken from logind, under a delay inhibitor so the lock lands before the freeze",
  sleepScript.includes("--dest org.freedesktop.login1") && sleepScript.includes("--what=sleep") && sleepScript.includes("--mode=delay"),
  sleepScript)

// sed quits on the match, but the monitor would then keep the pipeline open
// until it next wrote -- which is on the far side of the suspend. Killing it
// is what lets the inhibitor be released and the loop come round again.
check("the monitor is killed rather than left to a broken pipe",
  sleepScript.includes("kill \"$g\""), sleepScript)

check("the loop never exits, so a failure cannot become a hot restart",
  sleepScript.includes("while :; do") && /sleep 300/.test(sleepScript) && /sleep 5/.test(sleepScript),
  sleepScript)

check("sed is unbuffered, so the token is not held back past the suspend",
  /sed -une/.test(sleepScript), sleepScript)

// End to end against stub gdbus and systemd-inhibit (nothing here inhibits or
// suspends Linux). The panel acks once `bw lock` has finished; the
// inhibitor is held until that ack, or the cap if none comes, and the loop is
// ready for the next suspend either way. The monitor runs as it does in the
// shell: its own process group, stdin a pipe the owner holds.
const os = require("os")
const { spawn } = require("child_process")
const work = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-lock-"))
const log = path.join(work, "inhibit.log")
// Real gdbus is a single process, so the stub execs its wait rather than
// backgrounding it -- otherwise the stub would leak a child that the real
// thing does not have.
fs.writeFileSync(path.join(work, "gdbus"), `#!/bin/bash
echo "Monitoring signals on object /org/freedesktop/login1 owned by org.freedesktop.login1"
echo "/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (false,)"
echo "/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (true,)"
exec sleep 600
`)
fs.writeFileSync(path.join(work, "systemd-inhibit"), `#!/bin/bash
while [[ "$1" == --* ]]; do shift; done
echo "ACQUIRED $(date +%s%3N)" >> "${log}"
"$@"; rc=$?
echo "RELEASED $(date +%s%3N)" >> "${log}"
exit $rc
`)
for (const f of ["gdbus", "systemd-inhibit"]) fs.chmodSync(path.join(work, f), 0o755)

// Runs the monitor for `ms`, acking each sleep token after `ackAfterMs`
// (never, if null); `acksFor(n)` says how many acks the nth token gets (one by
// default). Returns the tokens and the inhibitor log.
function runMonitor(ms, ackAfterMs, acksFor) {
  fs.writeFileSync(log, "")
  const cmd = Model.sleepMonitorCommand()
  return new Promise(resolve => {
    const child = spawn(cmd[0], cmd.slice(1), {
      env: { ...process.env, PATH: `${work}:${process.env.PATH}` },
      stdio: ["pipe", "pipe", "ignore"]
    })
    let out = ""
    let seen = 0
    child.stdout.on("data", chunk => {
      out += chunk
      const tokens = String(chunk).split("\n").map(t => t.trim())
      for (const t of tokens) {
        if (t !== Model.sleepSignalToken()) continue
        const count = acksFor ? acksFor(seen) : 1
        seen++
        if (ackAfterMs === null) continue
        for (let i = 0; i < count; i++) {
          setTimeout(() => { try { child.stdin.write(Model.sleepAckLine()) } catch (e) {} }, ackAfterMs)
        }
      }
    })
    setTimeout(() => child.stdin.end(), ms)
    child.on("exit", () => {
      const entries = fs.readFileSync(log, "utf8").trim().split("\n").filter(Boolean)
      resolve({ tokens: out.split("\n").map(t => t.trim()).filter(Boolean), entries })
    })
  })
}

const held = entries => {
  const out = []
  let acquired = null
  for (const line of entries) {
    const [what, at] = line.split(" ")
    if (what === "ACQUIRED") acquired = Number(at)
    else if (what === "RELEASED" && acquired !== null) { out.push(Number(at) - acquired); acquired = null }
  }
  return out
}

const suspendChecks = (async () => {
  try {
    // Acked 300 ms after each announcement, as a quick `bw lock` would be.
    const acked = await runMonitor(3500, 300)
    const tokens = acked.tokens
    check("an announcement produces the sleep token",
      tokens[0] === Model.sleepSignalToken(), JSON.stringify(tokens))
    check("resuming produces the wake token",
      tokens[1] === Model.wakeSignalToken(), JSON.stringify(tokens))
    // A `false` announcement is a resume, not a sleep. Two tokens per cycle,
    // so an odd count would mean the resume line matched as well.
    check("only a true announcement counts as a sleep",
      tokens.filter(t => t === Model.sleepSignalToken()).length
        === tokens.filter(t => t === Model.wakeSignalToken()).length
        || tokens[tokens.length - 1] === Model.sleepSignalToken(),
      JSON.stringify(tokens))
    // The bug this shape exists to avoid: the loop coming round only once.
    check("the loop detects more than one suspend per session",
      tokens.filter(t => t === Model.sleepSignalToken()).length >= 2, JSON.stringify(tokens))
    const acquired = acked.entries.filter(l => l.startsWith("ACQUIRED")).length
    const released = acked.entries.filter(l => l.startsWith("RELEASED")).length
    check("an inhibitor is taken for every cycle",
      acquired >= 2 && released >= 1 && acquired - released <= 1, acked.entries.join(" | "))
    // Held until the panel's ack, not a fixed second: `bw lock` is a 1-3 s
    // cold start, and the suspend used to go ahead before it had finished.
    const ackedHolds = held(acked.entries)
    check("the inhibitor is released once the lock is acknowledged",
      ackedHolds.length >= 1 && ackedHolds.every(ms => ms >= 250 && ms < 2500), `${ackedHolds.join(", ")}ms`)

    // No ack at all: the cap releases it, well inside logind's
    // InhibitDelayMaxSec (5 s by default), so a stuck lock cannot hold up the
    // suspend, and the loop still comes round.
    const unacked = await runMonitor(Model.SLEEP_ACK_TIMEOUT_S * 1000 + 1500, null)
    const capHolds = held(unacked.entries)
    check("without an ack the inhibitor is released at the cap",
      capHolds.length >= 1 && capHolds[0] >= Model.SLEEP_ACK_TIMEOUT_S * 1000 - 200
        && capHolds[0] < Model.SLEEP_ACK_TIMEOUT_S * 1000 + 1500,
      `${capHolds.join(", ")}ms`)
    check("the cap stays inside logind's default delay limit",
      Model.SLEEP_ACK_TIMEOUT_S < 5, String(Model.SLEEP_ACK_TIMEOUT_S))

    // An ack left over from an earlier cycle cannot release the next one
    // early: it is drained before the token goes out. The first cycle gets
    // two acks, the second none, so the second must run to the cap.
    const stale = await runMonitor(Model.SLEEP_ACK_TIMEOUT_S * 1000 + 2500, 100, n => n === 0 ? 2 : 0)
    const staleHolds = held(stale.entries)
    check("a spare ack from one cycle does not release the next",
      staleHolds.length >= 2 && staleHolds[0] < 2000
        && staleHolds[1] >= Model.SLEEP_ACK_TIMEOUT_S * 1000 - 200,
      `${staleHolds.join(", ")}ms`)
  } finally {
    fs.rmSync(work, { recursive: true, force: true })
  }
})()

// -------------------------------------------------------------------------
// Session handoff window
// -------------------------------------------------------------------------

const NOW = 1_700_000_000_000
const WINDOW = Model.HANDOFF_WINDOW_MS

check("the window is closed when no terminal login was ever launched",
  Model.handoffWindowOpen(0, NOW) === false, "0")

check("the window is open right after launching one",
  Model.handoffWindowOpen(NOW, NOW) === true, "same instant")

check("the window is still open partway through a slow login",
  Model.handoffWindowOpen(NOW - WINDOW / 2, NOW) === true, "half the window")

check("the window is open at the boundary",
  Model.handoffWindowOpen(NOW - WINDOW, NOW) === true, "exactly the window")

check("the window is closed past the boundary",
  Model.handoffWindowOpen(NOW - WINDOW - 1, NOW) === false, "one ms past")

// A clock stepped backwards is evidence the clock moved, not that the login
// was recent, so it must not reopen the window.
check("a clock stepped backwards closes the window rather than reopening it",
  Model.handoffWindowOpen(NOW + 60_000, NOW) === false, "start in the future")

check("a window long enough for a real 2FA login",
  WINDOW >= 5 * 60 * 1000, `${WINDOW}ms`)

const expecting = Model.sessionHandoffReadCommand(true)[2]
const discarding = Model.sessionHandoffReadCommand(false)[2]

// Both forms, run for real against a planted file.
{
  const runtime = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-handoff-"))
  try {
    const dir = path.join(runtime, "qs-bitwarden-cli")
    fs.mkdirSync(dir)
    const file = path.join(dir, "session-handoff")
    const KEY = "A".repeat(88)

    for (const [label, script, wantOut] of [
      ["expected", expecting, KEY],
      ["unexpected", discarding, ""],
    ]) {
      fs.writeFileSync(file, KEY)
      const out = execFileSync("bash", ["-c", script],
        { encoding: "utf8", env: { ...process.env, XDG_RUNTIME_DIR: runtime } })
      check(`an ${label} handoff returns ${wantOut ? "the key" : "nothing"}`,
        out.trim() === wantOut, JSON.stringify(out))
      check(`an ${label} handoff leaves no file behind`,
        !fs.existsSync(file), "file still present")
    }
  } finally {
    fs.rmSync(runtime, { recursive: true, force: true })
  }
}

// -------------------------------------------------------------------------
// Both settings reach the settings screen
// -------------------------------------------------------------------------

for (const k of ["lockOnScreenLock", "lockOnSuspend"]) {
  const entry = Model.SETTINGS_SCHEMA.find(e => e.key === k)
  check(`${k} is a toggle on the Lock & clipboard page of the settings screen`,
    !!entry && entry.type === "bool" && entry.group === "locking", JSON.stringify(entry))
}

// The manifest is what the shell reads defaults from, so the two have to agree.
const manifest = JSON.parse(read("manifest.json"))
for (const k of ["lockOnScreenLock", "lockOnSuspend"]) {
  check(`${k} has a manifest default`,
    manifest.barWidget.defaults[k] === true, JSON.stringify(manifest.barWidget.defaults[k]))
  check(`${k} has a manifest schema entry`,
    manifest.barWidget.schema.some(e => e.key === k && e.type === "boolean"), k)
}

// -------------------------------------------------------------------------

suspendChecks.then(done, error => { console.error(error); process.exit(1) })
