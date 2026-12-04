#!/usr/bin/env node
// Exercise the service's actual scheduling/completion code with a fake clock
// and CLI, including an offline server returning, edits and stale sessions.
const vm = require("vm")
const { createSuite, functionBody, loadModule, read } = require("./harness")
const { check, eq, done } = createSuite("auto-sync")
const Model = loadModule()
const source = read("Service.qml")
const functions = ["autoSyncIdle", "maybeAutoSync", "syncVault", "onSyncFinished",
  "onListFinished", "dropVaultState", "beginVaultRead", "vaultReadIsStale",
  "beginEpochOperation", "epochOperationIsStale", "loadItems", "loadPendingMetadata", "abandonSyncReload",
  "vaultProcBusy", "vaultReadRunning", "startVaultRead", "supersededVaultRead"]
const deps = Model.parseDependencies("bw=1\njq=1\nomarchy=1", null, {})
const noJq = Model.parseDependencies("bw=1\njq=0\nomarchy=1", null, {})

function fixture() {
  const c = {
    now: 1000000, live: true, session: "test-session", status: "unlocked",
    opened: true, pinentryActive: false, currentScreen: "main", autoSyncMinutes: 5, lastSyncAttemptAt: 0,
    isLoading: false, isUnlocking: false, logoutPending: false,
    metadataLoadPending: false, creatingFolder: false, repromptBusy: false,
    sendBusy: false, sshTotalPendingCount: 0, isSyncing: false,
    autoLockMinutes: 15, autoLockArmedAt: 1000000, suspendLockPending: false, syncReloadPending: false,
    autoSyncReloadPending: false, backgroundSync: false,
    autoSyncError: "Automatic sync failed. The local vault may be out of date.",
    errorMessage: "", listReadError: "", watchtowerReport: null, itemChangeError: "", vaultEpoch: 1, readEpochs: {}, queuedReads: {}, vaultChanges: 0, listReadChanges: 0, itemsLoadedAt: 100,
   
    quickAccessOpen: false, secretPendingCount: 0, watchtowerBusy: false, breachBusy: false,
    rotationSaving: false, lastSyncAt: 0,
    statusRefreshAfterItems: false, loadCalls: [], flashes: [], closedFilters: 0,
    dependencies: deps, listReadEarly: false, listReadMode: "", listReads: 0,
    Model, authAttemptInFlight: () => false,
    beginInitialVaultLoad: (spinner, metadata) => c.loadCalls.push([spinner, metadata]),
    startVaultListRead: () => { c.listReads += 1; c.listProc.running = true },
    closeFilterGroup: () => c.closedFilters++,
    flashNotification: message => c.flashes.push(message),
    refreshDerivedFromItems() {}, reconcileOpenDetail() {}, recheckArmedAutoType() {}, recheckTotpFollowup() {}, recheckLargeType() {}, maybeStartupLoad() {}, commitStagedList() {}, discardStagedList() {}, listCommitRetried: false,
    deferredMetadataTimer: { restart() {} }
  }
  for (const proc of ["listProc", "listOrgsProc", "listFoldersProc", "createItemProc",
    "editItemProc", "deleteItemProc", "createFolderProc", "syncProc"])
    c[proc] = { running: false, command: [] }
  for (const name of ["cancelEnvelopeUnlockJobs", "cancelPinentry", "resetPinentryChoice",
    "cancelFingerprintUnlock", "cancelFaceUnlock", "cancelFidoUnlock", "stopLegacyMasterLookup",
    "cancelAttachmentDownloads", "forgetVault", "resetItemForm", "dropVaultSecrets"]) c[name] = () => {}
  c.Date = { now: () => c.now }
  c.root = c
  vm.createContext(c)
  vm.runInContext(functions.map(n => functionBody(source, n)).join("\n"), c)
  c.finish = code => { c.syncProc.running = false; c.onSyncFinished(code) }
  return c
}

const schema = Model.settingSchemaEntry("autoSyncMinutes")
eq("automatic sync defaults to every 15 minutes", Model.intSetting("autoSyncMinutes", undefined), 15)
eq("schema exposes General setting", schema.group, "general")
for (const value of [null, false, "invalid", -1, Infinity])
  eq(`invalid interval ${value} falls back to the default`, Model.intSetting("autoSyncMinutes", value), 15)
eq("large interval is bounded", Model.intSetting("autoSyncMinutes", 1e12), 1440)
eq("a one-minute interval is supported", Model.intSetting("autoSyncMinutes", 1), 1)
{
  const c = fixture(); c.autoSyncMinutes = 0; c.maybeAutoSync()
  eq("disabled does no network work", c.syncProc.running, false)
}
for (const [key, value] of [["live", false], ["session", ""], ["status", "locked"],
  ["currentScreen", "edit"], ["currentScreen", "detail"], ["currentScreen", "settings"],
  ["isLoading", true], ["isUnlocking", true], ["logoutPending", true],
  ["metadataLoadPending", true], ["creatingFolder", true], ["repromptBusy", true],
  ["sendBusy", true], ["isSyncing", true], ["quickAccessOpen", true], ["secretPendingCount", 1],
  ["watchtowerBusy", true], ["breachBusy", true], ["rotationSaving", true]]) {
  const c = fixture(); c[key] = value; c.maybeAutoSync()
  eq(`defer while ${key}=${value}`, c.syncProc.running, false)
}
for (const screen of ["detail", "edit", "settings", "generator", "sends", "accounts"]) {
  // Closing on a copy from an item leaves the screen behind; opening an
  // unlocked panel goes back to the list anyway.
  const c = fixture(); c.opened = false; c.currentScreen = screen; c.maybeAutoSync()
  eq(`a closed panel left on ${screen} still syncs`, c.syncProc.running, true)
}
{
  const c = fixture(); c.opened = false; c.currentScreen = "edit"; c.pinentryActive = true
  c.maybeAutoSync()
  eq("defer while pinentry hides the panel, which returns to its screen", c.syncProc.running, false)
}
{
  const c = fixture(); c.maybeAutoSync(); c.currentScreen = "edit"; c.finish(0)
  eq("an open edit form defers the reload", c.loadCalls.length, 0)
  c.opened = false; c.maybeAutoSync()
  eq("closing the panel releases it", c.loadCalls.length, 1)
}
for (const proc of ["listProc", "listOrgsProc", "listFoldersProc", "createItemProc",
  "editItemProc", "deleteItemProc", "createFolderProc", "syncProc"]) {
  const c = fixture(); c[proc].running = true; c.maybeAutoSync()
  eq(`do not start beside ${proc}`, c.lastSyncAttemptAt, 0)
}
{
  const c = fixture(); c.authAttemptInFlight = () => true; c.maybeAutoSync()
  eq("defer during authentication", c.syncProc.running, false)
}
{
  // Resumed with lockOnSuspend off: the watchdog locks on its next poll.
  const c = fixture(); c.now = c.autoLockArmedAt + 15 * 60 * 1000; c.maybeAutoSync()
  eq("no sync for a vault past its auto-lock deadline", c.syncProc.running, false)
  c.now -= 1; c.maybeAutoSync()
  eq("a vault inside its deadline syncs", c.syncProc.running, true)
  eq("the sync leaves the deadline where it was", c.autoLockArmedAt, 1000000)
}
{
  const c = fixture(); c.autoLockMinutes = 0; c.now += 24 * 3600 * 1000; c.maybeAutoSync()
  eq("auto-lock off never blocks a sync", c.syncProc.running, true)
}
{
  const c = fixture(); c.suspendLockPending = true; c.maybeAutoSync()
  eq("no sync while locking for a suspend", c.syncProc.running, false)
}
{
  // A key load fails every signing request the SSH agent holds for approval.
  const c = fixture(); c.sshTotalPendingCount = 1; c.maybeAutoSync()
  eq("defer while an SSH request waits for approval", c.syncProc.running, false)
  c.sshTotalPendingCount = 0; c.maybeAutoSync(); c.sshTotalPendingCount = 1; c.finish(0)
  eq("an SSH request arriving during the sync defers the list reload", c.loadCalls.length, 0)
  c.sshTotalPendingCount = 0; c.maybeAutoSync()
  eq("the reload runs once the request is answered", c.loadCalls.length, 1)
}
{
  // The reload of an automatic sync, with a secret request arriving while
  // the list is read: the helper would refuse its approval after a commit.
  const make = () => {
    const c = fixture(), seen = { committed: 0, discarded: 0, reread: 0 }
    vm.runInContext(functionBody(source, "onListProcessExited"), c)
    Object.assign(c, { listAgentBranchActive: false, listRetriedWithoutAgent: false, finishScrubRun: () => false, endSshAgentLoad() {}, listSnapshotOutdated: () => false,
      commitStagedList: () => seen.committed++, discardStagedList: () => seen.discarded++ })
    c.maybeAutoSync(); c.finish(0); c.maybeAutoSync()
    // What maybeAutoSync()'s reload asks of the (stubbed) loader.
    c.beginVaultRead("items"); c.listProc.staged = 7
    return { c, seen }
  }
  const { c, seen } = make()
  c.secretPendingCount = 1
  c.onListProcessExited(0, "[]", "")
  check("a pending secret request holds the automatic reload's commit",
    seen.committed === 0 && seen.discarded === 1 && c.autoSyncReloadPending && !c.isSyncing && !c.syncReloadPending,
    JSON.stringify(seen))
  const calls = c.loadCalls.length; c.maybeAutoSync()
  eq("which stays held while it waits", c.loadCalls.length, calls)
  c.secretPendingCount = 0; c.maybeAutoSync()
  eq("and runs once it is answered", c.loadCalls.length, calls + 1)
  const user = make()
  user.c.syncVault(); user.c.secretPendingCount = 1; user.c.onListProcessExited(0, "[]", "")
  eq("a sync the user took over is shown", user.seen.committed, 1)
  // An outdated snapshot with a reload already owed is not read again under a request.
  const old = make()
  old.c.autoSyncReloadPending = true; old.c.secretPendingCount = 1
  old.c.listSnapshotOutdated = () => true; old.c.itemChangeRunning = () => false
  old.c.startVaultRead = () => old.seen.reread++
  old.c.onListProcessExited(0, "[]", "")
  eq("nor is an outdated snapshot read again under one", old.seen.reread, 0)
}
{
  // A manual sync that fails must not lose the reload an earlier one owes.
  const c = fixture(); c.maybeAutoSync(); c.currentScreen = "edit"; c.finish(0)
  c.syncVault(); c.finish(1)
  eq("a failed manual sync keeps the owed reload", c.autoSyncReloadPending, true)
  c.syncVault(); c.finish(0)
  eq("a successful manual sync's reload covers it", c.autoSyncReloadPending, false)
}
{
  const c = fixture(); c.maybeAutoSync(); c.finish(1)
  eq("a failed sync records no last-sync time", c.lastSyncAt, 0)
  c.syncVault(); c.finish(0)
  eq("a successful sync records its time", c.lastSyncAt, c.now)
  c.dropVaultState()
  eq("dropping the vault forgets it", c.lastSyncAt, 0)

  const s = fixture()
  for (const name of ["restartStaleStatusProbe", "cancelAuthPrewarm", "cancelFingerprintUnlock", "cancelFaceUnlock",
    "cancelFidoUnlock", "abandonAuthSecrets", "ensureItemsFresh", "loadPendingMetadata", "resetAutoLockTimer",
    "focusAppropriateField", "noteActiveAccount", "maybeMigrateLegacyFingerprint"]) s[name] = () => {}
  vm.runInContext(functionBody(source, "onStatusFinished"), s)
  Object.assign(s, { items: [], statusCheckAuthoritative: true, accountId: "", userEmail: "", loginEmail: "",
    initialSyncAttempted: true, Qt: { callLater() {} } })
  const report = lastSync => {
    s.beginEpochOperation("status")
    s.onStatusFinished(JSON.stringify({ status: "unlocked", userEmail: "a@x", userId: "id-a", lastSync }))
  }
  const at = "2026-01-02T03:04:05.000Z"
  report(at)
  eq("bw status seeds the last-sync time", s.lastSyncAt, Date.parse(at))
  report("2025-01-01T00:00:00.000Z"); report("nonsense")
  eq("an older or unreadable one does not replace it", s.lastSyncAt, Date.parse(at))

  // The check after an unlock or a session handoff is not authoritative.
  const follow = (lastSync, state) => {
    s.statusCheckAuthoritative = false
    s.beginEpochOperation("status")
    s.onStatusFinished(JSON.stringify({ status: state || "unlocked", userEmail: "a@x", userId: "id-a", lastSync }))
  }
  const later = "2026-02-02T03:04:05.000Z"
  s.lastSyncNow = 0
  follow(later)
  eq("a non-authoritative status seeds it too", s.lastSyncAt, Date.parse(later))
  eq("with the label's clock set at once", s.lastSyncNow, s.now)
  follow(at)
  eq("keeping the newer one", s.lastSyncAt, Date.parse(later))
  s.lastSyncAt = 0; follow(later, "locked")
  eq("not from a locked report", s.lastSyncAt, 0)
  s.status = "locked"; follow(later)
  eq("nor into a vault no longer open", s.lastSyncAt, 0)
}
for (const [args, text] of [[[true, true, "4m ago"], "Syncing..."], [[false, true, "4m ago"], "Auto-sync failed"],
  [[false, false, "4m ago"], "Synced 4m ago"], [[false, false, ""], ""]])
  eq(`footer sync text ${JSON.stringify(args)}`, Model.syncStatusText(...args), text)
for (const [age, text] of [[-5000, "just now"], [59999, "just now"], [60000, "1m ago"], [3599999, "59m ago"],
  [3600000, "1h ago"], [86399999, "23h ago"], [86400000, "1d ago"]])
  eq(`last sync ${age}ms old`, Model.formatLastSync(1e12, 1e12 + age), text)
eq("an unknown last sync has no label", Model.formatLastSync(0, 1e12), "")
check("the label ticks only with the panel open",
  /id: lastSyncLabelTimer[\s\S]{0,120}running: root\.opened && root\.status === "unlocked"/.test(source), "timer guard")
{
  const c = fixture(); c.maybeAutoSync()
  eq("first unlocked idle tick starts sync", c.syncProc.running, true)
  eq("background sync leaves the filter drawer alone", c.closedFilters, 0)
  eq("uses the existing bounded CLI command", JSON.stringify(c.syncProc.command), JSON.stringify(Model.syncCommand()))
  const started = c.lastSyncAttemptAt
  c.now += 30000; c.maybeAutoSync()
  eq("a second tick cannot replace an in-flight sync", c.lastSyncAttemptAt, started)
  c.finish(1)
  eq("offline failure preserves the local item timestamp", c.itemsLoadedAt, 100)
  eq("offline failure does not reload the vault", c.loadCalls.length, 0)
  eq("offline failure is visible", c.errorMessage, c.autoSyncError)
  c.now = started + 299999; c.maybeAutoSync()
  eq("no busy retry loop while offline", c.syncProc.running, false)
  c.now = started + 300000; c.maybeAutoSync()
  eq("retry is due at the configured interval", c.syncProc.running, true)
  c.finish(0)
  eq("recovery clears its own failure", c.errorMessage, "")
  eq("recovery reloads without a foreground spinner", JSON.stringify(c.loadCalls), "[[false,true]]")
  c.beginVaultRead("items"); c.onListFinished("[]")
  eq("background success does not flash a notification", c.flashes.length, 0)
  eq("completion releases the sync guard", c.isSyncing, false)
}
{
  const c = fixture(); c.errorMessage = "An unrelated edit failed"
  c.maybeAutoSync(); c.finish(1)
  eq("background failure preserves unrelated errors", c.errorMessage, "An unrelated edit failed")
  c.now += 300000; c.maybeAutoSync(); c.finish(0)
  eq("background recovery preserves unrelated errors", c.errorMessage, "An unrelated edit failed")
}
{
  const c = fixture(); c.maybeAutoSync(); c.currentScreen = "edit"; c.finish(0)
  eq("finishing during an edit defers the list reload", c.loadCalls.length, 0)
  eq("the pending reload is remembered", c.autoSyncReloadPending, true)
  c.autoSyncMinutes = 0; c.maybeAutoSync()
  eq("disabled setting does not interrupt the edit", c.loadCalls.length, 0)
  c.currentScreen = "main"; c.maybeAutoSync()
  eq("finish the already successful sync after returning, even when disabled", c.loadCalls.length, 1)
}
{
  const c = fixture(); c.syncVault()
  eq("manual sync still closes filters", c.closedFilters, 1)
  c.finish(0); c.beginVaultRead("items"); c.onListFinished("[]")
  eq("manual sync still reports success", c.flashes.length, 1)
  c.now += 299999; c.maybeAutoSync()
  eq("manual sync delays the next automatic attempt", c.syncProc.running, false)
}
{
  // The user asks while an automatic sync is in flight: it is theirs now.
  const c = fixture(); c.maybeAutoSync(); c.syncVault()
  eq("a manual request does not start a second sync", c.lastSyncAttemptAt, c.now)
  eq("it closes the filter drawer like a manual sync", c.closedFilters, 1)
  c.finish(0)
  eq("its reload shows the spinner", JSON.stringify(c.loadCalls), "[[true,true]]")
  c.beginVaultRead("items"); c.onListFinished("[]")
  eq("and reports success", JSON.stringify(c.flashes), JSON.stringify(["Vault synced with Bitwarden"]))
}
{
  const c = fixture(); c.errorMessage = "An unrelated edit failed"
  c.maybeAutoSync(); c.syncVault(); c.finish(1)
  eq("a taken-over failure says so like a manual one", c.errorMessage, "Sync failed")
  // The list's re-read failed while this sync ran: the list on screen is not
  // known to be current, and the sync's own failure does not take that down.
  const l = fixture()
  l.syncVault(); l.errorMessage = l.listReadError = "Could not safely read vault items."
  l.finish(1)
  eq("a failed sync leaves a failed list read's message up", l.errorMessage + "/" + l.flashes.join(), "Could not safely read vault items./Sync failed")
}
{
  // Asked for during the reload an automatic sync owed.
  const c = fixture(); c.maybeAutoSync(); c.currentScreen = "edit"; c.finish(0)
  c.currentScreen = "main"; c.maybeAutoSync(); c.syncVault()
  eq("no second sync during the reload", c.syncProc.running, false)
  c.beginVaultRead("items"); c.onListFinished("[]")
  eq("the reload reports success", c.flashes.length, 1)
}
{
  // Auto-lock off, or an hour's suspend would have locked the vault.
  const c = fixture(); c.autoLockMinutes = 0
  c.maybeAutoSync(); c.finish(1); c.now += 3600000; c.maybeAutoSync()
  eq("catch up after suspend", c.syncProc.running, true)
  c.finish(1); c.now -= 7200000; c.maybeAutoSync()
  eq("a backwards clock does not freeze retries", c.syncProc.running, true)
}
for (const code of [0, 1]) {
  const c = fixture(); c.maybeAutoSync(); c.dropVaultState()
  c.session = "new-account-session"; c.status = "unlocked"
  c.maybeAutoSync()
  eq("old in-flight command cannot have its epoch overwritten", c.lastSyncAttemptAt, 0)
  c.finish(code)
  eq(`late exit ${code} cannot reload another account`, c.loadCalls.length, 0)
  eq(`late exit ${code} cannot set another account's error`, c.errorMessage, "")
  c.maybeAutoSync()
  eq("new account gets its own first sync", c.readEpochs.sync, c.vaultEpoch)
}
{
  const c = fixture(); c.maybeAutoSync(); c.currentScreen = "edit"; c.finish(0)
  c.dropVaultState()
  eq("locking drops a deferred reload", c.autoSyncReloadPending, false)
  eq("locking clears the background flag", c.backgroundSync, false)
}
{
  // The list read is blocked (jq gone): the reload a sync ends with cannot
  // run, and used to leave "syncing" set until a lock.
  const c = fixture(); c.dependencies = noJq; c.maybeAutoSync()
  eq("no automatic sync while the list read is blocked", c.syncProc.running, false)
  const reloads = x => { x.beginInitialVaultLoad = spinner => x.loadItems(spinner) }
  // The read goes blocked while a background sync runs: its reload is held
  // (not stranded as "syncing"), and runs once the read can.
  const d = fixture(); reloads(d); d.maybeAutoSync(); d.dependencies = noJq; d.finish(0)
  check("a background sync finishing with the read blocked holds its reload",
    !d.isSyncing && !d.syncReloadPending && d.autoSyncReloadPending && d.listReads === 0,
    JSON.stringify({ isSyncing: d.isSyncing, reload: d.syncReloadPending, held: d.autoSyncReloadPending }))
  d.dependencies = noJq; d.now += 300000; d.maybeAutoSync()
  eq("and no new sync starts behind it meanwhile", d.syncProc.running, false)
  d.dependencies = deps; d.maybeAutoSync()
  check("the held reload runs once the read can", d.listReads === 1 && d.isSyncing && d.syncReloadPending, "")
  d.onListFinished("[]")
  check("and completes the sync", !d.isSyncing && !d.syncReloadPending && !d.backgroundSync, "")
  // A manual sync's reload is not held back by the idle check; blocked, it
  // used to leave "syncing" set until a lock.
  const m = fixture(); reloads(m); m.syncVault(); m.dependencies = noJq; m.finish(0)
  check("a manual sync whose reload is blocked is over, not stranded",
    !m.isSyncing && !m.syncReloadPending && !m.backgroundSync && m.listReads === 0,
    JSON.stringify({ isSyncing: m.isSyncing, reload: m.syncReloadPending }))
  eq("and the blocked read says why", m.errorMessage, Model.vaultListBlockedMessage(noJq))
  m.dependencies = deps; m.now += 300000; m.maybeAutoSync()
  eq("the next automatic sync is not stuck behind it", m.syncProc.running, true)
  const t = fixture(); t.isSyncing = true; t.syncReloadPending = true; t.session = ""; t.loadItems(false)
  check("a reload that finds no session is over too", !t.isSyncing && !t.syncReloadPending, "")
  const p = fixture(); p.isSyncing = true; p.dependencies = noJq; p.loadItems(true)
  check("a plain load owes no sync and leaves one in flight alone", p.isSyncing && !p.isLoading, "")
  check("a failed list read releases the background flag with the sync guard",
    /isSyncing = false\s*syncReloadPending = false\s*backgroundSync = false/.test(functionBody(source, "listReadFailed")),
    functionBody(source, "listReadFailed"))
}
{
  // A list read that failed leaves its message up until a list is accepted;
  // it used to stay over the "synced" notice of the read that worked.
  const blocked = Model.vaultListBlockedMessage(noJq)
  const c = fixture(); c.dependencies = noJq; c.loadItems(false)
  eq("a blocked list read says why", c.errorMessage, blocked)
  c.dependencies = deps; c.syncReloadPending = true; c.beginVaultRead("items"); c.onListFinished("[]")
  eq("the next accepted list takes its message down", c.errorMessage, "")
  check("under the success notice", c.flashes.includes("Vault synced with Bitwarden"), JSON.stringify(c.flashes))
  const u = fixture(); u.dependencies = noJq; u.loadItems(false)
  u.errorMessage = "An unrelated edit failed"
  u.dependencies = deps; u.beginVaultRead("items"); u.onListFinished("[]")
  eq("but not a message something else put up since", u.errorMessage, "An unrelated edit failed")
  u.errorMessage = blocked; u.beginVaultRead("items"); u.onListFinished("[]")
  eq("nor one it no longer owns", u.errorMessage, blocked)
  // Dropping the vault (lock, logout, account switch) takes a list-read
  // message and its marker with it, and nothing else.
  const d = fixture(); d.dependencies = noJq; d.loadItems(false)
  let dropped = "threw"
  try { d.dropVaultState(); dropped = d.errorMessage + "|" + d.listReadError } catch (e) { dropped = "threw: " + e.message }
  eq("dropping the vault drops its list-read message and the marker", dropped, "|")
  const k = fixture(); k.dependencies = noJq; k.loadItems(false); k.errorMessage = "An unrelated edit failed"
  try { k.dropVaultState() } catch (e) { k.errorMessage = "threw: " + e.message }
  check("but keeps a message something else put up", k.errorMessage === "An unrelated edit failed" && k.listReadError === "",
    k.errorMessage + "|" + k.listReadError)
  // The reviewer's sequence: the list read fails and says so, then the
  // status check fails too (it says nothing) and the vault is dropped for
  // the sign-in screen. The list's message is the only reason on screen.
  const s = fixture()
  Object.assign(s, { items: [], organizations: [], folders: [], sends: [], detailItem: null, itemPayloadJson: "",
    sendPayloadJson: "", statusCheckAuthoritative: true, listAgentBranchActive: false, listRetriedWithoutAgent: false,
    metadataForceRefresh: false, accountId: "", userEmail: "", loginEmail: "", focused: 0, cleared: 0 })
  for (const name of ["restartStaleStatusProbe", "cancelAuthPrewarm", "followVaultClosedInSshAgent", "endSshAgentLoad",
    "noteActiveAccount", "maybeMigrateLegacyFingerprint"]) s[name] = () => {}
  s.finishScrubRun = () => false
  s.requestSessionCredentialClear = () => { s.cleared++ }
  s.focusAppropriateField = () => { s.focused++ }
  vm.runInContext(["onListProcessExited", "listReadFailed", "onStatusFinished", "vaultStatePresent"].map(n => functionBody(source, n)).join("\n"), s)
  s.loadItems(false)
  s.listProc.running = false
  s.onListProcessExited(1, "", "Could not safely read vault items.\n")
  const shown = s.errorMessage
  check("premise: the failed list read shows its message", shown !== "" && s.listReadError === shown && s.status === "unlocked", shown)
  // The status check is asked for through its entry point, which clears an
  // ordinary message; the probe behind it (dependencies, registry, session
  // file, `bw status`) is not driven here, only its answer.
  Object.assign(s, { vaultHelperLostMessage: "lost", logoutPending: false, depsChecked: false, probes: 0 })
  s.checkDependencies = () => { s.probes++ }
  vm.runInContext(functionBody(source, "refreshStatus"), s)
  s.refreshStatus()
  check("asking for a status check keeps the failed list read's message", s.errorMessage === shown && s.probes === 1, s.errorMessage)
  s.beginEpochOperation("status")
  s.onStatusFinished("")
  check("a status check failing after it drops the vault for the sign-in screen",
    s.status === "unauthenticated" && s.currentScreen === "login" && s.session === "" && s.cleared === 1,
    s.status + " " + s.currentScreen)
  eq("and the list read's message is still there to say why", s.errorMessage, shown)
  eq("still marked as the list's, so the next accepted list takes it down", s.listReadError, shown)
  s.session = "next-session"; s.beginVaultRead("items"); s.onListFinished("[]")
  eq("which it does", s.errorMessage, "")
  const o = fixture()
  Object.assign(o, { vaultHelperLostMessage: "lost", logoutPending: false, depsChecked: false, checkDependencies() {} })
  vm.runInContext(functionBody(source, "refreshStatus"), o)
  o.errorMessage = "Sync failed"; o.listReadError = ""
  o.refreshStatus()
  eq("any other message is cleared by a status check, as before", o.errorMessage, "")
  o.errorMessage = "Something newer"; o.listReadError = "Could not safely read vault items."
  o.refreshStatus()
  eq("as is one that replaced the list read's on screen", o.errorMessage, "")
  // A status that answers (locked elsewhere) explains itself: the message goes with the vault.
  const l = fixture()
  Object.assign(l, { items: [], organizations: [], folders: [], sends: [], detailItem: null, itemPayloadJson: "",
    sendPayloadJson: "", statusCheckAuthoritative: true, accountId: "", userEmail: "", loginEmail: "", sshAuthSurfaceActive: false })
  for (const name of ["restartStaleStatusProbe", "cancelAuthPrewarm", "followVaultClosedInSshAgent", "noteActiveAccount",
    "maybeMigrateLegacyFingerprint", "requestSessionCredentialClear", "focusAppropriateField"]) l[name] = () => {}
  vm.runInContext(["onStatusFinished", "vaultStatePresent"].map(n => functionBody(source, n)).join("\n"), l)
  l.dependencies = noJq; l.loadItems(false); l.dependencies = deps
  l.beginEpochOperation("status")
  l.Qt = { callLater() {} }
  l.onStatusFinished(JSON.stringify({ status: "locked", userEmail: "a@x", userId: "id-a", serverUrl: null }))
  check("a vault the status reports locked takes its list-read message along, as a lock does",
    l.status === "locked" && l.errorMessage === "" && l.listReadError === "", l.status + "|" + l.errorMessage)
  // With no list error up, a failed status check puts nothing up.
  const n = fixture()
  Object.assign(n, { items: [], organizations: [], folders: [], sends: [], detailItem: null, itemPayloadJson: "",
    sendPayloadJson: "", statusCheckAuthoritative: true })
  for (const name of ["restartStaleStatusProbe", "cancelAuthPrewarm", "followVaultClosedInSshAgent",
    "requestSessionCredentialClear", "focusAppropriateField"]) n[name] = () => {}
  vm.runInContext(["onStatusFinished", "vaultStatePresent"].map(n => functionBody(source, n)).join("\n"), n)
  n.errorMessage = "An unrelated edit failed"; n.beginEpochOperation("status"); n.onStatusFinished("")
  eq("another message is left exactly as dropping the vault leaves it", n.errorMessage, "An unrelated edit failed")
  // The same, run: a list answer for a vault no longer open, with a message up.
  const st = fixture(); st.dependencies = noJq; st.loadItems(false); st.dependencies = deps
  const up = st.errorMessage
  st.syncReloadPending = true; st.beginVaultRead("items"); st.vaultEpoch += 1
  st.onListFinished("[]")
  check("a stale list answer leaves the message, its marker, the timestamp and a pending sync as they were",
    up !== "" && st.errorMessage === up && st.listReadError === up && st.itemsLoadedAt === 100 && st.syncReloadPending === true
      && st.flashes.length === 0, st.errorMessage + "|" + st.listReadError)
}
check("timer belongs to the shared service", /id: autoSyncTimer/.test(source)
  && !/id: autoSyncTimer/.test(read("Panel.qml")), "one timer across monitors")
check("timer stops while locked and can finish a pending reload", /running: root.live && root.status === "unlocked" && root.session !== ""\s*&& \(root.autoSyncMinutes > 0 \|\| root.autoSyncReloadPending\)/.test(source), "timer guard missing")
for (const name of ["maybeAutoSync", "syncVault", "onSyncFinished"])
  check(`${name} never extends the lock deadline`, !/resetAutoLockTimer|autoLockArmedAt\s*=/.test(functionBody(source, name)), name)
// A background sync that succeeds says nothing: the header and the sync
// button show only a sync the user asked for, and the button stays usable so a
// click during a background sync can take it over (syncVault()).
const panel = read("Panel.qml")
check("the panel shows only a user's sync",
  /readonly property bool userSyncing: root\.vault\.isSyncing && !root\.vault\.backgroundSync/.test(panel)
    && /if \(root\.userSyncing\) return "Syncing\.\.\."/.test(panel)
    && /tooltipText: root\.userSyncing \? "Syncing\.\.\." : "Sync vault \(r\)"/.test(panel)
    && /enabled: !root\.userSyncing/.test(panel),
  "header text, tooltip and enabled must go through userSyncing")
check("and reaches isSyncing nowhere else",
  (panel.match(/\bisSyncing\b/g) || []).length === 1, String((panel.match(/\bisSyncing\b/g) || []).length))
{
  const c = fixture(); c.autoSyncMinutes = 5; c.now += 400000; c.maybeAutoSync()
  check("a background sync is not a user's", c.isSyncing && c.backgroundSync, "")
  c.syncVault()
  check("asking during it makes it one, reported like any other", c.isSyncing && !c.backgroundSync && c.syncProc.running, "")
}
// The footer is the last thing in the panel's column, and the scrolling areas
// above it leave it room under the panel's 640 cap: the list is 342 side by
// side (was 380) and 286 compact (was 320), a compact detail 346 (was 380).
{
  const code = panel.replace(/"(?:[^"\\\n]|\\.)*"|\/\/[^\n]*/g, "")
  const open = code.lastIndexOf("{", code.indexOf("id: mainColumn"))
  let depth = 0, end = open, last = ""
  for (; end < code.length; end++) {
    if (code[end] === "{") {
      if (depth === 1) last = code.slice(0, end).match(/([\w.]+)\s*$/)?.[1] || last
      depth++
    } else if (code[end] === "}" && --depth === 0) break
  }
  eq("the footer is the main column's last child", last, "SyncStatusFooter")
  check("the lists and the compact detail leave it room",
    /height: \(?root\.splitView \? Style\.space\(342\) : Style\.space\(286\)\)?/.test(panel)
      && /Math\.min\(Style\.space\(346\), detailContentColumn\.implicitHeight\)/.test(panel), "heights")
}
done()
