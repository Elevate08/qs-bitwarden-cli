#!/usr/bin/env node
// The settings screen's structure (what is pinned, what scrolls, how sections
// are drawn), and that every scrolling view keeps clear of its scrollbar.
//
//   node tests/settings-screen.test.js

const { sourceText, createSuite, readPluginSource } = require("./harness")

const panelSrc = sourceText(readPluginSource("Panel.qml"))

const { check, done } = createSuite("settings-screen")

// The settings screen, from its wrapper Column to the end of the Flickable.
const screenAt = panelSrc.indexOf("id: settingsScreen")
const flickAt = panelSrc.indexOf("id: settingsFlick")
const colAt = panelSrc.indexOf("id: settingsCol")
const screen = screenAt < 0 ? "" : panelSrc.slice(screenAt, panelSrc.indexOf("SCREEN 1", screenAt))

const shieldAt = panelSrc.indexOf("id: shieldIconComp")
const statusBarAt = panelSrc.indexOf("// Status Bar Button", shieldAt)
const shield = shieldAt < 0 ? "" : panelSrc.slice(shieldAt, statusBarAt)

// --- colorized menu-bar icon ------------------------------------------------

check("colorized icon reads the persisted boolean setting",
  /readonly property bool colorizeIcon: Model\.boolSetting\("colorizeIcon", setting\("colorizeIcon", false\)\)/.test(panelSrc),
  "expected a false-safe colorizeIcon setting property")

check("colorized icon uses the theme accent only when enabled",
  /color:\s*root\.colorizeIcon \? Commons\.Color\.accent : \(bar \? bar\.barForeground : Commons\.Color\.foreground\)/.test(shield),
  "expected the primary shield to select Color.accent or its existing foreground")

check("colorized icon leaves status badges independent",
  shield.includes("color: bar ? bar.urgent : Commons.Color.urgent")
    && shield.includes("color: bar ? bar.barForeground : Commons.Color.foreground"),
  "expected urgent and locked badge colors to remain independently bound")

check("custom shield corrects its painted side bearings",
  shield.includes("id: shieldGlyphMetrics")
    && shield.includes("shieldGlyphMetrics.tightBoundingRect")
    && shield.includes("x: -shieldIcon.ink.x")
    && shield.includes("y: -(shieldGlyph.baselineOffset + shieldIcon.ink.y)"),
  "expected the shield's ink placed at the icon's origin")

// The shell's BarIconContent loads the icon into a zero-sized Loader and
// scales it so every child's painted bounds fill the icon size. A root that
// fills its parent collapses to 0x0, which put the padlock top left and let
// it shrink the shield.
check("shield icon sizes itself rather than filling a zero-sized parent",
  /id: shieldIcon\n/.test(shield)
    && !/id: shieldIconComp\s*\n\s*Item \{\s*\n\s*anchors\.fill: parent/.test(shield)
    && shield.includes("width: ink.width + overhang")
    && shield.includes("height: ink.height + overhang"),
  "expected the icon sized to the shield's ink plus the badge overhang")

check("status badges sit inside the icon's bottom-right corner",
  (shield.match(/width: shieldIcon\.badgeSize/g) || []).length === 2
    && !shield.includes("rightMargin: -")
    && !shield.includes("bottomMargin: -"),
  "expected both badges sized from the shield and not pushed outside the icon")

// NativeRendering, like the rest of Omarchy (QtRendering fringed the glyph
// with color).
check("shield renders the way the rest of the bar does",
  shield.includes("renderType: Text.NativeRendering")
    && !shield.includes("renderType: Text.QtRendering"),
  "expected the shield to use Text.NativeRendering, as Omarchy's own glyphs do")

// --- what must not scroll away -----------------------------------------------

check("the way out is pinned, not scrolled",
  screenAt < flickAt && screen.indexOf('text: "Back (Esc)"') < screen.indexOf("id: settingsFlick"),
  "the Back button must sit above the Flickable, not inside settingsCol")

check("the scrolling column no longer draws its own Back button",
  panelSrc.slice(colAt).indexOf('text: "Back (Esc)"') < 0
    || panelSrc.slice(colAt).indexOf('text: "Back (Esc)"') > panelSrc.slice(colAt).indexOf("SCREEN 1"),
  "settingsCol still contains a Back button")

// Where you are goes left, the way back goes right.
check("the title anchors left above the scroll area, and the exit anchors right",
  /id: settingsTitle[\s\S]{0,200}anchors\.left: parent\.left/.test(screen)
    && screen.indexOf("id: settingsTitle") < screen.indexOf("id: settingsFlick")
    && screen.indexOf("anchors.right: parent.right") < screen.indexOf('text: "Back (Esc)"')
    && screen.indexOf("anchors.right: parent.right") > screen.indexOf("id: settingsTitle"),
  "expected the title on the left, Back on the right")

// --- categories, then pages ---------------------------------------------------
//
// Settings opens on a list of categories; Enter (or Right) opens one, and
// Escape or Backspace steps back a level at a time.
{
  const { functionBody } = require("./harness")
  const service = readPluginSource("Service.qml")
  const Model = require("./harness").loadModule()
  const deps = { items: [], sshCliStatus: "supported" }
  const calls = []
  const v = {
    Model, settingsPage: "", settingsCategoryId: "unlock", settingsIndex: 0, settingConfirmKey: "",
    get settingsCategories() { return Model.settingsCategories(deps, true) },
    get settingsCategoryIndex() {
      return Math.max(0, this.settingsCategories.findIndex(c => c.id === this.settingsCategoryId))
    },
    get settingsEntries() { return Model.pageSettings(this.settingsPage, deps, true) },
    closeSettings() { calls.push("close") },
    restoreScreenFocus() {},
    activateSettingRow() { calls.push("activate:" + v.settingsEntries[v.settingsIndex].key) },
    adjustSetting(d) { calls.push("adjust:" + d) }
  }
  for (const name of ["moveSettingsCursor", "moveSettingsCategory", "openSettingsPage", "settingsBack",
    "settingsMove", "settingsActivate"]) {
    v[name] = new Function("scope", "with(scope){" + functionBody(service, name) + "\nreturn " + name + "}")(v)
  }
  v.settingsMove(0, 1)
  v.settingsActivate()
  const opened = v.settingsPage
  v.settingsMove(0, 1)
  v.settingsMove(1, 0)
  v.settingsActivate()
  v.settingsBack()
  const backTo = v.settingsPage
  v.settingsMove(1, 0)
  const reopened = v.settingsPage
  // Left on a toggle goes back rather than switching it off.
  v.settingsMove(0, 2)
  v.settingsMove(-1, 0)
  const leftTo = v.settingsPage
  v.settingsBack()
  check("the keyboard walks categories, opens one, works its rows and steps back out",
    opened === "locking" && backTo === "" && reopened === "locking" && leftTo === ""
      && JSON.stringify(calls) === JSON.stringify(["adjust:1", "activate:clearClipboardSec", "close"]),
    JSON.stringify({ opened, backTo, reopened, leftTo, calls }))
}

check("Escape and Backspace both step back a level",
  /\} else if \(currentScreen === "settings"\) \{\s*\n\s*settingsBack\(\)/.test(panelSrc)
    && /event\.key === Qt\.Key_Backspace[\s\S]{0,160}root\.settingsBack\(\)/.test(panelSrc),
  "expected handleEscape and the Backspace key to call settingsBack()")

check("a page's block loads only while that page is open",
  ["keys", "sshAgent", "secretInjection"].every(page =>
    new RegExp(`active: root\\.settingsPage === "${page}"`).test(screen)),
  "expected the Quick Access, SSH and secret injection blocks gated on their page")

// --- every scrollbar gets a lane of its own ----------------------------------
//
//
// Overlay scrollbars would cover right-edge controls, so every scrolling view
// subtracts one shared gutter.

check("the gutter is measured from a real scrollbar, not guessed",
  /settingsScrollBar \? settingsScrollBar\.implicitWidth : 0/.test(panelSrc),
  "a theme with a wider bar would put it back over the controls")

check("the gutter has a floor for a null bar and for the frames before layout",
  /Math\.max\(settingsScrollBar[\s\S]{0,120}Style\.space\(10\)\)/.test(panelSrc),
  "expected a minimum gutter")

// Every scrolling view in the panel, by the id its content width is bound to.
const scrollViews = [
  "sendFlick", "fpFlick", "genFlick", "pinFlick", "setupFlick", "settingsFlick",
  "filterOptionsList", "detailFlickable", "editFlickable",
  "folderPickList", "orgPickList", "collectionList", "paletteList",
]
const underBar = scrollViews.filter(view => !new RegExp(`width: ${view}\\.width - root\\.scrollGutter`).test(panelSrc))
check("every scrolling view keeps its content clear of the scrollbar", underBar.length === 0,
  `content runs under its own scrollbar: ${underBar.join(", ")}`)

// The vault list is a ListView, so its delegate takes the width directly
// rather than through a content column.
check("the vault list's rows keep clear of the scrollbar too",
  /width: ListView\.view\.width - root\.scrollGutter/.test(panelSrc),
  "the item rows run under the bar")

// A PanelFlick brings its own scrollbar (tests/scrolling.test.js).
const scrollBars = (panelSrc.match(/ScrollBar\.vertical:|PanelFlick \{/g) || []).length
check("every scrolling view is accounted for",
  scrollBars === scrollViews.length + 1,
  `${scrollBars} scrollbars for ${scrollViews.length} views plus the list`)

check("the pinned settings row is inset to match its rows",
  /anchors\.rightMargin: root\.scrollGutter/.test(panelSrc),
  "Back would otherwise overhang every control beneath it")

// Heading rows carry no description and no zeroLabel, and QML evaluates the
// bindings of invisible items, so these ran for every heading in the list.
check("bindings that also run for heading rows tolerate the missing fields",
  /Russian\.translate\(Omarchy\.I18n\.language, modelData\.description \|\| ""\)/.test(panelSrc)
    && /Russian\.translate\(Omarchy\.I18n\.language, modelData\.zeroLabel \|\| ""\)/.test(panelSrc),
  "undefined reaching a QString property is a warning on every frame")

// A row is one short line; what else there is to know (`details`) is behind
// its info icon.
const wordy = require("./harness").loadModule().SETTINGS_SCHEMA
  .filter(e => e.description.length > 70 || e.label.length > 40).map(e => e.key)
check("every setting is described in one short line, with the rest behind its info icon",
  wordy.length === 0 && /details: Russian\.translate\(Omarchy\.I18n\.language, modelData\.details \|\| ""\)/.test(panelSrc), `too long: [${wordy}]`)

// --- the auto-type keybinding row -----------------------------------------------

const keybindRow = sourceText(readPluginSource("AutoTypeKeybind.qml"))
check("the keybinding row loads under the auto-type setting, and only while it is on",
  /Loader \{[\s\S]{0,120}active: settingDelegate\.modelData\.key === "autoTypeEnabled"\s*&& root\.autoTypeEnabled[\s\S]{0,80}sourceComponent: AutoTypeKeybind \{ panel: root; vault: root\.vault \}/.test(screen)
    && (panelSrc.match(/AutoTypeKeybind \{/g) || []).length === 1,
  "expected one AutoTypeKeybind, loaded off the autoTypeEnabled row")
check("it sits above that row's separator, inside the same delegate",
  screen.indexOf("sourceComponent: AutoTypeKeybind") < screen.indexOf("sourceComponent: SshAgentSettings")
    && /sourceComponent: AutoTypeKeybind[^\n]*\n\s*\}\s*\n\s*PanelSeparator \{ width: parent\.width \}/.test(screen),
  "expected the row directly under its setting")
check("the chord field, Register Keybinding and Copy Line show only while no key is bound",
  /readonly property bool choosing: section\.keybind\.checked && !section\.keybind\.bound/.test(keybindRow)
    && /LineField \{[\s\S]{0,120}visible: section\.choosing/.test(keybindRow)
    && /visible: section\.choosing && section\.keybind\.canRegister\s*\n\s*text: "Register Keybinding"/.test(keybindRow)
    && /visible: section\.choosing\s*\n\s*text: "Copy Line"/.test(keybindRow),
  "expected the choosing gate on the field and both buttons")
check("Remove Keybinding shows only for the plugin's own pair",
  /visible: section\.keybind\.bound && section\.keybind\.removable === true\s*\n\s*text: "Remove Keybinding"/.test(keybindRow),
  "expected the removable gate")
{
  const before = keybindRow.slice(0, keybindRow.indexOf('text: "Register Keybinding"'))
  check("its buttons wrap rather than run off the panel",
    before.lastIndexOf("Flow {") > before.lastIndexOf("Row {")
      && keybindRow.indexOf('text: "Remove Keybinding"') > keybindRow.indexOf("Flow {"),
    "expected the three buttons in one Flow")
}
check("Return in the chord field registers, and Escape leaves it",
  /submitsForm: false\s*\n\s*onAccepted: section\.panel\.registerAutoTypeKeybind\(\)/.test(keybindRow)
    && /Keys\.onEscapePressed:[\s\S]{0,80}section\.panel\.restoreScreenFocus\(\)/.test(keybindRow),
  "expected Return to register and Escape to hand focus back")
check("opening settings with auto-type on reads the binding again",
  /function openSettings\(\)[\s\S]*?if \(autoTypeEnabled\) inspectAutoTypeKeybind\(\)[\s\S]*?currentScreen = "settings"/.test(panelSrc),
  "expected openSettings to inspect")

// --- the danger zone ----------------------------------------------------------

check("destructive actions are separated from maintenance ones",
  /text: "MAINTENANCE"/.test(panelSrc) && /text: "DANGER ZONE"/.test(panelSrc),
  "expected both headings")

check("the danger heading is drawn in the urgent color",
  /text: "DANGER ZONE"[\s\S]{0,120}foreground: Commons\.Color\.urgent/.test(panelSrc),
  "a destructive section should not look like every other heading")

check("the danger zone is set off by a separator",
  /PanelSeparator \{ width: parent\.width \}\s*\n\s*\n?\s*PanelSectionHeader \{[\s\S]{0,120}DANGER ZONE/.test(panelSrc),
  "expected a rule above the destructive section")

check("Remove Plugin Data sits under the danger heading, not beside Dependencies",
  panelSrc.indexOf('text: "DANGER ZONE"') < panelSrc.indexOf('text: "Remove Plugin Data"')
    && panelSrc.indexOf('text: "Dependencies"') < panelSrc.indexOf('text: "DANGER ZONE"'),
  "ordering puts the destructive button in the wrong section")

check("the settings cursor bar does not shift the row's text",
  !/(Margin|Padding)\s*:\s*[\w.]*cursored\s*\?/.test(screen),
  "a margin or padding depends on the cursor, so selection moves the text")

done()
