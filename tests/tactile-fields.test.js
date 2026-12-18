#!/usr/bin/env node
// Split-view preview, click-to-copy with its mark, the favorite toggle and
// Open & Arm: the real functions run against the detail stand-in, and the
// invariants each must keep.
//
//   node tests/tactile-fields.test.js

const { createSuite, functionBody, loadModule, read, readView } = require("./harness")
const { src, body, makeVault, answer, confirm } = require("./detail-vault")

const Model = loadModule()
const { check, done } = createSuite("tactile-fields")

const row = (id, name, extra, held) => Model.parseItems([Object.assign({ id, type: 1, name, reprompt: 0,
  login: { username: "me", uris: [{ uri: "https://" + id + ".example/" }] },
  qsbwHeld: held || { password: true, totp: true, notes: true } }, extra || {})])[0]
const plain = row("aaa", "Alpha")
const guarded = row("bbb", "Bravo", { reprompt: 1 })

// The detail stand-in plus the functions under test, with the panel open on
// the list and a pane to preview into.
const names = ["refreshPreview", "clearPreview", "engagePreview", "markCopied", "isCopied", "copyPasswordNow",
  "copyPassword", "copyUsername", "copyTotpCode", "repromptConfirmedFor", "openAndArm", "openUrl", "smartCopy", "armTotpFollowup",
  "toggleFavorite", "toggleFavoriteNow", "keepSelection", "syncDetailFavorite"]
function vault(items, fallback) {
  const v = makeVault(items, fallback)
  Object.assign(v, { filteredItems: items, selectedIndex: 0, previewPane: true, opened: true, previewing: false,
    copiedKey: "", reselectId: "", totpTimer: 0, learned: [], opens: [], armed: [], closed: 0, closeOnCopy: false,
    autoTypeEnabled: false, copiedTimer: { restart() {} },
    totpFollowupTimer: { restart() {}, stop() {} }, autoCopyTotpSec: 0,
    previewTotpTimer: { restart() { v.totpTimer++ }, stop() {} },
    Quickshell: { execDetached(a) { v.opens.push(a) } },
    learnFromPick(item) { v.learned.push(item.id) }, close() { v.closed++ },
    copyPasswordAndArm(item) { v.armed.push(item.id) } })
  const make = new Function("root", "with (root) {\n" + names.map(body).join("\n")
    + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")
  Object.assign(v, make(v))
  return v
}

// --- 1. preview ----------------------------------------------------------------

{
  const v = vault([plain, guarded])
  v.refreshPreview()
  check("the highlighted row is previewed, on the list screen",
    v.previewing && v.detailItem.id === "aaa" && v.currentScreen === "main", JSON.stringify(v.detailItem))
  check("a preview asks the helper nothing, learns nothing and holds no secret",
    v.queries.length === 0 && v.learned.length === 0 && v.detailPassword === ""
      && v.detailItem.secretsWithheld === true && v.detailItem.totpKey === "", JSON.stringify(v.queries))
  check("its code is left to the settle timer", v.totpTimer === 1)
  v.selectedIndex = 1
  v.refreshPreview()
  check("it follows the cursor, and a re-prompt item's code is not scheduled",
    v.detailItem.id === "bbb" && v.totpTimer === 1 && v.queries.length === 0)
  v.copyDetailField("password", "Password")
  check("a protected copy from the preview asks first, and marks nothing yet",
    v.repromptPending && v.queries.length === 0 && v.copiedKey === "")
  confirm(v)
  answer(v, 0, true)
  check("confirmed, it copies and marks the field", v.queries[0].kind === "copyField" && v.isCopied("password"))
  check("but a preview keeps no grant: the next copy asks again", v.repromptVerifiedId === "" && !v.repromptSatisfied(guarded))
  v.filteredItems = []
  v.refreshPreview()
  check("only an empty list leaves the pane empty", !v.previewing && v.detailItem === null)
}
{
  // Without the helper the row holds the item: the preview still shows none of
  // it, and a copy from it copies the real value.
  const full = Model.parseItems([{ id: "ccc", type: 1, name: "C", notes: "N0TE", login: { username: "me", password: "S3CRET",
    totp: "JBSWY3DPEHPK3PXP" } }])[0]
  const v = vault([full], true)
  v.refreshPreview()
  check("no helper: the preview still carries no secret",
    !/S3CRET|N0TE|JBSWY3DP/.test(JSON.stringify(v.detailItem)), JSON.stringify(v.detailItem))
  v.copyDetailField("password", "Password")
  check("no helper: copying from the preview copies the value, not the mask", v.copied[0] && v.copied[0][0] === "S3CRET",
    JSON.stringify(v.copied))
  v.engagePreview()
  check("engaging opens the item without learning from it",
    v.currentScreen === "detail" && !v.previewing && v.detailPassword === "S3CRET" && v.learned.length === 0)
}
check("a preview is only made with a pane, a view open, an unlocked vault and the list on screen",
  /previewRow: previewPane && opened && status === "unlocked" && currentScreen === "main"/.test(read("Service.qml")))
check("the placeholder yields to the preview",
  /visible: root\.splitView && root\.vault\.activeScreen === "main" && !root\.vault\.previewing/.test(readView()))

// --- 2. click to copy ------------------------------------------------------------

check("DetailField's box copies, beneath its buttons",
  /CopyArea \{[^}]*onClicked: root\.copyRequested\(\)[\s\S]*?id: fieldActions/.test(read("DetailField.qml")))
for (const [what, key] of [["password", '"password"'], ["public key", '"publicKey"'], ["fingerprint", '"fingerprint"'],
  ["URL", "uriRow.copyKey"]]) {
  const view = readView()
  check(`the ${what} box is clickable and marked`,
    view.includes(`copied: root.vault.isCopied(${key})`) && view.includes(`visible: root.vault.isCopied(${key})`))
}
check("URL rows copy as well as open", /tooltipText: (?:root\.vault\.t\()?"Copy URL"[\s\S]*?tooltipText: (?:root\.vault\.t\()?"Open in browser \(w\)"/.test(readView()))
check("SSH keys offer both copies",
  Model.itemActions({ typeCode: 5, publicKey: "k", fingerprint: "f" }, { screen: "detail" }).map(a => a.id).join()
    === "copyPublicKey,copyFingerprint,share")

// --- 3. favorite -----------------------------------------------------------------

{
  const v = vault([plain, row("zzz", "Zulu")])
  v.selectedIndex = 1
  v.toggleFavorite(v.items[1])
  const command = v.editItemProc.command.join(" ")
  check("the star is saved at once, with no form and no item in QML",
    v.editItemProc.running && v.itemPayloadJson === "" && v.currentScreen === "main"
      && v.items.find(i => i.id === "zzz").favorite && v.pendingSave.form === null && v.queries.length === 0)
  check("the command writes back the vault's own item", /bw get item -- /.test(command)
    && /\.favorite = true/.test(command) && /bw edit item -- /.test(command) && /\|\| exit 1/.test(command), command)
  check("the cursor stays on its item", v.reselectId === "zzz", v.reselectId)
  v.onSaveItemFinished(1, "", "refused")
  check("a refusal puts the star back and keeps no draft",
    !v.items.find(i => i.id === "zzz").favorite && v.failedSave === null && /Could not save Zulu/.test(v.errorMessage))
}
{
  const v = vault([guarded])
  v.toggleFavorite(guarded)
  check("a re-prompt item asks before it is edited", v.repromptPending && !v.editItemProc.running)
  check("an SSH key has no favorite command", Model.favoriteItemCommand("k", 5, true).length === 0)
}
check("* and the palette toggle it",
  /case "\*": if \(item\) toggleFavorite\(item\)/.test(src) && /lower === "\*"[\s\S]{0,80}toggleFavorite/.test(readView())
    && Model.itemActions(plain, { screen: "main" }).some(a => a.id === "toggleFavorite" && a.label === "Add to favorites"))

// --- 4. open and arm ---------------------------------------------------------------

{
  const v = vault([plain])
  check("a login with a website is opened and its password copied",
    v.openAndArm(plain) === true && v.opens.length === 1 && v.queries.some(q => q.kind === "copyPassword")
      && v.armed.length === 0)
  const a = vault([plain])
  a.autoTypeEnabled = true
  a.openAndArm(plain)
  check("with auto-type on it is armed instead", a.opens.length === 1 && a.armed.join() === "aaa"
    && !a.queries.some(q => q.kind === "copyPassword"))
  const g = vault([guarded])
  g.openAndArm(guarded)
  check("a re-prompt item opens and copies nothing until confirmed",
    g.repromptPending && g.opens.length === 0 && g.queries.length === 0)
  g.cancelReprompt()
  check("and nothing once canceled", g.opens.length === 0 && g.queries.length === 0)
  const none = row("ddd", "D", { login: { username: "me", uris: [{ uri: "ssh://host" }] } })
  check("no openable website is not for Shift+Enter", vault([none]).openAndArm(none) === false)
}
{
  // The palette's copy (closeAfter) closes as Enter's does, after the prompt;
  // the letter's leaves the panel open.
  const g = vault([guarded])
  g.closeOnCopy = true
  g.copyPassword(guarded, true)
  check("palette copy: no close while the re-prompt asks", g.repromptPending && g.closed === 0)
  confirm(g)
  check("palette copy: closes once confirmed", g.queries.some(q => q.kind === "copyPassword") && g.closed === 1)
  check("palette copy: arms the TOTP follow-up as Enter's does, once confirmed",
    g.totpFollowupActive === true && g.totpFollowupItem && g.totpFollowupItem.id === "bbb")
  const p = vault([plain])
  p.closeOnCopy = true
  p.copyPassword(plain)
  check("letter copy: stays open", p.queries.some(q => q.kind === "copyPassword") && p.closed === 0)
  p.copyUsername(plain)
  check("letter username: stays open", p.closed === 0)
  p.copyUsername(plain, true)
  check("palette username: closes", p.closed === 1)
  const t = vault([guarded])
  t.closeOnCopy = true
  t.copyTotpCode(guarded, true)
  check("palette TOTP: no close while the re-prompt asks", t.repromptPending && t.closed === 0)
  confirm(t)
  check("palette TOTP: closes once confirmed", t.closed === 1)
  const f = vault([guarded])
  Object.assign(f, { closeOnCopy: true, totpFollowupActive: true, totpFollowupItem: guarded })
  f.copyTotpCode(guarded, true)
  check("palette TOTP during the follow-up: no prompt, closes", !f.repromptPending && f.closed === 1)
}
const interceptor = readView().slice(readView().indexOf("id: shortcutInterceptor"), readView().indexOf("id: keyCatcher"))
check("Shift+Enter is taken ahead of Enter, only where the catcher has the keys",
  /Qt\.Key_Return[\s\S]{0,200}Qt\.ShiftModifier[\s\S]{0,100}!keyCatcher\.blocked[\s\S]*?openAndArmOrEnter/.test(interceptor))

done()
