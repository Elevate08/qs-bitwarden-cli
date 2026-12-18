#!/usr/bin/env node
// The live status indicators (armed auto-type, a secret on the clipboard,
// SSH approvals) and the SSH key detail's setup snippets. The vault's own
// functions run against a stand-in vault; the timers are checked in source.
//
//   node tests/live-indicators.test.js

const { createSuite, functionBody, loadModule, read } = require("./harness")
const { spawnSync } = require("child_process")
const fs = require("fs")
const os = require("os")
const path = require("path")

const Model = loadModule()
const service = read("Service.qml")
const body = name => functionBody(service, name)
const { check, eq, done } = createSuite("live-indicators")

// --- the projected path -------------------------------------------------------------

const identity = (itemId, name) => ({ itemId, name, fingerprint: "SHA256:" + itemId, publicKey: "ssh-ed25519 AAAA " })
const identities = [identity("a", "work"), identity("b", "work"), identity("c", "it's $(x)\n`y`")]
const projected = Model.sshProjectedKeys(identities)
eq("the detail names the files the export writes, duplicates included",
  JSON.stringify(Object.keys(projected).map(id => projected[id].fileName)),
  JSON.stringify(JSON.parse(Model.sshExportPayload(identities)).map(e => e.fileName)))
eq("under XDG_DATA_HOME", Model.sshProjectedKeyPath("/data", "/home/u", "work.pub"), "/data/qs-bitwarden-cli/ssh/work.pub")
eq("or ~/.local/share", Model.sshProjectedKeyPath("", "/home/u", "work.pub"),
  "/home/u/.local/share/qs-bitwarden-cli/ssh/work.pub")
for (const [why, args] of [["a relative data dir", ["data", "/h", "k.pub"]], ["no home", ["", "", "k.pub"]],
  ["a separator in the name", ["/d", "/h", "../k.pub"]], ["a newline", ["/d", "/h", "a\nb.pub"]],
  ["a bidi override", ["/d", "/h", "a‮b.pub"]]]) {
  eq(`no path for ${why}`, Model.sshProjectedKeyPath(...args), "")
}

// --- the snippets ---------------------------------------------------------------------

const hostile = "/h/it's $(touch pwned) `id`; & %h.pub"
{
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-snippet-"))
  try {
    // `git` records its arguments; nothing else in the snippet may run.
    fs.writeFileSync(path.join(dir, "git"), "#!/bin/sh\nprintf '%s\\n' \"$4\" >> args\n", { mode: 0o755 })
    const run = spawnSync("bash", ["-c", Model.gitSigningSnippet(hostile)],
      { cwd: dir, env: { PATH: `${dir}:/usr/bin:/bin` }, encoding: "utf8" })
    eq("a hostile name reaches git as one argument", fs.readFileSync(path.join(dir, "args"), "utf8"),
      "ssh\n" + hostile + "\ntrue\n")
    check("and runs nothing", run.status === 0 && !fs.existsSync(path.join(dir, "pwned")), run.stderr)
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
}
eq("ssh_config quotes the path and doubles %", Model.sshConfigSnippet("/h/a b %h.pub", "github.com"),
  "Host github.com\n  IdentityFile \"/h/a b %%h.pub\"\n  IdentitiesOnly yes")
eq("a host cannot add a line", Model.sshConfigSnippet("/h/k.pub", "x\nProxyCommand id").split("\n").length, 3)
for (const bad of ["", "relative.pub", "/h/a\nb.pub", "/h/a\rb.pub", "/h/a b.pub", "/h/a\u001bb.pub"]) {
  check(`no snippet for ${JSON.stringify(bad)}`,
    Model.gitSigningSnippet(bad) === "" && Model.sshConfigSnippet(bad, "h") === "", "")
}
for (const bad of ["/h/a\"b.pub", "/h/${HOME}.pub", "/h/a\\b.pub"]) {
  eq(`no ssh_config block for ${JSON.stringify(bad)}`, Model.sshConfigSnippet(bad, "h"), "")
}

// --- grants and the summaries --------------------------------------------------------------

const grants = [{ fingerprint: "SHA256:a", remainingSec: 24 }, { fingerprint: "SHA256:b", remainingSec: 240 }]
eq("a key's grants are its own", JSON.stringify(Model.sshGrantsForKey(grants, ["", "SHA256:b"])), JSON.stringify([grants[1]]))
eq("a key with no fingerprint has none", Model.sshGrantsForKey([{ fingerprint: "" }], ["", undefined]).length, 0)
eq("several show shortest to longest", Model.sshGrantsSummary(grants), "2 SSH approvals · 24s to 4m left")
eq("one shows its own", Model.sshGrantsSummary([grants[0]]), "1 SSH approval · 24s left")
eq("nothing live, no tooltip line", Model.liveStatusSummary(false, false, 0), "")

// --- state transitions -------------------------------------------------------------------------

function vault(extra) {
  const names = ["copyToClipboard", "noteSensitiveCopy", "forgetSensitiveCopy", "clearClipboard",
    "clearSensitiveClipboardNow", "liveTick", "scheduleLiveExpiry", "disarmAutoType", "copySetupSnippet",
    "revokeAllSshGrants", "revokeSshGrant"]
  let timer = null
  const v = Object.assign({
    Model, t: s => s, clearClipboardSec: 30, liveNowMs: 0, sensitiveClipboardLabel: "", sensitiveClipboardDeadlineMs: 0,
    sshGrantsAnnounced: [], sshGrantTick: 0, detached: [], flashes: [], sent: [],
    autoTypeItemId: "", autoTypeArmEpoch: -1, autoTypeArmReprompt: false, autoTypeArmDeadlineMs: 0,
    autoTypeArmTimer: { stop() {} },
    liveExpiryTimer: { interval: 0, running: false, stop() { this.running = false }, restart() { this.running = true } },
    Quickshell: { execDetached(o) { v.detached.push(o) } },
    resetAutoLockTimer() {}, flashNotification(m) { v.flashes.push(m) }, sshAgentWrite(l) { v.sent.push(l) }
  }, extra || {})
  v.root = v
  Object.assign(v, new Function("root", "with (root) {\n" + names.map(body).join("\n")
    + "\nreturn {" + names.map(n => `${n}: ${n}`).join(", ") + "} }")(v))
  return v
}
{
  const v = vault()
  v.copyToClipboard("hunter2", "Password")
  check("a copy is counted, by label and deadline only",
    v.sensitiveClipboardLabel === "Password" && v.sensitiveClipboardDeadlineMs - v.liveNowMs === 30000
      && v.liveExpiryTimer.running, JSON.stringify([v.sensitiveClipboardLabel, v.sensitiveClipboardDeadlineMs]))
  check("the value is not kept", !Object.keys(v).some(k => k !== "detached" && v[k] === "hunter2"), "")
  v.sensitiveClipboardDeadlineMs = Date.now() - 1
  v.liveTick()
  check("the tick after the deadline drops it", v.sensitiveClipboardLabel === "" && v.sensitiveClipboardDeadlineMs === 0, "")
  v.copyToClipboard("hunter2", "Password")
  v.detached = []
  v.clearSensitiveClipboardNow()
  check("Clear now clears only a sensitive copy, and the pill",
    JSON.stringify(v.detached) === JSON.stringify([Model.clipboardClearSensitiveCommand()])
      && v.sensitiveClipboardDeadlineMs === 0, JSON.stringify(v.detached))
  v.copyToClipboard("hunter2", "Password")
  v.copySetupSnippet("git config x", "Git signing setup")
  check("a snippet replaces the clipboard, unmarked, and ends the countdown",
    v.sensitiveClipboardDeadlineMs === 0
      && !v.detached[v.detached.length - 1].command.join(" ").includes("--sensitive"), "")
  const off = vault({ clearClipboardSec: 0 })
  off.copyToClipboard("x", "Password")
  eq("with no timed clear there is no countdown", off.sensitiveClipboardDeadlineMs, 0)

  const armed = vault({ autoTypeItemId: "i", autoTypeArmEpoch: 1, autoTypeArmDeadlineMs: Date.now() + 5000 })
  armed.disarmAutoType()
  check("Disarm drops the arm and its countdown", armed.autoTypeItemId === "" && armed.autoTypeArmDeadlineMs === 0, "")

  const g = vault({ sshGrantsAnnounced: [{ expiresAtMs: Date.now() + 90000 }, { expiresAtMs: Date.now() + 5000 }] })
  g.scheduleLiveExpiry()
  check("with the panel shut, one shot wakes at the first lapse",
    g.liveExpiryTimer.running && g.liveExpiryTimer.interval > 4000 && g.liveExpiryTimer.interval <= 5000,
    String(g.liveExpiryTimer.interval))
  g.revokeAllSshGrants()
  g.revokeSshGrant("g1")
  eq("revoke goes to the companion", JSON.stringify(g.sent),
    JSON.stringify([Model.sshAgentRevokeGrantsLine(), Model.sshAgentRevokeGrantLine("g1")]))
}

// --- lock, logout, account switch ------------------------------------------------------------------

check("clearing the clipboard (lock, account switch) forgets the countdown",
  /forgetSensitiveCopy\(\)/.test(body("clearClipboard"))
    && /clearClipboard\(\)/.test(body("lockVault")) && /clearClipboard\(\)/.test(body("leaveActiveAccount"))
    && /lockVault\(\)/.test(body("logoutAccount")), "")
check("and a lock disarms", /disarmAutoType\(\)/.test(body("dropVaultSecrets")), "")
check("removing the public files forgets their names", /sshProjectedKeys = \(\{\}\)/.test(body("clearSshPublicKeys")), "")
check("both helper copies are counted too",
  /noteSensitiveCopy\(label\)/.test(body("copyDetailFieldNow"))
    && /noteSensitiveCopy\(root\.t\("Password"\)\)/.test(body("copyPasswordNow")), "")

// --- timers ----------------------------------------------------------------------------------------------

check("one 1 s ticker, only while the panel is open and something is live",
  /id: liveIndicatorTicker\s+interval: 1000\s+repeat: true\s+triggeredOnStart: true\s+running: root\.opened && root\.liveIndicatorsActive/
    .test(service) && !/id: sshGrantCountdown/.test(service), "")
check("the shut-panel timer is a single shot", /id: liveExpiryTimer\s+repeat: false/.test(service), "")
check("something live is an arm, a counted copy or a grant",
  /liveIndicatorsActive: autoTypeItemId !== "" \|\| sensitiveClipboardDeadlineMs > 0\s+\|\| liveGrantsActive/.test(service), "")

done()
