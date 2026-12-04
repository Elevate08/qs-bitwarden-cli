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
const service = read('Service.qml')
const blockBody = (src, start) => {
  let depth = 0
  const open = src.indexOf('{', start)
  for (let i = open; i < src.length; i++) {
    if (src[i] === '{') depth++
    else if (src[i] === '}' && --depth === 0) return src.slice(open + 1, i)
  }
  return ''
}
function pamDevice(succeeds) {
  return { active: false, starts: 0, aborts: 0, succeeds,
    start() { this.starts++; this.active = this.succeeds; return this.succeeds },
    abort() { this.aborts++; this.active = false } }
}
const FACE_PREFLIGHT_OK = 'face_pam=1\nface_ready=1\nface_reason=ok\n'
// The fingerprint and face engine: one set of functions, a PamContext each.
function presence(over) {
  const v = Object.assign({ Model, PamResult: { Success: 0, MaxTries: 1 },
    fingerprintReady: true, faceReady: true, faceAvailable: true, fingerprintStored: true,
    status: 'locked', isUnlocking: false, sshAuthSurfaceActive: true, vaultEpoch: 1,
    fingerprintScanning: false, fingerprintAuthorized: false, fingerprintError: '', fingerprintMessage: '',
    faceScanning: false, faceAuthorized: false, faceError: '', faceMessage: '',
    facePreflightPending: false, facePamPreflightSeq: 0, faceAutoArmSuppressed: false,
    pamUnlockKind: 'fingerprint', pendingUnlockFrom: '',
    screenIsLocked: false, suspendLockPending: false, logoutPending: false, pinentryActive: false,
    opened: true, currentScreen: 'locked', sshApprovalPopupOpen: false, sshUnlockRequest: null,
    userName: 'synthetic-user', errorMessage: '',
    quickUnlockAvailable: true, accountId: 'synthetic-id', envelopeSummary: { fingerprint: true },
    opens: 0, openedFor: [], legacyLookups: [], depChecks: 0, unlocks: [], forgotten: [],
    fidoReady: false, fidoUnlock: false, fidoScanning: false,
    fidoUnlocker: { releases: 0, refreshes: 0, releaseSurface() { this.releases++ }, refresh() { this.refreshes++ } },
    fingerprintPam: pamDevice(true), facePam: pamDevice(true),
    facePamPreflightProc: { running: false, seq: 0, epoch: 0, command: null },
    keyringLookupMasterProc: { running: false }, activeSlot: 'default', newHeldName() { return 'fixture' },
    checkDependencies() { this.depChecks++ },
    openEnvelopeForPam(kind) { this.opens++; this.openedFor.push(kind) },
    startLegacyMasterLookup(kind) { this.legacyLookups.push(kind) },
    forgetHeldPassword(pw) { this.forgotten.push(pw) },
    clearProcessCollectorSoon() {},
    unlockVaultWithPassword(pw) { this.unlocks.push(pw) } }, over)
  v.root = v
  bind(v, 'Service.qml', ['pamContextFor', 'otherPamKind', 'pamText', 'startPamUnlock', 'launchPamConversation',
    'cancelPamUnlock', 'onPamResult', 'onPamPasswordRetrieved', 'beginFacePamPreflight', 'onFacePamPreflightExited',
    'presenceAutoArmBlocked', 'lockSurfaceShowing', 'armPresenceUnlock',
    'startFingerprintUnlock', 'cancelFingerprintUnlock', 'onFingerprintResult', 'onFingerprintPasswordRetrieved',
    'startFaceUnlock', 'cancelFaceUnlock', 'onFaceResult'])
  return v
}
function finishFacePreflight(v, exitCode = 0, raw = FACE_PREFLIGHT_OK) {
  v.facePamPreflightProc.running = false
  v.onFacePamPreflightExited(v.facePamPreflightProc.seq, v.facePamPreflightProc.epoch, exitCode, raw)
}
function startFaceActive(v) {
  v.startFaceUnlock()
  finishFacePreflight(v)
}

// Blocked states never launch PAM or preflight for either method.
for (const blocked of ['unavailable', 'unlocked', 'unlocking']) {
  for (const kind of ['fingerprint', 'face']) {
    const v = presence()
    if (blocked === 'unavailable') v[kind + 'Ready'] = false
    if (blocked === 'unlocked') v.status = 'unlocked'
    if (blocked === 'unlocking') v.isUnlocking = true
    v.startPamUnlock(kind)
    eq(kind + ' ' + blocked + ' never starts PAM', v.pamContextFor(kind).starts, 0)
    if (kind === 'face') eq('face ' + blocked + ' never starts preflight', v.facePreflightPending, false)
  }
}

// Fingerprint launches synchronously on its own PamContext.
{
  const v = presence(); v.startFingerprintUnlock(); v.startFingerprintUnlock()
  eq('one fingerprint PAM request while scanning', v.fingerprintPam.starts, 1)
  eq('fingerprint never touches the face PamContext', v.facePam.starts, 0)
  eq('fingerprint never runs face preflight', v.facePreflightPending, false)
  eq('fingerprint releases an outstanding FIDO surface', v.fidoUnlocker.releases, 1)
  v.onFingerprintResult(v.PamResult.Success)
  eq('fingerprint success opens the envelope once', v.opens, 1)
  eq('fingerprint opens as fingerprint', v.openedFor.join(), 'fingerprint')
  eq('fingerprint success is authorized', v.fingerprintAuthorized, true)
  eq('fingerprint sets pamUnlockKind', v.pamUnlockKind, 'fingerprint')
  eq('face state is untouched', v.faceAuthorized || v.faceScanning || v.facePreflightPending, false)
}

// Face runs preflight first, then launches facePam on success.
{
  const v = presence(); v.startFaceUnlock()
  eq('face waits on preflight before starting PAM', v.facePam.starts, 0)
  eq('face preflight is marked pending', v.facePreflightPending, true)
  eq('face preflight process started', v.facePamPreflightProc.running, true)
  eq('face preflight uses the model command', JSON.stringify(v.facePamPreflightProc.command),
    JSON.stringify(Model.facePamPreflightCommand()))
  eq('face releases an outstanding FIDO surface', v.fidoUnlocker.releases, 1)
  check('face shows checking status during preflight', v.faceMessage.includes('Checking face unlock'), v.faceMessage)
  const seq = v.facePamPreflightSeq
  v.startFaceUnlock()
  eq('duplicate start while facePreflightPending is ignored', v.facePamPreflightSeq, seq)
  eq('duplicate start during preflight does not launch PAM', v.facePam.starts, 0)
  finishFacePreflight(v)
  eq('preflight clears pending on completion', v.facePreflightPending, false)
  eq('face runs on its own PamContext after preflight', v.facePam.starts, 1)
  eq('face never touches the fingerprint PamContext', v.fingerprintPam.starts, 0)
  check('face asks to look at the camera', v.faceMessage.includes('Look at the camera'), v.faceMessage)
  v.startFaceUnlock()
  eq('one face PAM request while scanning', v.facePam.starts, 1)
  v.onFaceResult(v.PamResult.Success)
  eq('face success opens the envelope once', v.opens, 1)
  eq('through the shared way, as face', v.openedFor.join(), 'face')
  eq('face success is authorized', v.faceAuthorized, true)
  eq('and remembered for the legacy fallback', v.pamUnlockKind, 'face')
  eq('fingerprint state is untouched', v.fingerprintAuthorized || v.fingerprintScanning, false)
}

// Preflight rejections mark face unavailable, report reason, refresh deps, and never start facePam.
for (const [label, exitCode, raw, reason] of [
  ['non-zero exit', 1, '', ''],
  ['symlink', 0, 'face_pam=1\nface_ready=0\nface_reason=symlink\n', 'symlink'],
  ['wrong owner', 0, 'face_pam=1\nface_ready=0\nface_reason=owner\n', 'owner'],
]) {
  const v = presence(); v.startFaceUnlock()
  finishFacePreflight(v, exitCode, raw)
  eq('preflight rejection (' + label + '): faceAvailable cleared', v.faceAvailable, false)
  eq('preflight rejection (' + label + '): pending cleared', v.facePreflightPending, false)
  eq('preflight rejection (' + label + '): message cleared', v.faceMessage, '')
  eq('preflight rejection (' + label + '): faceError set', v.faceError, Model.facePamUnavailableNote(reason))
  eq('preflight rejection (' + label + '): checkDependencies called', v.depChecks, 1)
  eq('preflight rejection (' + label + '): facePam never started', v.facePam.starts, 0)
}

// Preflight success is still dropped if the surface or lock eligibility changed mid-flight.
for (const [label, mutate] of [
  ['faceReady false', v => { v.faceReady = false }],
  ['unlocked', v => { v.status = 'unlocked' }],
  ['unlocking', v => { v.isUnlocking = true }],
  ['panel closed', v => { v.opened = false }],
  ['left lock screen', v => { v.currentScreen = 'settings' }],
  ['screen locked', v => { v.screenIsLocked = true }],
  ['suspend pending', v => { v.suspendLockPending = true }],
  ['logout pending', v => { v.logoutPending = true }],
  ['pinentry active', v => { v.pinentryActive = true }],
]) {
  const v = presence(); v.startFaceUnlock()
  mutate(v)
  finishFacePreflight(v)
  eq('preflight ineligible (' + label + '): facePam never starts', v.facePam.starts, 0)
  eq('preflight ineligible (' + label + '): faceMessage cleared', v.faceMessage, '')
}

// Cancelling during preflight or bumping epoch drops late preflight completion.
{
  const v = presence(); v.startFaceUnlock()
  const staleSeq = v.facePamPreflightProc.seq
  const staleEpoch = v.facePamPreflightProc.epoch
  v.cancelFaceUnlock()
  eq('cancel during preflight stops probe process', v.facePamPreflightProc.running, false)
  eq('cancel during preflight clears pending flag', v.facePreflightPending, false)
  eq('cancel during preflight clears checking message', v.faceMessage, '')
  v.onFacePamPreflightExited(staleSeq, staleEpoch, 0, FACE_PREFLIGHT_OK)
  eq('late preflight after cancel never starts facePam', v.facePam.starts, 0)
  v.onFacePamPreflightExited(staleSeq, staleEpoch, 1, '')
  eq('late failing preflight after cancel does not flip faceAvailable', v.faceAvailable, true)
  eq('late failing preflight after cancel does not call checkDependencies', v.depChecks, 0)
}
{
  const v = presence(); v.startFaceUnlock()
  const seq = v.facePamPreflightProc.seq
  const staleEpoch = v.facePamPreflightProc.epoch
  v.vaultEpoch += 1
  v.onFacePamPreflightExited(seq, staleEpoch, 0, FACE_PREFLIGHT_OK)
  eq('stale epoch preflight never starts facePam', v.facePam.starts, 0)
}

// Duplicate startPamUnlock while already Authorized is ignored (Required #12).
{
  const fp = presence({ fingerprintAuthorized: true })
  fp.startFingerprintUnlock()
  eq('fingerprint start ignored while already authorized', fp.fingerprintPam.starts, 0)
  eq('fingerprint remains authorized', fp.fingerprintAuthorized, true)

  const face = presence({ faceAuthorized: true })
  face.startFaceUnlock()
  eq('face start ignored while already authorized (no preflight)', face.facePreflightPending, false)
  eq('face start ignored while already authorized (seq unchanged)', face.facePamPreflightSeq, 0)
  eq('face start ignored while already authorized (no PAM)', face.facePam.starts, 0)
  eq('face remains authorized', face.faceAuthorized, true)
}

// PAM failures report useful per-method errors and never read an envelope.
for (const result of [1, 2]) {
  const fp = presence(); fp.startFingerprintUnlock(); fp.onFingerprintResult(result)
  eq('fingerprint PAM failure ' + result + ' never reads an envelope', fp.opens, 0)
  check('fingerprint PAM failure ' + result + ' has a useful error', /fingerprint/i.test(fp.fingerprintError), fp.fingerprintError)
  eq('fingerprint failure leaves faceError alone', fp.faceError, '')
  eq('fingerprint PAM failure ' + result + ' remains unauthorized', fp.fingerprintAuthorized, false)

  const face = presence(); startFaceActive(face); face.onFaceResult(result)
  eq('face PAM failure ' + result + ' never reads an envelope', face.opens, 0)
  check('face PAM failure ' + result + ' has a useful error', /face/i.test(face.faceError), face.faceError)
  eq('face failure leaves fingerprintError alone', face.fingerprintError, '')
  eq('face PAM failure ' + result + ' remains unauthorized', face.faceAuthorized, false)
}

// Abandoned scans (cancel, surface closed, unlocked elsewhere) discard late PAM success.
for (const abandoned of ['cancel', 'closed', 'locked elsewhere']) {
  for (const kind of ['fingerprint', 'face']) {
    const v = presence()
    if (kind === 'face') startFaceActive(v)
    else v.startFingerprintUnlock()
    if (abandoned === 'cancel') v.cancelPamUnlock(kind)
    if (abandoned === 'closed') v.sshAuthSurfaceActive = false
    if (abandoned === 'locked elsewhere') v.status = 'unlocked'
    v.onPamResult(kind, v.PamResult.Success)
    eq(kind + ' ' + abandoned + ': late PAM success never reads a password', v.opens, 0)
    eq(kind + ' ' + abandoned + ': late PAM success is unauthorized', v[kind + 'Authorized'], false)
  }
}

// Readiness flipping false mid-flight rejects both onPamResult and onPamPasswordRetrieved (Critical #4).
for (const kind of ['fingerprint', 'face']) {
  const r = presence()
  if (kind === 'face') startFaceActive(r)
  else r.startFingerprintUnlock()
  r[kind + 'Ready'] = false
  r.onPamResult(kind, r.PamResult.Success)
  eq(kind + ' mid-flight !Ready: onPamResult never opens envelope', r.opens, 0)
  eq(kind + ' mid-flight !Ready: onPamResult stays unauthorized', r[kind + 'Authorized'], false)
  eq(kind + ' mid-flight !Ready: scanning cleared', r[kind + 'Scanning'], false)

  const p = presence()
  p[kind + 'Authorized'] = true
  p[kind + 'Ready'] = false
  const held = Model.heldSecretRef('mid-flight-' + kind)
  p.onPamPasswordRetrieved(kind, held)
  eq(kind + ' mid-flight !Ready: onPamPasswordRetrieved never unlocks', p.unlocks.length, 0)
  eq(kind + ' mid-flight !Ready: onPamPasswordRetrieved clears Authorized', p[kind + 'Authorized'], false)
  check(kind + ' mid-flight !Ready: held secret is forgotten', p.forgotten.includes(held), p.forgotten.join())
}

// Mutual exclusion between fingerprint and face (including during face preflight).
{
  const v = presence(); v.startFingerprintUnlock(); v.startFaceUnlock()
  eq('starting face cancels a running fingerprint scan', v.fingerprintPam.aborts, 1)
  eq('the fingerprint scan stops', v.fingerprintScanning, false)
  eq('face enters preflight', v.facePreflightPending, true)
  v.onFingerprintResult(v.PamResult.Success)
  eq('the cancelled fingerprint answer is ignored', v.opens, 0)
  finishFacePreflight(v)
  eq('face scans after preflight', v.faceScanning, true)
  v.startFingerprintUnlock()
  eq('starting fingerprint cancels active face scan', v.facePam.aborts, 1)
  eq('face stops scanning', v.faceScanning, false)
  eq('never both PAM contexts at once', v.facePam.active && v.fingerprintPam.active, false)
}
{
  const v = presence(); v.startFaceUnlock()
  const preSeq = v.facePamPreflightProc.seq
  const preEpoch = v.facePamPreflightProc.epoch
  v.startFingerprintUnlock()
  eq('starting fingerprint cancels pending face preflight', v.facePreflightPending, false)
  eq('face preflight process stopped', v.facePamPreflightProc.running, false)
  eq('fingerprint begins scanning', v.fingerprintScanning, true)
  v.onFacePamPreflightExited(preSeq, preEpoch, 0, FACE_PREFLIGHT_OK)
  eq('cancelled face preflight cannot preempt fingerprint', v.facePam.starts, 0)
}

// PAM startup failure reports error and clears scanning for both methods.
{
  const fp = presence(); fp.fingerprintPam.succeeds = false; fp.startFingerprintUnlock()
  eq('fingerprint PAM startup failure stops scanning', fp.fingerprintScanning, false)
  check('fingerprint PAM startup failure is reported', fp.fingerprintError.length > 0, '')

  const face = presence(); face.facePam.succeeds = false; startFaceActive(face)
  eq('face PAM startup failure stops scanning', face.faceScanning, false)
  check('face PAM startup failure is reported', face.faceError.length > 0, '')
}

// Auto-arm priority (fido -> fingerprint -> face), passive face suppression, and blocking guards (Critical #3).
function arm(over) {
  const calls = []
  const v = Object.assign({ fidoReady: false, fidoUnlock: false, fidoScanning: false,
    fingerprintReady: false, fingerprintScanning: false, fingerprintAuthorized: false,
    faceReady: false, faceScanning: false, faceAuthorized: false, facePreflightPending: false,
    faceAutoArmSuppressed: false, presenceMethodShown: '', screenIsLocked: false, suspendLockPending: false,
    logoutPending: false, pinentryActive: false, opened: true, currentScreen: 'locked',
    sshApprovalPopupOpen: false, sshUnlockRequest: null,
    fidoUnlocker: { refresh() {} },
    startFidoUnlock() { calls.push('fido') },
    startFingerprintUnlock() { calls.push('fingerprint') },
    startFaceUnlock() { calls.push('face') } }, over)
  bind(v, 'Service.qml', ['presenceAutoArmBlocked', 'lockSurfaceShowing', 'armPresenceUnlock'])
  v.armPresenceUnlock()
  return calls.join()
}
eq('FIDO2 arms before fingerprint and face', arm({ fidoReady: true, fingerprintReady: true, faceReady: true }), 'fido')
eq('fingerprint arms before face', arm({ fingerprintReady: true, faceReady: true }), 'fingerprint')
eq('face arms when it is the only presence method', arm({ faceReady: true }), 'face')

eq('passive face auto-arm is suppressed after lockVault()', arm({ faceReady: true, faceAutoArmSuppressed: true }), '')
eq('fingerprint is unaffected by faceAutoArmSuppressed',
  arm({ fingerprintReady: true, faceReady: true, faceAutoArmSuppressed: true }), 'fingerprint')
eq('FIDO2 is unaffected by faceAutoArmSuppressed',
  arm({ fidoReady: true, faceReady: true, faceAutoArmSuppressed: true }), 'fido')
for (const shown of ['password', 'pin', 'manual']) {
  eq('face does not auto-arm behind a form showing ' + shown,
    arm({ faceReady: true, presenceMethodShown: shown }), '')
}
eq('passive face auto-arm is suppressed on unsolicited sshUnlockRequest',
  arm({ faceReady: true, sshUnlockRequest: { id: 'req-1' } }), '')
eq('fingerprint still arms on sshUnlockRequest',
  arm({ fingerprintReady: true, faceReady: true, sshUnlockRequest: { id: 'req-1' } }), 'fingerprint')
eq('passive face auto-arm is suppressed on sshApprovalPopupOpen',
  arm({ faceReady: true, opened: false, currentScreen: 'main', sshApprovalPopupOpen: true }), '')
eq('fingerprint still arms on sshApprovalPopupOpen',
  arm({ fingerprintReady: true, faceReady: true, opened: false, currentScreen: 'main', sshApprovalPopupOpen: true }), 'fingerprint')

for (const [label, over] of [
  ['screenIsLocked', { screenIsLocked: true }],
  ['suspendLockPending', { suspendLockPending: true }],
  ['logoutPending', { logoutPending: true }],
  ['pinentryActive', { pinentryActive: true }],
  ['panel closed', { opened: false, sshApprovalPopupOpen: false }],
  ['non-locked screen', { currentScreen: 'main', sshApprovalPopupOpen: false }],
]) {
  eq('all presence auto-arm blocked when ' + label,
    arm(Object.assign({ fidoReady: true, fingerprintReady: true, faceReady: true }, over)), '')
}

for (const busy of ['faceScanning', 'faceAuthorized', 'facePreflightPending',
  'fingerprintScanning', 'fingerprintAuthorized', 'fidoScanning']) {
  eq('armPresenceUnlock does not preempt active ' + busy,
    arm({ fidoReady: true, fingerprintReady: true, faceReady: true, [busy]: true }), '')
}

// facePam configDirectory, onPamMessage interactive-prompt abort, and guarded onError.
{
  const facePamStart = service.indexOf('id: facePam\n')
  const facePamBlock = blockBody(service, service.lastIndexOf('PamContext {', facePamStart))
  check('facePam pins configDirectory to Model.facePamDir()',
    /configDirectory:\s*Model\.facePamDir\(\)/.test(facePamBlock) && Model.facePamDir() === '/etc/pam.d', facePamBlock)
  check('facePam sets config to Model.facePamService()',
    /config:\s*Model\.facePamService\(\)/.test(facePamBlock) && Model.facePamService() === 'qs-bitwarden-face', facePamBlock)

  const onPamMsgBody = blockBody(facePamBlock, facePamBlock.indexOf('onPamMessage:'))
  const runPamMsg = new Function('root', 'responseRequired', onPamMsgBody)
  const m1 = { faceScanning: true, faceMessage: 'Look', faceError: '', cancels: 0, cancelFaceUnlock() { this.cancels++ } }
  runPamMsg(m1, false)
  eq('onPamMessage ignores informational message without responseRequired', m1.cancels, 0)
  const m2 = { faceScanning: false, faceMessage: 'stale', faceError: '', cancels: 0, cancelFaceUnlock() { this.cancels++ } }
  runPamMsg(m2, true)
  eq('onPamMessage ignores prompt when not scanning', m2.cancels, 0)
  const m3 = { faceScanning: true, faceMessage: 'Look', faceError: '', cancels: 0, cancelFaceUnlock() { this.cancels++ } }
  runPamMsg(m3, true)
  eq('onPamMessage aborts interactive prompt during face scan', m3.cancels, 1)
  eq('onPamMessage clears faceMessage', m3.faceMessage, '')
  check('onPamMessage records interactive-input error in faceError', /interactive input/i.test(m3.faceError), m3.faceError)

  const onErrBody = blockBody(facePamBlock, facePamBlock.indexOf('onError:'))
  const runErr = new Function('root', 'error', onErrBody)
  const e1 = { faceScanning: false, faceAuthorized: true, faceMessage: 'keep', faceError: 'keep-err' }
  runErr(e1, 1)
  eq('onError is a no-op when faceScanning is false (preserves error)', e1.faceError, 'keep-err')
  eq('onError is a no-op when faceScanning is false (preserves authorized)', e1.faceAuthorized, true)
  const e2 = { faceScanning: true, faceAuthorized: true, faceMessage: 'Look', faceError: '' }
  runErr(e2, 1)
  eq('onError clears faceScanning when active', e2.faceScanning, false)
  eq('onError clears faceAuthorized when active', e2.faceAuthorized, false)
  eq('onError clears faceMessage when active', e2.faceMessage, '')
  check('onError writes faceError when active', e2.faceError.length > 0, e2.faceError)
}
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
// A lock from elsewhere (`bw lock` in a terminal) shows the lock screen
// without a glance unlocking it again, as after lockVault().
{
  const v = { Model, status: 'unlocked', currentScreen: 'main', faceAutoArmSuppressed: false,
    statusCheckAuthoritative: true, isLoading: false, sshAuthSurfaceActive: true, session: '',
    userEmail: '', loginEmail: 'a@example.test', accountId: '', accountServer: '',
    epochOperationIsStale() { return false }, authAttemptInFlight() { return false },
    noteActiveAccount() {}, Qt: { callLater() {} }, followVaultClosedInSshAgent() {},
    vaultStatePresent() { return false }, focusAppropriateField() {}, prepareUnlock() {},
    armPresenceUnlock() { this.armedSuppressed = this.faceAutoArmSuppressed } }
  bind(v, 'Service.qml', ['onStatusFinished'])
  v.onStatusFinished(JSON.stringify({ status: 'locked', userEmail: 'a@example.test' }))
  eq('external lock reaches the lock screen', v.currentScreen, 'locked')
  eq('external lock suppresses face before re-arming', v.armedSuppressed, true)
}
done()
