import QtQuick
import qs.Commons
import qs.Ui

// The passkeys settings page below its switch: whether the key is up, and how
// to put the broker it needs back if that was declined. Stateless; reads the vault.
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
    visible: vault.passkeyBrokerBusy
    text: "Waiting for the password dialog."
  }

  SshCaption {
    panel: section.panel
    visible: vault.passkeyBrokerNote !== ""
    text: vault.passkeyBrokerNote
    color: panel.urgent
  }

  Button {
    visible: vault.passkeysEnabled && !vault.passkeyStatus.enabled
    enabled: !vault.passkeyBrokerBusy
    text: "Install Broker"
    iconText: "󰑐"
    fontFamily: panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: vault.setPasskeyBroker(true)
  }
}
