// SecretInjectionSnippets.qml against the real kit: nothing with the feature
// off, one button until opened, then the snippets.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_secret_snippets.qml
//
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "SecretSnippets"
  when: windowShown
  width: 480; height: 900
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
    property bool secretInjectionEnabled: false
    property var detailItem: ({ id: "g", typeCode: 1, name: "GitHub", hasPassword: true, fields: [] })
    property var items: [detailItem]
    property string secretSnippetsItemId: ""
    property string secretSnippetsField: ""
    property string shellPluginFlash: ""
    property var shellPlugins: ({ bindings: [] })
    function toggleSecretSnippets(id) { secretSnippetsItemId = secretSnippetsItemId === id ? "" : id }
    function bindShellPlugin(a, b, c, d, e) {}
    function unbindShellPlugin(command) {}
    function copySetupSnippet(text, label) {}
  }

  Column {
    width: 440
    SecretInjectionSnippets { id: section; panel: fakePanel; vault: fakeVault }
  }

  function test_collapsed_until_opened() {
    verify(!section.visible)
    fakeVault.secretInjectionEnabled = true
    tryVerify(function() { return section.visible && section.height > 0 })
    var closed = section.height
    compare(section.snippets.length, 0)
    fakeVault.toggleSecretSnippets("g")
    tryVerify(function() { return section.height > closed * 3 })
    compare(section.snippets[0].text, "GITHUB_TOKEN='bw://GitHub/password'")
    compare(section.suggested, "gh")
    // Another item opens collapsed.
    fakeVault.detailItem = { id: "h", typeCode: 1, name: "Other", hasPassword: true, fields: [] }
    verify(!section.expanded)
  }
}
