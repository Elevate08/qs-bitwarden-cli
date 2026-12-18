#!/usr/bin/env node
// What a lock leaves behind: `bw lock` and the keyring clear are checked and
// retried rather than fired and forgotten, a suspend waits for them, turning
// "remember session" off removes the stored session, and an unload with it
// off locks.
//
//   node tests/lock-cleanup.test.js

const { createSuite, functionBody, loadModule, readPluginSource } = require("./harness")
const fs = require("fs")
const os = require("os")
const path = require("path")
const { spawnSync } = require("child_process")

const Model = loadModule()
const src = readPluginSource("Panel.qml")
const body = name => functionBody(src, name)
const { check, done } = createSuite("lock-cleanup")

// --- `bw lock` ---------------------------------------------------------------

check("lock and account switch both go through the checked lock",
  /requestBwLock\(\)/.test(body("lockVault")) && /requestBwLock\(\)/.test(body("leaveActiveAccount"))
    && !/lockProc\.running\s*=\s*true/.test(body("lockVault"))
    && !/lockProc\.running\s*=\s*true/.test(body("leaveActiveAccount")),
  body("lockVault") + "\n" + body("leaveActiveAccount"))
check("each lock keeps the environment it was asked with (the account being left)",
  /env:\s*bwEnv\(\)/.test(body("requestBwLock"))
    && /lockProc\.environment\s*=\s*run\.env/.test(body("runBwLockStep")),
  body("requestBwLock") + "\n" + body("runBwLockStep"))
const lockBlock = src.slice(src.indexOf("id: lockProc"), src.indexOf("id: lockProc") + 400)
check("the lock process has no environment binding a switch could change under a retry",
  !/environment:\s*root\.bwEnv\(\)/.test(lockBlock) && /onBwLockExited\(exitCode/.test(lockBlock), lockBlock)
const exited = body("onBwLockExited")
check("a failed lock is retried once, then checked with bw status",
  /run\.attempts\s*>=\s*2\)\s*run\.checking\s*=\s*true/.test(exited)
    && /Model\.statusCommand\(\)/.test(body("runBwLockStep")), exited)
check("a lock bw status still reports unlocked is reported to the user",
  /st\s*&&\s*st\.unlocked[\s\S]{0,300}errorMessage\s*=/.test(exited), exited)
check("the session held for the retry is dropped once the lock settles",
  /lockRun\s*=\s*null/.test(body("finishBwLock")) && /lockProc\.environment\s*=\s*\{\}/.test(body("finishBwLock"))
    // And what a `bw status` check printed.
    && /lockStdout\.text = ""/.test(body("finishBwLock")),
  body("finishBwLock"))
// Without the helper a run's environment is copied into the inner Process:
// dropped before the caller hears of the exit, whichever way the run ended.
{
  const vp = readPluginSource("VaultProcess.qml")
  check("a settled local run keeps no environment (a password, the session key)",
    (vp.match(/local\.environment = \(\{\}\)\s*(?:\/\/[^\n]*\s*)*[^\n]*proc\.finish\(127/g) || []).length === 1
      && /var err = localErr\.text\s*(?:\/\/[^\n]*\s*)*local\.environment = \(\{\}\)/.test(vp), "")
}

// --- the remembered session's clear ---------------------------------------------

check("the session clear's exit status is read, retried once and reported",
  /onSessionClearExited\(exitCode\)/.test(src.slice(src.indexOf("id: keyringClearProc"), src.indexOf("id: keyringClearProc") + 300))
    && /run\.attempt\s*<\s*2/.test(body("onSessionClearExited"))
    && /errorMessage\s*=/.test(body("onSessionClearExited")),
  body("onSessionClearExited"))

// The clear against a stand-in keyring: exit 0 only once nothing is left.
{
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-clear-"))
  try {
    const bin = path.join(dir, "bin")
    const store = path.join(dir, "store")
    fs.mkdirSync(bin)
    fs.mkdirSync(store)
    // One file per `account` attribute; `clear` can be told to fail, as a
    // locked collection's matches are skipped.
    fs.writeFileSync(path.join(bin, "secret-tool"), `#!/bin/bash
cmd="$1"; shift
account=""; while [ $# -gt 0 ]; do case "$1" in account) account="$2"; shift 2;; *) shift;; esac; done
f="$STORE_DIR/$account"
case "$cmd" in
  clear) [ -n "$KEEP" ] && exit 1; [ -f "$f" ] || exit 1; rm -f "$f" ;;
  search) [ -f "$f" ] && printf 'secret = %s\\n' "$(cat "$f")"; exit 0 ;;
  *) exit 2 ;;
esac
`, { mode: 0o755 })
    const run = (extra) => spawnSync("bash", ["-c", Model.keyringClearCommand("default")[2]],
      { env: Object.assign({ PATH: `${bin}:/usr/bin:/bin`, STORE_DIR: store }, extra || {}), encoding: "utf8" })
    fs.writeFileSync(path.join(store, "session"), "boot token")
    check("a cleared session reports success", run().status === 0, "")
    check("and it is gone", !fs.existsSync(path.join(store, "session")), "")
    check("nothing to clear is success too, not a failure", run().status === 0, "")
    fs.writeFileSync(path.join(store, "session"), "boot token")
    const kept = run({ KEEP: "1" })
    check("an entry still there after the clear is a failure", kept.status !== 0, String(kept.status))
    check("and the check prints nothing (the search output holds the secret)",
      kept.stdout === "" && !String(kept.stderr).includes("token"), JSON.stringify(kept))
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}

// What the list races keep between a request and its answer is per-vault.
check("a lock drops reads still waiting for their process, a list read owed after a save, and a held detail handoff",
  /queuedReads = \(\{\}\)/.test(body("dropVaultState")) && /listRereadOwed = false/.test(body("dropVaultState"))
    && /createdItemHandoff = null/.test(body("dropVaultState")), body("dropVaultState"))
// The arm, and whether its item asked for the master password when armed.
check("a lock drops an auto-type arm and how it was made",
  /dropVaultSecrets\(\)/.test(body("dropVaultState")) && /disarmAutoType\(\)/.test(body("dropVaultSecrets"))
    && /autoTypeItemId = ""\s*autoTypeArmEpoch = -1\s*autoTypeArmReprompt = false/.test(body("disarmAutoType")), body("disarmAutoType"))

// --- a suspend waits for the lock ---------------------------------------------------

const sleepSignal = body("onSleepSignal")
check("a suspend while unlocked locks and holds the suspend until the lock settles",
  /suspendLockPending\s*=\s*true[\s\S]*lockVault\(\)[\s\S]*maybeAckSleep\(\)/.test(sleepSignal), sleepSignal)
check("a suspend with nothing to lock is let go at once",
  /status\s*!==\s*"unlocked"\)\s*\{\s*ackSleep\(\)/.test(sleepSignal), sleepSignal)
check("the ack waits for bw lock and the keyring clear",
  /lockRun\s*!==\s*null\s*\|\|\s*lockQueue\.length\s*>\s*0/.test(body("maybeAckSleep"))
    && /sessionClearRun\s*!==\s*null\s*\|\|\s*sessionClearSlots\.length\s*>\s*0/.test(body("maybeAckSleep")),
  body("maybeAckSleep"))
check("both of them ask for the ack when they finish",
  /maybeAckSleep\(\)/.test(body("finishBwLock")) && /maybeAckSleep\(\)/.test(body("onSessionClearExited")), "")
check("the ack is written to the monitor's stdin",
  /sleepMonitorProc\.write\(Model\.sleepAckLine\(\)\)/.test(body("ackSleep")), body("ackSleep"))

// --- a lock while signed out ----------------------------------------------------------

// lockVault() against a stand-in: what it calls, and what it leaves the
// status and screen as.
function lockFixture(status) {
  const v = { t: s => s, status, currentScreen: status === "unauthenticated" ? "login" : "main", sshAuthSurfaceActive: true,
    fingerprintMessage: "stale", fingerprintError: "stale", flashed: [], calls: [] }
  for (const name of ["closeFilterGroup", "cancelAuthPrewarm", "clearClipboard", "requestBwLock",
    "requestSessionCredentialClear", "dropVaultState", "focusAppropriateField", "armPresenceUnlock"]) {
    v[name] = () => v.calls.push(name)
  }
  v.applySshAgentLifecycle = what => v.calls.push("ssh:" + what)
  v.flashNotification = m => v.flashed.push(m)
  v.root = v
  v.lockVault = new Function("root", "with (root) {\n" + body("lockVault") + "\nreturn lockVault }")(v)
  return v
}
{
  const cleanup = ["closeFilterGroup", "cancelAuthPrewarm", "clearClipboard", "ssh:lock", "requestBwLock",
    "requestSessionCredentialClear", "dropVaultState"]
  const v = lockFixture("unlocked")
  v.lockVault()
  check("an unlocked vault locks: cleanup, then the lock screen",
    v.status === "locked" && v.currentScreen === "locked" && v.flashed.join() === "Vault locked"
      && cleanup.every(c => v.calls.indexOf(c) >= 0) && v.calls.indexOf("focusAppropriateField") >= 0
      && v.fingerprintMessage === "" && v.fingerprintError === "", v.calls.join())
  const w = lockFixture("locked")
  w.lockVault()
  check("a locked one locks again, as before", w.status === "locked" && w.currentScreen === "locked", w.calls.join())
  // The IPC `lock`, or a helper lost, with no account signed in.
  const u = lockFixture("unauthenticated")
  u.lockVault()
  check("signed out, a lock does the cleanup but shows no unlock form for an account that is not there",
    u.status === "unauthenticated" && u.currentScreen === "login" && u.flashed.length === 0
      && cleanup.every(c => u.calls.indexOf(c) >= 0) && u.calls.indexOf("focusAppropriateField") === -1
      && u.calls.indexOf("armPresenceUnlock") === -1, u.calls.join())
}

// --- what a lock drops -----------------------------------------------------------------

check("the envelope queue's collector (a bw session key in the no-helper verify) is scrubbed with the other secret readers",
  /envelopeProc/.test(body("secretProcesses")) && /finishScrubRun\(envelopeProc\)/.test(body("onEnvelopeJobExited")),
  body("secretProcesses"))

check("a lock drops the old master password held for a re-seal",
  /rotationOldPassword = ""/.test(body("dropVaultSecrets")), body("dropVaultSecrets"))
check("and a legacy PIN kept for a migration, a Send draft's name and error, a confirmed re-prompt's item name",
  ["pendingPinForMigration", "sendFormName", "sendError", "repromptItemName"]
    .every(name => new RegExp("\\n\\s*" + name + ' = ""').test(body("dropVaultSecrets"))), body("dropVaultSecrets"))
check("a search answer for a vault since closed is not taken, and what waits for it holds no search text",
  /searchAnswered\(searchAskSeq, vaultEpoch\)/.test(body("askHelperSearch")) && !/function\s*\(/.test(body("askHelperSearch").slice(10))
    && /if \(epoch !== root\.vaultEpoch \|\|/.test(body("searchAnswered")),
  body("askHelperSearch") + "\n" + body("searchAnswered"))
check("and so does closing the panel",
  /rotationOldPassword = ""/.test(body("abandonAuthSecrets")), body("abandonAuthSecrets"))
check("a lock, logout or switch drops a refused save's form",
  /failedSave = null/.test(body("dropVaultState")), body("dropVaultState"))
check("a Send from before a lock still holding its process is waited for, so its exit answers for no Send of the next vault",
  [["submitCreateSend", "createSendProc"], ["deleteSend", "deleteSendProc"]].every(([fn, proc]) =>
    new RegExp("if \\(vaultProcBusy\\(" + proc + "\\)\\) \\{[^}]*return\\s*\\}[\\s\\S]*sendBusy = true").test(body(fn))),
  body("submitCreateSend") + "\n" + body("deleteSend"))
// Suggestions are vault items, and the key they were matched under spells
// out the focused window's title.
{
  // The purge as written, over a stand-in where every name it touches is a
  // plain property and every function it calls does nothing.
  const state = { errorMessage: "", autoSyncError: "x", listReadError: "", vaultEpoch: 1, session: "s",
    items: [{ id: "1" }], filteredItems: [{ id: "1" }], suggestedItems: [{ id: "1", name: "Bank" }],
    detectedContext: { kind: "web", key: "bank.example" }, learnedIds: { 1: true },
    contextMatchKey: "3|{\"class\":\"firefox\",\"title\":\"Bank - Mozilla Firefox\"}",
    // A save and a delete still running, a search answered, a notice and a
    // refusal that name what they were about.
    pendingSave: { name: "Bank", form: { password: "p" } }, pendingDelete: { name: "Bank", previous: { id: "1" } },
    searchAskedQuery: "bank", searchAnsweredQuery: "bank", searchAnsweredIds: { 1: true },
    flashMessage: "Opening https://bank.example", itemChangeError: "Could not save Bank. " }
  state.errorMessage = state.itemChangeError
  const v = new Proxy(state, { has: (t, k) => typeof k === "string" && !["Object", "Model"].includes(k),
    get: (t, k) => k in t ? t[k] : (typeof k === "string" && /^[a-z]/.test(k) ? () => {} : undefined) })
  new Function("scope", "Model", "with (scope) {\n" + body("dropVaultState") + "\ndropVaultState() }")(v, Model)
  check("a lock, logout or switch, run as written, leaves no items, session, suggestions for the focused window, their context, learned marks or match key, "
      + "save or delete in flight, search answer, notice or item's refusal",
    state.pendingSave === null && state.pendingDelete === null && state.searchAskedQuery === "" && state.searchAnsweredQuery === ""
      && state.searchAnsweredIds === null && state.flashMessage === "" && state.errorMessage === "" && state.itemChangeError === ""
      && state.suggestedItems.length === 0 && state.detectedContext === null && JSON.stringify(state.learnedIds) === "{}"
      && state.contextMatchKey === "" && state.items.length === 0 && state.filteredItems.length === 0 && state.session === "",
    JSON.stringify([state.suggestedItems, state.detectedContext, state.learnedIds, state.contextMatchKey]))
}
check("a refused save's form reopens only in an unlocked vault",
  /if \(status !== "unlocked"\) return/.test(body("reopenFailedSave")), body("reopenFailedSave"))

// --- remember session ---------------------------------------------------------------

const rememberChanged = src.slice(src.indexOf("onRememberSessionChanged:"), src.indexOf("onRememberSessionChanged:") + 300)
check("turning remember session off removes the stored session",
  /rememberSession\)\s*return[\s\S]*requestSessionCredentialClear\(\)/.test(rememberChanged), rememberChanged)
check("and a start with it off removes one left from before",
  /if\s*\(!rememberSession\)\s*requestSessionCredentialClear\(\)/.test(body("refreshAccountCredentials")),
  body("refreshAccountCredentials"))
const destruction = src.slice(src.indexOf("Component.onDestruction:"), src.indexOf("Component.onDestruction:") + 300)
check("an unload while unlocked with the session not remembered locks bw",
  /root\.lockSessionOnUnload\(\)/.test(destruction)
    && /if \(!session \|\| rememberSession\) return/.test(body("lockSessionOnUnload"))
    // With the helper holding the key, it starts the lock itself, detached.
    && /vaultHelperLine\("exec", \{ id: 0, argv: Model\.lockCommand\(\),[\s\S]*?detach: true/.test(body("lockSessionOnUnload"))
    // Falling back, the session is added here for that one command.
    && /env\[Model\.sessionEnvVar\(\)\] = String\(session\)\s*Quickshell\.execDetached\(\{ command: Model\.lockCommand\(\), environment: env \}\)/
      .test(body("lockSessionOnUnload")),
  destruction + "\n" + body("lockSessionOnUnload"))

done()
