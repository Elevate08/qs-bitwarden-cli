// SecretInjectionSettings.qml against the real kit, with every part of the CLI
// tool manager showing.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_secret_settings.qml
//
import QtQuick
import QtTest
import "../.."

TestCase {
  id: tc
  name: "SecretSettings"
  when: windowShown
  width: 480; height: 1200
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
    property bool secretInjectionEnabled: true
    property var secretSocketStatus: ({ tone: "ok", text: "Socket open" })
    property string secretRunPath: "/p/qs-bitwarden-run"
    property var secretRunHelper: ({ state: "ok", source: "bundled", message: "" })
    property var secretRunLink: ({ state: "installed", installable: false, removable: true, message: "Linked" })
    property string secretLinkFlash: ""
    property bool secretLinkBusy: false
    property var secretGrants: [{ grantId: "1", processName: "bash", commandName: "gh", itemsLabel: "GitHub",
      remainingLabel: "1m" }]
    property var items: [{ id: "g", typeCode: 1, name: "GitHub", hasPassword: true, username: "me", fields: [] }]
    property var shellPlugins: ({ checked: true, usable: true, message: "", bash: "available", zsh: "symlink",
      fish: true, bindings: [{ tool: "gh", command: "gh",
        env: [{ varName: "GH_TOKEN", itemId: "g", itemName: "GitHub", field: "password" }] }] })
    property bool shellPluginAdding: true
    property string shellPluginTool: "custom"
    property string shellPluginItemId: "g"
    property string shellPluginQuery: ""
    property string shellPluginField: ""
    property string shellPluginCommand: ""
    property string shellPluginVar: ""
    property string shellPluginFlash: ""
    function installSecretRunLink() {}
    function removeSecretRunLink() {}
    function copySetupSnippet(text, label) {}
    function copyShellSourceLine() {}
    function unbindShellPlugin(command) {}
    function openShellPluginPicker(open) { shellPluginAdding = open }
    function addShellPluginFromPicker() {}
    function connectShell(file, connect) {}
    function restoreScreenFocus() {}
    function revokeSecretGrant(id) {}
    function revokeSecretGrants() {}
  }

  Column {
    width: 440
    SecretInjectionSettings { id: section; panel: fakePanel; vault: fakeVault }
  }

  function test_builds_with_every_part_showing() {
    tryVerify(function() { return section.height > 300 })
    var open = section.height
    fakeVault.shellPluginAdding = false
    tryVerify(function() { return section.height < open })
  }
}
