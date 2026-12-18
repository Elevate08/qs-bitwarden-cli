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
  const v = { Model, secretInjectionEnabled: false, sshAgentSettingsReady: false, secretLinkBusy: false,
    secretLinkAutoPending: false, secretLinkRecheck: false, shellPluginSyncPending: false, secretRunLink: null,
    secretRunPath: "/p/run", sshAgentPluginDir: "/p", secretLinkInspectProc: { running: false }, Qt: { callLater() {} },
    inspectSecretRun() {}, inspectShellPlugins() {}, installSecretRunLink() { calls.push("install") },
    removeSecretRunLink() { calls.push("remove") }, writeShellPlugins(save) { calls.push("write " + save) } }
  v.root = v
  const handler = service.match(/onSecretInjectionEnabledChanged: (\{[\s\S]*?\n  \})/)[1]
  const names = ["inspectSecretRunLink", "onSecretRunLinkInspected", "onSecretLinkActionFinished"]
  const api = new Function("root", "with (root) {\n" + names.map(n => functionBody(service, n)).join("\n")
    + "\nreturn { inspected: onSecretRunLinkInspected, finished: onSecretLinkActionFinished, changed: function() " + handler + " } }")(v)
  const toggle = on => { v.secretInjectionEnabled = on; api.changed() }
  const seen = state => { v.secretLinkInspectProc.running = false; api.inspected(state) }

  toggle(true)
  seen("missing")
  eq("on at startup installs nothing", calls.join(), "")
  v.sshAgentSettingsReady = true
  for (const [state, installs] of [["missing", 1], ["stale", 1], ["installed", 0], ["foreign-link", 0],
      ["not-a-link", 0]]) {
    toggle(true)
    calls.length = 0
    seen(state)
    seen(state)
    eq(`turned on with the link ${state}`, calls.filter(c => c === "install").length, installs)
  }
  toggle(true)
  calls.length = 0
  seen("")
  v.secretLinkBusy = true
  seen("missing")
  v.secretLinkBusy = false
  seen("missing")
  eq("it waits for a readable answer and an idle link", calls.join(), "install")
  calls.length = 0
  toggle(false)
  eq("off removes the link and the wrappers, keeping the bindings", calls.join(), "remove,write false")
  calls.length = 0
  api.finished(0, "installed")
  eq("an install that finishes after off is undone", calls.join(), "remove")
}

// --- CLI tool bindings ----------------------------------------------------------------

const tool = (id, name, extra) => Object.assign({ id, typeCode: 1, name, username: "AKIA", hasPassword: true,
  fields: [] }, extra)
eq("the presets and their variables",
  Model.SHELL_PLUGIN_PRESETS.map(p => p.command + ":" + p.envs.map(e => e.varName + "=" + e.field).join("+")).join(" "),
  "gh:GH_TOKEN=password aws:AWS_ACCESS_KEY_ID=username+AWS_SECRET_ACCESS_KEY=password "
  + "stripe:STRIPE_API_KEY=password psql:PGPASSWORD=password wrangler:CLOUDFLARE_API_TOKEN=password "
  + "hass-cli:HASS_TOKEN=password")
eq("every preset passes the custom rules", Model.SHELL_PLUGIN_PRESETS.every(p =>
  Model.shellPluginValidCommand(p.command) && p.envs.every(e => Model.shellPluginValidVar(e.varName))), true)
eq("suggestions go by name", ["GitHub", "Anthropic", "Prod Postgres", "Home Assistant", "Bank"]
  .map(name => Model.shellPluginSuggest({ name })).join(), "gh,,psql,hass-cli,")
eq("variable names", [["GitHub", "password"], ["Stripe", "password"], ["AWS", "username"], ["My DB", "password"],
  ["x", "custom:api key"], ["1st", "notes"], ["Home Assistant", "password"], ["Anthropic", "password"]]
  .map(([name, f]) => Model.secretEnvVarName({ name }, f)).join(),
  "GITHUB_TOKEN,STRIPE_API_KEY,AWS_ACCESS_KEY_ID,MY_DB_PASSWORD,API_KEY,_1ST_NOTES,HASS_TOKEN,ANTHROPIC_PASSWORD")
eq("a binding saved with a retired preset is read back as custom",
  JSON.stringify(Model.shellPluginClean([{ tool: "claude", command: "claude",
    env: [{ varName: "ANTHROPIC_API_KEY", itemId: "id-a", itemName: "Anthropic", field: "password" }] }])
    .map(b => [b.tool, b.command])), '[["custom","claude"]]')
for (const command of ["cd", "exec", "eval", "source", "export", "alias", "sudo", "su", "sh", "bash", "zsh", "fish",
  "qs-bitwarden-run", "command", "function", "-x", ".x", "a b", "a;b", "a$(id)", "a/b", "a\nb", "x".repeat(33), ""]) {
  eq(`refused command ${JSON.stringify(command.slice(0, 16))}`, Model.shellPluginValidCommand(command), false)
}
for (const name of ["PATH", "LD_PRELOAD", "BASH_ENV", "IFS", "lower", "A-B", "A=B", "A B", "1A", "X".repeat(65)]) {
  eq(`refused variable ${name.slice(0, 16)}`, Model.shellPluginValidVar(name), false)
}
const gh = Model.shellPluginBinding("gh", tool("id-gh", "GitHub"))
const aws = Model.shellPluginBinding("aws", tool("id-aws", "it's $(touch pwned)"))
eq("a custom token where there is no password", Model.shellPluginBinding("gh",
  tool("id-t", "t", { hasPassword: false, username: "", fields: [{ name: "TOKEN", value: "v", type: 0 }] }))
  .binding.env[0].field, "custom:TOKEN")
eq("aws needs a username", Model.shellPluginBinding("aws", tool("id-n", "n", { username: "" })).ok, false)
eq("an item id with shell in it", Model.shellPluginBinding("gh", tool("a'; id #", "x")).ok, false)
const hostile = [{ command: "ok", env: [{ varName: "A", itemId: "i", field: "custom:x'$(id)" }] },
  { command: "x; rm -rf ~", env: gh.binding.env }, { command: "y", env: [{ varName: "A", itemId: "i'", field: "password" }] },
  { command: "z", env: [] }]
eq("a tampered file's entries are dropped", Model.shellPluginClean(hostile).length, 0)

// --- the files, in a temporary HOME ---------------------------------------------------

const homeRoot = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-shell-"))
try {
  const home = path.join(homeRoot, "h ome")
  const stub = path.join(homeRoot, "bin")
  fs.mkdirSync(home)
  fs.mkdirSync(stub)
  // Stands in for the real command: prints what it was given and runs the rest.
  fs.writeFileSync(path.join(stub, "qs-bitwarden-run"),
    '#!/bin/bash\necho "run: $*"\necho "GH=$GH_TOKEN"\nwhile [ "$1" != -- ]; do shift; done; shift; exec "$@"\n',
    { mode: 0o755 })
  fs.writeFileSync(path.join(stub, "gh"), '#!/bin/sh\necho "gh got $*"\n', { mode: 0o755 })
  const env = { HOME: home, PATH: stub + ":/usr/bin:/bin" }
  const sh = (command, extra) => spawnSync(command[0], command.slice(1),
    { cwd: homeRoot, env: Object.assign({}, env, extra), encoding: "utf8" })
  const write = (bindings, enabled, save) => {
    const r = sh(Model.shellPluginsWriteCommand(), Model.shellPluginsEnvironment(bindings, enabled, save))
    return Model.parseShellPluginsWrite(r.status, r.stdout).code
  }
  const inspect = () => Model.parseShellPluginsInspection(sh(Model.shellPluginsInspectCommand()).stdout)
  const dir = path.join(home, ".config/qs-bitwarden")
  const script = path.join(dir, "shell-plugins.sh")
  const json = path.join(dir, "shell-plugins.json")
  const fishDir = path.join(home, ".config/fish")
  const fish = path.join(fishDir, "conf.d/qs-bitwarden-plugins.fish")
  const mode = file => (fs.statSync(file).mode & 0o777).toString(8)
  const bindings = [gh.binding, aws.binding]

  eq("written, with no fish config", write(bindings, true, true) + " " + fs.existsSync(fishDir), "WRITTEN false")
  eq("private", [mode(dir), mode(json), mode(script)].join(), "700,600,600")
  eq("no temporary files left", fs.readdirSync(dir).sort().join(), "shell-plugins.json,shell-plugins.sh")
  const text = fs.readFileSync(script, "utf8")
  check("header, single-quoted references, no item names",
    text.startsWith("# Managed by qs-bitwarden-cli\n") && text.includes("GH_TOKEN='bw://id-gh/password'")
      && !text.includes("pwned"), text)
  eq("bindings read back", inspect().bindings.map(b => b.command).join(), "gh,aws")

  const call = body => sh(["bash", "-c", 'shopt -s expand_aliases\nalias gh="gh --aliased"\nsource "$1"\n'
    + body, "bash", script]).stdout
  eq("the wrapper runs the tool once, from PATH", call("\\gh 'a b'"),
    "run: run --no-masking -- gh a b\nGH=bw://id-gh/password\ngh got a b\n")
  eq("bw-run without an env file", call("bw-run echo hi"), "run: run -- echo hi\nGH=\nhi\n")
  fs.writeFileSync(path.join(homeRoot, ".env.secrets"), "A=b\n")
  eq("bw-run with one", call("bw-run echo hi"), "run: run --env-file .env.secrets -- echo hi\nGH=\nhi\n")
  check("nothing ran from a name", !fs.existsSync(path.join(homeRoot, "pwned")), "")

  fs.mkdirSync(fishDir, { recursive: true })
  write(bindings, true, false)
  check("fish gets its functions", fs.readFileSync(fish, "utf8").includes("function gh --wraps=gh\n"), "")
  if (fs.existsSync("/usr/bin/fish")) eq("which fish parses", sh(["/usr/bin/fish", "--no-execute", fish]).status, 0)
  write([], true, true)
  eq("nothing bound: no fish file, bw-run stays", fs.existsSync(fish) + " "
    + fs.readFileSync(script, "utf8").includes("function bw-run"), "false true")
  write(bindings, true, true)
  write(bindings, false, false)
  eq("off: wrappers gone, bindings kept", [fs.existsSync(script), fs.existsSync(fish), inspect().bindings.length].join(),
    "false,false,2")
  fs.writeFileSync(script, "mine\n")
  eq("a file without our header is left", write(bindings, true, false) + " " + fs.readFileSync(script, "utf8"),
    "FOREIGN mine\n")
  fs.writeFileSync(json, "{nope")
  eq("an unreadable bindings file is not usable", inspect().usable, false)

  // --- the rc files ---
  const rc = path.join(home, ".bashrc")
  const act = connect => { const r = sh(Model.shellRcCommand(".bashrc", connect)); return Model.parseShellRcResult(r.status, r.stdout).code }
  eq("no .bashrc", inspect().bash, "absent")
  fs.writeFileSync(rc, "alias a=b", { mode: 0o640 })
  fs.chmodSync(rc, 0o640)
  eq("available", inspect().bash, "available")
  eq("connect twice appends once", act(true) + act(true) + " " + inspect().bash + " "
    + fs.readFileSync(rc, "utf8").split(Model.shellPluginSourceLine()).length, "CONNECTEDCONNECTED ours 2")
  eq("disconnect restores it, mode kept", act(false) + " " + JSON.stringify(fs.readFileSync(rc, "utf8")) + " " + mode(rc),
    "DISCONNECTED \"alias a=b\\n\" 640")
  fs.writeFileSync(rc, Model.shellPluginSourceLine() + "\n")
  eq("a line the user wrote is not ours to remove", inspect().bash + " " + act(false), "connected NOT_OURS")
  const dotfile = path.join(homeRoot, "dotfiles-bashrc")
  fs.writeFileSync(dotfile, "# theirs\n")
  fs.rmSync(rc)
  fs.symlinkSync(dotfile, rc)
  eq("a symlinked rc is reported and never written", [inspect().bash, act(true), act(false),
    fs.readFileSync(dotfile, "utf8"), fs.lstatSync(rc).isSymbolicLink()].join(), "symlink,SYMLINK,SYMLINK,# theirs\n,true")
  eq("only the two rc files", Model.shellRcCommand(".profile", true).length, 0)
} finally {
  fs.rmSync(homeRoot, { recursive: true, force: true })
}

// --- bw:// references ----------------------------------------------------------------

const field = (name, extra) => Object.assign({ name, value: "v", type: 0, sensitive: false, linkedId: null }, extra)
const login = { id: "id-1", typeCode: 1, name: "Work/prod DB", username: "me", hasPassword: true, hasTotp: true,
  hasNotes: true, fields: [field("API KEY"), field("a/b"), field("twice"), field("twice"), field("empty", { value: "" }),
    field("linked", { type: 3, linkedId: 300 }), field("it's")] }
const card = { id: "id-2", typeCode: 3, name: "Visa", card: { number: "4111", code: "" }, heldFlags: { cardCode: true } }
const items = [login, card]
const refs = (item, env) => Model.secretReferenceActions(item, items, env).map(a => a.label + "=" + a.id).join()
eq("one reference per item in Ctrl+K", refs(login), "Copy bw:// reference=secretRef:password")
eq("a card's is its number", refs(card), "Copy bw:// reference=secretRef:number")
eq("Quick Access adds the .env line", refs(login, true),
  "Copy bw:// reference=secretRef:password,Copy .env line=secretEnv:password")
const named = { id: "g", typeCode: 1, name: "GitHub", hasPassword: true }
eq("the .env line", Model.secretEnvLine(named, "password", [named]), "GITHUB_TOKEN='bw://GitHub/password'")
const mcp = JSON.parse(Model.secretMcpSnippet(named, "password", [named])).mcpServers.example
eq("the MCP entry", [mcp.command, mcp.args.join(" "), mcp.env.GITHUB_TOKEN].join("|"),
  "qs-bitwarden-run|run --no-masking -- <server>|bw://GitHub/password")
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
  Model.secretRefFields(login).concat(Model.secretRefFields(card))
    .map(a => a.field).every(f => f.startsWith("custom:") || (fields.includes(f) && doc.includes("`" + f + "`"))), "")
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
  /label: strip\.grantsSummary\(strip\.vault\.secretGrants, "%1 secret injection approvals · %2 left"\)\s+actionText: strip\.vault\.t\("Revoke all"\)\s+onTriggered: strip\.vault\.revokeSecretGrants\(\)/
    .test(read("LiveStatusStrip.qml")), "")

done()
