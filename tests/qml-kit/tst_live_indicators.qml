// LiveStatusStrip.qml and SshConfigSnippets.qml build against the real kit,
// take no space with nothing live, and draw once something is.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_live_indicators.qml
//
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "LiveIndicators"
  when: windowShown
  width: 480; height: 600
  visible: true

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
    property string activeScreen: "detail"
    property bool liveIndicatorsActive: false
    property string autoTypeItemId: ""
    property string autoTypeArmedName: ""
    property int autoTypeRemainingSec: 0
    property string sensitiveClipboardLabel: ""
    property double sensitiveClipboardDeadlineMs: 0
    property int sensitiveClipboardRemainingSec: 0
    property bool liveGrantsActive: false
    property var sshGrants: []
    property var secretGrants: []
    property bool sshAgentEnabled: true
    property string sshExportError: ""
    property var sshProjectedKeys: ({})
    property var detailItem: ({ id: "k", typeCode: 5 })
    property string path: ""
    function sshGrantsForItem(item) { return sshGrants }
    function sshProjectedKeyPath(id) { return path }
    function disarmAutoType() {}
    function clearSensitiveClipboardNow() {}
    function revokeAllSshGrants() {}
    function revokeSshGrant(id) {}
    function revokeSecretGrants() {}
    function copySetupSnippet(text, label) {}
  }

  Column {
    width: 440
    LiveStatusStrip { id: strip; panel: fakePanel; vault: fakeVault }
    SshConfigSnippets { id: snippets; panel: fakePanel; vault: fakeVault }
  }

  function test_strip_shows_only_while_live() {
    verify(!strip.visible)
    fakeVault.autoTypeItemId = "i"
    fakeVault.liveIndicatorsActive = true
    verify(strip.visible)
    tryVerify(function() { return strip.height > 0 })
  }

  function test_snippets_follow_the_projected_path() {
    var before = snippets.height
    fakeVault.path = "/home/u/.local/share/qs-bitwarden-cli/ssh/work.pub"
    fakeVault.sshGrants = [{ grantId: "g", processName: "ssh", operationLabel: "", hostKey: "", remainingLabel: "4m left" }]
    tryVerify(function() { return snippets.height > before })
  }
}
