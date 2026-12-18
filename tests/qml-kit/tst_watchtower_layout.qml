// WatchtowerScreen.qml, built with the real kit, stays inside the panel's
// width and height whatever sits above it, and its findings scroll.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_watchtower_layout.qml
//
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "WatchtowerLayout"
  when: windowShown
  width: 450; height: 900
  visible: true

  QtObject {
    id: fakePanel
    property string fontFamily: "monospace"
    property color fg: "white"
    property color dim: "gray"
    property real scrollGutter: 10
    // The panel's 640 less the card's padding and border.
    property real screenHeightBudget: 610
  }

  QtObject {
    id: fakeVault

    // Translations: English, the catalog keys.

    function t(key) { return key }

    function tn(key, count) { return key }
    property string activeScreen: "watchtower"
    property string currentScreen: "watchtower"
    property var watchtowerReport: ({ scanned: 243 })
    property var watchtowerRows: []
    property var watchtowerCounts: ({ all: 243, breached: 243, reused: 243, weak: 243, expiring: 243, insecure: 243, no2fa: 243 })
    property string watchtowerFilter: "all"
    property bool watchtowerBusy: false
    property string watchtowerError: ""
    property bool breachRan: true
    property bool breachBusy: false
    property int breachChecked: 243
    property int breachTotal: 243
    property int breachFailed: 2
    property string breachError: "Have I Been Pwned could not be reached for 2 lookups; run the check again later."
    property bool rotationSaving: false
    property bool showWebsiteIcons: false
    property string accountServer: ""
    function runAudit() {}
    function setWatchtowerFilter(id) {}
    function startBreachCheck() {}
    function cancelBreachCheck() {}
    function openDetail(item) {}
    function startRotation(item) {}
  }

  // The panel's main column: the header, then any banners, then the screen.
  Column {
    id: host
    width: 450
    spacing: 12
    Item { width: parent.width; height: 50 }
    Item { id: banner; width: parent.width; height: 90; visible: false }
    WatchtowerScreen { id: screen; panel: fakePanel; vault: fakeVault }
  }

  function initTestCase() {
    var rows = []
    for (var i = 0; i < 30; i++) {
      rows.push({
        name: "A very long item name that cannot possibly fit on one line of the panel " + i,
        item: { id: "i" + i, typeCode: 1, name: "x" },
        badges: ["Breached (17,043 times)", "Reused by 12 items", "Weak", "No two-step login", "Insecure website"],
        rank: 0,
        rotatable: true
      })
    }
    fakeVault.watchtowerRows = rows
  }

  function find(item, test) {
    if (test(item)) return item
    for (var i = 0; i < item.children.length; i++) {
      var found = find(item.children[i], test)
      if (found) return found
    }
    return null
  }

  function overflowing(item, out) {
    if (!item.visible) return out
    if (item.width > 0 && item.mapToItem(host, item.width, 0).x > host.width + 0.5)
      out.push(String(item) + " " + (item.text || ""))
    for (var i = 0; i < item.children.length; i++) overflowing(item.children[i], out)
    return out
  }

  function test_fits_the_panel_data() {
    return [{ tag: "no banner", banner: false }, { tag: "banner", banner: true }]
  }

  function test_fits_the_panel(data) {
    failOnWarning(/Binding loop/)
    banner.visible = data.banner
    var flick = find(screen, function(i) { return i.contentY !== undefined && i.contentHeight !== undefined })
    verify(flick)
    // Positioners lay out on the next frame: wait for the screen to move,
    // then for the list to follow it.
    tryCompare(screen, "y", data.banner ? 164 : 62)
    tryVerify(function() { return flick.height >= 80 && screen.y + screen.height <= fakePanel.screenHeightBudget })
    verify(screen.implicitHeight <= 550, "height " + screen.implicitHeight)
    verify(flick.clip)
    verify(flick.contentHeight > flick.height)
    compare(overflowing(screen, []).join("\n"), "")
  }
}
