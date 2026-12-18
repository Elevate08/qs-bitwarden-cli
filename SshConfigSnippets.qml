import QtQuick
import qs.Commons
import qs.Ui
import "BitwardenModel.js" as Model

// An SSH key detail's live approvals and developer setup, under its public
// key. Stateless; reads the vault and calls back into it.
Column {
  id: section

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  readonly property var item: vault.detailItem && vault.detailItem.typeCode === 5 ? vault.detailItem : null
  readonly property var grants: vault.sshGrantsForItem(item)
  readonly property string pubPath: item ? vault.sshProjectedKeyPath(item.id) : ""
  readonly property var snippets: [
    { title: section.vault.t("GIT COMMIT SIGNING"), label: section.vault.t("Git signing setup"), text: Model.gitSigningSnippet(pubPath) },
    { title: "~/.SSH/CONFIG", label: section.vault.t("SSH config block"), text: Model.sshConfigSnippet(pubPath, "") }
  ]

  width: parent.width
  spacing: Style.space(6)

  SshSectionHeader {
    panel: section.panel
    visible: section.grants.length > 0
    text: section.vault.t("ACTIVE APPROVALS")
  }

  Repeater {
    model: section.grants

    delegate: Row {
      id: grantRow
      required property var modelData
      width: section.width
      spacing: Style.space(8)

      SshCaption {
        panel: section.panel
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - revoke.width - parent.spacing
        text: grantRow.modelData.processName
          + (grantRow.modelData.operationLabel ? "  ·  " + grantRow.modelData.operationLabel : "")
          + (grantRow.modelData.hostKey ? "  ·  " + grantRow.modelData.hostKey : "")
          + "  ·  " + grantRow.modelData.remainingLabel
      }

      Button {
        id: revoke
        text: section.vault.t("Revoke")
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.revokeSshGrant(grantRow.modelData.grantId)
      }
    }
  }

  // The files exist only for keys the SSH agent has loaded.
  SshCaption {
    panel: section.panel
    visible: section.vault.sshAgentEnabled && section.pubPath === ""
    text: section.vault.sshExportError !== "" ? section.vault.t(section.vault.sshExportError)
      : section.item && section.vault.sshProjectedKeys[section.item.id]
      ? section.vault.t("No setup snippet: this key's file path cannot be written into one safely.")
      : section.vault.t("Setup snippets appear once the SSH agent has loaded this key.")
  }

  Repeater {
    model: section.snippets

    delegate: Column {
      id: snippet
      required property var modelData
      visible: modelData.text !== ""
      width: section.width
      spacing: Style.space(4)

      SshSectionHeader {
        panel: section.panel
        text: snippet.modelData.title
      }

      SshCaption {
        panel: section.panel
        text: snippet.modelData.text
        color: section.panel.fg
        wrapMode: Text.WrapAnywhere
      }

      Button {
        text: section.vault.t("Copy")
        iconText: "󰆏"
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.copySetupSnippet(snippet.modelData.text, snippet.modelData.label)
      }
    }
  }
}
