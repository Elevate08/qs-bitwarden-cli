#!/usr/bin/env node
// Behavioral advisory regressions. REVIEW_SOURCE_ROOT permits the same tests
// to execute the immutable baseline's functions, without expecting new APIs.
const { createSuite, functionBody } = require("./harness")
const fs = require("fs")
const path = require("path")
const { spawnSync } = require("child_process")
const os = require("os")
const sourceRoot = process.env.REVIEW_SOURCE_ROOT || path.join(__dirname, "..")
const read = file => fs.readFileSync(path.join(sourceRoot, file), "utf8")
const src = read("BitwardenModel.js").replace(/^\.pragma library\s*$/m, "")
const exportsList = [...src.matchAll(/^(?:function\s+(\w+)|var\s+(\w+))/gm)].map(m => m[1] || m[2])
const Model = new Function(src + "\nreturn {" + exportsList.join(",") + "}")()
const service = read("Service.qml")
const { check, eq, done } = createSuite("quick-unlock-cleanup")
function bind(v, text, names) {
  const bodies = names.map(n => functionBody(text, n))
  if (bodies.some(b => !b)) throw new Error("test requires an existing baseline function")
  for (let i = 0; i < names.length; i++) {
    v[names[i]] = new Function("scope", "with(scope){" + bodies[i] + "\nreturn " + names[i] + "}")(v)
  }
}
function vault() {
  const v = {
    Model, Qt: { callLater: (f, ...args) => f(...args) }, console: { log() {}, warn() {} },
    status: "locked", sshAuthSurfaceActive: false, pinUnlockSubmitted: true, pinBusy: true,
    fingerprintReady: true, faceReady: true,
    fingerprintScanning: false, fingerprintAuthorized: true,
    faceScanning: false, faceAuthorized: false, facePreflightPending: false, facePamPreflightSeq: 0,
    pamUnlockKind: "fingerprint", lastPresenceForgetKind: "",
    pinAttempts: 1, pendingUnlockFrom: "", pinFromEnvelope: false,
    heldPinName: "", pinEntry: "", pendingPinForMigration: "", session: "", readEpochs: {},
    forgotten: [], unlocks: [], refreshes: 0, activeSlot: "default", vaultEpoch: 4,
    logoutPending: false, allCredentialsClearPending: false, listProc: {},
    loginSubmitted: false, unlockSubmitted: false, statusRecheckAfterUnlock: false, statusChecks: 0,
    runStatusCheck() { this.statusChecks++ }, pinUnlockError: "",
    fingerprintError: "", fingerprintMessage: "", faceError: "", faceMessage: "",
    fingerprintPam: { active: false, abort() { this.active = false } },
    facePam: { active: false, abort() { this.active = false } },
    facePamPreflightProc: { running: false, seq: 0, epoch: 0 },
    pendingSettingWrites: [], settingWriteProc: { running: false, command: null },
    settingsFlash: "", settingsFlashTimer: { restarts: 0, restart() { this.restarts++ } },
    envelopeJobs: [], envelopeJob: null, envelopeProc: { running: false, outputHeld: true },
    envelopeStdout: { text: "" }, seq: 0,
    newHeldName() { return "pw" + (++this.seq) },
    forgetVaultSecret(name) { this.forgotten.push(name) },
    unlockVaultWithPassword(value) { this.unlocks.push(value) },
    releaseHeldPin() { return false }, countWrongPin() {}, retryPinentryPin() {},
    clearProcessCollectorSoon() {}, finishScrubRun() { return false },
    vaultKill(proc) { this.vaultWaiting = this.vaultWaiting.filter(p => p !== proc) }, vaultWaiting: [],
    refreshEnvelope() { this.refreshes++ }, pinUnlockProc: { running: false, runId: 0 },
    keyringLookupMasterProc: { running: false, requestKind: "", requestSlot: "", requestEpoch: 0 },
    cancelPinentry() {}, resetPinentryChoice() {}, cancelFidoUnlock() {},
    cancelAttachmentDownloads() {}, forgetVault() {}, resetItemForm() {}, dropVaultSecrets() {},
    otherAccountsExist: () => false,
    quickUnlockAvailable: true, accountId: "synthetic-id", quickUnlockEnabledAt: {},
    quickUnlockEnableGraceMs: 60000, reconciledMethods: {},
    quickUnlockPurgeAttempts: {}, quickUnlockPurgePending: {}, quickUnlockPurgeMaxAttempts: 3,
    quickUnlockPurgeFailures: {}, errorMessage: "", itemChangeError: "",
    autoSyncError: /readonly property string autoSyncError: "([^"]+)"/.exec(service)[1],
    listReadError: "",
    lastSyncAttemptAt: 0, backgroundSync: false, autoSyncReloadPending: false,
    quickUnlockMethodGeneration: {}, quickUnlockAccountGeneration: {}, pendingPurges: [],
    settings: { pinUnlock: false, fingerprintUnlock: true, fidoUnlock: true },
    fingerprintUnlock: true, faceUnlock: false,
    envelopeTool() { return "/synthetic/tool" },
    envelopeAccount() { return { slot: this.activeSlot, id: this.accountId, server: "https://synthetic.invalid" } }
  }
  v.root = v
  bind(v, service, ["forgetHeldPassword", "onEnvelopePinResult", "onPinUnlockResult",
    "onFingerprintPasswordRetrieved", "onPamPasswordRetrieved", "queueEnvelopeJob", "pumpEnvelopeJobs",
    "onEnvelopeJobExited", "dropVaultState", "authAttemptInFlight", "unlockJobInFlight",
    "envelopeUnlockJobPending", "recheckStatusAfterUnlock", "onPinJobDropped", "quickUnlockSettingOff",
    "quickUnlockWayOff", "reconcileDisabledMethods", "openEnvelopeForPam", "startLegacyMasterLookup",
    "stopLegacyMasterLookup", "forgetPresenceUnlock", "presenceForgottenText", "pamText", "otherPamKind",
    "presenceSettingOn", "cancelPamUnlock", "cancelFingerprintUnlock", "cancelFaceUnlock", "pamContextFor",
    "enqueueSettingWrite", "pumpSettingWrites", "writeSetting", "noteQuickUnlockEnabled", "dropEnvelopeState"])
  // Optional additions are exercised through their existing callers.
  for (const name of ["cancelEnvelopeUnlockJobs", "onQuickUnlockPurgeDone", "queueQuickUnlockPurge", "reportQuickUnlockPurgeFailure"]) {
    if (functionBody(service, name)) bind(v, service, [name])
  }
  return v
}
// Closing during a legacy PIN run must not allow a new submission to rename
// the capture that owns the first run's held master password.
{
  const v = vault()
  Object.assign(v, { sshAuthSurfaceActive: true, pinReady: true, isUnlocking: false,
    pinBusy: false, pinEntry: "123456", envelopeSummary: null, pendingUnlockPassword: "",
    syncLoginFieldsToState() {}, clearLoginAttempt() {} })
  bind(v, service, ["submitPinUnlock", "abandonAuthSecrets"])
  v.submitPinUnlock()
  v.pinUnlockProc.runId = 1
  const capture = v.pinUnlockProc.capture
  v.abandonAuthSecrets()
  eq("abandoned legacy PIN remains busy until its process exits", v.pinBusy, true)
  v.pinEntry = "654321"
  v.submitPinUnlock()
  eq("resubmission preserves the in-flight legacy capture", v.pinUnlockProc.capture, capture)
  v.pinUnlockProc.running = false
  v.pinUnlockProc.runId = 0
  v.onPinUnlockResult(0, Model.heldSecretRef(capture.slice(7)))
  check("abandoned legacy answer is forgotten", v.forgotten.includes(capture.slice(7)))
  eq("legacy exit releases busy state", v.pinBusy, false)
}
// A status held back during a legacy PIN run is re-run on every exit that
// does not hand off to a typed unlock, including a wrong PIN.
for (const [label, code, out] of [["wrong PIN", 1, ""], ["empty output", 0, ""]]) {
  const v = vault()
  Object.assign(v, { sshAuthSurfaceActive: true, pinBusy: true, pinMaxAttempts: 5,
    statusRecheckAfterUnlock: true, runStatusCheck: () => { v.statusChecks++ } })
  v.onPinUnlockResult(code, out)
  eq(`legacy ${label}: held status is re-run`, v.statusChecks, 1)
  eq(`legacy ${label}: recheck flag cleared`, v.statusRecheckAfterUnlock, false)
  eq(`legacy ${label}: no unlock started`, v.unlocks.length, 0)
}
// A run the plugin did not send (too large for the vault helper) checked
// nothing: four such PINs once removed PIN unlock.
{
  const refused = (legacy) => {
    const v = vault(); let counted = 0
    Object.assign(v, { sshAuthSurfaceActive: true, vaultRunRefusedMessage: "too large", countWrongPin() { counted++ } })
    if (legacy) { v.pinUnlockProc.refused = true; v.onPinUnlockResult(1, "") }
    else { v.envelopeProc.refused = true; v.onEnvelopePinResult(1, "") }
    return counted === 0 && v.pinUnlockError === "too large" && v.unlocks.length === 0
  }
  check("a PIN run refused before it was sent is not counted as a wrong PIN (legacy or envelope)", refused(true) && refused(false))
}
{
  const v = vault()
  Object.assign(v, { sshAuthSurfaceActive: true, statusRecheckAfterUnlock: true,
    runStatusCheck: () => { v.statusChecks++ } })
  v.onPinUnlockResult(0, Model.heldSecretRef("pwx"))
  eq("legacy accepted PIN hands off without a status recheck", v.statusChecks, 0)
}
// VaultProcess keeps its runId after a kill request; only finish releases it.
// Exercise the real cancellation/result paths while its helper exit is delayed.
for (const cleanup of ["dismiss", "dismiss twice", "dismiss then panel close"]) {
  for (const exitCode of [143, 0]) {
    const v = vault(); const starts = []; const held = new Set()
    Object.assign(v, { sshAuthSurfaceActive: true, pinReady: true, isUnlocking: false,
      pinBusy: false, pinAttempts: 0, pinMaxAttempts: 5, pinEntry: "123456",
      envelopeSummary: null, pendingUnlockPassword: "", cancelAuthPrewarm() {},
      syncLoginFieldsToState() {}, clearLoginAttempt() {} })
    bind(v, service, ["submitPinUnlock", "clearSshPopupUnlockState", "abandonAuthSecrets",
      "countWrongPin", "releaseHeldPin", "heldOutput"])
    v.forgetVaultSecret = name => { v.forgotten.push(name); held.delete(name) }
    // Model the process boundary, including the running-change start guard.
    let running = false
    v.pinUnlockProc = { runId: 0, capture: "plain", outputHeld: false,
      get running() { return running },
      set running(value) {
        if (running === value) return
        running = value
        if (value && this.runId === 0) {
          this.runId = starts.length + 1
          starts.push(this.capture)
        }
      }
    }
    const finish = code => {
      if (code === 0) held.add(starts[starts.length - 1].slice(7))
      v.pinUnlockProc.outputHeld = code === 0
      v.pinUnlockProc.runId = 0
      running = false
      v.onPinUnlockResult(code, v.heldOutput(v.pinUnlockProc, ""))
    }
    const label = `${cleanup}, exit ${exitCode}`
    v.submitPinUnlock()
    const capture = v.pinUnlockProc.capture
    v.clearSshPopupUnlockState()
    if (cleanup === "dismiss twice") v.clearSshPopupUnlockState()
    if (cleanup === "dismiss then panel close") v.abandonAuthSecrets()
    eq(`${label}: kill awaits the original exit`, v.pinUnlockProc.runId, 1)
    eq(`${label}: cancellation stays busy until exit`, v.pinBusy, true)
    // A newly opened auth surface may submit before the cancelled run exits.
    v.sshAuthSurfaceActive = true
    v.pinEntry = "654321"
    v.submitPinUnlock()
    eq(`${label}: original process is still the only run`, starts.length, 1)
    eq(`${label}: pending run retains capture ownership`, v.pinUnlockProc.capture, capture)
    eq(`${label}: pending run has no replacement submission`, v.pinUnlockSubmitted, false)
    finish(exitCode)
    eq(`${label}: cancellation does not charge a PIN attempt`, v.pinAttempts, 0)
    eq(`${label}: cancelled result does not unlock`, v.unlocks.length, 0)
    if (exitCode === 0) eq(`${label}: abandoned held output is forgotten`, held.size, 0)
    eq(`${label}: exit releases busy`, v.pinBusy, false)
    v.pinEntry = "654321"
    v.submitPinUnlock()
    eq(`${label}: next attempt actually starts`, starts.length, 2)
    finish(0)
    eq(`${label}: next correct PIN unlocks`, v.unlocks.length, 1)
    eq(`${label}: next correct PIN retains its own password`,
      v.unlocks[0], Model.heldSecretRef(starts[1].slice(7)))
  }
}
// A queued legacy process is running with no id until the helper starts it.
// Generic panel cleanup must preserve its ownership; popup cancellation can
// release it immediately because no started process will send an exit.
{
  const v = vault()
  Object.assign(v, { sshAuthSurfaceActive: true, pinReady: true, isUnlocking: false,
    pinBusy: false, pinEntry: "123456", envelopeSummary: null, pendingUnlockPassword: "",
    cancelAuthPrewarm() {}, syncLoginFieldsToState() {}, clearLoginAttempt() {} })
  bind(v, service, ["submitPinUnlock", "abandonAuthSecrets", "clearSshPopupUnlockState"])
  v.submitPinUnlock()
  const capture = v.pinUnlockProc.capture
  eq("waiting legacy run has no exit id yet", v.pinUnlockProc.runId, 0)
  v.abandonAuthSecrets()
  eq("waiting legacy run remains busy", v.pinBusy, true)
  v.pinEntry = "654321"
  v.submitPinUnlock()
  eq("waiting legacy run keeps its capture", v.pinUnlockProc.capture, capture)
  v.clearSshPopupUnlockState()
  eq("cancelling a never-started legacy run releases busy", v.pinBusy, false)
  eq("never-started cancellation cannot accept a result", v.pinUnlockSubmitted, false)
}
const ref = Model.heldSecretRef("late-master")
for (const method of ["envelope PIN", "legacy PIN", "fingerprint", "face", "FIDO2"]) {
  for (const active of [false, true]) {
    const v = vault()
    v.sshAuthSurfaceActive = active
    if (method === "envelope PIN") v.onEnvelopePinResult(0, ref)
    else if (method === "legacy PIN") v.onPinUnlockResult(0, ref)
    else if (method === "fingerprint") v.onFingerprintPasswordRetrieved(ref)
    else if (method === "face") { v.faceAuthorized = true; v.onPamPasswordRetrieved("face", ref) }
    else {
      const f = { Model, vault: v, assertProc: {}, assertStdout: { text: "" },
        assertMode: "envelope", scanning: true, authorized: false, busyRetries: 0,
        abandonedAtMs: 0, message: "", legacyStored: false, unlocked: value => v.unlocks.push(value) }
      v.heldOutput = () => ref
      bind(f, read("FidoUnlock.qml"), ["onAssertExited"])
      f.onAssertExited(0)
    }
    eq(`${method}, ${active ? "live" : "abandoned"}: unlock count`, v.unlocks.length, active ? 1 : 0)
    eq(`${method}, ${active ? "live" : "abandoned"}: held password ownership`,
      v.forgotten.includes("late-master"), !active)
  }
}
// A typed or FIDO unlock bumps the epoch while a PIN open and a fingerprint
// open are both pending. Each dropped job cleans up its own method's state
// (another method's job must not hold it back), and the last cleanup to run
// releases the held status recheck.
for (const order of ["running PIN job exits first", "queued PIN job dropped last"]) {
  const v = vault()
  Object.assign(v, { sshAuthSurfaceActive: true, pinReady: true, isUnlocking: false,
    pinBusy: false, pinAttempts: 0, pinMaxAttempts: 5, pinEntry: "123456",
    envelopeSummary: { pin: true }, pendingUnlockPassword: "", cancelAuthPrewarm() {},
    syncLoginFieldsToState() {}, clearLoginAttempt() {}, statusRecheckAfterUnlock: true,
    runStatusCheck() { v.statusChecks++ } })
  bind(v, service, ["submitPinUnlock"])
  if (order.startsWith("running")) {
    v.submitPinUnlock()
    v.openEnvelopeForPam("fingerprint")
  } else {
    v.envelopeProc.running = true // blocks both until released
    v.submitPinUnlock()
    v.openEnvelopeForPam("fingerprint")
    v.envelopeProc.running = false
  }
  v.vaultEpoch++ // onUnlockSuccess()
  if (order.startsWith("running")) {
    v.envelopeProc.running = false
    v.onEnvelopeJobExited(0)
  }
  v.pumpEnvelopeJobs()
  v.pumpEnvelopeJobs()
  eq(`${order}: PIN submit marker cleared`, v.pinUnlockSubmitted, false)
  eq(`${order}: PIN busy cleared`, v.pinBusy, false)
  eq(`${order}: fingerprint authorization cleared`, v.fingerprintAuthorized, false)
  eq(`${order}: held status recheck ran`, v.statusChecks, 1)
}
// A master password check (a re-prompt's) waiting or running at a lock: its
// password goes, its caller is told no, once, and its exit is nobody's.
{
  const cancelled = stage => {
    const v = vault()
    Object.assign(v, { status: "unlocked", forgets: 0, bwSecretEnv: env => env, beginEpochOperation() {},
      epochOperationIsStale: () => false, storeCurrentSession() {}, forgetVault() { this.forgets++ } })
    bind(v, service, ["verifyWithBw", "refuseVerifyJob"])
    if (stage === "queued") v.envelopeProc.running = true // An unrelated write is in flight.
    const answers = []
    v.verifyWithBw("typed-master", ok => answers.push(ok))
    const job = stage === "queued" ? v.envelopeJobs[0] : v.envelopeJob
    if (stage === "popup") {
      // An SSH popup answered, or the panel closed, while the vault stays
      // open: authentication opens are given up, the check is not.
      v.cancelEnvelopeUnlockJobs()
      v.envelopeStdout.text = "A".repeat(88)
      v.onEnvelopeJobExited(0)
      return answers.join() === "true" && v.forgets === 0
    }
    v.dropVaultState()
    v.status = "locked"
    const stopped = stage === "queued" || v.envelopeProc.running === false
    if (stage === "running") {
      v.envelopeStdout.text = "A".repeat(88)
      v.onEnvelopeJobExited(0)
    }
    return stopped && answers.join() === "false" && v.envelopeJobs.length === 0 && job.env === null
      && !JSON.stringify(v.envelopeProc.environment || {}).includes("typed-master") && job.onDone === null
      // The lock's own forget, and none after it from the late exit.
      && v.forgets === 1 && v.session === ""
  }
  check("a lock cancels a master password check, queued or running; giving up an unlock in an open vault does not",
    cancelled("queued") && cancelled("running") && cancelled("popup"))
}
for (const invalidate of ["lock", "account switch", "epoch change"]) {
  const v = vault()
  v.envelopeProc.running = true // An unrelated write is in flight.
  v.openEnvelopeForPam("fingerprint")
  const keptWrite = { command: ["synthetic-purge"], writes: true }
  v.queueEnvelopeJob(keptWrite)
  if (invalidate === "lock") v.dropVaultState()
  else if (invalidate === "account switch") v.activeSlot = "0123456789abcdef"
  else v.vaultEpoch++
  v.envelopeProc.running = false
  v.pumpEnvelopeJobs()
  check(`${invalidate}: queued open never starts; maintenance write still runs`,
    v.envelopeProc.command && v.envelopeProc.command[0] === "synthetic-purge",
    JSON.stringify(v.envelopeProc.command))
}
for (const reason of ["old account", "old epoch", "logout"]) {
  const v = vault()
  let accepted = 0
  v.queueEnvelopeJob({ command: ["synthetic-open"], holdOutput: true, secretOutput: true, unlock: true,
    onDone() { accepted++ } })
  const name = v.envelopeJob.heldName
  if (reason === "old account") v.activeSlot = "0123456789abcdef"
  else if (reason === "old epoch") v.vaultEpoch++
  else v.logoutPending = true
  v.envelopeProc.running = false
  v.onEnvelopeJobExited(0)
  eq(`${reason}: stale held result is not delivered`, accepted, 0)
  check(`${reason}: stale held result is forgotten`, v.forgotten.includes(name), v.forgotten.join())
}
{
  const v = vault(); const later = []
  v.Qt.callLater = f => later.push(f)
  v.envelopeProc.runId = 0
  v.openEnvelopeForPam("fingerprint")
  v.vaultWaiting = [v.envelopeProc]
  v.queueEnvelopeJob({ command: ["synthetic-reseal"], writes: true })
  v.dropVaultState()
  while (later.length) later.shift()()
  eq("helper-waiting auth open is removed from the helper waiting list", v.vaultWaiting.length, 0)
  eq("cancelling a helper-waiting open resumes preserved reseal work",
    v.envelopeProc.command[0], "synthetic-reseal")
}
{
  const v = vault()
  const queued = []
  v.queueEnvelopeJob = job => queued.push(job)
  v.reconcileDisabledMethods()
  eq("disabled PIN queues a purge", queued.length, 1)
  queued.shift().onDone(1)
  check("failed purge is surfaced", /could not|failed|way in/i.test(v.errorMessage), v.errorMessage)
  for (let i = 0; i < 12; i++) {
    v.reconcileDisabledMethods()
    if (queued.length) queued.shift().onDone(1)
  }
  // Track actual invocations separately from the drained queue.
  const retry = vault(); let attempts = 0
  retry.queueEnvelopeJob = job => { attempts++; queued.push(job) }
  for (let i = 0; i < 12; i++) {
    retry.reconcileDisabledMethods()
    if (queued.length) queued.shift().onDone(1)
  }
  eq("failed cleanup receives bounded retries", attempts, 3)
  const success = vault(); let successfulAttempts = 0
  success.queueEnvelopeJob = job => { successfulAttempts++; queued.push(job) }
  success.reconcileDisabledMethods(); queued.shift().onDone(0)
  success.reconcileDisabledMethods()
  eq("successful cleanup is reconciled once", successfulAttempts, 1)
  eq("successful cleanup has no failure notice", success.errorMessage, "")
}
{
  const v = vault(); const queued = []; const later = []
  v.queueEnvelopeJob = job => queued.push(job)
  v.Qt.callLater = f => later.push(f)
  v.reconcileDisabledMethods()
  queued.shift().onDone(1)
  v.noteQuickUnlockEnabled("pin")
  while (later.length) later.shift()()
  eq("a delayed purge retry cannot remove a newly enabled method", queued.length, 0)
}
{
  const v = vault()
  v.envelopeProc.running = true
  v.reconcileDisabledMethods()
  v.noteQuickUnlockEnabled("pin")
  v.queueEnvelopeJob({ command: ["synthetic-setup"], writes: true })
  v.envelopeProc.running = false
  v.pumpEnvelopeJobs()
  eq("a queued old purge cannot remove a newly enabled method", v.envelopeProc.command[0], "synthetic-setup")
}
// A discarded maintenance job must settle, including a last allowed attempt.
for (const attempts of [0, 2]) {
  const v = vault(); const key = "default:pin"
  v.quickUnlockPurgeAttempts[key] = attempts
  v.queueEnvelopeJob({ command: ["blocked-write"], writes: true })
  v.reconcileDisabledMethods()
  eq(`switch at attempt ${attempts}: purge is queued behind a write`, v.envelopeJobs.length, 1)
  const abandoned = v.envelopeJobs[0]
  v.dropEnvelopeState()
  v.activeSlot = "0123456789abcdef"
  v.activeSlot = "default"; v.accountId = "synthetic-id"
  v.reconcileDisabledMethods()
  eq(`switch at attempt ${attempts}: returning queues a fresh purge`, v.envelopeJobs.length, 1)
  check(`switch at attempt ${attempts}: replacement differs from discarded purge`, v.envelopeJobs[0] !== abandoned, "")
}
// Failure schedules a retry behind an already queued add-method write. The
// add's completion enables PIN before that retry gets its turn to dispatch.
{
  const v = vault(); const later = []; const key = "default:pin"
  v.Qt.callLater = f => later.push(f)
  v.reconcileDisabledMethods()
  const obsolete = v.envelopeJob
  let wrap = false
  v.queueEnvelopeJob({ command: ["add-pin"], writes: true,
    onDone() { wrap = true; v.noteQuickUnlockEnabled("pin") } })
  v.envelopeProc.running = false; v.onEnvelopeJobExited(1)
  while (later.length) later.shift()()
  eq("add-method write runs before automatic retry", v.envelopeProc.command[0], "add-pin")
  eq("automatic retry is waiting behind add-method", v.envelopeJobs.length, 1)
  v.envelopeProc.running = false; v.onEnvelopeJobExited(0)
  while (later.length) later.shift()()
  // Any purge dispatched here would remove the newly stored wrap.
  if (v.envelopeJob) { wrap = false; v.envelopeProc.running = false; v.onEnvelopeJobExited(0) }
  eq("reenabled wrap survives queued obsolete retry", wrap, true)
  obsolete.onDone(0)
  eq("obsolete successful completion cannot reconcile newly enabled PIN", !!v.reconciledMethods[key], false)
  v.quickUnlockEnabledAt.pin = 0
  v.reconcileDisabledMethods()
  check("a later disable can dispatch a fresh purge", !!v.envelopeJob, "")
  if (v.envelopeJob) {
    const fresh = v.envelopeJob
    obsolete.onDone(1)
    check("obsolete failure cannot clear fresh pending ownership", v.quickUnlockPurgePending[key] === fresh, "")
    eq("obsolete failure cannot report a new cleanup error", v.errorMessage, "")
    v.envelopeProc.running = false; v.onEnvelopeJobExited(0)
    eq("fresh purge can reconcile", !!v.reconciledMethods[key], true)
  }
}
for (const code of [0, 1]) for (const priorAttempts of [0, 2]) {
  const v = vault(); const later = []; const key = "default:pin"
  v.quickUnlockPurgeAttempts[key] = priorAttempts
  v.Qt.callLater = f => later.push(f)
  v.reconcileDisabledMethods()
  const obsolete = v.envelopeJob
  v.dropEnvelopeState()
  v.activeSlot = "0123456789abcdef"; v.accountId = "other-synthetic-id"
  v.envelopeProc.running = false; v.onEnvelopeJobExited(code)
  while (later.length) later.shift()()
  eq(`switched account at attempt ${priorAttempts}: old completion ${code} does not reconcile`, !!v.reconciledMethods[key], false)
  check(`switched account at attempt ${priorAttempts}: old completion ${code} cannot retry`, v.envelopeJob === null, "")
  eq(`switched account at attempt ${priorAttempts}: old completion ${code} cannot report failure`, v.errorMessage, "")
  v.activeSlot = "default"; v.accountId = "synthetic-id"
  v.reconcileDisabledMethods()
  check(`return at attempt ${priorAttempts} after completion ${code}: cleanup remains retriable`, !!v.envelopeJob, "")
  obsolete.onDone(0)
  check(`return at attempt ${priorAttempts} after completion ${code}: obsolete completion cannot settle replacement`,
    v.quickUnlockPurgePending[key] === v.envelopeJob, "")
}
// Forgetting fingerprint unlock on the settings screen deletes the account's
// envelope (its wrap holds the data key in the clear) rather than removing
// the wrap, and the write's completion re-reads the summary, so the PIN and
// key rows read off. An envelope without the wrap is left alone.
for (const [label, summary, wantDelete, wantNote] of [
  ["fingerprint with a PIN", { fingerprint: true, pin: { m: 1 }, fido: [] }, true, /stored password was deleted, so set up PIN or security-key unlock again/],
  ["fingerprint with a key", { fingerprint: true, pin: null, fido: [{ cred: "c" }] }, true, /stored password was deleted/],
  ["fingerprint alone", { fingerprint: true, pin: null, fido: [] }, true, /^Fingerprint unlock forgotten$/],
  ["no fingerprint wrap", { fingerprint: false, pin: { m: 1 }, fido: [] }, false, /^Fingerprint unlock forgotten$/],
  ["no envelope", null, false, /^Fingerprint unlock forgotten$/]]) {
  const v = vault()
  Object.assign(v, { envelopeSummary: summary, legacyFingerprintStored: true, fingerprintStored: true, flashes: [],
    cleared: 0, requestMasterCredentialClear() { this.cleared++ }, flashNotification(msg) { this.flashes.push(msg) } })
  bind(v, service, ["forgetFingerprintUnlock", "removeQuickUnlockMethod", "writeEnvelope"])
  v.forgetFingerprintUnlock()
  const expected = Model.unlockEnvelopeUpdateCommand("/synthetic/tool", v.envelopeAccount(), { kind: "delete" })
  eq(`forget ${label}: the envelope entry is deleted`,
    v.envelopeJob ? JSON.stringify(v.envelopeJob.command) : null, wantDelete ? JSON.stringify(expected) : null)
  eq(`forget ${label}: the legacy entry goes too`, v.cleared, 1)
  eq(`forget ${label}: fingerprint reads off at once`, v.fingerprintStored && v.legacyFingerprintStored, false)
  check(`forget ${label}: the notice says what went`, v.flashes.length === 1 && wantNote.test(v.flashes[0]), JSON.stringify(v.flashes))
  if (wantDelete) {
    check(`forget ${label}: the delete is an envelope write with no secret`,
      v.envelopeJob.writes === true && Object.keys(v.envelopeProc.environment).every(k => /^QSBW_(ACCOUNT_ID|SERVER)$/.test(k)), "")
    v.envelopeProc.running = false; v.onEnvelopeJobExited(0)
    eq(`forget ${label}: the summary is re-read once it lands`, v.refreshes, 1)
  }
}
// Fingerprint and face share the one fingerprint way in: it is purged only
// once both settings are off, and enabling the second does not add it again.
function presenceVault(over) {
  const v = vault()
  Object.assign(v, { started: true, accountsLoaded: true, purged: [], flashes: [], writes: [], cleared: 0,
    legacyFingerprintStored: true, fingerprintStored: true,
    fingerprintMessage: "x", fingerprintError: "x", faceMessage: "x", faceError: "x",
    envelopeSummary: { fingerprint: true, pin: null, fido: [] },
    purgeQuickUnlockMethod(method) { this.purged.push(method) },
    flashNotification(msg) { this.flashes.push(msg) },
    writeSetting(key, value, type) { this.writes.push(key + "=" + value + (type ? ":" + type : "")) },
    requestMasterCredentialClear() { this.cleared++ }, refreshFingerprintAvailability() {} }, over)
  bind(v, service, ["presenceSettingChanged", "forgetFaceUnlock", "forgetFingerprintUnlock",
    "removeQuickUnlockMethod", "writeEnvelope"])
  return v
}
{
  const v = presenceVault({ fingerprintUnlock: true, faceUnlock: false })
  v.presenceSettingChanged("face")
  eq("face off with fingerprint on: no purge", v.purged.length, 0)
  eq("face off with fingerprint on: the way stays stored", v.fingerprintStored, true)
  eq("face off with fingerprint on: face messages clear", v.faceMessage + v.faceError, "")
}
{
  const v = presenceVault({ fingerprintUnlock: false, faceUnlock: true })
  v.presenceSettingChanged("fingerprint")
  eq("fingerprint off with face on: no purge", v.purged.length, 0)
  eq("fingerprint off with face on: the way stays stored", v.fingerprintStored, true)
  eq("fingerprint off with face on: fingerprint messages clear", v.fingerprintMessage + v.fingerprintError, "")
}
for (const kind of ["face", "fingerprint"]) {
  const v = presenceVault({ fingerprintUnlock: false, faceUnlock: false })
  v.presenceSettingChanged(kind)
  eq(`last one off (${kind}): the shared way is purged`, v.purged.join(), "fingerprint")
  eq(`last one off (${kind}): it reads off at once`, v.fingerprintStored, false)
  check(`last one off (${kind}): the notice names it`, new RegExp("^" + (kind === "face" ? "Face" : "Fingerprint")
    + " unlock forgotten").test(v.flashes[0] || ""), JSON.stringify(v.flashes))
}
{
  const v = presenceVault({ fingerprintUnlock: true, faceUnlock: true })
  v.forgetFaceUnlock()
  eq("forgetting face while fingerprint is on deletes nothing", v.envelopeJob, null)
  eq("only the face setting goes", v.writes.join(), "faceUnlock=false:bool")
  eq("the legacy entry stays", v.cleared, 0)
  eq("the way stays stored", v.fingerprintStored, true)
}
{
  const v = presenceVault({ fingerprintUnlock: true, faceUnlock: true })
  v.forgetFingerprintUnlock()
  eq("forgetting fingerprint while face is on deletes nothing", v.envelopeJob, null)
  eq("only the fingerprint setting goes", v.writes.join(), "fingerprintUnlock=false:bool")
  eq("the legacy entry stays for face", v.cleared, 0)
  eq("the way stays stored for face", v.fingerprintStored, true)
}
// Critical #1: disabling the last presence method via forgetFaceUnlock() /
// forgetFingerprintUnlock() writes the setting false and remembers
// lastPresenceForgetKind so the subsequent shell.json hot-reload purges
// across accounts without flashing a duplicate notification.
for (const [kind, setting, fn] of [
  ["face", "faceUnlock", "forgetFaceUnlock"],
  ["fingerprint", "fingerprintUnlock", "forgetFingerprintUnlock"],
]) {
  const v = presenceVault({
    fingerprintUnlock: kind === "fingerprint",
    faceUnlock: kind === "face",
    envelopeSummary: { fingerprint: true, pin: { m: 1 }, fido: [] }
  })
  v[fn]()
  const expected = Model.unlockEnvelopeUpdateCommand("/synthetic/tool", v.envelopeAccount(), { kind: "delete" })
  eq(`forgetting last method (${kind}): deletes the envelope`,
    v.envelopeJob ? JSON.stringify(v.envelopeJob.command) : null, JSON.stringify(expected))
  eq(`forgetting last method (${kind}): writes ${setting}=false`, v.writes.join(), `${setting}=false:bool`)
  eq(`forgetting last method (${kind}): sets lastPresenceForgetKind`, v.lastPresenceForgetKind, kind)
  eq(`forgetting last method (${kind}): flashes once initially`, v.flashes.length, 1)
  // Hot-reload arrives after shell.json updates.
  v[setting] = false
  v.presenceSettingChanged(kind)
  eq(`hot-reload after ${fn}: purges fingerprint wrap across accounts`, v.purged.join(), "fingerprint")
  eq(`hot-reload after ${fn}: clears lastPresenceForgetKind`, v.lastPresenceForgetKind, "")
  eq(`hot-reload after ${fn}: does not flash a duplicate notification`, v.flashes.length, 1)
}
// The setting is shared: with another account, forgetting the last presence
// method deletes only this account's envelope, never writes the setting off
// (which would purge every account's).
{
  const v = presenceVault({ fingerprintUnlock: false, faceUnlock: true, otherAccountsExist: () => true })
  v.forgetFaceUnlock()
  check("forgetting with another account deletes this account's envelope", v.envelopeJob !== null)
  eq("forgetting with another account leaves the shared setting on", v.writes.join(), "")
}
// One shell.json write turning fingerprint off and face on: the face binding
// has not re-read yet when the fingerprint handler runs.
{
  const later = []
  const v = presenceVault({ fingerprintUnlock: false, faceUnlock: false })
  v.Qt = { callLater: (f, ...args) => later.push(() => f(...args)) }
  v.presenceSettingChanged("fingerprint")
  v.faceUnlock = true
  v.presenceSettingChanged("face")
  later.forEach(f => f())
  eq("fingerprint off and face on in one write: nothing purged", v.purged.length, 0)
}
// Re-enabling clears a pending lastPresenceForgetKind so a later external disable still notifies.
{
  const v = presenceVault({ fingerprintUnlock: false, faceUnlock: true })
  v.forgetFaceUnlock()
  eq("pending lastPresenceForgetKind set before re-enable", v.lastPresenceForgetKind, "face")
  v.presenceSettingChanged("face")
  eq("re-enable clears lastPresenceForgetKind", v.lastPresenceForgetKind, "")
  v.faceUnlock = false
  v.presenceSettingChanged("face")
  eq("later external disable flashes normally", v.flashes.length, 2)
}
// Pre-start cleanup (skipSettingWrite = true) skips writeSetting in both shared and last-method branches.
{
  const shared = presenceVault({ fingerprintUnlock: true, faceUnlock: true })
  shared.forgetPresenceUnlock("face", true)
  eq("pre-start forgetPresenceUnlock (shared) skips writeSetting", shared.writes.length, 0)

  const last = presenceVault({ fingerprintUnlock: false, faceUnlock: true })
  last.forgetPresenceUnlock("face", true)
  eq("pre-start forgetPresenceUnlock (last) skips writeSetting", last.writes.length, 0)
  eq("pre-start forgetPresenceUnlock (last) leaves lastPresenceForgetKind empty", last.lastPresenceForgetKind, "")

  const preStart = presenceVault({ started: false, fingerprintUnlock: false, faceUnlock: false })
  preStart.presenceSettingChanged("face")
  eq("presenceSettingChanged before start does not write settings", preStart.writes.length, 0)
  eq("presenceSettingChanged before start clears legacy entry", preStart.cleared, 1)
}
// Sole-account logout turns off pinUnlock, fingerprintUnlock, and faceUnlock; multi-account leaves them alone.
for (const hasOther of [false, true]) {
  const v = vault()
  Object.assign(v, {
    pinUnlock: true, fingerprintUnlock: true, faceUnlock: true, pinConfigured: true,
    associationsEpoch: 0, pendingAssociationsJson: "", associationsWritePending: false,
    associationsWriteProc: { running: false }, associationsClearPending: false,
    associationsClearProc: { running: false }, associations: null, activeWindowData: {},
    fidoUnlocker: { resets: 0, reset() { this.resets++ } },
    pinError: "", clearContextMatch() {}, requestAllCredentialClear() {},
    otherAccountsExist: () => hasOther,
    writes: [],
    writeSetting(key, value, type) { this.writes.push(`${key}=${value}:${type}`) }
  })
  bind(v, service, ["forgetStoredCredentials"])
  v.forgetStoredCredentials()
  eq(`forgetStoredCredentials (${hasOther ? "multi" : "sole"} account): writes`,
    v.writes.join(","),
    hasOther ? "" : "pinUnlock=false:bool,fingerprintUnlock=false:bool,faceUnlock=false:bool")
}
// settingWriteProc FIFO queue drains back-to-back writeSetting() calls in order instead of dropping them.
{
  const v = vault()
  const started = []
  let running = false
  v.settingWriteProc = {
    command: null,
    get running() { return running },
    set running(val) {
      running = val
      if (val) started.push(JSON.stringify(this.command))
    }
  }
  const procIdx = service.indexOf("id: settingWriteProc")
  const exitIdx = service.indexOf("onExited:", procIdx)
  const openBrace = service.indexOf("{", exitIdx)
  let depth = 0, exitBody = ""
  for (let i = openBrace; i < service.length; i++) {
    if (service[i] === "{") depth++
    else if (service[i] === "}" && --depth === 0) { exitBody = service.slice(openBrace + 1, i); break }
  }
  const settingWriteStderr = { text: "" }
  const runExited = new Function("root", "Qt", "settingWriteStderr", "exitCode", exitBody)
  const finishWrite = (code = 0, err = "") => {
    settingWriteStderr.text = err
    running = false
    runExited(v, v.Qt, settingWriteStderr, code)
  }
  v.writeSetting("pinUnlock", false, "bool")
  v.writeSetting("fingerprintUnlock", false, "bool")
  v.writeSetting("faceUnlock", false, "bool")
  eq("first write starts immediately", started.length, 1)
  eq("remaining two writes wait in FIFO queue", v.pendingSettingWrites.length, 2)
  finishWrite(0)
  eq("second write starts after first exits", started.length, 2)
  eq("one write left in FIFO queue", v.pendingSettingWrites.length, 1)
  finishWrite(1, "boom")
  eq("failed write records stderr and clears flash", v.errorMessage + "|" + v.settingsFlash, "boom|")
  eq("third write still drains after a failed write", started.length, 3)
  finishWrite(0)
  eq("queue is empty after final exit", v.pendingSettingWrites.length, 0)
  eq("process is idle after final exit", v.settingWriteProc.running, false)
  eq("writes ran in exact FIFO order", started.join("\n"), [
    JSON.stringify(Model.settingWriteCommand("pinUnlock", false, "bool")),
    JSON.stringify(Model.settingWriteCommand("fingerprintUnlock", false, "bool")),
    JSON.stringify(Model.settingWriteCommand("faceUnlock", false, "bool")),
  ].join("\n"))
}
function reconcileMethods(settings) {
  const v = vault(); const methods = []
  v.settings = settings
  v.queueQuickUnlockPurge = (slots, method) => methods.push(method)
  v.reconcileDisabledMethods()
  return methods
}
eq("reconcile: fingerprint off, face on keeps the way",
  reconcileMethods({ fingerprintUnlock: false, faceUnlock: true }).indexOf("fingerprint"), -1)
eq("reconcile: face off, fingerprint on keeps the way",
  reconcileMethods({ fingerprintUnlock: true, faceUnlock: false }).indexOf("fingerprint"), -1)
check("reconcile: both off purges it",
  reconcileMethods({ fingerprintUnlock: false, faceUnlock: false }).indexOf("fingerprint") !== -1, "")
check("reconcile: fingerprint off without a face setting purges it, as before",
  reconcileMethods({ fingerprintUnlock: false }).indexOf("fingerprint") !== -1, "")
check("reconcile: face off without a fingerprint setting purges it",
  reconcileMethods({ faceUnlock: false }).indexOf("fingerprint") !== -1, "")
eq("reconcile: neither set is never read as off",
  reconcileMethods({ pinUnlock: true }).indexOf("fingerprint"), -1)
function submitPresence(over) {
  const v = vault(); const queued = []
  Object.assign(v, { fpBusy: false, fpSetupActive: false, fpSetupSeq: 0, fpError: "",
    fpSetupMaster: "typed-password", presenceSetupKind: "face",
    quickUnlockAvailable: true, envelopeSummary: { fingerprint: true },
    beginEpochOperation() {}, invalidateEpochOperation() {}, epochOperationIsStale() { return false },
    addCalls: [], removed: [],
    addQuickUnlockMethod(pw, op, extra, done) { queued.push("add:" + op.kind); this.addCalls.push(done); this.addDone = done },
    removeQuickUnlockMethod(op) { this.removed.push(op) },
    queueEnvelopeJob(job) { queued.push(job) },
    writes: [], writeSetting(key, value) { this.writes.push(key + "=" + value) },
    legacyFingerprintStored: false, requestMasterCredentialClear() {}, recomputeFingerprintStored() {},
    flashNotification() {}, currentScreen: "fingerprint" }, over)
  bind(v, service, ["submitFingerprintSetup", "abandonFingerprintSetup", "checkMasterAgainstEnvelope",
    "presenceWayShared", "noteQuickUnlockEnabled", "quickUnlockErrorText"])
  v.submitFingerprintSetup()
  return { v, queued }
}
{
  const { v, queued } = submitPresence({ fingerprintUnlock: true, faceUnlock: false })
  eq("enabling face with fingerprint's way in place skips the add", queued.filter(q => typeof q === "string").length, 0)
  const check0 = queued[0] || {}
  eq("checkMasterAgainstEnvelope uses Model.unlockEnvelopeCheckCommand", JSON.stringify(check0.command),
    JSON.stringify(Model.unlockEnvelopeCheckCommand("/synthetic/tool", v.envelopeAccount())))
  eq("checkMasterAgainstEnvelope marks job verify: true", check0.verify, true)
  check("checkMasterAgainstEnvelope does not set holdOutput or secretOutput",
    !check0.holdOutput && !check0.secretOutput, JSON.stringify({ holdOutput: check0.holdOutput, secretOutput: check0.secretOutput }))
  check0.onDone(0)
  eq("a matching password enables face", v.writes.join(), "faceUnlock=true")
  eq("a matching shared check refreshes the envelope", v.refreshes, 1)
  eq("and leaves the setup screen", v.currentScreen, "settings")
}
{
  const { v, queued } = submitPresence({ fingerprintUnlock: true, faceUnlock: false })
  queued[0].onDone(3)
  eq("a wrong password enables nothing", v.writes.length, 0)
  check("and says so", /not your master password/.test(v.fpError), v.fpError)
}
{
  const { v, queued } = submitPresence({ fingerprintUnlock: true, faceUnlock: false,
    envelopeSummary: { fingerprint: true, stale: true } })
  queued[0].onDone(3)
  check("a stale envelope during shared check is reported as stale", /has not caught up yet/.test(v.fpError), v.fpError)
}
{
  const { v, queued } = submitPresence({ fingerprintUnlock: true, faceUnlock: false })
  queued[0].onRefused()
  eq("a refused shared check clears busy silently", v.fpBusy === false && v.fpError === "" && v.writes.length === 0, true)
}
{
  const { queued } = submitPresence({ fingerprintUnlock: false, faceUnlock: false })
  eq("enabling face alone adds the fingerprint way", queued.join(), "add:add-fingerprint")
}
{
  const { queued } = submitPresence({ fingerprintUnlock: true, faceUnlock: false, envelopeSummary: { fingerprint: false } })
  eq("fingerprint on but its way gone: face adds it", queued.join(), "add:add-fingerprint")
}
// fpSetupSeq guard: an abandoned face setup landing after a newer fingerprint
// setup started must not clear fpBusy/fpSetupActive or remove the wrap.
{
  const { v } = submitPresence({ fingerprintUnlock: false, faceUnlock: false, presenceSetupKind: "face" })
  const abandonedFaceDone = v.addCalls[0]
  v.abandonFingerprintSetup()
  v.presenceSetupKind = "fingerprint"
  v.fpSetupMaster = "typed-password-2"
  v.submitFingerprintSetup()
  const newerFpDone = v.addCalls[1]
  eq("newer setup bumped fpSetupSeq", v.fpSetupSeq, 2)
  abandonedFaceDone(true, "")
  eq("abandoned face setup leaves newer fpBusy intact", v.fpBusy, true)
  eq("abandoned face setup leaves newer fpSetupActive intact", v.fpSetupActive, true)
  eq("abandoned face setup does not remove the wrap while newer run owns it", v.removed.length, 0)
  eq("abandoned face setup writes no setting", v.writes.length, 0)
  newerFpDone(true, "")
  eq("newer fingerprint setup finishes and clears fpBusy", v.fpBusy, false)
  eq("newer fingerprint setup writes fingerprintUnlock=true", v.writes.join(), "fingerprintUnlock=true")
}
{
  // If no newer setup started, an abandoned non-shared setup still removes its own wrap.
  const { v } = submitPresence({ fingerprintUnlock: false, faceUnlock: false, presenceSetupKind: "face" })
  const abandonedDone = v.addCalls[0]
  v.abandonFingerprintSetup()
  abandonedDone(true, "")
  eq("uncontested abandoned setup removes its own wrap",
    JSON.stringify(v.removed), JSON.stringify([{ kind: "remove", method: "fingerprint" }]))
}
// Execute the real purge builder with a synthetic keyring executable. The
// real secret-tool is unreachable even if the tested script is incorrect.
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-purge-regression-"))
try {
  fs.writeFileSync(path.join(scratch, "secret-tool"), `#!/bin/bash
case "$1" in
 lookup) case "$LOOKUP_CASE" in
   present) cat "$SYNTHETIC_ENVELOPE"; exit 0;;
   absent) exit 1;;
   failed) echo 'synthetic service unavailable' >&2; exit 1;;
   newline-error) printf '\\n' >&2; exit 1;;
   killed) kill -KILL $$;;
   invalid-status) exit 2;;
   empty-success) exit 0;;
   present-newline-error) cat "$SYNTHETIC_ENVELOPE"; printf '\\n' >&2; exit 0;;
   present-error) cat "$SYNTHETIC_ENVELOPE"; echo "synthetic warning" >&2; exit 0;;
 esac ;;
 clear) case "$PURGE_CASE" in present) exit 0;; absent) exit 1;; failed) echo 'synthetic service unavailable' >&2; exit 1;; newline-error) printf '\\n' >&2; exit 1;; killed) kill -KILL $$;; esac ;;
esac
`, { mode: 0o755 })
  for (const [kind, ok] of [["present", true], ["absent", true], ["failed", false], ["newline-error", false], ["killed", false]]) {
    const command = Model.quickUnlockPurgeCommand("/synthetic/tool", ["default"], "pin")
    const r = spawnSync(command[0], command.slice(1), { encoding: "utf8", timeout: 5000,
      env: { PATH: `${scratch}:/usr/bin:/bin`, HOME: scratch, LOOKUP_CASE: "absent", PURGE_CASE: kind } })
    eq(`legacy purge ${kind}: success disposition`, r.status === 0, ok)
  }
  fs.writeFileSync(path.join(scratch, "systemd-creds"), "#!/bin/bash\ncat\n", { mode: 0o755 })
  const tool = path.join(scratch, "unlock-tool")
  fs.writeFileSync(tool, `#!/bin/bash
case "$1" in
 inspect) cat;;
 remove) echo "remove $3" >> "\${SYNTHETIC_CALLS:-/dev/null}"; jq '.pin = null';;
 verify) cat >/dev/null;;
 *) exit 2;;
esac
`, { mode: 0o755 })
  // Store is intercepted too; no fallback to a real keyring executable. A
  // clear of the envelope entry itself answers ENVELOPE_CLEAR_CASE and is
  // logged; the legacy entry's clear keeps answering PURGE_CASE.
  const stub = path.join(scratch, "secret-tool")
  fs.writeFileSync(stub, fs.readFileSync(stub, "utf8").replace(' clear)',
    ' store) cat > "$SYNTHETIC_ENVELOPE";;\n clear) [ "$5" = unlock_envelope ] && { echo clear >> "\${SYNTHETIC_CALLS:-/dev/null}";'
    + ' case "$ENVELOPE_CLEAR_CASE" in present) rm -f "$SYNTHETIC_ENVELOPE"; exit 0;; absent) exit 1;;'
    + ' failed) echo "synthetic service unavailable" >&2; exit 1;; newline-error) printf "\\n" >&2; exit 1;; killed) kill -KILL $$$$;; esac; };'))  // $$$$: replace() reads $$ as one $
  const envelope = path.join(scratch, "envelope")
  const initial = JSON.stringify({ account: { id: "synthetic", server: "https://synthetic.invalid" }, pin: { wrap: "synthetic" } })
  for (const legacy of ["present", "absent"]) {
    for (const [kind, ok] of [["present", true], ["absent", true], ["failed", false],
      ["newline-error", false], ["killed", false], ["invalid-status", false], ["empty-success", false], ["present-error", false], ["present-newline-error", false]]) {
      fs.writeFileSync(envelope, initial)
      const command = Model.quickUnlockPurgeCommand(tool, ["default"], "pin")
      const r = spawnSync(command[0], command.slice(1), { encoding: "utf8", timeout: 5000,
        env: { PATH: `${scratch}:/usr/bin:/bin`, HOME: scratch, LOOKUP_CASE: kind,
          PURGE_CASE: legacy, SYNTHETIC_ENVELOPE: envelope } })
      eq(`envelope lookup ${kind}, legacy ${legacy}: success disposition`, r.status === 0, ok)
      eq(`envelope lookup ${kind}, legacy ${legacy}: stored wrap disposition`,
        JSON.parse(fs.readFileSync(envelope, "utf8")).pin !== null, kind !== "present")
    }
  }
  // The fingerprint wrap holds the data key in the clear, so its purge deletes
  // the envelope entry instead of storing one without the wrap; an envelope
  // with no fingerprint wrap is left as it is.
  const calls = path.join(scratch, "calls")
  const account = { id: "synthetic", server: "https://synthetic.invalid" }
  const withFingerprint = JSON.stringify({ account, fingerprint: true, pin: { wrap: "synthetic" }, fido: [] })
  const withoutFingerprint = JSON.stringify({ account, fingerprint: false, pin: { wrap: "synthetic" }, fido: [] })
  const purge = (method, summary, clearCase, legacy) => {
    fs.writeFileSync(envelope, summary)
    fs.rmSync(calls, { force: true })
    const command = Model.quickUnlockPurgeCommand(tool, ["default"], method)
    const r = spawnSync(command[0], command.slice(1), { encoding: "utf8", timeout: 5000,
      env: { PATH: `${scratch}:/usr/bin:/bin`, HOME: scratch, LOOKUP_CASE: "present", PURGE_CASE: legacy,
        ENVELOPE_CLEAR_CASE: clearCase, SYNTHETIC_ENVELOPE: envelope, SYNTHETIC_CALLS: calls } })
    return { status: r.status, kept: fs.existsSync(envelope) ? JSON.parse(fs.readFileSync(envelope, "utf8")) : null,
      calls: fs.existsSync(calls) ? fs.readFileSync(calls, "utf8").trim().split("\n").join(",") : "" }
  }
  for (const legacy of ["present", "absent"]) {
    const r = purge("fingerprint", withFingerprint, "present", legacy)
    eq(`fingerprint purge, legacy ${legacy}: succeeds`, r.status, 0)
    eq(`fingerprint purge, legacy ${legacy}: the envelope entry is cleared, not stored again`, r.kept, null)
    eq(`fingerprint purge, legacy ${legacy}: the wrap is never removed on its own`, r.calls, "clear")
  }
  {
    const r = purge("fingerprint", withoutFingerprint, "present", "present")
    eq("no fingerprint wrap: the purge succeeds", r.status, 0)
    check("no fingerprint wrap: the envelope and its PIN are left alone",
      r.kept !== null && r.kept.pin !== null && r.calls === "", JSON.stringify(r))
  }
  {
    const r = purge("pin", withFingerprint, "present", "present")
    eq("a PIN purge beside a fingerprint wrap still removes only the PIN", r.status, 0)
    check("and stores the envelope again with the fingerprint wrap kept",
      r.kept !== null && r.kept.pin === null && r.kept.fingerprint === true && r.calls === "remove pin", JSON.stringify(r))
  }
  for (const [clearCase, ok] of [["absent", true], ["failed", false], ["newline-error", false], ["killed", false]]) {
    const r = purge("fingerprint", withFingerprint, clearCase, "present")
    eq(`fingerprint purge, envelope clear ${clearCase}: success disposition`, r.status === 0, ok)
    check(`fingerprint purge, envelope clear ${clearCase}: nothing was stored`,
      r.kept !== null && r.kept.fingerprint === true && r.calls === "clear", JSON.stringify(r))
  }
  const legacyName = Model.keyringEntryName(Model.LEGACY_ENTRY_FOR_METHOD.fingerprint, "default")
  check("the fingerprint purge still clears the legacy plaintext entry",
    Model.quickUnlockPurgeCommand(tool, ["default"], "fingerprint")[2].includes("secret-tool clear service 'qs-bitwarden-cli' account '" + legacyName + "'"),
    legacyName)

} finally { fs.rmSync(scratch, { recursive: true, force: true }) }
done()
