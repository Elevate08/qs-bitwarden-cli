// The Quick Access block of Settings (QuickAccessKeybind.qml), built with the
// real kit: it loads, launches only on an unlocked vault, and registers only
// while neither keybinding is being written.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_quick_access_keybind.qml
//
import QtQuick
import QtTest
import "../.."
import "../../BitwardenModel.js" as Model

TestCase {
  id: tc
  name: "QuickAccessKeybind"
  when: windowShown
  width: 460; height: 500
  visible: true

  property var calls: []

  QtObject {
    id: fakePanel
    property string fontFamily: "monospace"
    property color fg: "white"
    property color dim: "gray"
    property color urgent: "red"
  }

  QtObject {
    id: fakeVault

    // Translations: English, the catalog keys.

    function t(key) { return key }

    function tn(key, count) { return key }
    property string status: "unlocked"
    property var quickAccessKeybind: Model.quickAccessKeybindState(Model.parseAutoTypeKeybindInspection(
      "home=1\nbinds=[]\nrequires=1\nfile=present\n---\n"))
    property string quickAccessChordText: "CTRL + SHIFT + SPACE"
    readonly property var quickAccessChordCheck: Model.quickAccessChordCheck(quickAccessChordText, quickAccessKeybind)
    property bool keybindBusy: false
    property var quickAccessKeybindResult: null
    function toggleQuickAccess() { tc.calls.push("launch") }
    function registerQuickAccessKeybind() { tc.calls.push("register") }
    function removeQuickAccessKeybind() {}
    function copyQuickAccessBindLine() {}
    function restoreScreenFocus() {}
  }

  QuickAccessKeybind {
    id: block
    width: 420
    panel: fakePanel
    vault: fakeVault
  }

  function findText(item, text) {
    if (!item || !item.visible) return null
    if (String(item.text || "") === text) return item
    for (var i = 0; i < item.children.length; i++) {
      var found = findText(item.children[i], text)
      if (found) return found
    }
    return null
  }

  function test_launch_and_register() {
    waitForRendering(block)
    mouseClick(findText(block, "Launch Quick Access"))
    mouseClick(findText(block, "Register Keybinding"))
    compare(tc.calls.join(), "launch,register")
    fakeVault.keybindBusy = true
    mouseClick(findText(block, "Register Keybinding"))
    compare(tc.calls.join(), "launch,register", "registered while the file was being written")
    fakeVault.status = "locked"
    compare(findText(block, "Launch Quick Access"), null)
  }
}
