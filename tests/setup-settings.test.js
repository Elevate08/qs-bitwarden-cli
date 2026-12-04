#!/usr/bin/env node
// The setup dependency probe and the settings writer, including cases a fully
// set-up machine cannot exercise (missing tools, fprintd without a finger).
//
//   node tests/setup-settings.test.js

const { createSuite, functionBody, loadModule, read, readPluginSource } = require("./harness")
const { legacyKeyring } = require("./legacy-keyring")
const path = require("path")
const panelSrc = readPluginSource("Panel.qml")

const Model = loadModule()

const { check, done } = createSuite("setup-settings")
const byKey = (deps, k) => deps.items.find(d => d.key === k)
const dependencyProbe = Model.dependencyCheckCommand()[2]
const sshCliSupport = Model.sshCliSupport

// KeyboardPanel applies focusTarget after the panel's own open handler. Keep
// that final open-time choice aligned with the locked screen's PIN-first UI.
check("a locked panel focuses whichever field the offered unlock method uses",
  /focusTarget:[\s\S]{0,800}unlockForm\.focusField\s*\?\s*unlockForm\.focusField\s*:\s*keyCatcher/.test(panelSrc),
  "focusTarget must follow UnlockForm.focusField, which is the PIN field when PIN unlock leads")

// The wtype row says whether a key runs auto-type, from the model's text.
check("the setup screen's wtype row carries the keybinding note",
  /PanelNote \{\s*visible: depCard\.modelData\.key === "wtype" && root\.autoTypeKeybind\.setupNote !== ""\s*\n\s*text: root\.autoTypeKeybind\.setupNote/.test(panelSrc)
    && /component PanelNote: PanelText \{\s*width: parent \? parent\.width : 0\s*wrapMode: Text\.WordWrap/.test(panelSrc),
  "expected the wtype card to show autoTypeKeybind.setupNote, full width and wrapped")
check("the setup screen reads the binding while auto-type is on",
  /onCurrentScreenChanged: \{\s*\n\s*if \(currentScreen === "setup" && autoTypeEnabled\) inspectAutoTypeKeybind\(\)/.test(panelSrc)
    && /function checkDependencies\(\)[\s\S]{0,260}if \(autoTypeEnabled && currentScreen === "setup"\) inspectAutoTypeKeybind\(\)/.test(panelSrc),
  "expected the setup screen and its re-checks to inspect the keybinding")
{
  const unbound = Model.autoTypeKeybindState(Model.parseAutoTypeKeybindInspection("home=1\nbinds=[]\nrequires=1\nfile=present\n---\n"))
  const boundState = Model.autoTypeKeybindState(Model.parseAutoTypeKeybindInspection(
    "home=1\nbinds=\nrequires=1\nfile=present\n---\n" + Model.AUTO_TYPE_BIND_COMMENT + "\n"
      + Model.autoTypeBindLine("SUPER + ALT + A") + "\n"))
  check("setup says to register a key, or which key it is",
    /^No keybinding yet: register one under Settings > General > Auto-type logins\.$/.test(unbound.setupNote)
      && boundState.setupNote === "Keybinding: SUPER + ALT + A.",
    JSON.stringify([unbound.setupNote, boundState.setupNote]))
}

// --- everything present -----------------------------------------------------
const all = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.2\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("all present: nothing required is missing",
  Model.missingRequired(all).length === 0,
  `got [${Model.missingRequired(all).map(d => d.key)}]`)
check("all present: fprintd reported ready", byKey(all, "fprintd").ready === true, "expected ready")
check("the dependency probe checks for jq before vault reads",
  dependencyProbe.includes("command -v jq"),
  dependencyProbe)
check("the per-open dependency probe never starts bw itself",
  !/bw\s+--version|bw\s+-v\b/.test(dependencyProbe) && dependencyProbe.includes("bw_id="),
  dependencyProbe)
check("the bw CLI version for SSH gating comes from its own probe",
  /bw\s+-v\b/.test(Model.bwVersionCommand()[2]),
  Model.bwVersionCommand()[2])
{
  const probeOut = "bw=1\nbw_id=66311:4194817:3303444:1773600000\njq=1\nfprintd=0\nfingerprint_ready=0\nomarchy=1"
  const pending = Model.parseDependencies(probeOut, null)
  const answered = Model.parseDependencies(probeOut, Model.parseBwVersionProbe("bw_version=2026.2.0\n"))
  const unreadable = Model.parseDependencies(probeOut, Model.parseBwVersionProbe("bw_version=\n"))
  check("SSH support is 'checking' until the version probe answers, and stays hidden",
    pending.sshCliStatus === "checking" && Model.sshUiAvailable(pending, true) === false
      && byKey(pending, "bw").note === "",
    JSON.stringify({ status: pending.sshCliStatus, bw: byKey(pending, "bw") }))
  check("the version probe's answer gates SSH like an inline version",
    answered.sshCliStatus === "supported" && answered.bwVersion === "2026.2.0"
      && unreadable.sshCliStatus === "unknown",
    JSON.stringify({ answered: answered.sshCliStatus, unreadable: unreadable.sshCliStatus }))
  check("the bw identity is read strictly, so a stray value cannot match a cache",
    Model.dependencyBwId(probeOut) === "66311:4194817:3303444:1773600000"
      && pending.bwId === "66311:4194817:3303444:1773600000"
      && Model.dependencyBwId("bw_id=1:2:3") === ""
      && Model.dependencyBwId("bw_id=1:2:3:4; rm") === ""
      && Model.dependencyBwId("bw_id=") === "",
    Model.dependencyBwId("bw_id=1:2:3"))
}

// Service wiring: a cached version skips `bw -v`; only a new binary re-asks.
{
  const svc = read("Service.qml")
  const checked = functionBody(svc, "onDependenciesChecked")
  check("the dependency answer reuses the cached version for the same bw binary",
    /bwId\s*===\s*bwVersionId/.test(checked)
      && /parseDependencies\(depsRaw,\s*cached\s*\?\s*bwVersionValue\s*:\s*null[,)]/.test(checked)
      && /if\s*\(!cached\b[^\n]{0,80}\)\s*probeBwVersion\(bwId\)/.test(checked),
    checked)
  const probed = functionBody(svc, "onBwVersionProbed")
  check("a version answer for a replaced binary is not applied",
    /latestId\s*!==\s*probedId/.test(probed)
      && probed.indexOf("latestId !== probedId") < probed.indexOf("dependencies = Model.parseDependencies"),
    probed)
}
check("sshCliSupport marks 2025.1.2 as supported",
  sshCliSupport("2025.1.2") === "supported",
  JSON.stringify(sshCliSupport("2025.1.2")))
check("sshCliSupport marks 2025.1.1 as unsupported",
  sshCliSupport("2025.1.1") === "unsupported",
  JSON.stringify(sshCliSupport("2025.1.1")))
check("sshCliSupport treats malformed versions as unknown",
  sshCliSupport("development-build") === "unknown",
  JSON.stringify(sshCliSupport("development-build")))
check("sshCliSupport treats a missing version as unknown",
  sshCliSupport("") === "unknown",
  JSON.stringify(sshCliSupport("")))
check("SSH surfaces stay hidden until the probe confirms a supported CLI",
  Model.sshUiAvailable(all, true) === true
    && Model.sshUiAvailable(all, false) === false,
  JSON.stringify({ checked: Model.sshUiAvailable(all, true), unchecked: Model.sshUiAvailable(all, false) }))
const oldCli = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.1\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("an unsupported CLI hides SSH but still reports why on the bw row",
  Model.sshUiAvailable(oldCli, true) === false
    && byKey(oldCli, "bw").note.includes("2025.1.2")
    && byKey(oldCli, "bw").note.includes("2025.1.1"),
  JSON.stringify(byKey(oldCli, "bw")))
const unreadableCli = Model.parseDependencies(
  "bw=1\nbw_version=development-build\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("an unreadable CLI version hides SSH rather than assuming support",
  Model.sshUiAvailable(unreadableCli, true) === false
    && unreadableCli.sshCliStatus === "unknown"
    && byKey(unreadableCli, "bw").note !== "",
  JSON.stringify({ status: unreadableCli.sshCliStatus, bw: byKey(unreadableCli, "bw") }))

check("bw version metadata is preserved for feature gating",
  byKey(all, "bw") && byKey(all, "bw").version === "2025.1.2" && all.sshCliStatus === "supported",
  JSON.stringify({ bw: byKey(all, "bw"), sshCliStatus: all.sshCliStatus }))

// --- the case that matters: a required tool is absent -----------------------
const noBw = Model.parseDependencies(
  "bw=0\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
const missing = Model.missingRequired(noBw)
check("missing bw is reported as required",
  missing.length === 1 && missing[0].key === "bw" && missing[0].pkg === "bitwarden-cli",
  `got [${missing.map(d => d.key + ":" + d.pkg)}]`)
check("missing bw is not marked installed", byKey(noBw, "bw").installed === false, "expected false")
const noJq = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.2\njq=0\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
const missingNoJq = Model.missingRequired(noJq)
check("missing jq is reported as required",
  missingNoJq.length === 1 && missingNoJq[0].key === "jq" && missingNoJq[0].pkg === "jq",
  `got [${missingNoJq.map(d => d.key + ":" + d.pkg)}]`)
check("missing jq does not alter optional dependency semantics",
  byKey(noJq, "fprintd").required === false,
  JSON.stringify(byKey(noJq, "fprintd")))
check("supported bw without jq blocks the vault list until setup finishes",
  Model.vaultListMode(noJq) === "blocked"
    && Model.vaultListBlockedMessage(noJq).includes("jq"),
  `${Model.vaultListMode(noJq)} / ${Model.vaultListBlockedMessage(noJq)}`)

// On a CLI older than the malformed-SSH-item fix, a failed read names the fix;
// attribution comes from the probed version, never the read's output.
const rawCliFailure = "TypeError: Cannot read properties of null (reading 'keyFingerprint') for item work-ssh"
check("a list failure on a pre-2026.8.0 CLI names the release that fixes it",
  Model.vaultListFailureMessage(rawCliFailure, all, "sanitized").includes("2026.8.0"),
  Model.vaultListFailureMessage(rawCliFailure, all, "sanitized"))
check("the failure message never echoes raw CLI output",
  !Model.vaultListFailureMessage(rawCliFailure, all, "sanitized").includes("keyFingerprint")
    && !Model.vaultListFailureMessage(rawCliFailure, all, "sanitized").includes("TypeError")
    && !Model.vaultListFailureMessage(rawCliFailure, all, "sanitized").includes("work-ssh"),
  Model.vaultListFailureMessage(rawCliFailure, all, "sanitized"))
const fixedCli = Model.parseDependencies(
  "bw=1\nbw_version=2026.8.0\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("a list failure on a fixed CLI does not blame the SSH-item bug",
  !Model.vaultListFailureMessage(rawCliFailure, fixedCli, "sanitized").includes("2026.8.0"),
  Model.vaultListFailureMessage(rawCliFailure, fixedCli, "sanitized"))
check("a blocked list reports the missing tool instead of the SSH hint",
  Model.vaultListFailureMessage(rawCliFailure, noJq, "blocked").includes("jq")
    && !Model.vaultListFailureMessage(rawCliFailure, noJq, "blocked").includes("2026.8.0"),
  Model.vaultListFailureMessage(rawCliFailure, noJq, "blocked"))

// An optional tool going missing must not trigger the blocking wizard.
const noFprintd = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.2\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=0\nfingerprint_ready=0\nomarchy=1")
check("missing optional tool does not block setup",
  Model.missingRequired(noFprintd).length === 0,
  `got [${Model.missingRequired(noFprintd).map(d => d.key)}]`)

// --- fprintd installed but no finger enrolled -------------------------------
const noFinger = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.2\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=0\nomarchy=1")
check("fprintd on PATH without an enrolled finger is installed-but-not-ready",
  byKey(noFinger, "fprintd").installed === true && byKey(noFinger, "fprintd").ready === false,
  `installed=${byKey(noFinger, "fprintd").installed} ready=${byKey(noFinger, "fprintd").ready}`)

const oldBw = Model.parseDependencies(
  "bw=1\nbw_version=2025.1.1\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("older bw versions remain installed but are marked unsupported for SSH",
  byKey(oldBw, "bw").installed === true
    && byKey(oldBw, "bw").version === "2025.1.1"
    && oldBw.sshCliStatus === "unsupported"
    && byKey(oldBw, "bw").note.includes(Model.SSH_CLI_MIN_VERSION),
  JSON.stringify({ bw: byKey(oldBw, "bw"), sshCliStatus: oldBw.sshCliStatus }))
check("older bw with jq still uses the sanitized list path for ordinary items",
  Model.vaultListMode(oldBw) === "sanitized",
  JSON.stringify({ mode: Model.vaultListMode(oldBw), deps: oldBw }))

const unknownBw = Model.parseDependencies(
  "bw=1\nbw_version=development-build\njq=1\nwlcopy=1\nhyprctl=1\nsecrettool=1\nfprintd=1\nfingerprint_ready=1\nomarchy=1")
check("unknown bw versions are reported separately from unsupported ones",
  byKey(unknownBw, "bw").installed === true
    && byKey(unknownBw, "bw").version === ""
    && unknownBw.sshCliStatus === "unknown",
  JSON.stringify({ bw: byKey(unknownBw, "bw"), sshCliStatus: unknownBw.sshCliStatus }))
check("unknown bw with jq still uses the sanitized list path and never falls back to a raw legacy read",
  Model.vaultListMode(unknownBw) === "sanitized",
  JSON.stringify({ mode: Model.vaultListMode(unknownBw), deps: unknownBw }))

// --- malformed / empty probe output -----------------------------------------
for (const [label, raw] of [["empty", ""], ["garbage", "???\n=\nbw\n"]]) {
  const d = Model.parseDependencies(raw)
  check(`${label} probe output degrades to all-missing`,
    d.items.length === Model.DEPENDENCIES.length && d.items.every(i => !i.installed),
    `got ${d.items.length} items, installed=[${d.items.filter(i => i.installed).map(i => i.key)}]`)
}

// --- settings writer --------------------------------------------------------
// Values must reach shell.json as real JSON types; the writer runs via bash
// (to cap stderr), so the script is checked.
const writeScript = (k, v, t) => Model.settingWriteCommand(k, v, t)[2]

// --- colorized menu-bar icon setting ----------------------------------------
const colorizeIcon = Model.SETTINGS_SCHEMA.find(e => e.key === "colorizeIcon")
check("colorized icon setting is declared in General", !!colorizeIcon
  && colorizeIcon.group === "general"
  && colorizeIcon.type === "bool",
  JSON.stringify(colorizeIcon))
check("colorized icon defaults off", !!colorizeIcon && colorizeIcon.defaultValue === false,
  JSON.stringify(colorizeIcon))
check("colorized icon accepts only actual booleans",
  Model.boolSetting("colorizeIcon", true) === true
    && Model.boolSetting("colorizeIcon", false) === false
    && Model.boolSetting("colorizeIcon", "true") === false
    && Model.boolSetting("colorizeIcon", 1) === false,
  "malformed colorizeIcon input was accepted")

check("boolean settings accept actual JSON booleans",
  Model.boolSetting("fingerprintUnlock", true) === true
    && Model.boolSetting("fingerprintUnlock", false) === false,
  "actual booleans were not preserved")
check("malformed strings cannot enable opt-in credential storage",
  Model.boolSetting("fingerprintUnlock", "false") === false
    && Model.boolSetting("pinUnlock", "true") === false,
  "a string enabled an opt-in unlock method")
check("malformed lock settings fail back to their secure defaults",
  Model.boolSetting("lockOnScreenLock", "false") === true
    && Model.boolSetting("lockOnSuspend", 0) === true,
  "a malformed setting disabled locking")

check("int setting is written with --json",
  writeScript("autoLockMinutes", 15, "int")
    .includes("omarchy bar set io.github.elevate08.qs-bitwarden-cli 'autoLockMinutes' '15' --json"),
  writeScript("autoLockMinutes", 15, "int"))

for (const [v, want] of [[true, "true"], [false, "false"]]) {
  const script = writeScript("closeOnCopy", v, "bool")
  check(`bool ${v} is written as ${want}`,
    script.includes(`'closeOnCopy' '${want}' --json`), `got ${script}`)
}
check("a zero int is written as 0, not dropped",
  writeScript("autoLockMinutes", 0, "int").includes("'autoLockMinutes' '0' --json"),
  writeScript("autoLockMinutes", 0, "int"))

// stderr from `omarchy bar set` is collected by the panel, so it needs the same
// producer-side cap as every other stream the long-lived shell buffers.
check("setting writer caps its diagnostic stderr",
  writeScript("autoLockMinutes", 15, "int").includes("exec 2> >(head -c 8192 >&2)"),
  writeScript("autoLockMinutes", 15, "int"))

// Every schema key must exist in the manifest, or the settings screen would
// write a key the plugin never reads.
const manifest = JSON.parse(read("manifest.json"))
const manifestKeys = new Set(manifest.barWidget.schema.map(e => e.key))
const notInManifest = Model.SETTINGS_SCHEMA.map(e => e.key).filter(k => !manifestKeys.has(k))
check("every schema key exists in manifest.json", notInManifest.length === 0, `missing [${notInManifest}]`)
const colorizeManifest = manifest.barWidget.schema.find(e => e.key === "colorizeIcon")
check("manifest colorized icon schema matches the model contract",
  !!colorizeManifest
    && colorizeManifest.type === "boolean"
    && colorizeManifest.label === colorizeIcon.label
    && colorizeManifest.description === colorizeIcon.description
    && colorizeManifest.defaultValue === false
    && manifest.barWidget.defaults.colorizeIcon === false,
  JSON.stringify({ model: colorizeIcon, manifest: colorizeManifest }))

// --- install command --------------------------------------------------------
check("no packages yields no command", Model.installPackagesCommand([]) === null, "expected null")
const inst = Model.installPackagesCommand(["bitwarden-cli", "wl-clipboard"])
check("install goes through Omarchy's own floating-terminal installer",
  inst.slice(0, 3).join(" ") === "omarchy install app" && inst[4] === "bitwarden-cli wl-clipboard",
  inst.join(" "))

// The package list lands in an unquoted expansion inside omarchy-install-app,
// so anything that is not a plain package name must not reach it.
check("install refuses a package name that is not one",
  Model.installPackagesCommand(["bitwarden-cli; rm -rf /"]) === null,
  JSON.stringify(Model.installPackagesCommand(["bitwarden-cli; rm -rf /"])))

// --- a Node.js provider bitwarden-cli would replace (#101) ------------------
// omarchy-pkg-add runs pacman with --noconfirm, which answers "Remove nodejs?"
// with N, so that install can never succeed while the swap is pending.
const swapRaw = "bw=0\njq=1\nfprintd=0\nfingerprint_ready=0\nomarchy=1\n"
const nodeSwap = Model.parseDependencies(swapRaw + "bw_provider_have=nodejs\nbw_provider_need=nodejs-lts-jod")
check("a conflicting Node provider is reported on the bw row, with the way to keep it",
  byKey(nodeSwap, "bw").swap.installed === "nodejs"
    && byKey(nodeSwap, "bw").swap.required === "nodejs-lts-jod"
    && /nodejs-lts-jod/.test(byKey(nodeSwap, "bw").note)
    && /npm or mise/.test(byKey(nodeSwap, "bw").note),
  JSON.stringify(byKey(nodeSwap, "bw")))
const swapCmd = Model.dependencyInstallCommand(nodeSwap, ["bitwarden-cli", "jq"], "Bitwarden plugin dependencies")
check("a pending swap installs with pacman itself, which can ask",
  swapCmd.slice(0, 6).join(" ") === "omarchy launch floating terminal with presentation"
    && swapCmd.length === 7
    && /; sudo pacman -S --needed bitwarden-cli jq \|\| printf /.test(swapCmd[6])
    && !/--noconfirm|--ask/.test(swapCmd[6]),
  JSON.stringify(swapCmd))
{
  // Declining the swap leaves pacman non-zero; the terminal still says
  // "Done!", so the script has to say nothing went in. Run it with a sudo
  // that fails the way a declined pacman does.
  const fs = require("fs"), os = require("os"), cp = require("child_process")
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-sudo-"))
  fs.writeFileSync(path.join(bin, "sudo"), "#!/bin/bash\nexit 1\n", { mode: 0o755 })
  const r = cp.spawnSync("bash", ["-c", swapCmd[6]],
    { env: Object.assign({}, process.env, { PATH: bin + ":" + process.env.PATH }) })
  fs.writeFileSync(path.join(bin, "sudo"), "#!/bin/bash\nexit 0\n", { mode: 0o755 })
  const ok = cp.spawnSync("bash", ["-c", swapCmd[6]],
    { env: Object.assign({}, process.env, { PATH: bin + ":" + process.env.PATH }) })
  fs.rmSync(bin, { recursive: true, force: true })
  check("a declined swap says nothing was installed; a completed one does not",
    /Error: Bitwarden plugin dependencies did not install/.test(r.stderr.toString())
      && ok.stderr.toString() === "",
    JSON.stringify({ declined: r.stderr.toString(), completed: ok.stderr.toString() }))
}
check("the tooltip names the command the swap actually runs",
  Model.dependencyInstallHint(nodeSwap, ["bitwarden-cli"]) === "sudo pacman -S --needed bitwarden-cli",
  Model.dependencyInstallHint(nodeSwap, ["bitwarden-cli"]))
check("a swap on bw does not reroute an install that leaves bw out",
  Model.dependencyInstallCommand(nodeSwap, ["jq"], "jq").slice(0, 3).join(" ") === "omarchy install app",
  JSON.stringify(Model.dependencyInstallCommand(nodeSwap, ["jq"], "jq")))
check("the pacman install refuses a package name that is not one",
  Model.confirmedInstallCommand(["bitwarden-cli; rm -rf /"]) === null
    && Model.confirmedInstallCommand([]) === null,
  JSON.stringify(Model.confirmedInstallCommand(["bitwarden-cli; rm -rf /"])))
for (const [label, fields] of [
  ["the needed provider already installed", "bw_provider_have=nodejs-lts-jod\nbw_provider_need=nodejs-lts-jod"],
  ["no Node installed", "bw_provider_have=\nbw_provider_need=nodejs-lts-jod"],
  ["an unreadable sync database", "bw_provider_have=nodejs\nbw_provider_need="],
  ["a package that takes any nodejs", "bw_provider_have=nodejs-lts-krypton\nbw_provider_need=nodejs"],
  ["a crafted provider name", "bw_provider_have=nodejs;id\nbw_provider_need=nodejs-lts-jod"],
  ["a probe from before this check", ""]
]) {
  const deps = Model.parseDependencies(swapRaw + fields)
  check("no swap, so Omarchy's installer as before: " + label,
    byKey(deps, "bw").swap === null && byKey(deps, "bw").note === ""
      && Model.dependencyInstallCommand(deps, ["bitwarden-cli"], "Bitwarden CLI").slice(0, 3).join(" ")
        === "omarchy install app",
    JSON.stringify(byKey(deps, "bw")))
}
check("an installed bw never reports a swap",
  byKey(Model.parseDependencies("bw=1\nbw_version=2026.2.0\njq=1\nomarchy=1\n"
    + "bw_provider_have=nodejs\nbw_provider_need=nodejs-lts-jod"), "bw").swap === null,
  "expected null")
check("the probe asks pacman only while bw is missing, in the C locale",
  /if ! command -v bw [^;]*&& command -v pacman[^;]*; then printf 'bw_provider_have=%s\\n' "\$\(pacman -Qq nodejs /.test(dependencyProbe)
    && dependencyProbe.includes("LC_ALL=C pacman -Si bitwarden-cli"),
  dependencyProbe)
{
  // Run the probe's pacman half against fake pacman output.
  const fs = require("fs"), os = require("os"), cp = require("child_process")
  const bin = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-pacman-"))
  fs.writeFileSync(path.join(bin, "pacman"), [
    "#!/bin/bash",
    "case \"$*\" in",
    "  '-Qq nodejs') echo nodejs ;;",
    "  '-Si bitwarden-cli') [ \"$LC_ALL\" = C ] && printf 'Name            : bitwarden-cli\\nDepends On      : nodejs-lts-jod>=22  argon2  semver\\n' ;;",
    "  *) exit 1 ;;",
    "esac"].join("\n"), { mode: 0o755 })
  const probe = Model.providerProbe(Object.assign({}, Model.DEPENDENCIES.find(d => d.key === "bw"),
    { binary: "qsbw-no-such-binary" }))
  const out = cp.execFileSync("bash", ["-c", probe],
    { env: Object.assign({}, process.env, { PATH: bin + ":" + process.env.PATH }) }).toString()
  fs.rmSync(bin, { recursive: true, force: true })
  check("the probe reads the installed provider and the versioned dependency",
    out === "bw_provider_have=nodejs\nbw_provider_need=nodejs-lts-jod\n", JSON.stringify(out))
}

// The probe must be a single process, not one per tool.
check("dependency probe is one shell invocation",
  Model.dependencyCheckCommand()[0] === "bash" && Model.dependencyCheckCommand().length === 3,
  JSON.stringify(Model.dependencyCheckCommand().slice(0, 2)))


// --- settings grouping ------------------------------------------------------
const grouped = Model.groupedSettings()
check("grouping keeps every setting",
  grouped.length === Model.SETTINGS_SCHEMA.length,
  `${grouped.length} vs ${Model.SETTINGS_SCHEMA.length}`)
check("exactly one header per group",
  grouped.filter(e => e.groupLabel !== "").length === Model.SETTINGS_GROUPS.length,
  `got ${grouped.filter(e => e.groupLabel !== "").length} headers`)
check("entries are contiguous within a group",
  JSON.stringify(grouped.map(e => e.group)) ===
    JSON.stringify(grouped.map(e => e.group).slice().sort(
      (a, b) => Model.SETTINGS_GROUPS.findIndex(g => g.id === a) - Model.SETTINGS_GROUPS.findIndex(g => g.id === b))),
  grouped.map(e => e.group).join(","))
check("grouping does not mutate the schema",
  Model.SETTINGS_SCHEMA.every(e => e.groupLabel === undefined), "schema was mutated")

// --- PIN validation ---------------------------------------------------------
// The stored item is sealed to this machine, but a program running as the
// user can decrypt it and guess offline on every core (about 17 guesses a
// second on a 16-thread laptop): 4 digits fell in minutes. Six is the floor.
check("minimum PIN length is 6", Model.pinMinLength() === 6, String(Model.pinMinLength()))
check("recommended PIN length is 8", Model.pinRecommendedLength() === 8, String(Model.pinRecommendedLength()))
check("a PIN set before the floor was raised still unlocks",
  Model.pinUnlockMinLength() === 4 && /Model\.pinUnlockMinLength\(\)/.test(functionBody(readPluginSource("Panel.qml"), "submitPinUnlock")),
  String(Model.pinUnlockMinLength()))

check("a 4-digit PIN is refused", Model.validatePin("1234", "1234") !== "", Model.validatePin("1234", "1234"))
check("a 5-digit PIN is refused", Model.validatePin("12345", "12345") !== "", Model.validatePin("12345", "12345"))
check("the refusal names the floor", Model.validatePin("12345", "12345").includes("6 digits"), Model.validatePin("12345", "12345"))
// Between the floor and the recommendation: allowed, and flagged.
check("a 6-digit PIN validates", Model.validatePin("123456", "123456") === "", Model.validatePin("123456", "123456"))
check("but 6 digits is flagged weak", Model.isPinWeak("123456"), "expected weak")
check("and 7 digits is flagged weak", Model.isPinWeak("1234567"), "expected weak")
check("8 digits is not flagged", !Model.isPinWeak("12345678"), Model.pinWeakWarning("12345678"))
check("longer than 8 is not flagged", !Model.isPinWeak("1234567890"), Model.pinWeakWarning("1234567890"))

// No warning while still typing towards a good PIN, or it would flash on
// every keystroke from the first digit onwards.
check("nothing is flagged before the floor is even reached",
  !Model.isPinWeak("") && !Model.isPinWeak("1") && !Model.isPinWeak("12345"),
  "expected no warning below the minimum")

// The warning has to carry the actual number and the offline attack it is
// about, not a vague 'weak' or a one-core figure.
check("the warning names the search space for 6 digits",
  Model.pinWeakWarning("123456").includes("1,000,000") && Model.pinWeakWarning("123456").includes("6-digit"),
  Model.pinWeakWarning("123456"))
check("the warning says the stored item can be copied and guessed offline",
  Model.pinWeakWarning("123456").includes("copy the stored item"), Model.pinWeakWarning("123456"))
check("the warning's time is the measured offline rate",
  Model.pinWeakWarning("123456").includes("about 16 hours") && Model.pinWeakWarning("1234567").includes("about 7 days"),
  Model.pinWeakWarning("123456") + " / " + Model.pinWeakWarning("1234567"))
check("the warning points at the recommendation",
  Model.pinWeakWarning("123456").includes("8 or more") && Model.pinWeakWarning("123456").includes("about 2 months"),
  Model.pinWeakWarning("123456"))
check("the guess times scale by ten per digit",
  Model.pinGuessTime(4) === "about 10 minutes" && Model.pinGuessTime(5) === "about 2 hours",
  Model.pinGuessTime(4) + " / " + Model.pinGuessTime(5))
// The same figures wherever the cost is described.
const manifestPin = JSON.parse(read("manifest.json")).barWidget.schema.find(e => e.key === "pinUnlock").description
const schemaPin = Model.SETTINGS_SCHEMA.find(e => e.key === "pinUnlock").description
for (const [where, text] of [["manifest", manifestPin], ["settings screen", schemaPin],
                             ["README", read("README.md")], ["features doc", read("docs/features.md")]]) {
  check(`the ${where} gives the offline guess time, not the old one-core figure`,
    text.includes("16 hours") && !/9 days for 6|2 hours of one CPU core|4 is the floor/.test(text), where)
}
// Turning off the last presence method deletes the stored password; the setting says so in
// the same words wherever it is described, and the README under its section.
const manifestFp = JSON.parse(read("manifest.json")).barWidget.schema.find(e => e.key === "fingerprintUnlock").description
const schemaFp = Model.SETTINGS_SCHEMA.find(e => e.key === "fingerprintUnlock").description
const fpDeletes = "Turning off the last of fingerprint and face unlock deletes the stored password, so PIN and security-key unlock need setting up again."
for (const [where, text] of [["manifest", manifestFp], ["settings screen", schemaFp]]) {
  check(`the ${where} says turning fingerprint off deletes the stored password`,
    text.endsWith(fpDeletes) && !/removes the fingerprint's access/.test(text), text)
}
check("the README's fingerprint section says the same",
  /### Fingerprint unlock[\s\S]*?Turning the setting off deletes the stored password itself[\s\S]*?PIN and FIDO2 unlock for those accounts must be set up again[\s\S]*?### FIDO2 key unlock/
    .test(read("README.md")), "")

// --- face unlock --------------------------------------------------------------
// Its own setting, next to fingerprint's, with the same entry in the manifest.
const faceSchema = Model.SETTINGS_SCHEMA.find(e => e.key === "faceUnlock")
const fpSchema = Model.SETTINGS_SCHEMA.find(e => e.key === "fingerprintUnlock")
const faceManifest = JSON.parse(read("manifest.json")).barWidget.schema.find(e => e.key === "faceUnlock")
check("face unlock is its own setting, off by default, gated on its setup row",
  faceSchema && faceSchema.label === "Unlock with face" && faceSchema.defaultValue === false
    && faceSchema.type === "bool" && faceSchema.group === "security"
    && faceSchema.requires === "faceAuth" && faceSchema.action === "face",
  JSON.stringify(faceSchema))
check("the manifest agrees on its label and default",
  faceManifest && faceManifest.label === faceSchema.label && faceManifest.type === "boolean"
    && faceManifest.defaultValue === false
    && JSON.parse(read("manifest.json")).barWidget.defaults.faceUnlock === false,
  JSON.stringify(faceManifest))
check("it sits right after fingerprint on the settings screen",
  Model.SETTINGS_SCHEMA.findIndex(e => e.key === "faceUnlock")
    === Model.SETTINGS_SCHEMA.findIndex(e => e.key === "fingerprintUnlock") + 1, "")
check("it goes through the quick-unlock tool",
  Model.isQuickUnlockSetting("faceUnlock") === true, "")
check("its descriptions say the stored password goes with the last of the two",
  faceSchema.description.endsWith(fpDeletes) && faceManifest.description.endsWith(fpDeletes), "")
check("the fingerprint setting is unchanged",
  fpSchema.requires === "fprintd" && fpSchema.action === "fingerprint", "")

// Blocked while off and its setup row is not ready, with a reason that names it;
// never trapped on once enabled (e.g. after --remove or a tampered PAM file).
{
  const service = readPluginSource("Service.qml")
  const unreadyDeps = Model.parseDependencies(
    "bw=1\njq=1\nfprintd=0\nfingerprint_ready=0\nfingerprint_hw=1\nface_pam=0\nface_ready=0\nface_hw=1\nomarchy=1")
  const tamperedDeps = Model.parseDependencies(
    "bw=1\njq=1\nfprintd=0\nfingerprint_ready=0\nfingerprint_hw=1\nface_pam=1\nface_ready=0\nface_reason=symlink\nface_hw=1\nomarchy=1")
  const makeScope = extra => {
    const v = Object.assign({
      Model, dependencies: unreadyDeps, unlockKeyHelper: { state: "unknown" },
      quickUnlockPrereqs: { checked: false }, quickUnlockAvailable: true,
      quickUnlockUnavailableReason: "", faceUnlock: false, fingerprintUnlock: false,
      settingValue() { return false }
    }, extra)
    for (const name of ["settingDependencyMissing", "quickUnlockToolMissing", "settingBlocked", "settingBlockedReason"]) {
      v[name] = new Function("scope", "with(scope){" + functionBody(service, name) + "\nreturn " + name + "}")(v)
    }
    return v
  }

  const v = makeScope()
  check("face dependency is missing while off and unready",
    v.settingDependencyMissing(faceSchema) === true && v.settingBlocked(faceSchema) === true, "")
  check("and says what to set up",
    v.settingBlockedReason(faceSchema) === "Needs face unlock setup -- see Dependencies below.",
    v.settingBlockedReason(faceSchema))
  check("fingerprint dependency is missing while off and unready, keeping its own reason",
    v.settingDependencyMissing(fpSchema) === true
      && v.settingBlockedReason(fpSchema) === "Needs fingerprint setup -- see Dependencies below.",
    v.settingBlockedReason(fpSchema))

  v.dependencies = tamperedDeps
  check("tampered PAM symlink still blocks enabling face unlock while off",
    v.settingDependencyMissing(faceSchema) === true && v.settingBlocked(faceSchema) === true, "")

  // Already enabled: user can still turn it off after --remove or tampered PAM file,
  // even when settingValue() is false (e.g. !fingerprintStored).
  for (const [label, deps] of [["missing (--remove)", unreadyDeps], ["tampered PAM", tamperedDeps]]) {
    const faceOn = makeScope({ dependencies: deps, faceUnlock: true, settingValue: () => false })
    check(`settingDependencyMissing is false when faceUnlock is already enabled (${label})`,
      faceOn.settingDependencyMissing(faceSchema) === false
        && faceOn.settingBlocked(faceSchema) === false
        && faceOn.settingBlockedReason(faceSchema) === "",
      faceOn.settingBlockedReason(faceSchema))
    const faceValOn = makeScope({ dependencies: deps, faceUnlock: false, settingValue: () => true })
    check(`settingDependencyMissing is false when face settingValue is true (${label})`,
      faceValOn.settingDependencyMissing(faceSchema) === false, "")
  }
  const fpOn = makeScope({ dependencies: unreadyDeps, fingerprintUnlock: true, settingValue: () => false })
  check("settingDependencyMissing is false when fingerprintUnlock is already enabled",
    fpOn.settingDependencyMissing(fpSchema) === false
      && fpOn.settingBlocked(fpSchema) === false
      && fpOn.settingBlockedReason(fpSchema) === "",
    fpOn.settingBlockedReason(fpSchema))
  const fpValOn = makeScope({ dependencies: unreadyDeps, fingerprintUnlock: false, settingValue: () => true })
  check("settingDependencyMissing is false when fingerprint settingValue is true",
    fpValOn.settingDependencyMissing(fpSchema) === false, "")

  v.dependencies = Model.parseDependencies(
    "bw=1\njq=1\nfprintd=0\nface_pam=1\nface_ready=1\nface_hw=1\nomarchy=1")
  check("a root-owned PAM file unblocks face unlock",
    v.settingDependencyMissing(faceSchema) === false && v.settingBlocked(faceSchema) === false, "")
}

// PIN and FIDO2 rows warn that the shared stored password is only as
// protected as whichever presence method is on.
{
  const service = readPluginSource("Service.qml")
  const note = (fp, face, key) => {
    const v = { Model, settingConfirmKey: "", autoTypeEnabled: false, depsChecked: true, dependencies: { items: [] },
      fingerprintUnlock: fp, faceUnlock: face, fingerprintStored: true, settingValue() { return true } }
    v.settingNote = new Function("scope", "with(scope){" + functionBody(service, "settingNote") + "\nreturn settingNote}")(v)
    return v.settingNote({ key })
  }
  check("the PIN note names fingerprint when only it is on",
    /^Fingerprint unlock is also on, .*only as protected as fingerprint unlock: .*without the PIN\.$/.test(note(true, false, "pinUnlock")),
    note(true, false, "pinUnlock"))
  check("the key note names face when only it is on",
    /^Face unlock is also on, .*only as protected as face unlock: .*without the key\.$/.test(note(false, true, "fidoUnlock")),
    note(false, true, "fidoUnlock"))
  check("both on names both",
    /^Fingerprint and face unlock are also on/.test(note(true, true, "pinUnlock")), note(true, true, "pinUnlock"))
  check("neither on says nothing", note(false, false, "pinUnlock") === "", note(false, false, "pinUnlock"))
}
for (const [pin, confirm, wantErr] of [
  ["12345",  "12345",  true],   // too short
  ["123456", "123456", false],  // the minimum is accepted
  ["12345678901234", "12345678901234", false], // longer is allowed, no upper bound
  ["12a456", "12a456", true],   // non-digits refused
  ["",       "",       true],
  ["123456", "654321", true],   // mismatch
]) {
  const err = Model.validatePin(pin, confirm)
  check(`validatePin(${JSON.stringify(pin)}, ${JSON.stringify(confirm)})`,
    (err !== "") === wantErr, `err=${JSON.stringify(err)}`)
}
check("confirm is optional when omitted", Model.validatePin("123456") === "", Model.validatePin("123456"))

// --- legacy PIN blob -------------------------------------------------------
// Read only, to migrate it; must match what older versions wrote.
const store = legacyKeyring(Model).storePin()[2]

const unlock = Model.pinUnlockCommand()[2]
check("unlock decrypts with the PIN-derived key",
  unlock.includes("openssl enc -d") && unlock.includes("env:QSBW_PIN"), unlock)
check("unlock fails loudly when the lookup fails (pipefail)",
  unlock.includes("set -o pipefail"), unlock)
check("unlock iteration count matches store",
  unlock.match(/-iter\s+(\d+)/)[1] === store.match(/-iter\s+(\d+)/)[1],
  `${unlock.match(/-iter\s+(\d+)/)[1]} vs ${store.match(/-iter\s+(\d+)/)[1]}`)
check("unlock uses the same explicit PBKDF2 digest as store",
  unlock.includes("-md sha256"), unlock)

done()
