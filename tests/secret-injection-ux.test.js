#!/usr/bin/env node
// Secret injection's setup conveniences: the ~/.local/bin link (run in a
// temporary HOME), bw:// references for the palette, and the live approvals.
//
//   node tests/secret-injection-ux.test.js

const { createSuite, functionBody, loadModule, read } = require("./harness")
const { spawnSync } = require("child_process")
const fs = require("fs")
const os = require("os")
const path = require("path")

const Model = loadModule()
const service = read("Service.qml")
const { check, eq, done } = createSuite("secret-injection-ux")

// --- the PATH link -------------------------------------------------------------------

const root = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-link-"))
try {
  const home = path.join(root, "home dir")
  // A plugin path the shell would mangle if it were part of the script.
  const plugin = path.join(root, "plug 'in' $(touch pwned) *")
  const link = path.join(home, ".local/bin/qs-bitwarden-run")
  const target = path.join(plugin, "bin/x/qs-bitwarden-run")
  const older = path.join(plugin, "old/qs-bitwarden-run")
  fs.mkdirSync(home)
  for (const file of [target, older]) {
    fs.mkdirSync(path.dirname(file), { recursive: true })
    fs.writeFileSync(file, "#!/bin/sh\n", { mode: 0o755 })
  }
  const run = command => spawnSync(command[0], command.slice(1),
    { cwd: root, env: { HOME: home, PATH: "/usr/bin:/bin" }, encoding: "utf8" })
  const state = () => Model.parseSecretRunLinkInspection(run(Model.secretRunLinkInspectCommand(plugin, target)).stdout).state
  const act = command => { const r = run(command); return Model.parseSecretRunLinkResult(r.status, r.stdout).code }
  const install = () => act(Model.secretRunLinkInstallCommand(plugin, target))
  const remove = () => act(Model.secretRunLinkRemoveCommand(plugin))

  eq("missing at first", state(), "missing")
  eq("install", install() + " " + state() + " " + fs.readlinkSync(link), "INSTALLED installed " + target)
  fs.unlinkSync(link)
  fs.symlinkSync(older, link)
  eq("a link elsewhere in the plugin is stale", state(), "stale")
  eq("and is updated", install() + " " + fs.readlinkSync(link), "INSTALLED " + target)
  eq("remove", remove() + " " + state(), "REMOVED missing")
  eq("removing nothing", remove(), "ABSENT")
  fs.symlinkSync(path.join(plugin, "gone"), link)
  eq("a dangling link of ours can be removed", state() + " " + remove(), "stale REMOVED")

  const foreign = path.join(root, "other")
  fs.writeFileSync(foreign, "theirs", { mode: 0o755 })
  for (const [why, make, same] of [
    ["a regular file", () => fs.writeFileSync(link, "mine"), () => fs.readFileSync(link, "utf8") === "mine"],
    ["a directory", () => fs.mkdirSync(link), () => fs.readdirSync(link).length === 0],
    ["a foreign link", () => fs.symlinkSync(foreign, link), () => fs.readlinkSync(link) === foreign],
    ["a link out through ..", () => fs.symlinkSync(plugin + "/../other", link),
      () => fs.readlinkSync(link) === plugin + "/../other"],
    ["a sibling sharing the prefix", () => fs.symlinkSync(plugin + "-x/run", link),
      () => fs.readlinkSync(link) === plugin + "-x/run"]]) {
    make()
    eq(`${why} is a conflict, neither replaced nor removed`,
      [state(), install(), remove(), same()].join(), "conflict,FOREIGN,FOREIGN,true")
    fs.rmSync(link, { recursive: true, force: true })
  }
  eq("only a command inside the plugin is linked", act(Model.secretRunLinkInstallCommand(plugin, foreign)), "TARGET")
  fs.symlinkSync(foreign, link)
  eq("with no plugin directory nothing counts as ours", act(Model.secretRunLinkRemoveCommand("")), "FOREIGN")
  check("no path ran as shell", !fs.existsSync(path.join(root, "pwned")), "")
} finally {
  fs.rmSync(root, { recursive: true, force: true })
}

// --- the service's off and on --------------------------------------------------------

{
  const calls = []
  const v = { Model, secretInjectionEnabled: false, secretLinkBusy: true, secretLinkFlash: "",
    secretLinkRestorePending: false, secretRunLink: null,
    inspectSecretRunLink() {}, installSecretRunLink() { calls.push("install") } }
  v.root = v
  const names = ["onSecretLinkActionFinished", "onSecretRunLinkInspected"]
  Object.assign(v, new Function("root", "with (root) {\n" + names.map(n => functionBody(service, n)).join("\n")
    + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")(v))
  v.onSecretLinkActionFinished(0, "removed")
  v.onSecretRunLinkInspected("missing")
  eq("off: the removal is remembered and nothing reinstalls", calls.length + " " + v.secretLinkRestorePending, "0 true")
  v.secretInjectionEnabled = true
  v.onSecretRunLinkInspected("missing")
  v.onSecretRunLinkInspected("missing")
  eq("on again: restored once", calls.join(), "install")
}
check("turning it off removes the link, only after startup",
  /onSecretInjectionEnabledChanged: \{[^}]*else if \(sshAgentSettingsReady\) removeSecretRunLink\(\)/.test(service), "")

// --- bw:// references ----------------------------------------------------------------

const field = (name, extra) => Object.assign({ name, value: "v", type: 0, sensitive: false, linkedId: null }, extra)
const login = { id: "id-1", typeCode: 1, name: "Work/prod DB", username: "me", hasPassword: true, hasTotp: true,
  hasNotes: true, fields: [field("API KEY"), field("a/b"), field("twice"), field("twice"), field("empty", { value: "" }),
    field("linked", { type: 3, linkedId: 300 }), field("it's")] }
const card = { id: "id-2", typeCode: 3, name: "Visa", card: { number: "4111", code: "" }, heldFlags: { cardCode: true } }
const items = [login, card]
eq("a login's references", Model.secretReferenceActions(login, items).map(a => a.id.slice(10)).join(),
  "password,username,totp,notes,custom:API KEY")
eq("a card's", Model.secretReferenceActions(card, items).map(a => a.id.slice(10)).join(), "number,code")
eq("a unique name, slashes and all", Model.secretReferenceUri(login, "custom:API KEY", items),
  "bw://Work/prod DB/custom:API KEY")
eq("a field it lacks gives nothing", Model.secretReferenceUri(card, "password", items), "")
eq("an SSH key has none", Model.secretReferenceActions({ id: "k", typeCode: 5, name: "k" }, items).length, 0)
const uriFor = (name, others) => {
  const item = Object.assign({}, login, { name })
  return Model.secretReferenceUri(item, "password", [item].concat(others || []))
}
eq("a shared name goes by id", uriFor("Same", [{ id: "id-9", name: "Same" }]), "bw://id-1/password")
eq("a name that is another item's id goes by id", uriFor("id-9", [{ id: "id-9", name: "x" }]), "bw://id-1/password")
for (const name of ["", "Untitled", " lead", "trail ", "a\nb", "a‮b", "it's", "a\"b", "$HOME", "a}}b", "a #b",
  "x".repeat(257)]) {
  eq(`by id: ${JSON.stringify(name.slice(0, 12))}`, uriFor(name), "bw://id-1/password")
}
eq("256 characters, counted as the parser counts", uriFor("😀".repeat(256)), "bw://" + "😀".repeat(256) + "/password")

// The grammar, as the Rust parser and the document state it.
const reference = read("secret-run/src/reference.rs")
const fields = reference.match(/FIELDS: &\[&str\] = &\[([^\]]*)\]/)[1].match(/[a-z]+/g)
const doc = read("docs/secret-injection.md")
check("every field offered is one the parser and the document name",
  Model.secretReferenceActions(login, items).concat(Model.secretReferenceActions(card, items))
    .map(a => a.id.slice(10)).every(f => f.startsWith("custom:") || (fields.includes(f) && doc.includes("`" + f + "`"))), "")
check("the limits are the parser's", /MAX_ITEM: usize = 256;/.test(reference) && /MAX_CUSTOM_NAME: usize = 128;/.test(reference), "")
const panel = read("Panel.qml")
check("the palette offers them only with the feature on, and copies unmarked",
  /if \(v\.secretInjectionEnabled\) \{\s*actionPalette\.all = actionPalette\.all\.concat\(Model\.secretReferenceActions/.test(panel)
    && /if \(uri\) root\.vault\.copySetupSnippet\(uri,/.test(panel), "")

// --- live approvals ------------------------------------------------------------------

eq("one approval", Model.secretGrantsSummary([{ remainingSec: 252 }]), "1 secret injection approval · 4m 12s left")
eq("several", Model.secretGrantsSummary([{ remainingSec: 24 }, { remainingSec: 240 }]),
  "2 secret injection approvals · 24s to 4m left")
eq("the bar tooltip counts them", Model.liveStatusSummary(false, false, 0, 1), "1 secret approval")
check("a grant makes something live", /liveGrantsActive \|\| secretGrants\.length > 0/.test(service), "")
check("the strip shows them with Revoke all",
  /label: Model\.secretGrantsSummary\(strip\.vault\.secretGrants\)\s+actionText: "Revoke all"\s+onTriggered: strip\.vault\.revokeSecretGrants\(\)/
    .test(read("LiveStatusStrip.qml")), "")

done()
