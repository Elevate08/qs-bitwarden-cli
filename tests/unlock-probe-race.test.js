#!/usr/bin/env node
// #110: a panel-open status probe or remembered-session lookup landing while a
// quick unlock (PIN / fingerprint envelope open) runs must not cancel it
// silently, a dropped open must not wedge the next PIN, and a password that
// never reached `bw` must not read as a wrong one.
//
//   node tests/unlock-probe-race.test.js

const { createSuite, functionBody, loadModule, read } = require("./harness")
const { spawnSync } = require("child_process")

const Model = loadModule()
const service = read("Service.qml")
const { check, eq, done } = createSuite("unlock-probe-race")

function bind(v, names) {
  for (const n of names) {
    const body = functionBody(service, n)
    if (!body) throw new Error("missing function " + n)
    v[n] = new Function("scope", "with(scope){" + body + "\nreturn " + n + "}")(v)
  }
}

function vault(extra) {
  const v = {}
  Object.assign(v, {
    Model, Qt: { callLater: f => f() },
    status: "locked", sshAuthSurfaceActive: true, pinReady: true, isUnlocking: false,
    pinUnlockSubmitted: false, pinBusy: false, pinEntry: "123456", pinUnlockError: "",
    heldPinName: "",
    fingerprintReady: true, fingerprintAuthorized: false, fingerprintMessage: "", fingerprintError: "",
    faceReady: true, faceAuthorized: false, faceMessage: "", faceError: "",
    pamUnlockKind: "fingerprint", fingerprintFromEnvelope: false, fingerprintStored: true,
    legacyFingerprintStored: false, pendingUnlockFrom: "",
    facePam: { active: false, abort() { this.active = false } },
    facePamPreflightProc: { running: false, seq: 0, epoch: 0 },
    keyringLookupMasterProc: { running: false, requestKind: "", requestSlot: "", requestEpoch: 0, command: null, capture: "" },
    loginSubmitted: false, unlockSubmitted: false, statusRecheckAfterUnlock: false, statusChecks: 0,
    quickUnlockAvailable: true, accountId: "id", activeSlot: "default", vaultEpoch: 3,
    envelopeSummary: { pin: {}, fingerprint: {} }, envelopeJobs: [], envelopeJob: null,
    envelopeProc: { running: false, outputHeld: true }, envelopeStdout: { text: "" },
    logoutPending: false, allCredentialsClearPending: false, forgotten: [], unlocks: [], clearedCollectors: 0,
    refreshes: 0, seq: 0,
    pinUnlockProc: { running: false, runId: 0 },
    newHeldName() { return "pw" + (++this.seq) },
    forgetVaultSecret(name) { this.forgotten.push(name) },
    unlockVaultWithPassword(pw) { this.unlocks.push(pw) },
    refreshEnvelope() { this.refreshes++ },
    clearProcessCollectorSoon() { this.clearedCollectors++ }, finishScrubRun() { return false },
    envelopeTool() { return "/synthetic/tool" },
    envelopeAccount() { return { slot: "default", id: "id", server: "https://synthetic.invalid" } },
    runStatusCheck: () => { v.statusChecks++ },
    onEnvelopePinResult: () => { v.pinUnlockSubmitted = false; v.pinBusy = false }
  }, extra || {})
  v.root = v
  bind(v, ["forgetHeldPassword", "queueEnvelopeJob", "pumpEnvelopeJobs", "onEnvelopeJobExited",
    "authAttemptInFlight", "unlockJobInFlight", "envelopeUnlockJobPending", "recheckStatusAfterUnlock",
    "onPinJobDropped", "submitPinUnlock", "releaseHeldPin", "openEnvelopeForPam", "onPamPasswordRetrieved",
    "pamText", "startLegacyMasterLookup", "cancelEnvelopeUnlockJobs"])
  return v
}

// --- the status guard sees the quick-unlock phase ---------------------------
{
  const v = vault()
  eq("idle: no attempt in flight", v.authAttemptInFlight(), false)
  v.submitPinUnlock()
  eq("a queued/running PIN envelope open is an attempt in flight", v.authAttemptInFlight(), true)
  eq("the typed-unlock flag is still false during it", v.unlockSubmitted, false)
  const w = vault()
  w.queueEnvelopeJob({ command: ["x"], writes: true })
  eq("a maintenance write is not an unlock attempt", w.authAttemptInFlight(), false)
  const f = vault()
  f.openEnvelopeForPam("fingerprint")
  eq("a fingerprint envelope open is an attempt in flight", f.authAttemptInFlight(), true)
  const l = vault({ pinUnlockSubmitted: true })
  eq("the legacy PIN run counts too", l.authAttemptInFlight(), true)
}

const statusFinished = functionBody(service, "onStatusFinished")
check("a deferred status is asked for again after the quick unlock",
  /authAttemptInFlight\(\)\)\s*\{[\s\S]{0,200}statusRecheckAfterUnlock = true[\s\S]{0,40}return/.test(statusFinished),
  statusFinished.slice(0, 600))
check("the guard still precedes every branch that drops state",
  statusFinished.indexOf("authAttemptInFlight") < statusFinished.indexOf("dropVaultState"))

// --- the recheck runs once, and not over a typed unlock ---------------------
{
  const v = vault({ statusRecheckAfterUnlock: true })
  v.unlockSubmitted = true
  v.recheckStatusAfterUnlock()
  eq("no recheck while a typed unlock runs", v.statusChecks, 0)
  v.unlockSubmitted = false
  v.recheckStatusAfterUnlock()
  v.recheckStatusAfterUnlock()
  eq("one recheck once nothing is in flight", v.statusChecks, 1)
}
{
  // A failed PIN open: the deferred status is re-probed from the exit.
  const v = vault()
  v.submitPinUnlock()
  v.pumpEnvelopeJobs()
  v.envelopeProc.running = false
  v.statusRecheckAfterUnlock = true
  v.onEnvelopeJobExited(3)
  eq("a finished open triggers the deferred recheck", v.statusChecks, 1)
}

// --- a dropped open frees the next PIN ---------------------------------------
for (const how of ["queued", "running"]) {
  const v = vault()
  const held = "\u0000qsbw-held:pinentry1"
  if (how === "queued") v.envelopeProc.running = true // another write holds the slot
  v.submitPinUnlock(held)
  eq(how + ": submit took the PIN", v.pinBusy && v.pinUnlockSubmitted, true)
  if (how === "running") {
    v.pumpEnvelopeJobs()
    eq("running: the open started", v.envelopeJob !== null, true)
    v.vaultEpoch += 1
    v.envelopeProc.running = false
    v.onEnvelopeJobExited(0)
  } else {
    v.vaultEpoch += 1
    v.envelopeProc.running = false
    v.pumpEnvelopeJobs()
  }
  eq(how + ": busy flag released", v.pinBusy, false)
  eq(how + ": submitted flag released", v.pinUnlockSubmitted, false)
  check(how + ": the user is told to try again", /interrupted/.test(v.pinUnlockError), v.pinUnlockError)
  check(how + ": the held PIN is forgotten", v.forgotten.includes("pinentry1"), v.forgotten.join())
  v.pinEntry = "123456"
  v.submitPinUnlock()
  eq(how + ": the next PIN is accepted, not ignored", v.pinBusy && (v.envelopeJob !== null || v.envelopeJobs.length === 1), true)
}
{
  // A deliberate cancel has cleaned up; its late exit must not reset a new attempt.
  const v = vault()
  v.submitPinUnlock()
  v.pumpEnvelopeJobs()
  v.envelopeJob.cancelled = true
  v.pinBusy = false
  v.pinUnlockSubmitted = false
  v.pinEntry = "654321"
  v.submitPinUnlock()
  v.envelopeProc.running = false
  v.onEnvelopeJobExited(143)
  eq("a cancelled run's exit leaves the new attempt busy", v.pinBusy, true)
  eq("and still marked submitted", v.pinUnlockSubmitted, true)
}
{
  const v = vault({ fingerprintAuthorized: true })
  v.envelopeProc.running = true
  v.openEnvelopeForPam("fingerprint")
  v.vaultEpoch += 1
  v.envelopeProc.running = false
  v.pumpEnvelopeJobs()
  eq("a dropped fingerprint open clears the authorization", v.fingerprintAuthorized, false)
  check("and says to try again", /interrupted/.test(v.fingerprintError), v.fingerprintError)
}
// --- openEnvelopeForPam drops stale/unready completions and never falls back -
for (const kind of ["fingerprint", "face"]) {
  for (const drop of ["unauthorized", "unready"]) {
    const v = vault({ legacyFingerprintStored: true })
    v[kind + "Authorized"] = true
    v[kind + "Ready"] = true
    v.openEnvelopeForPam(kind)
    const heldName = v.envelopeJob.heldName
    if (drop === "unauthorized") v[kind + "Authorized"] = false
    else v[kind + "Ready"] = false
    v.envelopeProc.running = false
    v.onEnvelopeJobExited(0)
    eq(`${kind} openEnvelopeForPam (${drop}, exit 0): no unlock`, v.unlocks.length, 0)
    eq(`${kind} openEnvelopeForPam (${drop}, exit 0): Authorized cleared`, v[kind + "Authorized"], false)
    check(`${kind} openEnvelopeForPam (${drop}, exit 0): held secret forgotten`,
      v.forgotten.includes(heldName), v.forgotten.join())
    eq(`${kind} openEnvelopeForPam (${drop}, exit 0): no legacy fallback`, v.keyringLookupMasterProc.running, false)

    // Even on absent/7 with legacyFingerprintStored, must NOT fall back to startLegacyMasterLookup.
    const fb = vault({ legacyFingerprintStored: true })
    fb[kind + "Authorized"] = true
    fb[kind + "Ready"] = true
    fb.openEnvelopeForPam(kind)
    if (drop === "unauthorized") fb[kind + "Authorized"] = false
    else fb[kind + "Ready"] = false
    fb.envelopeProc.running = false
    fb.onEnvelopeJobExited(Model.envelopeExitCodes().absent)
    eq(`${kind} openEnvelopeForPam (${drop}, absent): no legacy fallback`, fb.keyringLookupMasterProc.running, false)
    eq(`${kind} openEnvelopeForPam (${drop}, absent): Authorized cleared`, fb[kind + "Authorized"], false)
  }
}

// --- startLegacyMasterLookup refuses overlapping runs instead of hanging -----
for (const kind of ["face", "fingerprint"]) {
  const v = vault()
  v[kind + "Authorized"] = true
  v[kind + "Message"] = v.pamText(kind).name + " verified"
  v.keyringLookupMasterProc.running = true
  v.keyringLookupMasterProc.requestKind = "fingerprint"
  v.keyringLookupMasterProc.requestSlot = "default"
  v.keyringLookupMasterProc.requestEpoch = v.vaultEpoch
  v.startLegacyMasterLookup(kind)
  eq(`${kind} overlapping legacy lookup: clears Authorized`, v[kind + "Authorized"], false)
  eq(`${kind} overlapping legacy lookup: clears verified message`, v[kind + "Message"], "")
  check(`${kind} overlapping legacy lookup: reports busy error`, /busy/i.test(v[kind + "Error"]), v[kind + "Error"])
}

// --- keyringLookupMasterProc.onExited drops mismatched slot/epoch/auth/ready -
{
  const procIdx = service.indexOf("id: keyringLookupMasterProc")
  const exitIdx = service.indexOf("onExited:", procIdx)
  const openBrace = service.indexOf("{", exitIdx)
  let depth = 0, exitBody = ""
  for (let i = openBrace; i < service.length; i++) {
    if (service[i] === "{") depth++
    else if (service[i] === "}" && --depth === 0) { exitBody = service.slice(openBrace + 1, i); break }
  }
  const runLookupExited = (v, exitCode, heldRef) => {
    const proc = v.keyringLookupMasterProc
    const stdout = { text: "" }
    v.heldOutput = () => heldRef
    new Function("root", "keyringLookupMasterProc", "keyringLookupMasterStdout", "exitCode",
      "with(keyringLookupMasterProc){" + exitBody + "}")(v, proc, stdout, exitCode)
  }
  for (const [label, mutate] of [
    ["empty requestKind", v => { v.keyringLookupMasterProc.requestKind = "" }],
    ["mismatched slot", v => { v.activeSlot = "other-slot" }],
    ["mismatched epoch", v => { v.vaultEpoch += 1 }],
    ["unauthorized", v => { v.faceAuthorized = false }],
    ["unready", v => { v.faceReady = false }],
  ]) {
    const v = vault({ faceAuthorized: true, faceReady: true })
    v.startLegacyMasterLookup("face")
    const heldName = v.keyringLookupMasterProc.capture.slice(7)
    mutate(v)
    runLookupExited(v, 0, Model.heldSecretRef(heldName))
    eq(`legacy lookup exit (${label}): no unlock`, v.unlocks.length, 0)
    check(`legacy lookup exit (${label}): held secret forgotten`,
      v.forgotten.includes(heldName), v.forgotten.join())
    eq(`legacy lookup exit (${label}): request fields reset`,
      v.keyringLookupMasterProc.requestKind + "|" + v.keyringLookupMasterProc.requestSlot + "|" + v.keyringLookupMasterProc.requestEpoch, "||0")
    check(`legacy lookup exit (${label}): collector cleared`, v.clearedCollectors >= 1, String(v.clearedCollectors))
    if (label !== "empty requestKind") {
      eq(`legacy lookup exit (${label}): faceAuthorized cleared`, v.faceAuthorized, false)
    }
  }
  // Happy path accepts the held password and unlocks once.
  const ok = vault({ faceAuthorized: true, faceReady: true })
  ok.startLegacyMasterLookup("face")
  const okRef = Model.heldSecretRef(ok.keyringLookupMasterProc.capture.slice(7))
  runLookupExited(ok, 0, okRef)
  eq("legacy lookup exit (valid): unlocks once", ok.unlocks.length, 1)
  eq("legacy lookup exit (valid): passes held ref", ok.unlocks[0], okRef)
  eq("legacy lookup exit (valid): forgotten list empty", ok.forgotten.length, 0)
  // Failure path clears Authorized, clears Message, sets Error.
  const fail = vault({ faceAuthorized: true, faceReady: true, faceMessage: "Face verified" })
  fail.startLegacyMasterLookup("face")
  runLookupExited(fail, 1, "")
  eq("legacy lookup exit (non-zero): clears Authorized", fail.faceAuthorized, false)
  eq("legacy lookup exit (non-zero): clears fingerprintStored", fail.fingerprintStored, false)
  eq("legacy lookup exit (non-zero): clears faceMessage", fail.faceMessage, "")
  check("legacy lookup exit (non-zero): writes faceError", /unavailable/i.test(fail.faceError), fail.faceError)
}

// --- a remembered session is not trusted until bw status says so -------------
{
  const v = vault({ session: "", rememberSession: false, epochOperationIsStale: () => false,
    beginInitialVaultLoad() {}, restartStaleStatusProbe() {} })
  bind(v, ["onKeyringLookupFinished"])
  v.submitPinUnlock()
  const epoch = v.vaultEpoch
  v.onKeyringLookupFinished("stale-token\n")
  eq("the token is adopted", v.session, "stale-token")
  eq("the epoch is untouched, so the queued unlock stays valid", v.vaultEpoch, epoch)
  v.pumpEnvelopeJobs()
  check("and the unlock job starts", v.envelopeJob !== null)
  v.onKeyringLookupFinished("another-token")
  check("replacing an earlier session still invalidates its reads", v.vaultEpoch === epoch + 1)
}

// --- a password that never reached bw is not a wrong password ---------------
{
  const v = vault({
    errorMessage: "", pendingUnlockPassword: "\u0000qsbw-held:pwX", pendingUnlockFrom: "pin",
    pinFromEnvelope: true, fingerprintFromEnvelope: false, fidoFromEnvelope: false,
    pinentryMasterName: "", pendingPinForMigration: "", prepared: 0,
    prepareUnlock: () => { v.prepared++ }, onUnlockSuccess() { this.success = true }
  })
  bind(v, ["onUnlockOutput"])
  v.onUnlockOutput("", "", 0)
  check("exit 0 with no output at all is a delivery failure",
    /Could not deliver the password/.test(v.errorMessage), v.errorMessage)
  check("it is not reported as an invalid password", !/invalid|not your master/i.test(v.errorMessage))
  check("the held password is forgotten", v.forgotten.includes("pwX"), v.forgotten.join())
  eq("the envelope origin is cleared, so no password-changed notice follows", v.pinFromEnvelope, false)
  eq("a new attempt is prepared", v.prepared, 1)
  eq("it never counted as success", v.success, undefined)
  v.errorMessage = ""
  v.onUnlockOutput("", "Invalid master password.", 1)
  check("a real refusal keeps its own message", /not your master password/.test(v.errorMessage), v.errorMessage)
}

// --- the helper's marker with no key behind it is not an unlock --------------
{
  const outcome = (out, held) => {
    const v = vault({
      errorMessage: "", pendingUnlockPassword: "", pendingUnlockFrom: "pin", pinAttempts: 0, pinsCleared: 0,
      pinFromEnvelope: false, fingerprintFromEnvelope: false, fidoFromEnvelope: false,
      pinentryMasterName: "", pendingPinForMigration: "", prepared: 0, unlockProc: { sessionHeld: held },
      clearPin: () => { v.pinsCleared++ }, focusAppropriateField() {},
      prepareUnlock: () => { v.prepared++ }, onUnlockSuccess() { this.success = true }
    })
    bind(v, ["onUnlockOutput"])
    v.onUnlockOutput(out, "", 0)
    return v
  }
  // A lock or forget overtook the run: the helper let the key go.
  const dropped = outcome(Model.vaultHeldSession(), false)
  check("an unlock the helper kept no key for is interrupted, not a success or a refusal, and can be tried again at once; "
      + "one it kept, and a key printed with no helper, unlock as before",
    dropped.success === undefined && dropped.status === "locked" && dropped.errorMessage === "Unlock was interrupted. Try again."
      && dropped.prepared === 1 && dropped.pinsCleared === 0 && dropped.pinAttempts === 0 && dropped.pinUnlockError === ""
      && outcome(Model.vaultHeldSession(), true).success === true
      && outcome("A".repeat(88), false).success === true, dropped.errorMessage)
}

// --- the FIFO writer refuses an absent password ------------------------------
{
  const cmd = Model.authPasswordWriteCommand("unlock")
  for (const [label, env] of [["unset", {}], ["empty", { BW_PASSWORD: "" }]]) {
    const r = spawnSync(cmd[0], cmd.slice(1), { encoding: "utf8", timeout: 5000,
      env: Object.assign({ PATH: process.env.PATH, XDG_RUNTIME_DIR: "/nonexistent-qsbw" }, env) })
    eq("writer with " + label + " password exits 3 at once", r.status, 3)
  }
}

// --- a cancelled open still releases a held-back status ----------------------
for (const how of ["queued", "waiting for the helper", "running"]) {
  const v = vault({ vaultWaiting: [], vaultKill() {} })
  if (how === "queued") v.envelopeProc.running = true // another write holds the slot
  v.submitPinUnlock()
  if (how !== "queued") v.pumpEnvelopeJobs()
  v.envelopeProc.runId = 0 // no helper run id yet
  if (how === "running") { v.envelopeProc.running = true; v.envelopeProc.runId = 7 }
  v.statusRecheckAfterUnlock = true // the startup status was held back
  v.pinUnlockSubmitted = false // every caller clears it first
  v.cancelEnvelopeUnlockJobs()
  if (how === "running") {
    eq(how + ": no recheck while the cancelled run is still exiting", v.statusChecks, 0)
    v.envelopeProc.running = false
    v.onEnvelopeJobExited(143)
  }
  eq(how + ": the held-back status is asked for once", v.statusChecks, 1)
  eq(how + ": the flag is cleared", v.statusRecheckAfterUnlock, false)
}
{
  const v = vault({ vaultWaiting: [], vaultKill() {} })
  v.statusRecheckAfterUnlock = true
  v.unlockSubmitted = true // a typed unlock took over
  v.cancelEnvelopeUnlockJobs()
  eq("a typed unlock in flight still defers the recheck", v.statusChecks, 0)
  eq("and the flag is kept for later", v.statusRecheckAfterUnlock, true)
}

{
  const body = functionBody(service, "clearSshPopupUnlockState")
  check("the popup clears the submitted flag before cancelling, so the recheck can run",
    body.indexOf("pinUnlockSubmitted = false") !== -1
      && body.indexOf("pinUnlockSubmitted = false") < body.indexOf("cancelEnvelopeUnlockJobs()"))
}

done()
