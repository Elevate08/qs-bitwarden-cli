#!/usr/bin/env node
// Large type: the cells one secret is spelled out in, the re-prompt in front
// of it, what drops it again, and the wiring to the overlay.
//
//   node tests/large-type.test.js

const { createSuite, functionBody, read } = require("./harness")
const { Model, src, body, handlerBody } = require("./detail-vault")
const { check, eq, done } = createSuite("large-type")

// --- cells ---------------------------------------------------------------------

const cells = Model.largeTypeCells("aZ7!é €")
eq("classes", cells.map(c => c.kind).join(), "letter,letter,digit,symbol,letter,space,symbol")
eq("positions are 1-based", cells.map(c => c.index).join(), "1,2,3,4,5,6,7")
eq("a space is marked", cells[5].display, "␣")
const astral = Model.largeTypeCells("a\u{1F511}b")
check("a code point outside the BMP is one cell",
  astral.length === 3 && astral[1].ch === "\u{1F511}" && astral[1].kind === "symbol" && astral[2].index === 3,
  JSON.stringify(astral))
// Table: nothing invisible, and no two look alike.
const invisible = ["\t", "\n", "\r", " ", "​", "­", "　", "﻿", "\u0000", "\u{e0041}"]
const shown = invisible.map(ch => Model.largeTypeCells(ch)[0])
check("invisible characters get distinct visible stand-ins",
  shown.every(c => c.kind === "space" && c.display !== c.ch)
    && new Set(shown.map(c => c.display)).size === invisible.length, JSON.stringify(shown))
check("a lone combining mark is drawn on a dotted circle",
  Model.largeTypeCells("́")[0].display === "◌́", "")
check("nothing gives no cells", Model.largeTypeCells(null).length === 0 && Model.largeTypeCells("").length === 0, "")

// --- the primary secret -----------------------------------------------------------

eq("a login's password", Model.largeTypePrimary({ typeCode: 1, hasPassword: true }).key, "password")
eq("a card's number", Model.largeTypePrimary({ typeCode: 3, card: { number: "1111" } }).key, "cardNumber")
check("none for a note, or a login without a password",
  Model.largeTypePrimary({ typeCode: 2 }) === null && Model.largeTypePrimary({ typeCode: 1, hasPassword: false }) === null, "")

// --- the vault, run against a stand-in -------------------------------------------

const names = ["openLargeType", "showPrimaryLargeType", "loadLargeType", "showLargeType", "onLargeTypeTick",
  "copyLargeType", "closeLargeType", "recheckLargeType", "repromptConfirmedFor", "itemNeedsReprompt", "repromptSatisfied", "withReprompt", "submitReprompt",
  "helperRow", "applyTotpCode", "totpWanted", "isFieldRevealed"]
const listed = Model.parseItems([
  { id: "g1", type: 1, name: "Bank", reprompt: 1, login: { username: "me" }, qsbwHeld: { password: true, totp: true } },
  { id: "n1", type: 1, name: "Mail", reprompt: 0, login: { username: "me" }, qsbwHeld: { password: true } }
])
const row = id => listed.find(i => i.id === id)

function makeVault() {
  const v = {
    Model, t: s => s, items: listed, status: "unlocked", vaultEpoch: 1, vaultHelperActive: true, currentScreen: "main",
    detailItem: null, revealedFields: {}, errorMessage: "", liveTotp: "", totpFollowupActive: false,
    totpCopyItemId: "", screenBeforeSshApproval: "main",
    repromptPending: false, repromptBusy: false, repromptItemId: "", repromptItemName: "", repromptError: "", repromptEpoch: -1, repromptVerifiedId: "", repromptActionId: "", repromptCallback: null,
    largeTypeActive: false, largeTypeTitle: "", largeTypeLabel: "", largeTypeText: "", largeTypeExpiresAt: 0,
    largeTypeSecondsLeft: 0, largeTypeItemId: "", largeTypeFieldKey: "", largeTypeSeq: 0, largeTypeTotpStep: 0,
    largeTypeTimeoutSec: 60, largeTypeReprompt: false, largeTypeBlocked: false,
    queries: [], answers: [], totps: [], copied: [],
    vaultQuery(kind, args, cb) { v.queries.push({ kind, args }); v.answers.push(cb) },
    fetchTotp(id) { v.totps.push(id) }, resetAutoLockTimer() {},
    getSelectedItem() { return row("n1") },
    copyToClipboard(value, label) { v.copied.push([value, label]) },
    verifyMasterPassword(pw, cb) { v.verify = cb }
  }
  v.root = v
  const make = new Function("root", "with (root) {\n" + names.map(body).join("\n")
    + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")
  Object.assign(v, make(v))
  return v
}
const held = v => JSON.stringify([v.largeTypeText, v.largeTypeTitle, v.largeTypeLabel, v.largeTypeItemId])
const EMPTY = JSON.stringify(["", "", "", ""])

{
  const v = makeVault()
  v.openLargeType(row("g1"), "password", "Password")
  check("a re-prompt item asks first and fetches nothing",
    v.repromptPending && v.queries.length === 0 && !v.largeTypeActive, JSON.stringify(v.queries))
  v.submitReprompt("pw"); v.verify(false)
  check("a wrong password fetches nothing", v.queries.length === 0 && !v.largeTypeActive, "")
  v.submitReprompt("pw"); v.verify(true)
  check("once confirmed only the one field is asked of the helper",
    v.queries.length === 1 && v.queries[0].kind === "field" && v.queries[0].args.field === "password",
    JSON.stringify(v.queries))
  v.answers[0](true, "hunter2")
  check("and it is shown", v.largeTypeActive && v.largeTypeText === "hunter2" && v.largeTypeTitle === "Bank", held(v))
  v.copyLargeType()
  eq("Copy copies what is shown", JSON.stringify(v.copied), JSON.stringify([["hunter2", "Password"]]))
  v.closeLargeType()
  check("closing keeps nothing", !v.largeTypeActive && held(v) === EMPTY, held(v))
}
{
  const v = makeVault()
  v.openLargeType(row("g1"), "totp", "Verification code")
  check("a protected TOTP code waits for the prompt", v.repromptPending && v.totps.length === 0, "")
  v.submitReprompt("pw"); v.verify(true)
  v.applyTotpCode("g1", "123456")
  check("then the live code is shown", v.largeTypeActive && v.largeTypeText === "123456", held(v))
  v.largeTypeExpiresAt = Date.now() - 1
  v.onLargeTypeTick()
  check("the timeout drops it", !v.largeTypeActive && held(v) === EMPTY, held(v))
  v.applyTotpCode("g1", "654321")
  check("a later code does not bring it back", !v.largeTypeActive && v.largeTypeText === "", held(v))
}
{
  const v = makeVault()
  v.showPrimaryLargeType()
  v.closeLargeType()
  v.answers[0](true, "late")
  check("an answer after a close is dropped", !v.largeTypeActive && held(v) === EMPTY, held(v))
  v.showPrimaryLargeType()
  v.vaultEpoch++
  v.answers[1](true, "late")
  check("an answer from another vault generation is dropped", v.largeTypeText === "", held(v))
}

for (const key of ["password", "totp"]) {
  const v = makeVault()
  v.openLargeType(row("n1"), key, key)
  if (key === "totp") v.applyTotpCode("n1", "123456")
  else v.answers[0](true, "secret")
  v.recheckLargeType()
  check(`${key}: an unchanged list leaves it up`, v.largeTypeActive, held(v))
  v.items = listed.map(i => Object.assign({}, i, { reprompt: 1 }))
  v.recheckLargeType()
  check(`${key}: a sync that turns the re-prompt on takes it down`, !v.largeTypeActive && held(v) === EMPTY, held(v))
}
check("an accepted list is rechecked", /recheckTotpFollowup\(\)\s*recheckLargeType\(\)/.test(src), "")

// --- what drops it ------------------------------------------------------------------

for (const name of ["dropVaultSecrets", "beginPinentry", "open", "onScreenLockState"]) {
  check(`${name}() closes large type`, /closeLargeType\(\)/.test(body(name)), body(name))
}
for (const name of ["onCurrentScreenChanged", "onStatusChanged"]) {
  check(`${name} closes large type`, /closeLargeType\(\)/.test(handlerBody(src, name)), handlerBody(src, name))
}
check("an SSH approval or unlock request closes it",
  /largeTypeBlocked: sshPrompt !== null \|\| sshUnlockRequest !== null\s*onLargeTypeBlockedChanged: if \(largeTypeBlocked\) closeLargeType\(\)/.test(src), "")
check("logout locks, and so drops it, before bw logout runs",
  /lockVault\(\)[\s\S]*logoutProc\.running = true/.test(body("logoutAccount")), body("logoutAccount"))
check("lock, logout and account switch all reach dropVaultSecrets()",
  /dropVaultState\(\)/.test(body("lockVault")) && /dropVaultState\(\)/.test(body("leaveActiveAccount"))
    && /dropVaultSecrets\(\)/.test(body("dropVaultState")), "")

// --- wiring ---------------------------------------------------------------------------

const overlay = read("LargeTypeOverlay.qml")
const panel = read("Panel.qml")
check("only the presenting view shows the overlay, and not over pinentry",
  /presenting: vault\.presenter === panel/.test(overlay)
    && /open: presenting && vault\.largeTypeActive && !vault\.pinentryActive/.test(overlay), "")
check("Escape and a click outside close it",
  /Key_Escape[\s\S]{0,80}closeLargeType\(\)/.test(overlay) && /onClicked: overlay\.vault\.closeLargeType\(\)/.test(overlay), "")
check("no cells exist while it is not showing",
  /model: overlay\.open \? Model\.largeTypeCells\(overlay\.vault\.largeTypeText\) : \[\]/.test(overlay), "")
check("the panel builds the overlay", /LargeTypeOverlay \{/.test(panel), "")
check("Ctrl+L works from the key catcher and the search box",
  (panel.match(/Key_L\) \{[\s\S]{0,100}?showPrimaryLargeType\(\)/g) || []).length === 2, "")
const palette = functionBody(panel, "runPaletteAction")
check("the palette's entries go through openLargeType()",
  ["largePassword", "largeCard", "largeTotp"].every(id => new RegExp(`case "${id}": root\\.vault\\.openLargeType\\(`).test(palette)),
  palette)
check("sensitive detail fields offer it",
  (panel.match(/onLargeTypeRequested: root\.showDetailLargeType\(/g) || []).length === 6
    && /signal largeTypeRequested\(\)/.test(read("DetailField.qml")), "")

done()
