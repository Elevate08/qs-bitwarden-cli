import QtQuick
import qs.Commons
import qs.Ui
import "BitwardenModel.js" as Model

// The passkeys settings page below its switch: whether the key is up, and how
// to install the broker it needs. Stateless; reads the vault.
Column {
  id: section

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  width: parent.width
  spacing: Style.space(6)

  Item { width: parent.width; height: Style.space(10) }

  SshSectionHeader {
    panel: section.panel
    text: "SECURITY KEY"
  }

  SshCaption {
    panel: section.panel
    text: !vault.passkeysEnabled ? "Off."
      : vault.passkeyStatus.enabled ? "Ready. In the browser's passkey dialog, pick the security key."
      : (vault.passkeyStatus.error || "Starting.")
    color: vault.passkeysEnabled && vault.passkeyStatus.error !== "" ? panel.urgent : panel.dim
  }

  SshCaption {
    panel: section.panel
    visible: vault.passkeysEnabled && !vault.passkeyStatus.enabled
    text: "Install the broker from a terminal, then try again:"
  }

  Text {
    textFormat: Text.PlainText
    width: parent.width
    visible: vault.passkeysEnabled && !vault.passkeyStatus.enabled
    text: "  " + Model.passkeyInstallCommand(vault.sshAgentPluginDir)
    color: panel.fg
    font.family: panel.fontFamily
    font.pixelSize: Style.font.caption
    wrapMode: Text.WrapAnywhere
  }

  Button {
    visible: vault.passkeysEnabled && !vault.passkeyStatus.enabled
    text: "Try Again"
    iconText: "󰑐"
    fontFamily: panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: vault.retryPasskeys()
  }
}
