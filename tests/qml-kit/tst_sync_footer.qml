// SyncStatusFooter.qml at the compact panel's width: one 22px line whose count
// and sync status are never cut, with the hint giving way.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_sync_footer.qml
//
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "SyncStatusFooter"
  when: windowShown
  width: 450; height: 200
  visible: true

  QtObject {
    id: fakePanel
    property string fontFamily: "monospace"
    property color fg: "white"
    property color dim: "gray"
    property color urgent: "red"
    property bool userSyncing: false
  }

  QtObject {
    id: fakeVault

    // Translations: English, the catalog keys.

    function t(key) { return key }

    function tn(key, count) { return key }
    property string status: "unlocked"
    property string activeScreen: "main"
    property var items: new Array(100000)
    property bool isLoading: false
    property string syncStatusText: "Synced 59m ago"
    property string errorMessage: ""
    readonly property string autoSyncError: "failed"
    property int syncs: 0
    function syncVault() { syncs++ }
  }

  // The compact column: 450 less the card's padding.
  Item {
    id: host
    width: 420; height: 22
    SyncStatusFooter { id: footer; panel: fakePanel; vault: fakeVault }
  }

  function lines() {
    return footer.children[0].children
  }

  function test_one_line_left_side_whole() {
    host.width = 420
    compare(footer.height, 22)
    var l = lines()
    tryVerify(function() { return l[1].width > 0 })
    verify(l[0].width >= l[0].implicitWidth)
    verify(l[1].width >= l[1].implicitWidth)
    host.width = l[0].implicitWidth + l[1].implicitWidth + 30
    tryVerify(function() { return l[2].truncated || l[2].width === 0 })
    verify(l[1].width >= l[1].implicitWidth)
    verify(l[1].x + l[1].width <= footer.width)
  }

  function test_click_syncs_unless_syncing() {
    host.width = 420
    var status = lines()[1]
    tryVerify(function() { return status.width > 0 })
    mouseClick(status)
    compare(fakeVault.syncs, 1)
    fakePanel.userSyncing = true
    mouseClick(status)
    compare(fakeVault.syncs, 1)
    fakePanel.userSyncing = false
  }
}
