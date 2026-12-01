#!/usr/bin/env node
// Wheel scrolling: one faster rate, set in one place for every view (Qt's
// default crawls in a small panel).
//
//   node tests/scrolling.test.js

const { createSuite, read, readPluginSource } = require("./harness")


const panelSrc = readPluginSource("Panel.qml")
const wheelSrc = read("BitwardenWheelScroll.qml")
// The panel's scrolling view: its own wheel handler and scrollbar, so a view
// built from it has both.
const flickSrc = read("PanelFlick.qml")
const flickViews = (panelSrc.match(/PanelFlick \{/g) || []).length

const { check, done } = createSuite("scrolling")

// --- the component ------------------------------------------------------------

check("it is one component rather than a handler pasted into every view",
  /required property Flickable view/.test(wheelSrc) && /property real step/.test(wheelSrc),
  "expected a reusable component taking the view it drives")

check("it accepts the event so the slower built-in handling does not also run",
  /event\.accepted = true/.test(wheelSrc),
  "an unaccepted wheel event would be handled twice, at two different rates")

check("it cannot scroll past either end",
  /Math\.max\(0, Math\.min\(limit, next\)\)/.test(wheelSrc),
  "expected the new position to be clamped to the content")

check("the limit accounts for the visible height, not just the content",
  /contentHeight - root\.view\.height/.test(wheelSrc),
  "scrolling would run past the bottom by one screen")

check("a wheel event carrying no vertical movement changes nothing",
  /if \(notches === 0\) return/.test(wheelSrc),
  "a horizontal wheel or a stray event must not move the view")

// --- every view uses it --------------------------------------------------------

// Each scrolling view in the panel. The list is spelled out so a view added
// later without tuned scrolling shows up as a failure rather than as an
// inconsistency somebody notices months later.
const scrollViews = [
  "sendFlick", "fpFlick", "genFlick", "pinFlick", "setupFlick", "settingsFlick",
  "itemsListView", "filterOptionsList", "detailFlickable", "editFlickable",
  "folderPickList", "orgPickList", "collectionList", "paletteList",
]

for (const view of scrollViews) {
  check(`${view} scrolls at the panel's rate`,
    new RegExp(`BitwardenWheelScroll \\{ view: ${view} \\}|PanelFlick \\{\\s*id: ${view}\\n`).test(panelSrc),
    `${view} still scrolls at the platform default`)
}

check("the panel's scrolling view carries the wheel handler and a scrollbar",
  /BitwardenWheelScroll \{ view: flick \}/.test(flickSrc) && /ScrollBar\.vertical: ScrollBar \{ policy: ScrollBar\.AsNeeded \}/.test(flickSrc),
  flickSrc)

check("every scrolling view is accounted for",
  (panelSrc.match(/BitwardenWheelScroll \{/g) || []).length + flickViews === scrollViews.length,
  `${(panelSrc.match(/BitwardenWheelScroll \{/g) || []).length + flickViews} handlers for ${scrollViews.length} views`)

check("and every one of them has a scrollbar, so the list is the same list",
  (panelSrc.match(/ScrollBar\.vertical:/g) || []).length + flickViews === scrollViews.length,
  "a view with a scrollbar but no wheel tuning would scroll at a different rate")

done()
