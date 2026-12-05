#!/usr/bin/env node
// Alt+F / Alt+O / Alt+T step the folder, vault scope and type without a
// drawer; Ctrl+Alt+<letter> opens that drawer.
//
//   node tests/scope-cycle.test.js

const { createSuite, loadModule, readPluginSource, functionBody } = require("./harness")
const Model = loadModule()
const { check, done } = createSuite("scope-cycle")

// Rows in the shape Service.filterOptions() builds.
const rows = (ids, active) => ids.map(id => ({ id, label: id, active: id === active }))
const orgs = ["all", "personal", "orgA", "orgB"]
const folders = ["all", "none", "f1", "f2"]

check("vault scope steps all -> personal -> each org",
  Model.nextFilterOptionId(rows(orgs, "all"), 1) === "personal"
  && Model.nextFilterOptionId(rows(orgs, "personal"), 1) === "orgA"
  && Model.nextFilterOptionId(rows(orgs, "orgA"), 1) === "orgB", "forward")
check("vault scope wraps back to all", Model.nextFilterOptionId(rows(orgs, "orgB"), 1) === "all", "wrap fwd")
check("backwards wraps from all to the last org", Model.nextFilterOptionId(rows(orgs, "all"), -1) === "orgB", "wrap back")
check("backwards steps one", Model.nextFilterOptionId(rows(orgs, "orgA"), -1) === "personal", "back")
check("folders include No Folder, then every folder, then all",
  Model.nextFilterOptionId(rows(folders, "all"), 1) === "none"
  && Model.nextFilterOptionId(rows(folders, "none"), 1) === "f1"
  && Model.nextFilterOptionId(rows(folders, "f2"), 1) === "all", "folders")
check("no active row counts as the first", Model.nextFilterOptionId(rows(orgs, "gone"), 1) === "personal", "unmatched")
check("a single option stays put", Model.nextFilterOptionId(rows(["all"], "all"), 1) === "all", "single")
check("empty or missing list gives empty id",
  Model.nextFilterOptionId([], 1) === "" && Model.nextFilterOptionId(null, -1) === "", "empty")

// Wiring: Panel's cycleFilterFromKey() run against a stand-in vault.
const panelSrc = readPluginSource("Panel.qml")
const Qt = { ShiftModifier: 0x02000000, ControlModifier: 0x04000000, AltModifier: 0x08000000,
  Key_F: 0x46, Key_O: 0x4f, Key_T: 0x54, Key_V: 0x56, Key_C: 0x43 }
const fromKeySrc = "return " + functionBody(panelSrc, "cycleFilterFromKey")
function press(modifiers, key, screen) {
  const calls = []
  const root = { status: "unlocked", currentScreen: screen || "main",
    cycleFilter: (g, d) => calls.push(`cycle ${g} ${d}`), cycleCategory: d => calls.push(`cycle types ${d}`),
    openFilterGroup: "", closeFilterGroup: () => {},
    toggleFilterGroup: g => { root.openFilterGroup = g; calls.push(`drawer ${g}`) } }
  const keyCatcher = { forceActiveFocus: () => calls.push("focus list") }
  const taken = new Function("root", "Qt", "keyCatcher", fromKeySrc)(root, Qt, keyCatcher)({ modifiers, key })
  return (taken ? "" : "untaken ") + calls.join()
}
const A = Qt.AltModifier, C = Qt.ControlModifier, S = Qt.ShiftModifier
for (const [what, mods, key, want] of [
  ["Alt+F cycles folders", A, Qt.Key_F, "cycle folders 1"],
  ["Alt+Shift+F cycles folders back", A | S, Qt.Key_F, "cycle folders -1"],
  ["Alt+O cycles the vault scope", A, Qt.Key_O, "cycle organizations 1"],
  ["Alt+V does nothing (Alt+O only)", A, Qt.Key_V, "untaken "],
  ["Alt+T cycles types", A, Qt.Key_T, "cycle types 1"],
  ["Alt+Shift+T cycles types back", A | S, Qt.Key_T, "cycle types -1"],
  ["Ctrl+Alt+F opens the Folders drawer", C | A, Qt.Key_F, "drawer folders,focus list"],
  ["Ctrl+Alt+O opens the Organizations drawer", C | A, Qt.Key_O, "drawer organizations,focus list"],
  ["Ctrl+Alt+V does nothing (Ctrl+Alt+O only)", C | A, Qt.Key_V, "untaken "],
  ["Ctrl+Alt+T opens the Types drawer", C | A, Qt.Key_T, "drawer types,focus list"],
  ["Alt+C is left to the other Alt shortcuts", A, Qt.Key_C, "untaken "]]) {
  const got = press(mods, key)
  check(what, got === want, got)
}
check("off the list screen nothing is taken", press(A, Qt.Key_F, "detail") === "untaken ", press(A, Qt.Key_F, "detail"))
check("both the interceptor and the search box call it",
  (panelSrc.match(/root\.cycleFilterFromKey\(event\)/g) || []).length === 2, "call sites")

done()
