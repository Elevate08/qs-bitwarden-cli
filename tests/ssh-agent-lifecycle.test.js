#!/usr/bin/env node
// The vault's lifecycle drives the companion's: on lock, deny first, cancel
// work, drop private keys, keep the public projection, and never wait on the
// companion.
//
//   node tests/ssh-agent-lifecycle.test.js

const { createSuite, loadModule, readPluginSource, functionBody } = require("./harness")
const path = require("path")

const Model = loadModule()

const { check, eq, done } = createSuite("ssh-agent-lifecycle")

const ctx = extra => Object.assign({
  enabled: true, helperReady: true, loggedIn: true,
  unlocked: true, loading: false, hasPublicCache: true
}, extra || {})

// -------------------------------------------------------------------------
// The state table from the design, as one function
// -------------------------------------------------------------------------

eq("the feature off is its own state", Model.sshAgentVaultState(ctx({ enabled: false })), "disabled")
eq("a stopped companion is disabled too", Model.sshAgentVaultState(ctx({ helperReady: false })), "disabled")
eq("no account is logged out", Model.sshAgentVaultState(ctx({ loggedIn: false })), "logged-out")
eq("a load in flight is loading", Model.sshAgentVaultState(ctx({ loading: true })), "loading")
eq("an unlocked vault with keys is unlocked", Model.sshAgentVaultState(ctx()), "unlocked")
eq("locked with a cache keeps the cache",
  Model.sshAgentVaultState(ctx({ unlocked: false })), "locked-cached")
eq("locked before any load is empty",
  Model.sshAgentVaultState(ctx({ unlocked: false, hasPublicCache: false })), "locked-empty")

// Logged out outranks everything below it: an account change must not leave a
// public projection behind just because one was loaded a moment ago.
eq("logged out outranks a stale cache",
  Model.sshAgentVaultState(ctx({ loggedIn: false, hasPublicCache: true })), "logged-out")
eq("disabled outranks logged out",
  Model.sshAgentVaultState(ctx({ enabled: false, loggedIn: false })), "disabled")

// -------------------------------------------------------------------------
// Lifecycle transitions
// -------------------------------------------------------------------------

const at = (event, extra) => Model.sshAgentLifecycleTransition(event, ctx(extra))

// A lock denies first and asks for an acknowledgment it will not wait on.
const lock = at("lock", { loadActive: true })
check("lock tells the companion to lock",
  lock.controlLines.indexOf(Model.sshAgentVaultLockedLine(ctx().epoch || 0)) >= 0
    || lock.controlLines.some(l => l.indexOf('"vault_locked"') >= 0),
  JSON.stringify(lock.controlLines))
eq("lock cancels an in-flight load", lock.cancelLoad, true)
eq("lock starts no new load", lock.startLoad, false)
eq("lock waits for an acknowledgment", lock.awaitLockAck, true)
eq("lock keeps the public projection", lock.clearPublic, false)
eq("lock does not stop the helper", lock.stopHelper, false)
eq("the acknowledgment wait is bounded at two seconds", Model.sshAgentLockAckTimeoutMs(), 2000)

// Screen lock and suspend are locks. They are listed separately so the table
// says so, rather than leaving it to a reader to infer from the panel.
for (const event of ["screen-lock", "suspend"]) {
  const t = at(event, { loadActive: true })
  eq(`${event} locks the companion`, t.awaitLockAck, true)
  eq(`${event} cancels an in-flight load`, t.cancelLoad, true)
  eq(`${event} keeps the public projection`, t.clearPublic, false)
  check(`${event} sends the same line a lock does`,
    JSON.stringify(t.controlLines) === JSON.stringify(lock.controlLines), JSON.stringify(t.controlLines))
}

// Logout and account change clear the public projection too.
for (const event of ["logout", "account-change"]) {
  const t = at(event, { loadActive: true })
  eq(`${event} clears the public projection`, t.clearPublic, true)
  eq(`${event} cancels an in-flight load`, t.cancelLoad, true)
  check(`${event} tells the companion the account is gone`,
    t.controlLines.some(l => l.indexOf('"vault_logged_out"') >= 0), JSON.stringify(t.controlLines))
  check(`${event} does not merely lock`,
    !t.controlLines.some(l => l.indexOf('"vault_locked"') >= 0), JSON.stringify(t.controlLines))
  eq(`${event} waits for no acknowledgment`, t.awaitLockAck, false)
  // The companion moves its epoch on with the logout; a panel that did not
  // started the next load at that same epoch, which was refused as stale.
  eq(`${event} moves the panel's epoch on with the companion's`, t.advanceEpoch, true)
  eq(`${event} with no live helper leaves the epoch alone`,
    Model.sshAgentLifecycleTransition(event, ctx({ helperReady: false })).advanceEpoch, false)
}
eq("a lock leaves the epoch to the next load", lock.advanceEpoch, false)

// Unlock and sync both ride the panel's existing read.
for (const event of ["unlock", "sync"]) {
  const t = at(event)
  eq(`${event} starts a key load`, t.startLoad, true)
  eq(`${event} clears nothing`, t.clearPublic, false)
  eq(`${event} sends no lifecycle line`, t.controlLines.length, 0)
}

// Startup into a vault the keyring already unlocked. A freshly started
// companion is in "locked, no cache yet" while the panel is unlocked, so
// startup is not evidence that the vault is locked.
const startup = at("startup", { unlocked: true, hasPublicCache: false })
eq("starting beside a remembered session loads keys", startup.startLoad, true)
const startupLocked = at("startup", { unlocked: false, hasPublicCache: false })
eq("starting into a locked vault loads nothing", startupLocked.startLoad, false)

// Disabling stops the companion outright; its socket and FIFO go with it.
const disabled = at("disable", { loadActive: true })
eq("disabling stops the helper", disabled.stopHelper, true)
eq("disabling cancels an in-flight load", disabled.cancelLoad, true)
eq("disabling clears the public projection", disabled.clearPublic, true)

const shutdown = at("shutdown", { loadActive: true })
eq("panel shutdown stops the helper", shutdown.stopHelper, true)
eq("panel shutdown cancels an in-flight load", shutdown.cancelLoad, true)

// Nothing is asked of a companion that is not there to answer.
for (const event of ["lock", "logout", "unlock", "sync", "screen-lock", "suspend"]) {
  const t = Model.sshAgentLifecycleTransition(event, ctx({ enabled: false, helperReady: false }))
  eq(`${event} sends nothing while disabled`, t.controlLines.length, 0)
  eq(`${event} starts no load while disabled`, t.startLoad, false)
  eq(`${event} waits for nothing while disabled`, t.awaitLockAck, false)
}

// A helper that has not finished its handshake cannot be sent lifecycle lines,
// but a lock must still cancel local work rather than quietly doing nothing.
const lockNoHelper = Model.sshAgentLifecycleTransition("lock", ctx({ helperReady: false, loadActive: true }))
eq("a lock with no live helper still cancels local work", lockNoHelper.cancelLoad, true)
eq("a lock with no live helper waits for no acknowledgment", lockNoHelper.awaitLockAck, false)

// -------------------------------------------------------------------------
// The panel's own lock is never blocked by the companion
// -------------------------------------------------------------------------

// The panel is three QML files now -- the SSH settings sections and the
// approval screen have their own. A check that reads only the largest one
// silently narrows as markup moves out of it.
const panelSrc = ["Panel.qml", "SshAgentSettings.qml", "SshApprovalScreen.qml"]
  .map(readPluginSource)
  .join("\n")
const lockVault = panelSrc.slice(panelSrc.indexOf("function lockVault()"),
  panelSrc.indexOf("function lockVault()") + 1400)

check("locking runs bw lock without waiting on the companion",
  /requestBwLock\(\)/.test(lockVault) && !/await|\.wait\(/.test(lockVault)
    && /lockProc\.running = true/.test(panelSrc.slice(panelSrc.indexOf("function runBwLockStep()"),
      panelSrc.indexOf("function runBwLockStep()") + 600)),
  lockVault.slice(0, 300))

check("a lock acknowledgment timeout kills the helper",
  /id: sshAgentLockAckTimer\s+interval: Model\.sshAgentLockAckTimeoutMs\(\)[\s\S]{0,200}?onTriggered:[\s\S]{0,200}?sshAgentProc\.running = false/
    .test(panelSrc),
  "no acknowledgment timeout kills the helper within the model's bound")
// The approvals' takedown as written, over a stand-in that records every
// function it calls: an unlock started since the lock, a message and the
// panel are not its to touch. A card held for an unlock goes too: its request
// was refused before the ack, and this one was promoted (its approval is the
// one taken down), so nothing behind it would answer.
const ackTakedown = (() => {
  const calls = []
  const state = { sshPrompt: { requestId: 7 }, sshPromptQueue: [{ requestId: 8 }], sshPromptRaw: {}, sshPromotedOldId: 6,
    sshPromotedRaw: {}, sshPromotedAmbiguous: true, sshUnlockRequest: { requestId: 6 }, sshUnlockRaw: {}, sshUnlockQueue: [{ requestId: 9 }],
    sshPromptOpenedPanel: true, currentScreen: "locked", screenBeforeSshApproval: "main", opened: true,
    errorMessage: "Bitwarden did not lock", isUnlocking: true, unlockSubmitted: true }
  const v = new Proxy(state, { has: (t, k) => typeof k === "string",
    get: (t, k) => k === "root" ? v : k in t ? t[k] : (typeof k === "string" ? () => { calls.push(k) } : undefined) })
  const fn = functionBody(panelSrc, "dropRefusedSshApprovals")
  if (fn) new Function("scope", "with (scope) {\n" + fn + "\ndropRefusedSshApprovals() }")(v)
  return fn !== "" && calls.join() === "stopSshNotifyFallback" && state.sshPrompt === null && state.sshPromptQueue.length === 0
    && state.sshUnlockRequest === null && state.sshUnlockQueue.length === 0
    && state.errorMessage === "Bitwarden did not lock" && state.isUnlocking && state.unlockSubmitted && state.opened
})()
check("a locked acknowledgment stops the timer, and takes down the cards (a promoted unlock card too) and grants from before it and nothing else (a helper that stops takes its grants too)",
  /"locked"[\s\S]{0,300}?sshAgentLockAckTimer\.stop\(\)\s*dropRefusedSshApprovals\(\)\s*root\.sshGrantsAnnounced = \[\]/.test(panelSrc)
    && /if \(!sshAgentGateOpen\) \{\s*(?:\/\/[^\n]*\s*)*root\.sshGrantsAnnounced = \[\]/.test(panelSrc) && ackTakedown,
  "the locked acknowledgment never stops the kill timer, leaves refused approvals and dropped grants on screen, or ends an unlock")

check("the panel's epoch follows the companion's past a logout",
  /function applySshAgentLifecycle\(event\)[\s\S]{0,700}?if \(action\.advanceEpoch\) sshAgentEpoch \+= 1/.test(panelSrc),
  "the next load after a logout reuses an epoch the companion has passed")
check("logout tells the companion the account is gone",
  /function logoutAccount\(\)[\s\S]{0,900}?applySshAgentLifecycle\("logout"\)/.test(panelSrc),
  "logoutAccount never notifies the companion")
// The vault closed under the panel: `bw status` says locked or logged out (a
// `bw lock` or `bw logout` in a terminal, or a failed check), or the vault
// helper died with the session key. The panel used to drop its own state and
// leave the companion signing with the vault's keys.
const statusFinished = functionBody(panelSrc, "onStatusFinished")
check("a status check that fails tells the companion before the vault goes",
  /if \(!st\) \{\s*cancelAuthPrewarm\(\)\s*followVaultClosedInSshAgent\("unauthenticated"\)/.test(statusFinished),
  statusFinished)
check("a vault bw reports locked locks the companion before the vault goes",
  /\} else if \(st\.locked\) \{\s*followVaultClosedInSshAgent\("locked"\)\s*if \(vaultStatePresent\(\)\)/.test(statusFinished),
  statusFinished)
check("an account bw reports logged out logs the companion out before the vault goes",
  /\} else \{\s*cancelAuthPrewarm\(\)\s*followVaultClosedInSshAgent\("unauthenticated"\)\s*if \(vaultStatePresent\(\)\)/.test(statusFinished),
  statusFinished)
const followClosed = functionBody(panelSrc, "followVaultClosedInSshAgent")
check("a vault found locked is a lock for the companion, only if it was open",
  /next === "locked" && status === "unlocked"\) applySshAgentLifecycle\("lock"\)/.test(followClosed), followClosed)
check("an account found logged out is a logout for the companion, from either signed-in state",
  /next === "unauthenticated" && \(status === "unlocked" \|\| status === "locked"\)\) applySshAgentLifecycle\("logout"\)/
    .test(followClosed), followClosed)
check("an unlock refused as not logged in drops the companion's public keys too",
  /"not logged in"\) !== -1\) \{\s*followVaultClosedInSshAgent\("unauthenticated"\)\s*status = "unauthenticated"/
    .test(functionBody(panelSrc, "onUnlockOutput")), functionBody(panelSrc, "onUnlockOutput").slice(-600))

// Every way the panel stops being unlocked reaches the companion. A new one
// that does not is the bug above again, so each assignment must sit in a
// function that tells it (directly or through a function that does), or be
// named here with the reason it need not.
{
  const service = readPluginSource("Service.qml")
  const tells = /applySshAgentLifecycle\(|lockVault\(\)|leaveActiveAccount\(\)|followVaultClosedInSshAgent\(/
  const exempt = {
    // The second half of logoutAccount(), which sent the logout.
    finishLogoutIfReady: true
  }
  const leaving = /\bstatus = "(locked|unauthenticated)"/g
  let m
  while ((m = leaving.exec(service)) !== null) {
    const before = service.slice(0, m.index)
    const start = before.lastIndexOf("  function ")
    const name = (/function (\w+)\(/.exec(service.slice(start)) || [])[1]
    if (name === "lockVault" || exempt[name]) continue
    check(`${name}() tells the companion when it sets ${m[0]}`, tells.test(service.slice(start, m.index)),
      service.slice(start, m.index).slice(-400))
  }
}

check("screen lock and suspend reach the companion through the lock path",
  /function onScreenLockState[\s\S]{0,400}?lockVault\(\)/.test(panelSrc)
    && /function onSleepSignal[\s\S]{0,900}?lockVault\(\)/.test(panelSrc),
  "screen lock or suspend does not lock the vault")

check("the gate opening arms a startup load",
  /onSshAgentGateOpenChanged[\s\S]{0,1400}?sshAgentStartupLoadTimer\.restart\(\)/.test(panelSrc),
  "the gate opening never arms a startup load")
check("the startup load happens once per vault epoch, not once per edge",
  /function maybeStartupLoad\(\)[\s\S]{0,1200}?sshAgentLoadedForVaultEpoch === root\.vaultEpoch/.test(panelSrc),
  "nothing stops the startup load repeating")
// On a shell restart the handshake and the first `bw status` race, so waiting
// on only one of them loses the load whenever the other is second.
check("both edges of the startup race trigger the load",
  /id: sshAgentStartupLoadTimer[\s\S]{0,200}?maybeStartupLoad\(\)/.test(panelSrc)
    && /onStatusChanged:[\s\S]{0,200}?maybeStartupLoad\(\)/.test(panelSrc),
  "only one edge triggers the startup load")

// The lock acknowledgment is what stops the kill timer, so it has to be
// consumed wherever the companion's messages are handled.
const messageHandler = panelSrc.slice(
  panelSrc.indexOf("function onSshAgentMessage(message)"),
  panelSrc.indexOf("function syncSshAgentSupervision()"))
check("a failed load is not treated as a lock acknowledgment",
  /message\.type === "load_failed"/.test(messageHandler)
    && !/"load_failed"[\s\S]{0,200}sshAgentLockAckTimer\.stop/.test(messageHandler),
  "load_failed must not stop the lock-ack timer; that timer is for vault_locked")
check("a failed load clears the startup-load guard so an unlocked vault can retry",
  /load_failed[\s\S]{0,500}sshAgentLoadedForVaultEpoch = -1/.test(messageHandler)
    && /load_failed[\s\S]{0,700}maybeStartupLoad\(\)/.test(messageHandler),
  "without clearing the epoch, maybeStartupLoad refuses a second attempt")
check("a load_failed for an older load is ignored",
  /message\.type === "load_failed"[\s\S]{0,400}?message\.epoch !== root\.sshAgentEpoch\) return[\s\S]{0,200}?sshAgentLoadFailStreak \+= 1/.test(messageHandler),
  "a stale failure clears the epoch a newer load already marked")
const startupLoad = panelSrc.slice(panelSrc.indexOf("function maybeStartupLoad()"),
  panelSrc.indexOf("onStatusChanged:", panelSrc.indexOf("function maybeStartupLoad()")))
check("a startup load waits for a nonce instead of spending the attempt without one",
  /isValidLoadId\(sshAgentNextLoadId\)[\s\S]{0,120}?return/.test(startupLoad)
    && startupLoad.indexOf("isValidLoadId") < startupLoad.indexOf("sshAgentLoadedForVaultEpoch = root.vaultEpoch"),
  startupLoad)
check("a nonce arriving picks up a load that was waiting for it",
  /function onSshAgentLoadIdRead\(raw\)[\s\S]{0,300}?maybeStartupLoad\(\)/.test(panelSrc),
  "nothing resumes the load once the nonce is ready")
check("an answered identity listing takes its prompt down",
  /request_cancelled[\s\S]{0,900}?reason === "released"[\s\S]{0,600}?list-identities[\s\S]{0,300}?if \(!listingAnswered\) return/.test(messageHandler),
  "a released listing is answered, not re-raised as an approval, so the prompt must close")
check("a failed load retries once, not in a loop",
  /property int sshAgentLoadFailStreak/.test(panelSrc)
    && /sshAgentLoadFailStreak \+= 1/.test(messageHandler)
    && /sshAgentLoadFailStreak === 1/.test(messageHandler),
  "a persistently bad FIFO must not relaunch the item list forever")
check("a successful load or a new helper clears the fail streak",
  /keys_loaded[\s\S]{0,600}sshAgentLoadFailStreak = 0/.test(messageHandler)
    && /onSshAgentGateOpenChanged[\s\S]{0,900}sshAgentLoadFailStreak = 0/.test(panelSrc)
    && /function dropVaultState\(\)[\s\S]{0,1200}sshAgentLoadFailStreak = 0/.test(panelSrc),
  "a later sync after recovery would inherit a spent retry")

// Disabling stops the helper via the supervisor, outside the lifecycle table,
// so the projection must be cleared explicitly.
check("disabling the feature clears the public projection",
  /onSshAgentEnabledChanged[\s\S]{0,700}?applySshAgentLifecycle\("disable"\)/.test(panelSrc),
  "disabling never applies the disable transition")

// A restarted helper is empty even if the vault epoch did not move.
check("a new helper is always eligible for a load",
  /onSshAgentGateOpenChanged[\s\S]{0,700}?sshAgentLoadedForVaultEpoch = -1/.test(panelSrc),
  "a restarted helper inherits the old load bookkeeping and never loads")
check("a departed helper's key count is not left standing",
  /onSshAgentGateOpenChanged[\s\S]{0,700}?sshAgentKeyCount = 0/.test(panelSrc),
  "the panel keeps reporting keys a dead helper no longer holds")

// -------------------------------------------------------------------------
// Control lines
// -------------------------------------------------------------------------

eq("revoke_grants is a versioned v1 line", Model.sshAgentRevokeGrantsLine(),
  JSON.stringify({ v: 1, type: "revoke_grants" }) + "\n")

for (const line of [Model.sshAgentVaultLockedLine(3), Model.sshAgentLoggedOutLine(),
                    Model.sshAgentRevokeGrantsLine()]) {
  check("no lifecycle line carries key material or a session token",
    line.indexOf("BW_SESSION") < 0 && line.indexOf("privateKey") < 0 && line.indexOf("PRIVATE") < 0, line)
}

// --- a killed helper's runtime files -----------------------------------------
//
// A helper killed with the shell objects (plugin disabled or removed) cannot
// remove its socket, FIFO and lock. The vault removes them from a detached
// script once the lock is free, and only then.
{
  const fs = require("fs")
  const os = require("os")
  const { spawnSync } = require("child_process")
  const names = ["ssh-agent.sock", "ssh-keys.fifo", "ssh-agent.lock"]
  const setup = () => {
    const rt = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-cleanup-"))
    const dir = path.join(rt, "qs-bitwarden-cli")
    fs.mkdirSync(dir, { mode: 0o700 })
    for (const n of names) fs.writeFileSync(path.join(dir, n), "")
    return { rt, dir }
  }
  const cmd = rt => Model.sshAgentRuntimeCleanupCommand(rt)

  const held = setup()
  const c = cmd(held.rt)
  const started = Date.now()
  const run = spawnSync("bash", ["-c", 'flock "$1" sleep 0.5 & sleep 0.1; shift; "$@"',
    "_", path.join(held.dir, "ssh-agent.lock"), ...c], { encoding: "utf8" })
  const waited = Date.now() - started
  check("cleanup waits for a held lock, then removes the files",
    run.status === 0 && !fs.existsSync(held.dir) && waited >= 400, `exit ${run.status}, waited ${waited} ms`)
  fs.rmSync(held.rt, { recursive: true, force: true })

  const linked = setup()
  const real = path.join(linked.rt, "real")
  fs.renameSync(linked.dir, real)
  fs.symlinkSync(real, linked.dir)
  spawnSync(cmd(linked.rt)[0], cmd(linked.rt).slice(1))
  check("cleanup never follows a symlinked runtime directory",
    names.every(n => fs.existsSync(path.join(real, n))), fs.readdirSync(real).join(","))
  fs.rmSync(linked.rt, { recursive: true, force: true })

  check("cleanup needs an absolute runtime directory", Model.sshAgentRuntimeCleanupCommand("relative") === null, "")

  const vaultSrc = readPluginSource("Service.qml")
  check("the vault runs the cleanup detached when it is destroyed with a helper",
    /Component\.onDestruction:[\s\S]{0,200}sshAgentRuntimeCleanupCommand\(root\.sshAgentRuntimeDir\)[\s\S]{0,80}Quickshell\.execDetached\(cleanup\)/.test(vaultSrc),
    "no cleanup on destruction")
}

// -------------------------------------------------------------------------
// An unlock releases held requests in any order; the shown card is bound only
// to its own request
// -------------------------------------------------------------------------

{
  const service = readPluginSource("Service.qml")
  const names = ["adoptSshPrompt", "onSshAgentMessage", "promoteUnlockToApproval", "sshCurrentRequestId",
    "sshAgentDecide", "withdrawSshCards", "dismissSshApproval"]
  const unlockMessage = (requestId, extra) => Object.assign({
    type: "unlock_required", requestId: requestId, reason: "sign", keyName: "k",
    fingerprint: "SHA256:A", pid: 10, processPath: "/usr/bin/ssh-keygen",
    operation: "sshsig", operationDetail: "git", hostKey: "", forwarded: false,
    grantOffered: true
  }, extra || {})
  const approvalOf = (requestId, unlock) =>
    Object.assign({}, unlock, { type: "approval_required", requestId: requestId, keyId: "i" })

  const makeVault = shown => {
    const v = {
      Model: Model, sshPromotedOldId: shown.requestId, sshPromotedRaw: shown.raw,
      sshPrompt: { requestId: shown.requestId }, sshPromptQueue: [], writes: [], shownNew: [],
      sshNotifyRequestId: shown.requestId,       // its notification is up
      sshPromotedAmbiguous: false,
      sshAgentInstance: 0, sshCardsInstance: 0, sshUnlockRequest: null, sshUnlockQueue: [], sshPromptRaw: null,
      currentScreen: "main", opened: false, stopSshNotifyFallback() { v.sshNotifyRequestId = -1 },
      sshAgentMayPrompt() { return true },
      sshAgentWrite(line) { v.writes.push(line) },
      showSshApproval(message) { v.shownNew.push(message) }
    }
    v.root = v
    const make = new Function("root", "with (root) {\n" + names.map(n => functionBody(service, n)).join("\n")
      + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")
    Object.assign(v, make(v))
    return v
  }

  const a = unlockMessage(1, { fingerprint: "SHA256:A", pid: 10 })
  const b = unlockMessage(2, { fingerprint: "SHA256:B", pid: 11, processPath: "/usr/bin/other" })

  // A is shown (promoted from its unlock prompt); B's release arrives first.
  const v = makeVault({ requestId: 1, raw: a })
  v.onSshAgentMessage(approvalOf(20, b))
  eq("another request's approval is not bound to the shown card", v.sshPrompt.requestId, 1)
  check("it is queued instead", v.sshPromptQueue.length === 1 && v.sshPromptQueue[0].requestId === 20,
    JSON.stringify(v.sshPromptQueue))
  check("the card is still waiting for its own request", v.sshPromotedOldId === 1, String(v.sshPromotedOldId))
  v.onSshAgentMessage(approvalOf(21, a))
  eq("the matching approval is adopted", v.sshPrompt.requestId, 21)
  eq("and the promotion is finished", v.sshPromotedOldId, null)
  eq("the notification shown for it is still its own, so its Deny is not dropped", v.sshNotifyRequestId, 21)
  eq("the other request stays queued", v.sshPromptQueue.length, 1)

  // A helper that names the request (`promotedFrom`) is taken at its word:
  // a twin that looks the same is another request, and the card's own is
  // adopted whatever it looks like, its notification with it. A terminal
  // that read the old number before the adoption still names that request,
  // on the card or in the queue.
  {
    const named = makeVault({ requestId: 1, raw: a })
    named.sshPromotedAmbiguous = true
    named.onSshAgentMessage(Object.assign(approvalOf(20, a), { promotedFrom: 2 }))
    named.onSshAgentMessage(Object.assign(approvalOf(21, b), { promotedFrom: 1 }))
    eq("a named release is adopted by the id it names, and nothing else is; the old numbers still name their requests",
      [named.sshPrompt.requestId, named.sshNotifyRequestId, named.sshPromptQueue.map(m => m.requestId).join(),
        named.sshCurrentRequestId(1), named.sshCurrentRequestId(2), named.sshCurrentRequestId(3)].join(),
      "21,21,20,21,20,3")
    // An ordinary approval says `promotedFrom: 0`; 0 names no request.
    const plain = makeVault({ requestId: 5, raw: null })
    plain.sshPromptRaw = Object.assign(approvalOf(5, a), { promotedFrom: 0 })
    plain.sshPromptQueue = [Object.assign(approvalOf(6, b), { promotedFrom: 0 })]
    eq("0 is never a request's number", [plain.sshCurrentRequestId(0),
      Function("root", "Model", "with (root) {" + functionBody(service, "replySshRequest")
        + "\nreturn replySshRequest('0', 'allow') }")(Object.assign(plain, { sshAgentTerminalApproval: true }), Model)].join(),
      "0,invalid")
    check("a terminal reply is resolved to the request's current number before it is looked up",
      /return "disabled"\s*id = sshCurrentRequestId\(id\)/.test(functionBody(service, "replySshRequest")), "")
  }

  // The helper stops, or another is ready: its numbers mean nothing to the
  // next one, which may give the same number to a request nobody has seen.
  // Every card, queued prompt, promotion record and notification claim goes
  // before anything else, and an answer for a card another run raised (were
  // one ever left) is not sent.
  {
    const stale = makeVault({ requestId: 1, raw: a })
    stale.sshPromptQueue = [approvalOf(2, b)]
    stale.sshAgentInstance = 1                   // a new helper, the card not withdrawn
    stale.sshAgentDecide(Model.sshAgentApproveLine(1, 0))
    const leaked = stale.writes.length
    stale.sshAgentInstance = 0
    stale.withdrawSshCards()
    stale.onSshAgentMessage(approvalOf(1, b))    // the new helper's own request 1
    stale.sshAgentDecide(Model.sshAgentDenyLine(1))
    eq("a helper restart withdraws every card first, and only the running helper's cards are answered",
      [leaked, stale.sshPrompt, stale.sshPromptQueue.length, stale.sshPromotedOldId, stale.sshNotifyRequestId,
        stale.shownNew.length, stale.writes.length,
        /onSshAgentGateOpenChanged: \{\s*(\/\/[^\n]*\n\s*)*withdrawSshCards\(\)/.test(service),
        /sshAgentWrite\(Model\.sshAgent(Approve|Deny|UnlockCancelled)Line/.test(service)].join(),
      "0,,0,,-1,1,1,true,false")
  }

  // Two held requests that look the same; the card is promoted from one. The
  // approval that arrives may be the other's: the notification is nobody's.
  {
    const twin = makeVault({ requestId: 1, raw: a })
    Object.assign(twin, { status: "unlocked", sshPrompt: null, sshUnlockRaw: a, sshUnlockQueue: [unlockMessage(2)],
      showSshApproval(message) { twin.sshPrompt = { requestId: message.requestId } } })
    twin.promoteUnlockToApproval()
    twin.onSshAgentMessage(approvalOf(21, a))
    eq("an ambiguous adoption leaves the notification unclaimed, so its Deny does nothing",
      [twin.sshPrompt.requestId, twin.sshNotifyRequestId].join(), "21,-1")
  }

  // Unlocked from a terminal under a locked screen: nothing is promoted.
  {
    const locked = makeVault({ requestId: 1, raw: a })
    Object.assign(locked, { status: "unlocked", sshPrompt: null, sshUnlockRaw: a, sshUnlockQueue: [unlockMessage(2)],
      sshAgentMayPrompt() { return false } })
    locked.promoteUnlockToApproval()
    eq("an unlock no card may follow cancels the requests that waited for it, and shows none",
      [locked.shownNew.length, locked.sshUnlockRaw, locked.sshUnlockQueue.length,
        locked.writes.map(w => JSON.parse(w).type + JSON.parse(w).requestId).join("|")].join(),
      "0,,0,unlock_cancelled1|unlock_cancelled2")
  }

  // Each field that tells two requests apart is compared.
  const differing = [["fingerprint", "SHA256:Z"], ["pid", 99], ["processPath", "/tmp/x"],
    ["operation", "ssh-auth"], ["operationDetail", "file"], ["hostKey", "SHA256:" + "h".repeat(43)],
    ["hostKeyClaimed", true], ["forwarded", true], ["grantOffered", false]]
  for (const [field, value] of differing) {
    const w = makeVault({ requestId: 1, raw: a })
    w.onSshAgentMessage(approvalOf(30, Object.assign({}, a, { [field]: value })))
    check(`a different ${field} is not adopted`, w.sshPrompt.requestId === 1 && w.sshPromptQueue.length === 1,
      JSON.stringify(w.sshPrompt))
  }
  // The promoted card was answered and the next request is shown: the
  // renumbered one must not take that card over.
  const moved = makeVault({ requestId: 1, raw: a })
  moved.sshPrompt = { requestId: 20 }
  moved.onSshAgentMessage(approvalOf(21, a))
  eq("without the promoted message, or with another request's card up, nothing is adopted",
    [makeVault({ requestId: 1, raw: null }).adoptSshPrompt(approvalOf(40, a)), moved.sshPrompt.requestId,
      moved.sshPromptQueue.map(m => m.requestId).join()].join(), "false,20,21")
}

done()
