#!/usr/bin/env node
// The Quick Access keybinding: the auto-type engine (auto-type-keybind.test.js
// covers it in full) with its own command, comment and chords, and both pairs
// living in one bindings.lua. Runs the real scripts in a throwaway HOME.
//
//   node tests/quick-access-keybind.test.js

const fs = require("fs")
const os = require("os")
const path = require("path")
const { spawnSync } = require("child_process")
const { createSuite, loadModule } = require("./harness")

const Model = loadModule()
const { check, eq, done } = createSuite("quick-access-keybind")

const COMMAND = "omarchy-shell io.github.elevate08.qs-bitwarden-cli quickAccess"
const COMMENT = "-- Added by the qs-bitwarden-cli plugin (Settings > Quick Access & auto-type > Quick Access)."
const chord = "CTRL + SHIFT + SPACE"
const line = `o.bind("${chord}", "Bitwarden quick access", "${COMMAND}")`

eq("the line", Model.quickAccessBindLine(chord), line)
eq("the suggestions", Model.quickAccessChordSuggestions()[0], chord)
check("only the quickAccess IPC is this bind",
  Model.isQuickAccessCommand(COMMAND) && !Model.isQuickAccessCommand(COMMAND + "X")
    && !Model.isQuickAccessCommand(COMMAND.replace("quickAccess", "closeQuickAccess"))
    && !Model.isAutoTypeCommand(COMMAND))

const inspect = (binds, file) => Model.parseAutoTypeKeybindInspection(
  "home=1\nbinds=" + JSON.stringify(binds) + "\nrequires=1\nfile=present\n---\n" + file)
const stateOf = (binds, file) => Model.quickAccessKeybindState(inspect(binds, file))
const bound = { modmask: 5, key: "SPACE", description: "Bitwarden quick access", dispatcher: "__lua", arg: "1" }

const none = stateOf([], "")
check("unbound, it can register", !none.bound && none.canRegister)
const mine = stateOf([bound], COMMENT + "\n" + line + "\n")
check("our pair: bound, live, removable", mine.bound && mine.live && mine.removable && mine.chord === chord,
  JSON.stringify(mine))
check("a taken chord is refused by name",
  /already bound to "Google Photos"/.test(Model.quickAccessChordCheck("SUPER + SHIFT + P",
    stateOf([{ modmask: 65, key: "P", description: "Google Photos", dispatcher: "__lua", arg: "2" }], "")).message))
check("a chord that already opens it says so",
  /already runs Quick Access/.test(Model.quickAccessChordCheck(chord, mine).message))
eq("the suggestion skips a taken chord",
  Model.quickAccessChordSuggestion(stateOf([Object.assign({}, bound, { description: "Other" })], "")),
  "CTRL + ALT + SPACE")
check("its messages are its own",
  /open Quick Access/.test(Model.parseQuickAccessKeybindResult(0, "appended\nreloaded", chord).message)
    && /runs Quick Access/.test(Model.parseQuickAccessKeybindResult(5, "", chord).message))

const home = fs.mkdtempSync(path.join(os.tmpdir(), "qsbw-qa-keybind-"))
try {
  const file = path.join(home, ".config", "hypr", "bindings.lua")
  const stubs = path.join(home, "bin")
  fs.mkdirSync(path.dirname(file), { recursive: true })
  fs.mkdirSync(stubs)
  fs.writeFileSync(path.join(stubs, "hyprctl"), "#!/bin/sh\nexit 0\n", { mode: 0o755 })
  fs.writeFileSync(file, "-- mine\n")
  const run = cmd => spawnSync(cmd[0], cmd.slice(1),
    { encoding: "utf8", env: { HOME: home, PATH: stubs + ":/usr/bin:/bin" } }).status
  const text = () => fs.readFileSync(file, "utf8")

  eq("auto-type registers", run(Model.autoTypeKeybindRegisterCommand("SUPER + ALT + A")), 0)
  const autoOnly = text()
  eq("its line does not block Quick Access", run(Model.quickAccessKeybindRegisterCommand(chord)), 0)
  check("the pair is appended", text() === autoOnly + "\n" + COMMENT + "\n" + line + "\n", text())
  eq("a second register is refused", run(Model.quickAccessKeybindRegisterCommand("CTRL + ALT + SPACE")), 5)
  eq("remove takes it out", run(Model.quickAccessKeybindRemoveCommand(chord)), 0)
  check("leaving auto-type's pair byte for byte", text() === autoOnly, text())
  run(Model.quickAccessKeybindRegisterCommand(chord))
  eq("and auto-type removes only its own", run(Model.autoTypeKeybindRemoveCommand("SUPER + ALT + A")), 0)
  check("Quick Access stays", text().includes(line) && !text().includes("Bitwarden auto-type"), text())
  eq("whose line does not block auto-type", run(Model.autoTypeKeybindRegisterCommand("SUPER + ALT + A")), 0)
} finally {
  fs.rmSync(home, { recursive: true, force: true })
}

done()
