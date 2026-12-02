#!/usr/bin/env node
// "Share via Send": the draft per item type, the confirmation and re-prompt
// before any secret is read, what clears it, and the palette entry.
//
//   node tests/share-via-send.test.js

const { createSuite, functionBody, loadModule, read, readPluginSource } = require("./harness")
const { makeVault: makeStandIn, answer, confirm } = require("./detail-vault")

const Model = loadModule()
const { check, done } = createSuite("share-via-send")
const eq = (label, actual, expected) => check(label, JSON.stringify(actual) === JSON.stringify(expected), `got ${JSON.stringify(actual)}`)

const detail = raw => Model.itemDetailFromObject(raw)
const scopes = d => Model.shareSendOptions(d).map(o => o.id)

// --- drafts ----------------------------------------------------------------------

const login = detail({ id: "l", type: 1, name: "Bank", notes: "login notes",
  login: { username: "me", password: "hunter2", totp: "SEED", uris: [{ uri: "https://bank.example" }] },
  fields: [{ name: "pin", value: "4242", type: 1 }] })
eq("login scopes", scopes(login), ["password", "login"])
eq("password only is the password and nothing else",
  Model.buildItemSendDraft(login, { password: "hunter2" }, "password"), { name: "Bank", text: "hunter2" })
eq("login details: username, password, website; no notes, TOTP key or custom field",
  Model.buildItemSendDraft(login, { password: "hunter2" }, "login").text,
  "Username: me\nPassword: hunter2\nWebsite: https://bank.example")
check("a secret comes from `secrets` only, never from the item",
  Model.buildItemSendDraft(login, {}, "password") === null && Model.buildItemSendDraft(login, {}, "login") === null)
eq("a login with no password shares its public details",
  scopes(detail({ id: "u", type: 1, login: { username: "me" } })), ["login"])
eq("an empty login offers nothing", scopes(detail({ id: "e", type: 1, login: {} })), [])

const note = detail({ id: "n", type: 2, name: "Words", notes: "one\ntwo" })
eq("note scopes", scopes(note), ["note"])
eq("note text", Model.buildItemSendDraft(note, { notes: "one\ntwo" }, "note").text, "one\ntwo")

const card = detail({ id: "c", type: 3, name: "Visa", card: { cardholderName: "Me", brand: "Visa",
  number: "4111111111111111", expMonth: "4", expYear: "2030", code: "123" } })
eq("card reads number and code", Model.shareSendOptions(card)[0].keys, ["cardNumber", "cardCode"])
eq("card text", Model.buildItemSendDraft(card, { cardNumber: "4111111111111111", cardCode: "123" }, "card").text,
  "Cardholder: Me\nBrand: Visa\nNumber: 4111111111111111\nExpiry: 4/2030\nSecurity code: 123")
check("a card with a secret missing makes no partial draft",
  Model.buildItemSendDraft(card, { cardNumber: "4111111111111111" }, "card") === null)

const identity = detail({ id: "i", type: 4, name: "Me", identity: { firstName: "Ada", lastName: "L",
  email: "ada@example.com", phone: "555", city: "York", ssn: "SSN-1", passportNumber: "PASS-1", licenseNumber: "LIC-1" } })
eq("identity text leaves government numbers out",
  Model.buildItemSendDraft(identity, { ssn: "SSN-1" }, "identity").text,
  "Name: Ada L\nEmail: ada@example.com\nPhone: 555\nAddress: York")

const ssh = Object.assign(detail({ id: "s", type: 5, name: "Key",
  sshKey: { publicKey: "ssh-ed25519 AAAA", fingerprint: "SHA256:x", privateKey: "PRIVATE-1" } }),
  { privateKey: "PRIVATE-2", notes: "PRIVATE-3" })
eq("SSH: one public scope, reading no secret", Model.shareSendOptions(ssh).map(o => [o.id, o.keys]), [["sshPublic", []]])
const sshDraft = Model.buildItemSendDraft(ssh, { privateKey: "PRIVATE-4", password: "PRIVATE-5", notes: "PRIVATE-6" }, "sshPublic")
eq("SSH: public key and fingerprint only", sshDraft.text, "Public key: ssh-ed25519 AAAA\nFingerprint: SHA256:x")
check("SSH: no other scope exists",
  ["password", "login", "note", "card", "identity"].every(s => Model.buildItemSendDraft(ssh, { password: "p", notes: "n" }, s) === null))

check("an item still being saved offers nothing",
  Model.shareSendOptions(Object.assign({}, login, { id: Model.pendingItemId(1) })).length === 0)
eq("defaults expire quickly", Model.shareSendDefaults(), { hidden: true, days: 1, maxAccess: 1 })

// --- palette ----------------------------------------------------------------------

for (const screen of ["main", "detail"]) {
  check(`${screen}: Share via Send is in the palette`,
    Model.filterActions(Model.itemActions(login, { screen }), "share").map(a => a.id).join() === "share")
  check(`${screen}: not offered for an item with nothing to share`,
    !Model.itemActions({ id: "e", typeCode: 2 }, { screen }).some(a => a.id === "share"))
}

// --- the vault's flow, against a stand-in ---------------------------------------------

const src = readPluginSource("Panel.qml")
const names = ["prepareShareViaSend", "cancelShareViaSend", "confirmShareViaSend", "shareStillWanted",
  "readShareSecrets", "openShareDraft", "discardShareDraft", "clearShareState", "openSends", "beginCreateSend"]

const listed = Model.parseItems([
  { id: "g", type: 1, name: "Guarded", reprompt: 1, login: { username: "me" }, qsbwHeld: { password: true } },
  { id: "k", type: 3, name: "Card", card: { brand: "Visa", number: "1111" }, qsbwHeld: { cardCode: true } }
])
const row = id => listed.find(i => i.id === id)

function makeVault(items, fallback) {
  const v = makeStandIn(items || listed, fallback)
  Object.assign(v, { sendBusy: false, createSendProc: { running: false }, sendMode: "list", sendFormName: "",
    sendFormText: "", sendFormHidden: false, sendFormDays: 7, sendFormMaxAccess: 0, sendFormPassword: "",
    sendError: "", sendIndex: 0, loadSends() {}, presenter: { focusField() {} }, Qt: { callLater() {} } })
  Object.assign(v, new Function("root", "with (root) {\n" + names.map(n => functionBody(src, n)).join("\n")
    + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")(v))
  return v
}

{
  const v = makeVault()
  v.openDetail(row("g"))
  v.prepareShareViaSend(v.detailItem)
  check("preparing only asks: no read, no re-prompt, no Send form",
    v.pendingShare && v.queries.length === 0 && !v.repromptPending && v.sendFormText === "" && v.currentScreen === "detail")
  v.confirmShareViaSend("password")
  check("confirming a protected item asks for the master password first", v.repromptPending && v.queries.length === 0)
  confirm(v)
  eq("then reads only that scope's field", v.queries.map(q => [q.kind, q.args.field]), [["field", "password"]])
  answer(v, 0, true, "hunter2")
  eq("and opens the Send form with the draft and safe defaults",
    [v.currentScreen, v.sendMode, v.sendFormName, v.sendFormText, v.sendFormHidden, v.sendFormDays, v.sendFormMaxAccess],
    ["sends", "create", "Guarded", "hunter2", true, 1, 1])
  v.clearShareState()
  eq("clearing drops the draft", [v.sendFormText, v.sendFormName, v.sendMode, v.shareDraftActive], ["", "", "list", false])
}

for (const [why, interrupt] of [
  ["cancel", v => v.cancelShareViaSend()],
  ["a close", v => v.clearShareState()],
  ["a lock, logout or switch", v => { v.vaultEpoch++ }],
  ["leaving the item", v => v.openDetail(row("g"))]]) {
  const v = makeVault()
  v.openDetail(row("k"))
  v.prepareShareViaSend(v.detailItem)
  v.confirmShareViaSend("card")
  interrupt(v)
  answer(v, 0, true, "4111111111111111")
  check(`after ${why} a late answer reads no more and fills nothing`,
    v.queries.length === 1 && v.sendFormText === "" && v.currentScreen !== "sends", JSON.stringify(v.queries))
}

{
  const v = makeVault()
  v.openDetail(row("k"))
  v.prepareShareViaSend(v.detailItem)
  v.confirmShareViaSend("card")
  answer(v, 0, true, "4111111111111111")
  answer(v, 1, false, null)
  check("one failed read makes no draft", v.sendFormText === "" && v.currentScreen === "detail" && v.errorMessage !== "")
  v.prepareShareViaSend(v.detailItem)
  v.cancelShareViaSend()
  v.confirmShareViaSend("card")
  check("a cancelled question cannot be confirmed", v.queries.length === 2)
}

{
  // No helper: the detail already holds the value.
  const v = makeVault(Model.parseItems([{ id: "f", type: 1, name: "F", login: { password: "pw" } }]), true)
  v.openDetail(v.items[0])
  v.prepareShareViaSend(v.detailItem, "password")
  v.confirmShareViaSend("password")
  eq("without the helper the draft comes from the detail", [v.sendFormText, v.queries.length], ["pw", 0])
}

// --- wiring -----------------------------------------------------------------------------

const service = read("Service.qml")
const body = name => functionBody(service, name)
check("lock, logout and switch clear it", /clearShareState\(\)/.test(body("dropVaultSecrets")))
check("closing the panel clears it", /clearShareState\(\)/.test(body("close")) && /clearShareState\(\)/.test(body("open"))
  && /else abandonAuthSecrets\(\)\s*clearShareState\(\)/.test(service))
check("a screen change drops the question and, off Sends, the draft",
  /if \(screen !== "detail"\) cancelShareViaSend\(\)\s*if \(screen !== "sends"\) discardShareDraft\(\)/.test(service))
check("leaving the create form drops the draft", /onSendModeChanged: if \(sendMode !== "create"\) discardShareDraft\(\)/.test(service))
check("Escape cancels the question", /if \(pendingShare\) \{\s*cancelShareViaSend\(\)/.test(body("handleEscape")))
const view = read("Panel.qml")
check("the banner takes 1 or 2 from the keyboard and Enter does nothing under it",
  /root\.vault\.confirmShareViaSend\(choice\.id\)/.test(view) && /if \(root\.vault\.pendingShare\) return/.test(view))

done()
