#!/usr/bin/env node
// Secret injection on the panel's side: the two settings, the card's view of a
// request (names and fields, never a value), the decisions sent back, and the
// popup's guards. tests/secret-run-bundle.test.js drives the real binaries.
//
//   node tests/secret-injection.test.js

const { createSuite, loadModule, read, functionBody } = require("./harness")

const Model = loadModule()
const { check, eq, done } = createSuite("secret-injection")

const service = read("Service.qml")
const popup = read("SecretApprovalPopup.qml")
const panel = read("Panel.qml")

// --- the settings ------------------------------------------------------------

const manifest = JSON.parse(read("manifest.json")).barWidget
for (const [key, type, manifestType, defaultValue] of [
  ["secretInjectionEnabled", "bool", "boolean", false],
  ["secretInjectionHeadlessUnlock", "bool", "boolean", false],
  ["secretInjectionApprovalWindowSec", "int", "integer", 120]]) {
  const model = Model.settingSchemaEntry(key)
  const listed = manifest.schema.find(e => e.key === key)
  check(`${key} agrees across the model, the manifest and its defaults`,
    model && listed && model.group === "secretInjection" && model.type === type && listed.type === manifestType
      && model.defaultValue === defaultValue && listed.defaultValue === defaultValue
      && manifest.defaults[key] === defaultValue
      && (type !== "int" || (model.min === 0 && model.max === 900 && model.step === 30
        && listed.min === 0 && listed.max === 900 && listed.step === 30)),
    JSON.stringify({ model, listed, defaultValue: manifest.defaults[key] }))
}
eq("the terminal row is drawn only while secret injection is on",
  [false, true].map(on => Model.pageSettings("secretInjection", {}, true, { secretInjectionEnabled: on })
    .map(e => e.key).includes("secretInjectionHeadlessUnlock")).join(), "false,true")
eq("secret injection is off unless shell.json holds a real true",
  [undefined, "true", 1, true].map(v => Model.boolSetting("secretInjectionEnabled", v)).join(), "false,false,false,true")
eq("the window clamps to the helper's limit", Model.intSetting("secretInjectionApprovalWindowSec", 5000), 900)
eq("the settings screen heads the section SECRET INJECTION",
  Model.SETTINGS_GROUPS.find(g => g.id === "secretInjection").label.toUpperCase(), "SECRET INJECTION")

// --- what the helper is told --------------------------------------------------

eq("the socket request carries the clamped window",
  Model.secretSocketLine(true, 99999), '{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":900}\n')
eq("the socket request says the vault is locked until it is ready, and leaves unlocked out as before",
  [Model.secretSocketLine(true, 120, "locked"), Model.secretSocketLine(true, 120, "unlocked")].map(l => l.trim()).join("|"),
  '{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":120,"vault":"locked"}|'
    + '{"type":"secretSocket","v":1,"enabled":true,"approvalWindowSec":120}')
eq("only the three decisions, for a request id, are sent",
  [Model.secretDecisionLine(4, "allowOnce"), Model.secretDecisionLine(4, "allow"), Model.secretDecisionLine("4", "deny")]
    .map(l => l.trim()).join("|"), '{"type":"secretDecision","v":1,"id":4,"decision":"allowOnce"}||')
eq("revoking without a grant id revokes every grant", Model.secretRevokeLine(-1).trim(), '{"type":"secretRevoke","v":1}')

// --- the card's view ----------------------------------------------------------

const request = {
  type: "secretRequest", id: 7, pid: 4242, processPath: "/usr/bin/bash", command: "/usr/bin/env", mode: "run",
  items: [{ item: "Prod‮DB", field: "password", found: true, reprompt: false, problem: "" },
    { item: "Gone", field: "custom:API_KEY", found: false, reprompt: false, problem: "no such item" }],
  reprompt: false, grantOffered: true, windowSec: 120, deadlineMs: 120000
}
const view = Model.secretPromptView(request)
check("the card names the program, the command and each item and field, with invisible characters shown",
  view.id === 7 && view.processName === "bash" && view.commandName === "env" && view.items.length === 2
    && view.items[0].label !== "Prod‮DB · password" && /password$/.test(view.items[0].label)
    && view.missingCount === 1 && view.provenanceNote === "Reported by the system, not verified",
  JSON.stringify(view))
check("a grant is offered for the window", view.grantOffered && view.grantSeconds === 120 && view.grantShortLabel === "Approve 2m",
  JSON.stringify(view))
const reprompted = Model.secretPromptView(Object.assign({}, request, { reprompt: true }))
check("never for an item that re-prompts, and the card says the master password is not asked",
  !reprompted.grantOffered && /once only/.test(reprompted.repromptNote), JSON.stringify(reprompted))
check("nor with no window", !Model.secretPromptView(Object.assign({}, request, { windowSec: 0 })).grantOffered, "")

// --- the service's handling ------------------------------------------------------

const names = ["onSecretEvent", "showSecretPrompt", "advanceSecretPrompt", "dismissSecretPrompts",
  "answerSecretRequest", "denySecretRequest", "approveSecretRequest", "syncSecretSocket",
  "secretScreenAllowsPrompt", "showSecretUnlock", "endSecretUnlock", "denySecretUnlock",
  "secretSocketKey", "refuseSecretOnLockedScreen", "secretUnlockedFromTerminal", "autoApproveSecretRequest",
  "onScreenLockState", "takeScreenLockAnswer", "barSaysLocked", "pickSecretCandidate"]
function scope(locked, extra) {
  const written = []
  const later = []
  const v = {
    Model, Date, Math, Qt: { callLater: f => later.push(f) }, root: null,
    secretSocketWanted: true, secretVaultReady: true, secretInjectionApprovalWindowSec: 120,
    secretSocketSent: "1:120:unlocked", status: "unlocked", vaultHelperInstance: 1, sshApprovalPopupOpen: false,
    secretUnlockRequest: null, secretUnlockHeld: 0, secretUnlockStartedMs: 0, secretUnlockRemainingSec: 0,
    secretUnlockPopupOpen: false, clearSshPopupUnlockState() {},
    secretSocket: {}, secretPrompt: null, secretPromptQueue: [], secretPromptStartedMs: 0, secretPromptRemainingSec: 0,
    secretGrantsAnnounced: [], secretGrantTick: 0, vaultHelperActive: true, screenIsLocked: locked,
    screenLockReadingFresh: () => true, written, later,
    vaultHelperProc: { write: line => written.push(JSON.parse(line)) },
    secretInjectionHeadlessUnlock: false, secretTerminalPin: false, secretTerminalRun: null,
    secretTerminalUnlockEpoch: -1, vaultEpoch: 5, onSecretTerminalAuth() {}, notices: [],
    Quickshell: { execDetached: argv => v.notices.push(argv) }, lockOnScreenLock: true, locks: 0,
    lockVault() { this.locks += 1 },
    closeLargeType() {}, screenLockCheckedAt: 0, items: [], folders: [], organizations: [], secretPromptPicks: {}
  }
  Object.assign(v, extra || {})
  v.root = v
  Object.assign(v, new Function("scope", "with (scope) {\n" + names.map(n => functionBody(service, n)).join("\n")
    + "\nreturn { " + names.join(", ") + " } }")(v))
  return v
}

{
  const v = scope(false)
  v.onSecretEvent(request)
  v.onSecretEvent(Object.assign({}, request, { id: 8 }))
  check("a request goes on the card and the next waits behind it",
    v.secretPrompt.id === 7 && v.secretPromptQueue.length === 1 && v.written.length === 0, JSON.stringify(v.written))
  v.approveSecretRequest(true)
  check("approving for the window sends allowWindow and shows the next",
    v.written.pop().decision === "allowWindow" && v.secretPrompt.id === 8, JSON.stringify(v.secretPrompt))
  v.onSecretEvent({ type: "secretRequestClosed", id: 8, reason: "timeout" })
  check("a request the helper closed leaves the card unanswered", v.secretPrompt === null && v.written.length === 0, "")
  v.onSecretEvent(Object.assign({}, request, { id: 9, reprompt: true }))
  v.approveSecretRequest(true)
  check("a window cannot be approved where none is offered", v.written.length === 0 && v.secretPrompt.id === 9, "")
  v.onSecretEvent({ type: "secretSocket", enabled: false, reason: "disabled" })
  check("the helper closing the socket clears the card and asks for nothing",
    v.secretPrompt === null && v.secretSocketSent === "0" && v.later.length === 0, JSON.stringify(v.later))
}
{
  const v = scope(true)
  v.onSecretEvent(request)
  check("over the lock screen a request is refused without a card",
    v.secretPrompt === null && v.written.length === 1 && v.written[0].decision === "deny", JSON.stringify(v.written))
  v.onSecretEvent({ type: "secretUnlockRequest", id: 11, processPath: "/usr/bin/bash", mode: "read",
    refs: [{ item: "Prod DB", field: "password" }], deadlineMs: 90000, held: 1 })
  check("and so is a request waiting for an unlock, with no unlock step",
    v.secretUnlockRequest === null && v.written.length === 2 && v.written[1].id === 11 && v.written[1].decision === "deny",
    JSON.stringify(v.written))
}
{
  const v = scope(true, { secretInjectionHeadlessUnlock: true })
  v.onSecretEvent({ type: "secretUnlockRequest", id: 12, processPath: "/usr/bin/bash", mode: "read",
    refs: [{ item: "Prod DB", field: "password" }], deadlineMs: 90000, held: 1 })
  check("with terminal unlock on, a request over the lock screen is kept for a terminal, not refused",
    v.written.length === 1 && v.written[0].type === "secretUnavailable" && v.written[0].id === 12,
    JSON.stringify(v.written))
}
{
  const told = on => {
    const v = scope(false, { secretInjectionHeadlessUnlock: on, secretTerminalPin: true, secretSocketSent: "" })
    v.syncSecretSocket()
    return JSON.stringify(v.written[0].terminal)
  }
  eq("the helper hears of terminal unlock (and the PIN) only while it is on", [told(false), told(true)].join("|"),
    '|{"pin":true}')
}
{
  const v = scope(false, { status: "locked", secretVaultReady: false })
  v.onSecretEvent({ type: "secretUnlockRequest", id: 13, processPath: "/usr/bin/bash", mode: "read",
    refs: [{ item: "Prod DB", field: "password" }], deadlineMs: 90000, held: 1 })
  v.onSecretEvent({ type: "secretSocket", enabled: true, path: "/run/s", reason: "forget" })
  check("a forget on a vault already locked keeps the unlock step it holds the request for",
    v.secretUnlockRequest !== null && v.secretUnlockRequest.id === 13, JSON.stringify(v.secretUnlockRequest))
}
{
  const locks = epoch => {
    const v = scope(true, { secretTerminalUnlockEpoch: epoch })
    v.onScreenLockState("true")
    return v.locks
  }
  eq("a locked screen locks a vault unlocked at the desktop, not one a terminal unlocked", [locks(-1), locks(5)].join(), "1,0")
}
{
  const answer = (epoch, message = request) => {
    const v = scope(true, { secretInjectionHeadlessUnlock: true, secretTerminalUnlockEpoch: epoch })
    v.onSecretEvent(message)
    return v.written.map(w => w.decision || w.type).join() + (v.notices.length ? "+notice" : "")
  }
  const reprompting = Object.assign({}, request, { items: [Object.assign({}, request.items[0], { reprompt: true })] })
  eq("under a locked screen, a request is approved once only after a terminal unlock, and notified, never one that re-prompts",
    [answer(5), answer(-1), answer(5, reprompting)].join("|"), "allowOnce+notice|secretUnavailable|secretUnavailable")
}
check("an approval made without a card is a critical notification, so it stays until seen",
  [Model.secretAutoApprovedNoticeCommand(request), Model.secretTerminalApprovedNoticeCommand(request)]
    .every(argv => argv.indexOf("--urgency=critical") !== -1 && argv.indexOf("--urgency=critical") < argv.indexOf("--")), "")
// A name two items share: the card offers both, drawn from the panel's list.
const twin = {
  type: "secretRequest", id: 20, processPath: "/usr/bin/bash", mode: "read",
  items: [{ item: "Twin", field: "password", found: false, reprompt: false,
    problem: "more than one item is named Twin", candidates: ["b", "c"] }],
  reprompt: false, grantOffered: true, windowSec: 120, deadlineMs: 120000
}
{
  const v = scope(false, { items: [{ id: "b", name: "Twin", subtitle: "me@b", typeCode: 1 },
    { id: "c", name: "Twin", subtitle: "me@c", typeCode: 1, folderId: "f" }], folders: [{ id: "f", name: "Work" }] })
  v.onSecretEvent(twin)
  eq("the card draws each item a name shares from the panel's list",
    v.secretPrompt.items[0].choices.map(c => c.subtitle + (c.place ? " " + c.place : "")).join("|"), "me@b|me@c \u{F024B} Work")
  v.approveSecretRequest(false)
  v.pickSecretCandidate(0, "a")
  v.approveSecretRequest(false)
  const unpicked = v.written.length
  v.pickSecretCandidate(0, "c")
  v.approveSecretRequest(true)
  check("an approval waits for a pick of one of those offered, and carries it",
    unpicked === 0 && v.written.length === 1 && v.written[0].decision === "allowWindow"
      && JSON.stringify(v.written[0].picks) === '{"0":"c"}', JSON.stringify(v.written))
}
{
  const v = scope(true, { secretInjectionHeadlessUnlock: true, secretTerminalUnlockEpoch: 5 })
  v.onSecretEvent(twin)
  check("after a terminal unlock, a name two items share is passed on unpicked (the helper refuses it), with no notice",
    v.written.length === 1 && v.written[0].decision === "allowOnce" && !v.written[0].picks && v.notices.length === 0,
    JSON.stringify([v.written, v.notices]))
}
check("the socket is wanted with the setting on while signed in (locked or unlocked) and the helper up",
  /readonly property bool secretSocketWanted: secretInjectionEnabled && vaultHelperActive\s*&& \(status === "unlocked" \|\| status === "locked"\)/.test(service), "")
check("a lost helper leaves nothing behind, and a ready one is told what the panel wants",
  /onVaultHelperActiveChanged: \{\s*if \(!vaultHelperActive\) resetSecretInjection\(\)\s*else syncSecretSocket\(\)/.test(service), "")
check("a new list ends the grants the helper no longer honors",
  /onItemsLoadedAtChanged: if \(secretGrantsAnnounced\.length > 0\) revokeSecretGrants\(\)/.test(service)
    && /function onListFinished[\s\S]{0,600}itemsLoadedAt = Date\.now\(\)/.test(service), "")

// --- the popup -------------------------------------------------------------------

check("only the presenting view shows the card or its unlock step, and never over the SSH card or the unlock prompt",
  /readonly property bool presenting: vault\.presenter === panel/.test(popup)
    && /readonly property bool open: presenting && \(vault\.secretPrompt !== null \|\| vault\.secretUnlockPopupOpen\)\s*&& !vault\.sshApprovalPopupOpen && !vault\.pinentryActive/.test(popup), "")
check("it arms after 800 ms with Deny focused, and the approvals wait for it",
  /readonly property int armDelayMs: 800/.test(popup) && /if \(popup\.armed\) denyButton\.forceActiveFocus\(\)/.test(popup)
    && (popup.match(/enabled: popup\.armed/g) || []).length === 2, "")
check("Escape and a click outside the card deny",
  /Qt\.Key_Escape\) \{\s*popup\.vault\.denySecretRequest\(\)/.test(popup)
    && /MouseArea \{\s*anchors\.fill: parent\s*onClicked: popup\.vault\.denySecretRequest\(\)/.test(popup), "")
check("the card shows names and fields only: nothing on it reads a value",
  !/\.value\b/.test(popup), "")
check("each bar's view instantiates it",
  /SecretApprovalPopup \{\s*id: secretApprovalPopup\s*panel: root\s*vault: root\.vault/.test(panel), "")

done()
