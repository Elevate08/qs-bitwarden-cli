#!/usr/bin/env node
// The settings screen's structure (what is pinned, what scrolls, how sections
// are drawn), and that every scrolling view keeps clear of its scrollbar.
//
//   node tests/settings-screen.test.js

const { createSuite, readPluginSource } = require("./harness")

const panelSrc = readPluginSource("Panel.qml")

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
  /color:\s*root\.colorizeIcon \? Color\.accent : \(bar \? bar\.barForeground : Color\.foreground\)/.test(shield),
  "expected the primary shield to select Color.accent or its existing foreground")

check("colorized icon leaves status badges independent",
  shield.includes("color: bar ? bar.urgent : Color.urgent")
    && shield.includes("color: bar ? bar.barForeground : Color.foreground"),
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
// with colour).
check("shield renders the way the rest of the bar does",
  shield.includes("renderType: Text.NativeRendering")
    && !shield.includes("renderType: Text.QtRendering"),
  "expected the shield to use Text.NativeRendering, as Omarchy's own glyphs do")

// --- what must not scroll away -----------------------------------------------

check("the way out is pinned, not scrolled",
  screenAt < flickAt && screen.indexOf('text: "Back (Esc)"') < screen.indexOf("id: settingsFlick"),
  "the Back button must sit above the Flickable, not inside settingsCol")

check("the pinned section indicator is also above the scroll area",
  screen.indexOf("id: stickySection") >= 0
    && screen.indexOf("id: stickySection") < screen.indexOf("id: settingsFlick"),
  "stickySection must be outside the Flickable")

check("the scrolling column no longer draws its own Back button",
  panelSrc.slice(colAt).indexOf('text: "Back (Esc)"') < 0
    || panelSrc.slice(colAt).indexOf('text: "Back (Esc)"') > panelSrc.slice(colAt).indexOf("SCREEN 1"),
  "settingsCol still contains a Back button")

// The section name goes left, the way out goes right.
check("the section indicator anchors left and the exit anchors right",
  /id: stickySection[\s\S]{0,200}anchors\.left: parent\.left/.test(screen)
    && screen.indexOf("anchors.right: parent.right") < screen.indexOf('text: "Back (Esc)"')
    && screen.indexOf("anchors.right: parent.right") > screen.indexOf("id: stickySection"),
  "expected section on the left, Back on the right")

// --- the pinned indicator tracks the scroll ----------------------------------

check("the indicator is recomputed as the view scrolls",
  /onContentYChanged: root\.updateSettingsSticky\(\)/.test(panelSrc),
  "scrolling must update which section the bar names")

check("and when folding changes what is in the list",
  /onContentHeightChanged: Qt\.callLater\(root\.updateSettingsSticky\)/.test(panelSrc),
  "a fold changes contentHeight and must re-run the check after layout")

// The bar names a section even at rest; the named section's in-list heading
// is hidden instead.
check("the bar names a section from the top of the list, before any scrolling",
  /if \(row\.y > top \+ 1\) break/.test(panelSrc),
  "a heading at the top edge is the section the view is in")

check("the in-list heading yields to the bar rather than drawing alongside it",
  /readonly property bool yieldsToBar: isGroup[\s\S]{0,140}root\.settingsStickyEntry\.group === modelData\.group/.test(panelSrc),
  "the pinned section's own heading must not be drawn twice")

// Going transparent hid the ink and kept the space, which left a
// heading-sized hole directly under the bar. It gives up the row instead.
check("it yields its space, not just its ink",
  /visible: isGroup && !yieldsToBar/.test(panelSrc)
    && !/opacity: \(root\.settingsStickyEntry/.test(panelSrc),
  "a transparent row leaves a gap where the heading was")

check("the gap above it goes too",
  /visible: isGroup && index > 0 && !yieldsToBar/.test(panelSrc),
  "the spacer above a hidden heading would leave a smaller hole in its place")

check("and only while part of that section is still on screen",
  /if \(top < settingsSectionEnd\(i\)\)/.test(panelSrc),
  "past the end of a section the bar must let go of it")

check("a section's extent is the next heading, or the last row for the final one",
  /function settingsSectionEnd\(index\)/.test(panelSrc)
    && /if \(next\) return next\.y/.test(panelSrc)
    && /if \(last\) return last\.y \+ last\.height/.test(panelSrc),
  "expected both the between-headings and the final-section cases")

// A heading is in the list so the indicator has geometry to read, but it is
// not something the cursor can act on -- stopping there and doing nothing on
// Enter is worse than stepping over it.
check("the keyboard cursor steps over headings",
  /while \(i >= 0 && i < n && settingsEntries\[i\] && settingsEntries\[i\]\.kind === "group"\) i \+= step/.test(panelSrc),
  "expected the cursor to skip group rows")

check("the screen opens on a setting, not on a heading",
  /settingsIndex = firstSettingIndex\(\)/.test(panelSrc),
  "the first row in the list is a heading")

// --- geometry access is funnelled ---------------------------------------------

check("both helpers survive being called before the view exists",
  /return settingsFlick \? settingsFlick\.contentY : 0/.test(panelSrc)
    && /return settingsRepeater \? settingsRepeater\.itemAt\(i\) : null/.test(panelSrc),
  "openSettings runs before the screen is built")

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
  /\(modelData\.description \|\| ""\)/.test(panelSrc)
    && /\(modelData\.zeroLabel \|\| ""\)/.test(panelSrc),
  "undefined reaching a QString property is a warning on every frame")

// --- the auto-type keybinding row -----------------------------------------------

const keybindRow = readPluginSource("AutoTypeKeybind.qml")
check("the keybinding row loads under the auto-type setting, and only while it is on",
  /Loader \{[\s\S]{0,120}active: !settingDelegate\.isGroup && settingDelegate\.modelData\.key === "autoTypeEnabled"\s*&& root\.autoTypeEnabled[\s\S]{0,80}sourceComponent: AutoTypeKeybind \{ panel: root; vault: root\.vault \}/.test(screen)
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

check("the danger heading is drawn in the urgent colour",
  /text: "DANGER ZONE"[\s\S]{0,120}foreground: Color\.urgent/.test(panelSrc),
  "a destructive section should not look like every other heading")

check("the danger zone is set off by a separator",
  /PanelSeparator \{ width: parent\.width \}\s*\n\s*\n?\s*PanelSectionHeader \{[\s\S]{0,120}DANGER ZONE/.test(panelSrc),
  "expected a rule above the destructive section")

check("Remove Plugin Data sits under the danger heading, not beside Dependencies",
  panelSrc.indexOf('text: "DANGER ZONE"') < panelSrc.indexOf('text: "Remove Plugin Data"')
    && panelSrc.indexOf('text: "Dependencies"') < panelSrc.indexOf('text: "DANGER ZONE"'),
  "ordering puts the destructive button in the wrong section")

done()
