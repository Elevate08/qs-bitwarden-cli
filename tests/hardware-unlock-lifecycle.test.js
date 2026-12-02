#!/usr/bin/env node
// Execute the production PAM/FIDO lifecycle functions. Only the physical
// device boundary is simulated; this is not a claim of real hardware coverage.
const { read, loadModule, functionBody, createSuite } = require('./harness')
const { eq, check, done } = createSuite('hardware-unlock-lifecycle')
const Model = loadModule()
const bind = (scope, file, names) => {
  for (const name of names) scope[name] = new Function('scope', 'with(scope){' + functionBody(read(file), name)
    + '\nreturn ' + name + '}')(scope)
}
function pamDevice(succeeds) {
  return { active: false, starts: 0, aborts: 0, succeeds,
    start() { this.starts++; this.active = this.succeeds; return this.succeeds }, abort() { this.aborts++; this.active = false } }
}
// The fingerprint and face engine: one set of functions, a PamContext each.
function presence() {
  const v = { Model, PamResult: { Success: 0, MaxTries: 1 }, fingerprintReady: true, faceReady: true, status: 'locked',
    isUnlocking: false, fingerprintScanning: false, fingerprintAuthorized: false, sshAuthSurfaceActive: true,
    faceScanning: false, faceAuthorized: false, faceError: '', faceMessage: '', pamUnlockKind: 'fingerprint',
    userName: 'synthetic-user', errorMessage: '', fingerprintError: '', fingerprintMessage: '',
    quickUnlockAvailable: true, accountId: 'synthetic-id', envelopeSummary: { fingerprint: true }, opens: 0, openedFor: [],
    fidoUnlocker: { releases: 0, releaseSurface() { this.releases++ } },
    fingerprintPam: pamDevice(true), facePam: pamDevice(true),
    keyringLookupMasterProc: { running: false }, activeSlot: 'default', newHeldName() { return 'fixture' },
    openEnvelopeForPam(kind) { this.opens++; this.openedFor.push(kind) } }
  v.root = v
  bind(v, 'Service.qml', ['pamContextFor', 'otherPamKind', 'pamText', 'startPamUnlock', 'cancelPamUnlock', 'onPamResult',
    'startFingerprintUnlock', 'cancelFingerprintUnlock', 'onFingerprintResult',
    'startFaceUnlock', 'cancelFaceUnlock', 'onFaceResult'])
  return v
}
const fingerprint = presence
for (const blocked of ['unavailable', 'unlocked', 'unlocking']) {
  const v = presence()
  if (blocked === 'unavailable') v.faceReady = false
  if (blocked === 'unlocked') v.status = 'unlocked'
  if (blocked === 'unlocking') v.isUnlocking = true
  v.startFaceUnlock(); eq('face ' + blocked + ' never starts PAM', v.facePam.starts, 0)
}
{
  const v = presence(); v.startFaceUnlock(); v.startFaceUnlock()
  eq('face runs on its own PamContext', v.facePam.starts, 1)
  eq('face never touches the fingerprint PamContext', v.fingerprintPam.starts, 0)
  check('face asks to look at the camera', v.faceMessage.includes('Look at the camera'), v.faceMessage)
  v.onFaceResult(v.PamResult.Success)
  eq('face success opens the envelope once', v.opens, 1)
  eq('through the shared way, as face', v.openedFor.join(), 'face')
  eq('face success is authorized', v.faceAuthorized, true)
  eq('and remembered for the legacy fallback', v.pamUnlockKind, 'face')
  eq('fingerprint state is untouched', v.fingerprintAuthorized || v.fingerprintScanning, false)
}
for (const result of [1, 2]) {
  const v = presence(); v.startFaceUnlock(); v.onFaceResult(result)
  eq('face PAM failure ' + result + ' never reads an envelope', v.opens, 0)
  check('face PAM failure ' + result + ' has a useful error', /face/i.test(v.faceError), v.faceError)
  eq('face failure leaves the fingerprint error alone', v.fingerprintError, '')
}
{
  const v = presence(); v.startFaceUnlock(); v.cancelFaceUnlock()
  eq('cancelling face aborts its PAM', v.facePam.aborts, 1)
  v.onFaceResult(v.PamResult.Success)
  eq('cancelled face: late success never reads a password', v.opens, 0)
}
{
  const v = presence(); v.startFingerprintUnlock(); v.startFaceUnlock()
  eq('starting face cancels a running fingerprint scan', v.fingerprintPam.aborts, 1)
  eq('the fingerprint scan stops', v.fingerprintScanning, false)
  eq('face scans', v.faceScanning, true)
  v.onFingerprintResult(v.PamResult.Success)
  eq('the cancelled fingerprint answer is ignored', v.opens, 0)
  v.startFingerprintUnlock()
  eq('and starting fingerprint cancels face', v.facePam.aborts, 1)
  eq('never both PAM contexts at once', v.facePam.active && v.fingerprintPam.active, false)
}
{
  const v = presence(); v.facePam.succeeds = false; v.startFaceUnlock()
  eq('face PAM startup failure stops scanning', v.faceScanning, false)
  check('face PAM startup failure is reported', v.faceError.length > 0, '')
}
// Auto-arm order: FIDO2, then fingerprint, then face.
function arm(over) {
  const calls = []
  const v = Object.assign({ fidoReady: false, fidoUnlock: false, fingerprintReady: false, faceReady: false,
    fidoUnlocker: { refresh() {} },
    startFidoUnlock() { calls.push('fido') }, startFingerprintUnlock() { calls.push('fingerprint') },
    startFaceUnlock() { calls.push('face') } }, over)
  bind(v, 'Service.qml', ['armPresenceUnlock'])
  v.armPresenceUnlock()
  return calls.join()
}
eq('FIDO2 arms before fingerprint and face', arm({ fidoReady: true, fingerprintReady: true, faceReady: true }), 'fido')
eq('fingerprint arms before face', arm({ fingerprintReady: true, faceReady: true }), 'fingerprint')
eq('face arms when it is the only presence method', arm({ faceReady: true }), 'face')

function fido() {
  const f = { Model, ready: true, vault: { status: 'locked', isUnlocking: false, quickUnlockAvailable: true,
      accountId: 'synthetic-id', sshAuthSurfaceActive: true, forgotten: [],
      finishScrubRun() { return false }, heldOutput() { return Model.heldSecretRef('device-answer') },
      clearProcessCollectorSoon() {}, forgetHeldPassword(v) { this.forgotten.push(v) },
      refreshEnvelope() {}, newHeldName() { return 'fixture' },
      envelopeTool() { return '/synthetic/tool' }, envelopeAccount() { return { id: 'synthetic-id', server: 'https://synthetic.invalid' } } },
    scanning: false, authorized: false, failure: '', message: '', busyRetries: 0, startAfterProbe: false,
    startedAtMs: 0, abandonedAtMs: 0, busyRetryLimit: 15, busyFailureMs: 1500, busyWindowMs: 40000,
    noTouchMs: 20000, touchMessage: 'Touch', busyMessage: 'Busy', assertMode: 'envelope',
    assertProc: { running: false }, probeProc: { running: false }, assertStdout: { text: '' },
    busyRetryTimer: { restarts: 0, restart() { this.restarts++ }, stop() {} },
    legacyStored: false, target: null, unavailableReason() { return 'No usable key' },
    unlockTarget() { return this.target }, answers: [], unlocked(value) { this.answers.push(value) } }
  bind(f, 'FidoUnlock.qml', ['startUnlock', 'launchAssert', 'releaseSurface', 'cancelUnlock',
    'deviceStillBusy', 'retryAfterBusy', 'onAssertExited'])
  return f
}
{
  const f = fido(); f.startUnlock()
  eq('FIDO re-probes before signing after a replug', f.probeProc.running, true)
  eq('no assertion before the fresh probe', f.assertProc.running, false)
  f.launchAssert(); eq('missing key stops scanning', f.scanning, false)
  check('missing key is reported', f.failure.length > 0, '')
}
{
  const f = fido(); f.assertProc.running = true; f.scanning = true
  f.releaseSurface(); eq('closing retains the pending physical request', f.assertProc.running, true)
  eq('closing revokes its acceptance', f.scanning, false)
  f.onAssertExited(0); eq('late FIDO answer never unlocks', f.answers.length, 0)
  eq('late FIDO answer is forgotten', f.vault.forgotten.length, 1)
}
{
  const f = fido(); f.assertProc.running = true; f.startUnlock()
  eq('returning adopts the existing request', f.scanning, true)
  eq('returning does not start another probe', f.probeProc.running, false)
  f.onAssertExited(0); eq('an adopted successful request unlocks once', f.answers.length, 1)
}
{
  const f = fido(); f.scanning = true; f.assertProc.running = true; f.cancelUnlock()
  eq('cancelling stops assertion', f.assertProc.running, false)
  check('cancelling records the abandoned request', f.abandonedAtMs > 0, '')
  f.onAssertExited(0); eq('cancelled FIDO answer is discarded', f.answers.length, 0)
}
{
  const f = fido(); f.scanning = true; f.startedAtMs = Date.now(); f.abandonedAtMs = Date.now()
  f.onAssertExited(Model.fidoExitCodes().assert)
  eq('a busy device schedules retry', f.busyRetryTimer.restarts, 1)
  eq('busy retry is counted', f.busyRetries, 1)
  f.scanning = true; f.busyRetries = f.busyRetryLimit; f.onAssertExited(Model.fidoExitCodes().assert)
  eq('busy retries are bounded', f.busyRetryTimer.restarts, 1)
  check('exhausted retry reports a failure', f.failure.length > 0, '')
}
{
  const f = fido(); f.scanning = true; f.startedAtMs = Date.now() - 30000
  f.onAssertExited(Model.fidoExitCodes().assert)
  check('no touch has a specific error', f.failure.includes('No touch'), '')
  eq('no touch never unlocks', f.answers.length, 0)
}
done()
