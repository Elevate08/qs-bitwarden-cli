import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model
import qs.Commons as Omarchy
import "Russian.js" as Russian

// What is still running while the vault is unlocked: an armed auto-type, a
// secret waiting to be cleared from the clipboard, live SSH and secret
// injection approvals. Takes no space with none. Stateless: the vault holds the state and the countdown.
Column {
  id: strip

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  visible: vault.status === "unlocked" && vault.liveIndicatorsActive
    && vault.activeScreen !== "sshApproval"
  width: parent.width
  spacing: Style.space(4)

  component Pill: BorderSurface {
    id: pill
    property string label: ""
    property string actionText: ""
    signal triggered()

    width: parent.width
    implicitHeight: Style.space(30)
    radius: Style.cornerRadius
    color: Util.alpha(Commons.Color.accent, 0.15)
    borderSpec: Border.controlSpec("normal", Commons.Color.accent, Commons.Color.accent)

    Text {
      textFormat: Text.PlainText
      anchors.left: parent.left
      anchors.leftMargin: Style.space(10)
      anchors.right: action.left
      anchors.rightMargin: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      text: pill.label
      color: strip.panel.fg
      font.family: strip.panel.fontFamily
      font.pixelSize: Style.font.caption
      elide: Text.ElideMiddle
    }

    Button {
      id: action
      anchors.right: parent.right
      anchors.rightMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      text: pill.actionText
      fontFamily: strip.panel.fontFamily
      fontSize: Style.font.caption
      onClicked: pill.triggered()
    }
  }

  Pill {
    visible: strip.vault.autoTypeItemId !== ""
    // The name is clipped so the countdown is never what gets elided.
    label: Russian.translate(Omarchy.I18n.language, "Auto-type armed: ") + Model.plainLabel(Model.clipLabel(strip.vault.autoTypeArmedName || "login", 28))
      + " · " + strip.vault.autoTypeRemainingSec + "s"
    actionText: "Disarm"
    onTriggered: strip.vault.disarmAutoType()
  }

  Pill {
    visible: strip.vault.sensitiveClipboardDeadlineMs > 0
    label: Model.plainLabel(Model.clipLabel(strip.vault.sensitiveClipboardLabel, 28)) + " on clipboard · "
      + strip.vault.sensitiveClipboardRemainingSec + "s"
    actionText: "Clear now"
    onTriggered: strip.vault.clearSensitiveClipboardNow()
  }

  Pill {
    visible: strip.vault.liveGrantsActive
    label: Model.sshGrantsSummary(strip.vault.sshGrants)
    actionText: "Revoke all"
    onTriggered: strip.vault.revokeAllSshGrants()
  }

  Pill {
    visible: strip.vault.secretGrants.length > 0
    label: Model.secretGrantsSummary(strip.vault.secretGrants)
    actionText: "Revoke all"
    onTriggered: strip.vault.revokeSecretGrants()
  }
}
