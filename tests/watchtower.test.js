// Watchtower: the vault health audit, the opt-in breach check and guided
// rotation. The helper's audit (vault/src/audit.rs) and the shell's copy in
// BitwardenModel.js must give the same report; neither may hand on a password
// or a hash of one; the breach check sends five hex digits a password and
// nothing that ties them to an item.
//
// Needs the helper built at vault/target/debug/ (cargo build --manifest-path
// vault/Cargo.toml --locked).

const fs = require("fs")
const path = require("path")
const { spawn } = require("child_process")
const { repoRoot, read, loadModule, functionBody, createSuite } = require("./harness")

const Model = loadModule()
const { check, eq, done } = createSuite("watchtower")
// JSON with object keys sorted, to compare the helper's answers (serde_json
// sorts them) with the shell's.
const canonical = value => JSON.stringify(value, (key, v) =>
  v && typeof v === "object" && !Array.isArray(v) ? Object.fromEntries(Object.keys(v).sort().map(k => [k, v[k]])) : v)

// --- the analyzer --------------------------------------------------------------

{
  const rust = read("vault/src/audit.rs")
  const list = rust.slice(rust.indexOf("pub const COMMON_PASSWORDS"), rust.indexOf("];", rust.indexOf("pub const COMMON_PASSWORDS")))
  const rustWords = [...list.matchAll(/"([^"]*)"/g)].map(m => m[1])
  eq("the shell's common-password list is the helper's, in order", JSON.stringify(Model.COMMON_PASSWORDS), JSON.stringify(rustWords))
}

const today = Model.auditToday(Date.now())
const pad = n => (n < 10 ? "0" : "") + n
// A card that runs out at the end of next month: always "expiring".
const soon = today.month === 12 ? { m: 1, y: today.year + 1 } : { m: today.month + 1, y: today.year }

const vaultItems = [
  { id: "a", type: 1, name: "Bank", login: { username: "me", password: "Xk9#mP2qLr8$Tz4w", totp: "JBSWY3DP",
    uris: [{ uri: "http://bank.test" }, { uri: "http://localhost" }, { uri: "http://abcdefé" }] } },
  { id: "b", type: 1, name: "Mail", login: { password: "Xk9#mP2qLr8$Tz4w", uris: [{ uri: "https://mail.test" }] } },
  { id: "c", type: 1, name: "Old", login: { password: "hunter2" } },
  { id: "d", type: 1, name: "Empty", login: { password: "" } },
  { id: "e", type: 3, name: "Visa", card: { expMonth: String(soon.m), expYear: String(soon.y) } },
  { id: "f", type: 3, name: "Amex", card: { expMonth: 1, expYear: 20 } },
  { id: "g", type: 2, name: "Note", notes: "hunter2" },
  { id: "h", type: 1, name: "Shop", login: { username: "jane.doe@mail.test", password: "jane.doe#Qx81",
    uris: [{ uri: "https://login.shop.test" }] } },
  { id: "i", type: 1, name: "Café", login: { password: "Pässwörd-Ünïcødé-✓-2024", totp: "x" } },
  { id: "j", type: 1, name: "Pattern", login: { password: "Qwerty123456!", totp: "x" } },
  { id: "k", type: 1, name: "Strong", login: { password: "correct-horse-battery-staple", totp: "x" } },
  { id: "l", type: 1, name: "Swaps", login: { password: "P@ssw0rd2024!", totp: "x" } },
  { id: "m", type: 1, name: "Site", login: { password: "Example!9xQ#trv", totp: "x", uris: [{ uri: "https://www.example.com/x" }] } },
  { id: "n", type: 1, name: "Old", login: { password: "hunter2", totp: "x" } }
]
const local = Model.auditItems(JSON.parse(JSON.stringify(vaultItems)), today)

{
  const byId = Object.fromEntries(local.items.map(e => [e.id, e]))
  eq("a reused login, also on plain HTTP once (localhost and a mangled host aside)",
    JSON.stringify([byId.a.issues, byId.a.insecureUris, byId.a.reuseGroup]), JSON.stringify([["reused", "insecure"], 2, 1]))
  eq("a card past its month is expired; one inside 60 days of it is expiring",
    [byId.f.issues, byId.f.expiry, byId.e.issues, byId.e.expiry].join("|"), `expired|01/2020|expiring|${pad(soon.m)}/${soon.y}`)
  eq("a common password is weak, with why", JSON.stringify([byId.c.issues, byId.c.strength.reasons]),
    JSON.stringify([["reused", "weak", "no2fa"], ["Too short", "Common password"]]))
  check("a note and an empty password have no findings", !byId.g && !byId.d, JSON.stringify(local.items.map(e => e.id)))
  const text = JSON.stringify(local)
  check("the shell's report holds no password", !/hunter2|Xk9#|JBSWY|Qx81|Pässw/.test(text), text)
}

// --- the breach check, shell side ----------------------------------------------------

{
  eq("SHA-1 of UTF-8, uppercase", Model.sha1Hex("é🔑") + Model.sha1Hex(""),
    "46F32153C9C464544EE2B3980207AFC03133DBB6" + "DA39A3EE5E6B4B0D3255BFEF95601890AFD80709")
  const prefixes = Model.breachPrefixesOf(vaultItems)
  check("prefixes are five hex digits, each once and sorted",
    prefixes.every(Model.isBreachPrefix) && prefixes.join() === [...new Set(prefixes)].sort().join() && prefixes.includes("F3BBB"),
    prefixes.join())

  const command = Model.breachRangeCommand()
  const script = command[command.length - 1]
  check("the fetch asks for padding, over HTTPS only, and takes prefixes from the environment, not its argv",
    /-H 'Add-Padding: true'/.test(script) && /--proto =https/.test(script) && /--max-redirs 0/.test(script)
      && script.includes("$" + Model.breachPrefixesEnvVar()) && /curl -q -sS --fail -K -/.test(script)
      && command.join(" ").startsWith("setsid bash -c "), script)

  // The fetch against a stand-in curl that answers each config url (and its
  // output) with a -w line: one curl for the whole group, in parallel.
  const dir = fs.mkdtempSync(path.join(require("os").tmpdir(), "qsbw-hibp-"))
  fs.writeFileSync(path.join(dir, "curl"), `#!/bin/bash
[ "$1" = -V ] && { echo "curl 8.23.0 (stub)"; echo "Features: HTTP2"; exit 0; }
for a in "$@"; do case "$a" in *F3BBB*|*00000*|*12345*|*ABCDE*) echo "prefix in argv: $a" >&2; exit 9;; esac; done
[[ " $* " == *" --parallel "* ]] && echo x >> "${dir}/calls"
while IFS= read -r line; do case "$line" in
  url\\ =\\ *) u="\${line#url = \\"}"; u="\${u%\\"}" ;;
  output\\ =\\ *) o="\${line#output = \\"}"; o="\${o%\\"}"; case "$u" in
    */range/F3BBB) printf '0000000000000000000000000000000000A:0\\r\\nD66A63D4BF1747940578EC3D0103530E21D:17043\\r\\n' > "$o"; echo "0 200 $u" ;;
    */range/00000) echo "22 404 $u" ;;
    */range/ABCDE) echo "7 000 $u" ;;
    *) printf '<html>' > "$o"; echo "0 200 $u" ;;
  esac ;;
esac; done
`, { mode: 0o755 })
  const env = Object.assign({}, process.env, { PATH: dir + ":" + process.env.PATH, [Model.breachPrefixesEnvVar()]: "F3BBB 00000 ;rm 12345 ABCDE" })
  const out = require("child_process").execFileSync(command[0], command.slice(1), { env }).toString()
  const calls = fs.existsSync(path.join(dir, "calls")) ? fs.readFileSync(path.join(dir, "calls"), "utf8").length / 2 : 0
  fs.rmSync(dir, { recursive: true, force: true })
  const parsed = Model.parseBreachRanges(out, ["F3BBB", "00000", "12345", "ABCDE"])
  eq("one parallel curl fetches the group; a failed fetch is failed, an unreachable one also unreachable; a garbage prefix is never fetched",
    JSON.stringify([calls, Object.keys(parsed.ranges).sort(), parsed.failed.sort(), parsed.unreachable]),
    JSON.stringify([1, ["12345", "F3BBB"], ["00000", "ABCDE"], ["ABCDE"]]))
  const found = Model.breachMatchItems(vaultItems, parsed.ranges)
  eq("the shell matches the full hash locally; an unreadable range is not checked; padding is no breach",
    JSON.stringify(found), JSON.stringify({ checked: ["F3BBB"], breached: [{ id: "c", count: 17043 }, { id: "n", count: 17043 }] }))
}

// --- the screen's rows ----------------------------------------------------------------

{
  const report = Model.parseAuditReport(local)
  const rows = vaultItems.map(i => ({ id: i.id, name: i.name, typeCode: i.type }))
  const all = Model.watchtowerRows(report, rows, { c: 17043 }, "all")
  eq("breached first; a missing second factor alone is not an issue under All",
    all[0].id + "|" + all[0].badges[0] + "|" + all.some(r => r.id === "i"), "c|Breached (17,043 times)|false")
  eq("a breached, reused or weak login can be rotated; a card or HTTP-only finding cannot",
    ["c", "a", "e"].map(id => all.find(r => r.id === id).rotatable).join(), "true,true,false")
  check("rows carry no secret", !/hunter2|Xk9#/.test(JSON.stringify(all.map(r => [r.badges, r.issues, r.name]))), "")
  const counts = Model.watchtowerCounts(report, rows, {})
  const marked = Model.watchtowerCounts(report, rows.slice(1), { c: 17043, gone: 3 })
  check("Missing 2FA is its own tab, and each tab counts the rows it lists",
    counts.no2fa > 0 && counts.breached === 0 && counts.cards === 2
      && Model.watchtowerFilters().every(f => marked[f.id] === Model.watchtowerRows(report, rows.slice(1), { c: 17043, gone: 3 }, f.id).length),
    JSON.stringify([counts, marked]))
}

// --- rotation ----------------------------------------------------------------------------

{
  // The save against a stand-in bw: `get` answers the stored item, `edit`
  // prints what it was given, decoded.
  const dir = fs.mkdtempSync(path.join(require("os").tmpdir(), "qsbw-rotate-"))
  fs.writeFileSync(path.join(dir, "bw"), `#!/bin/bash
case "$1 $2 $4" in
  "get item c") printf '%s' '{"id":"c","type":1,"name":"Old","login":{"username":"me","password":"hunter2"}}' ;;
  "get item k") printf '%s' '{"id":"k","type":3,"name":"Card"}' ;;
  "edit item "*) base64 -d ;;
esac
`, { mode: 0o755 })
  const save = (id, password) => require("child_process").spawnSync("bash", Model.rotationSaveCommand(id).slice(1), {
    env: Object.assign({}, process.env, { PATH: dir + ":" + process.env.PATH, QSBW_ITEM: "", [Model.rotationPasswordEnvVar()]: password })
  })
  const saved = save("c", "N3w-Pässwörd!")
  const item = JSON.parse(saved.stdout.toString()).items[0]
  check("a rotation's save writes the stored item with only its password changed, from the environment",
    saved.status === 0 && item.login.password === "N3w-Pässwörd!" && item.login.username === "me", saved.stdout.toString() + saved.stderr)
  check("and saves nothing for anything but a login, or without a new password",
    save("k", "x").status !== 0 && save("c", "").status !== 0, "")
  fs.rmSync(dir, { recursive: true, force: true })
  eq("Copy, Save & Open Site opens the first website that can be opened",
    Model.rotationSiteUrl({ uris: ["ftp://x", "old.test"] }), Model.normalizeOpenableUrl("old.test").url)
}

// --- the service ----------------------------------------------------------------------------

const service = read("Service.qml")
const body = name => functionBody(service, name)
{
  // A rotation against a stand-in vault: accepted once (behind any
  // re-prompt), staged by reference and saved through the edit process with
  // the password by reference, the held copy dropped.
  const names = ["startRotation", "acceptRotationPassword", "acceptRotationNow", "stageRotationPassword", "onRotationStaged",
    "saveRotation", "saveRotationNow", "finishRotationSave", "endRotation", "discardRotation", "itemEnv", "copyGenerated", "rotationNotSaved"]
  const v = { Model, status: "unlocked", opened: true, items: [{ id: "c", name: "Old", typeCode: 1, uris: ["old.test"] }],
    genValue: "", genBusy: false, generatorFeedsForm: false, genOpts: { type: "password" }, currentScreen: "watchtower", errorMessage: "", itemChangeError: "", pendingSave: null,
    rotationItemId: "", rotationItemName: "", rotationSecretName: "", rotationStagingName: "", rotationAutoSaveName: "", rotationOpenSite: false, rotationSiteOpened: false, rotationSaving: false,
    rotationSaveRef: "", rotationSaved: null, itemPayloadJson: "", watchtowerBreached: { c: 9 }, watchtowerReport: {}, itemsLoadedAt: 0,
    log: [], forgotten: [], held: 0, prompt: null,
    get rotationActive() { return this.rotationItemId !== "" },
    get rotationStaged() { return this.rotationSecretName !== "" },
    openGenerator() { this.currentScreen = "generator"; this.genValue = "Fresh-Value-1" },
    closeGenerator() { this.currentScreen = "watchtower" },
    copyToClipboard(text) { this.log.push("copy:" + text) },
    openUrl(url) { this.log.push("open:" + url) },
    newHeldName() { return "pw" + (++this.held) },
    forgetVaultSecret(name) { this.forgotten.push(name) },
    // A re-prompt item: the action waits for the confirm.
    withReprompt(item, cb) { this.prompt = cb },
    vaultProcBusy() { return false },
    beginVaultRead() {}, refreshDerivedFromItems() {}, flashNotification() {}, notifyRotation(text) { this.notices.push(text) }, notices: [],
    runAudit() { this.log.push("audit") },
    bwEnv(e) { return e },
    rotationStageProc: { capture: "", stdinText: "", running: false, outputHeld: false },
    editItemProc: { command: [], running: false }, createItemProc: {} }
  v.root = v
  Object.assign(v, new Function("scope", "with (scope) {\n" + names.map(body).join("\n") + "\nreturn { " + names.join(", ") + " } }")(v))
  const confirm = () => { const cb = v.prompt; v.prompt = null; cb() }
  const held = ok => { v.rotationStageProc.running = false; v.rotationStageProc.outputHeld = ok; v.onRotationStaged(ok ? 0 : 1) }

  v.startRotation(v.items[0])
  v.acceptRotationPassword(true)
  check("Copy, Save & Open Site asks the re-prompt first: nothing copied, opened or held before",
    v.prompt && v.log.length === 0 && !v.rotationStageProc.running, v.log.join())
  confirm()
  check("confirmed, it copies and hands the value to the helper",
    v.log.join() === "copy:Fresh-Value-1"
      && v.rotationStageProc.stdinText === "Fresh-Value-1" && v.rotationStageProc.capture === "secret:pw1", v.log.join())
  held(true)
  const env = v.itemEnv()
  check("once held it opens the website and is saved with no Save step: the edit, the password by reference only, no payload, no second prompt",
    v.log.join() === "copy:Fresh-Value-1,open:" + Model.normalizeOpenableUrl("old.test").url && v.currentScreen === "watchtower"
      && v.rotationSecretName === "pw1" && v.genValue === "" && v.prompt === null
      && v.editItemProc.running && v.editItemProc.command.join() === Model.rotationSaveCommand("c").join()
      && env[Model.rotationPasswordEnvVar()] === Model.heldSecretRef("pw1") && v.itemPayloadJson === ""
      && v.pendingSave.rotation === true && v.pendingSave.form === null, JSON.stringify(env))
  v.finishRotationSave(v.pendingSave, true)
  check("saved: the rotation ends, the held copy is dropped, the breach mark cleared and the site offered",
    v.forgotten.join() === "pw1" && !v.rotationActive && v.rotationSaveRef === "" && v.watchtowerBreached.c === undefined
      && v.rotationSaved.name === "Old" && v.rotationSaved.url === Model.normalizeOpenableUrl("old.test").url
      && v.notices.length === 1 && /kept in its history/.test(v.notices[0]), v.forgotten.join())

  // A canceled re-prompt copies, holds and saves nothing.
  v.startRotation(v.items[0])
  v.acceptRotationPassword(false)
  v.prompt = null
  check("a canceled re-prompt copies, holds and saves nothing", v.log.length === 2 && !v.rotationStageProc.running && v.rotationSaved === null, v.log.join())

  // A staging that ends after a lock (which cleared the session) holds nothing.
  v.editItemProc.running = false
  v.acceptRotationPassword(true)
  confirm()
  v.rotationItemId = ""
  v.rotationStagingName = ""
  held(true)
  check("a staging that ends after a lock is forgotten, and not saved",
    v.forgotten.join() === "pw1,pw2" && !v.editItemProc.running && !v.rotationSaving, v.forgotten.join())

  // A staging that fails opens nothing and keeps the value to accept again.
  v.startRotation(v.items[0])
  v.log = []
  v.acceptRotationPassword(true)
  confirm()
  held(false)
  check("a password that cannot be held opens no website, stays in the generator, and says so on the desktop too",
    v.log.join() === "copy:Fresh-Value-1" && v.genValue === "Fresh-Value-1" && v.currentScreen === "generator"
      && !v.rotationStaged && !v.editItemProc.running && /not saved/.test(v.notices[v.notices.length - 1]), v.log.join())

  // The generator's Copy is the accept too; a failed save keeps the password
  // held for Retry save, and the reason.
  Object.assign(v, { errorMessage: "", pendingSave: null, editItemProc: { command: [], running: false } })
  v.startRotation(v.items[0])
  v.copyGenerated()
  confirm()
  held(true)
  v.finishRotationSave(v.pendingSave, false, "Item not found.\n")
  check("a failed save keeps the password held, with bw's reason and Retry save",
    v.rotationStaged && v.rotationActive && /Item not found\.\)/.test(v.errorMessage) && /Retry save/.test(v.errorMessage), v.errorMessage)
  v.genValue = "Another-Value"
  v.editItemProc.running = false
  v.acceptRotationPassword(false)
  check("and is never replaced by another accept", v.prompt === null && v.rotationSecretName === "pw4" && /not saved/.test(v.errorMessage), v.errorMessage)
  v.startRotation({ id: "z", name: "Other", typeCode: 1 })
  check("nor by Rotate on another row", v.rotationItemId === "c" && /Retry save or Discard/.test(v.errorMessage), v.errorMessage)
  v.pendingSave = null
  v.saveRotation()
  confirm()
  check("Retry save runs the edit again", v.editItemProc.running && v.editItemProc.command.join() === Model.rotationSaveCommand("c").join(), "")

  const finished = body("onSaveItemFinished")
  check("a rotation's save reports back on either outcome, and a failed one keeps no form",
    /finishRotationSave\(save, false, stderrText\)/.test(finished) && /finishRotationSave\(save, true\)/.test(finished)
      && /if \(save\.form\) failedSave =/.test(finished), finished)
}

{
  // The fetch's process still counts as running when its output is
  // collected; the next batch starts once it has stopped, not never, and
  // none once the service has been unreachable for Model.breachGiveUpMs():
  // a refused lookup (!) does not count, an unreachable one (?) does.
  const names = ["nextBreachBatch", "launchBreachBatch", "onBreachProcStopped", "onBreachFetched"]
  const v = { Model, breachBusy: true, breachAsked: [], breachPending: ["AAAAA", "BBBBB", "CCCCC"], breachStartOwed: false,
    breachRunSeq: 1, vaultEpoch: 1, breachFailed: 0, breachChecked: 0, breachTotal: 3, breachRan: false, breachLaunchedAt: 0, breachUnreachableSince: 0,
    watchtowerBreached: {}, vaultHelperActive: false, starts: [], flashNotification() {},
    shellHeldItems() { return [] }, Math, Object, Number, Array,
    breachProc: { environment: {}, _running: false, get running() { return this._running },
      set running(on) { if (on && !this._running) v.starts.push(this.environment[Model.breachPrefixesEnvVar()]); this._running = on } } }
  v.root = v
  Object.assign(v, new Function("scope", "with (scope) {\n" + names.map(body).join("\n") + "\nreturn { " + names.join(", ") + " } }")(v))
  v.Model = Object.assign({}, Model, { breachFetchSize: () => 1, breachGiveUpMs: () => 0 })
  v.nextBreachBatch()
  v.onBreachFetched("!AAAAA\n")
  v.breachProc._running = false
  v.onBreachProcStopped()
  v.onBreachFetched("?BBBBB\n")
  check("each batch of the breach check starts after the last one's process stops; an unreachable service ends it",
    v.starts.join() === "AAAAA,BBBBB" && !v.breachBusy && v.breachRan && v.breachFailed === 3, v.starts.join())
}

check("a lock, logout or account switch drops the report, the breach check and marks, and the rotation",
  ["watchtowerReport = null", "forgetWatchtowerMemo()", "watchtowerBreached = ({})", "cancelBreachCheck()", "breachRan = false", "rotationItemId = \"\"",
    "rotationSecretName = \"\"", "rotationStagingName = \"\"", "rotationSaveRef = \"\""].every(t => body("dropVaultSecrets").includes(t))
    && /forgetVault\(\)/.test(body("dropVaultState")) && /dropVaultSecrets\(\)/.test(body("dropVaultState")), body("dropVaultSecrets"))
check("a canceled or dropped breach check stops its fetch",
  /breachProc\.running = false/.test(body("cancelBreachCheck")), body("cancelBreachCheck"))
check("an older helper is not asked: its error names no request",
  /vaultHelperAudit = vaultHelper\.audit === true/.test(body("onVaultHelperInspected"))
    && /vaultHelperAudit = false/.test(body("onVaultHelperExited"))
    && /if \(!vaultHelperAudit\)/.test(body("runAudit")) && /if \(!vaultHelperAudit\)/.test(body("startBreachCheck")), "")

// --- the view ---------------------------------------------------------------------------------

{
  const fs2 = require("fs")
  const qml = fs2.readdirSync(repoRoot).filter(f => f.endsWith(".qml") && f !== "ServiceCore.qml")
  const starts = qml.filter(f => /startBreachCheck\(/.test(read(f).replace(/^\s*\/\/.*$/gm, "")))
  check("the breach check starts from the Watchtower screen's button only, never on its own",
    starts.join() === "Service.qml,WatchtowerScreen.qml"
      && (read("WatchtowerScreen.qml").match(/startBreachCheck\(/g) || []).length === 1
      && /onClicked: vault\.startBreachCheck\(\)/.test(read("WatchtowerScreen.qml"))
      && (service.match(/breachProc\.running = true/g) || []).length === 1 && /breachProc\.running = true/.test(body("launchBreachBatch"))
      && !/startBreachCheck\(/.test(service.replace(body("startBreachCheck"), "")), starts.join())
  const screen = read("WatchtowerScreen.qml")
  // Thousands of findings froze the shell: every items change rebuilt every
  // row, the screen shown or not.
  const list = screen.slice(screen.indexOf("ListView {"))
  check("the findings build only the rows on screen, and only while Watchtower shows in an open panel; they scroll as PanelFlick does",
    /ListView \{\s*(\/\/.*\s*)*id: watchtowerFlick/.test(screen) && !/Repeater \{\s*model: screen\.rows/.test(screen)
      && /model = screen\.rows/.test(list) && /clip: true/.test(list) && /boundsBehavior: Flickable\.StopAtBounds/.test(list)
      && /ScrollBar\.vertical: ScrollBar/.test(list) && /BitwardenWheelScroll \{ view: watchtowerFlick \}/.test(list)
      && /watchtowerShown: Boolean\(watchtowerReport\) && activeScreen === "watchtower" && opened\n/.test(service)
      && /watchtowerShown \? watchtowerMemoRows\(/.test(service) && /watchtowerShown \? watchtowerMemoCounts\(/.test(service)
      && /WatchtowerScreen \{\s*panel: root\s*vault: root\.vault\s*\}/.test(read("Panel.qml")), "")
  // The kit layout test supplies its own budget, so the panel's is pinned here.
  check("the list is sized from the height the panel says it has",
    /readonly property real screenHeightBudget:\s*panel\.fittedContentHeight\(Style\.space\(640\), Style\.space\(640\)\) - panel\.verticalContentInset/.test(read("Panel.qml"))
      && /panel\.screenHeightBudget - screen\.y - y/.test(screen), "")
}

// --- the real helper ----------------------------------------------------------------------

const binary = path.join(repoRoot, "vault/target/debug/qs-bitwarden-vault")
if (!fs.existsSync(binary)) {
  check("the helper is built for the binary checks", false, "build it with: cargo build --manifest-path vault/Cargo.toml --locked")
  done()
} else {
  // Inspected where only the built helper is (bin/ holds the released one).
  const root = fs.mkdtempSync(path.join(require("os").tmpdir(), "qsbw-audit-"))
  fs.mkdirSync(path.join(root, "vault/target/debug"), { recursive: true })
  fs.symlinkSync(binary, path.join(root, "vault/target/debug/qs-bitwarden-vault"))
  const inspection = require("child_process").execFileSync(...(c => [c[0], c.slice(1)])(Model.vaultHelperInspectCommand(root))).toString()
  fs.rmSync(root, { recursive: true, force: true })
  check("the panel's inspection sees that the built helper audits", Model.parseVaultHelperInspection(inspection).audit === true, inspection)
  check("and that one which does not say so does not",
    Model.parseVaultHelperInspection(inspection.replace("audit=1", "audit=0")).audit === false, "")

  const child = spawn(binary, [], { stdio: ["pipe", "pipe", "inherit"] })
  let buffer = ""
  const replies = []
  const waiting = []
  child.stdout.on("data", chunk => {
    buffer += chunk
    let at
    while ((at = buffer.indexOf("\n")) >= 0) {
      replies.push(buffer.slice(0, at))
      buffer = buffer.slice(at + 1)
      for (const w of waiting.splice(0)) w()
    }
  })
  const reply = match => new Promise(resolve => {
    const look = () => {
      const i = replies.findIndex(line => match(JSON.parse(line)))
      if (i >= 0) resolve(replies.splice(i, 1)[0])
      else waiting.push(look)
    }
    look()
  })
  const send = text => child.stdin.write(text)

  ;(async () => {
    send(Model.vaultHelperLine("hello", {}))
    await reply(m => m.type === "ready")
    send(Model.vaultExecLine(1, ["sh", "-c", "cat"], {}, {}, "vault", JSON.stringify({ items: vaultItems, sshKeys: [] })))
    await reply(m => m.type === "exit" && m.id === 1)

    send(Model.vaultHelperLine("audit", { q: 2 }))
    const line = await reply(m => m.q === 2)
    check("no password, hash or prefix of one is in the helper's audit line",
      !/hunter2|Xk9#|JBSWY|Qx81|Pässw|F3BBB|D66A63/.test(line), line)
    eq("the helper's audit is the shell's, item for item", canonical(JSON.parse(line).value), canonical(local))

    send(Model.vaultHelperLine("breachPrefixes", { q: 3 }))
    eq("and its prefixes are the shell's", JSON.stringify(JSON.parse(await reply(m => m.q === 3)).value),
      JSON.stringify(Model.breachPrefixesOf(vaultItems)))
    const ranges = { F3BBB: "D66A63D4BF1747940578EC3D0103530E21D:17043\r\n", "12345": "<html>" }
    send(Model.vaultHelperLine("breachMatch", { q: 4, ranges }))
    eq("as is its match", canonical(JSON.parse(await reply(m => m.q === 4)).value),
      canonical(Model.breachMatchItems(vaultItems, ranges)))

    child.stdin.end()
    done()
  })().catch(e => { check("the helper run", false, e.stack); done() })
}
