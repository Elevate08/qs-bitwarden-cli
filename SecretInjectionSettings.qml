import QtQuick
import qs.Commons
import qs.Ui
import "BitwardenModel.js" as Model

// The end of the Secret Injection settings section: whether the socket is
// open, the command to run, what the feature does and does not protect, and
// the live grants. Stateless; reads the vault and calls back into it.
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
    text: "SECRET INJECTION STATUS"
  }

  Row {
    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: section.vault.secretSocketStatus.tone === "ok" ? "󰄬"
        : (section.vault.secretSocketStatus.tone === "error" ? "󰀪" : "󰅘")
      color: section.vault.secretSocketStatus.tone === "error" ? section.panel.urgent
        : (section.vault.secretSocketStatus.tone === "ok" ? Color.accent : section.panel.dim)
      font.family: section.panel.fontFamily
      font.pixelSize: Style.font.body
    }

    SshCaption {
      panel: section.panel
      width: parent.width - Style.space(30)
      text: section.vault.secretSocketStatus.text
      color: section.vault.secretSocketStatus.tone === "error" ? section.panel.urgent : section.panel.dim
      wrapMode: Text.WrapAnywhere
    }
  }

  // Where the command is, so it can be put on PATH or aliased.
  SshCaption {
    panel: section.panel
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunPath !== ""
    text: "Command: " + section.vault.secretRunPath
      + (section.vault.secretRunHelper.source === "development" ? " (a local build, not the shipped one)" : "")
    wrapMode: Text.WrapAnywhere
  }

  SshCaption {
    panel: section.panel
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunPath !== ""
      && section.vault.secretRunLink.message !== ""
    text: section.vault.secretRunLink.message
    color: section.vault.secretRunLink.state === "conflict" ? section.panel.urgent : section.panel.dim
    wrapMode: Text.WrapAnywhere
  }

  // Also shown with the feature off: turning it off removes the link.
  SshCaption {
    panel: section.panel
    visible: section.vault.secretLinkFlash !== ""
    text: section.vault.secretLinkFlash
    color: section.panel.fg
  }

  Flow {
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunPath !== ""
    width: parent.width
    spacing: Style.space(8)

    Button {
      visible: section.vault.secretRunLink.installable
      text: section.vault.secretRunLink.state === "stale" ? "Update PATH Link" : "Install on PATH"
      iconText: "󰌘"
      tooltipText: "Link " + Model.secretRunLinkDisplayPath() + " to this command"
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      enabled: !section.vault.secretLinkBusy
      onClicked: section.vault.installSecretRunLink()
    }

    Button {
      visible: section.vault.secretRunLink.removable
      text: "Remove from PATH"
      iconText: "󰩹"
      tooltipText: "Delete the " + Model.secretRunLinkDisplayPath() + " link"
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      enabled: !section.vault.secretLinkBusy
      onClicked: section.vault.removeSecretRunLink()
    }

    Button {
      text: "Copy Path"
      iconText: "󰆏"
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: section.vault.copySetupSnippet(section.vault.secretRunPath, "Command path")
    }
  }

  SshCaption {
    panel: section.panel
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunHelper.state !== "ok"
      && section.vault.secretRunHelper.state !== "unknown"
    text: section.vault.secretRunHelper.message
    color: section.panel.urgent
  }

  SshCaption {
    panel: section.panel
    text: "This is a check, not a wall. Only programs running as you can reach the socket, and the card names "
      + "the program as the system reports it, which such a program can disguise; it shows items and fields, "
      + "never values. Once approved, a value is in the command's environment, which any program running as you "
      + "can read, or in its output or the file you asked for. Masking hides values in what the command prints, "
      + "not from the command. An item that asks for your master password again in Bitwarden is approved here "
      + "once at a time, without it. See docs/secret-injection.md."
  }

  Item {
    visible: section.vault.secretGrants.length > 0
    width: parent.width
    height: visible ? Style.space(10) : 0
  }

  SshSectionHeader {
    panel: section.panel
    visible: section.vault.secretGrants.length > 0
    text: "ACTIVE SECRET APPROVALS"
  }

  // A live grant answers without a card, so each is listed and revocable.
  Repeater {
    model: section.vault.secretGrants

    delegate: Row {
      required property var modelData
      width: section.width
      spacing: Style.space(8)

      SshCaption {
        panel: section.panel
        width: parent.width - Style.space(110)
        text: modelData.processName
          + (modelData.commandName ? "  ·  " + modelData.commandName : "")
          + "  ·  " + modelData.itemsLabel
          + "  ·  " + modelData.remainingLabel
        wrapMode: Text.WrapAnywhere
      }

      Button {
        anchors.verticalCenter: parent.verticalCenter
        text: "Revoke"
        iconText: "󰩹"
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.revokeSecretGrant(modelData.grantId)
      }
    }
  }

  Button {
    visible: section.vault.secretGrants.length > 1
    text: "Revoke All Secret Approvals"
    iconText: "󰩹"
    tooltipText: "Drop every live approval; the next request asks again"
    fontFamily: section.panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: section.vault.revokeSecretGrants()
  }
}
