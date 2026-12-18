import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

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

  // Model.sshGrantsSummary and Model.secretGrantsSummary in the panel's
  // language: the count, then the shortest to the longest time left.
  function grantsSummary(grants, key) {
    var list = grants || []
    if (list.length === 0) return ""
    var left = list.map(function(g) { return g.remainingSec })
    var low = Math.min.apply(null, left)
    var high = Math.max.apply(null, left)
    var span = low === high ? Model.formatDuration(low, strip.vault.tr)
      : strip.vault.t("%1 to %2").arg(Model.formatDuration(low, strip.vault.tr)).arg(Model.formatDuration(high, strip.vault.tr))
    return strip.vault.tn(key, list.length).arg(Commons.I18n.formatNumber(list.length)).arg(span)
  }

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
    label: Model.plainLabel(strip.vault.t("Auto-type armed: %2 · %1s").arg(Commons.I18n.formatNumber(strip.vault.autoTypeRemainingSec)).arg(Model.clipLabel(strip.vault.autoTypeArmedName || strip.vault.t("login"), 28)))
    actionText: strip.vault.t("Disarm")
    onTriggered: strip.vault.disarmAutoType()
  }

  Pill {
    visible: strip.vault.sensitiveClipboardDeadlineMs > 0
    label: Model.plainLabel(strip.vault.t("%2 on clipboard · %1s").arg(Commons.I18n.formatNumber(strip.vault.sensitiveClipboardRemainingSec)).arg(Model.clipLabel(strip.vault.sensitiveClipboardLabel, 28)))
    actionText: strip.vault.t("Clear now")
    onTriggered: strip.vault.clearSensitiveClipboardNow()
  }

  Pill {
    visible: strip.vault.liveGrantsActive
    label: strip.grantsSummary(strip.vault.sshGrants, "%1 SSH approvals · %2 left")
    actionText: strip.vault.t("Revoke all")
    onTriggered: strip.vault.revokeAllSshGrants()
  }

  Pill {
    visible: strip.vault.secretGrants.length > 0
    label: strip.grantsSummary(strip.vault.secretGrants, "%1 secret injection approvals · %2 left")
    actionText: strip.vault.t("Revoke all")
    onTriggered: strip.vault.revokeSecretGrants()
  }
}
