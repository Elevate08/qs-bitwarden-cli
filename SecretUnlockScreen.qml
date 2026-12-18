import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The step before a qs-bitwarden-run card when the vault is locked: the
// helper holds the request (vault.secretUnlockRequest) and the same request
// becomes the card once the vault is unlocked and its list loaded. Uses the
// shared UnlockForm, as SshUnlockScreen.qml does, so it cannot drift from the
// panel lock screen. Stateless: draws the vault and calls back into it.
Column {
  id: screen

  required property var panel
  required property var vault
  property bool active: false

  readonly property alias unlockForm: unlockForm
  readonly property var request: vault.secretUnlockRequest

  visible: active && request !== null
  width: parent ? parent.width : 0
  spacing: Style.space(12)

  // As SshUnlockScreen.qml: the request can arrive mid-typing, and stray keys
  // and an Enter would submit a wrong PIN (five remove PIN unlock) or part of
  // another password. For armDelayMs after the step appears, its request or
  // the vault's status changes, or the popup takes focus, the guard holds the
  // keyboard and drops everything but Escape; then the field gets focus. A
  // change in how many requests wait is not a new request (secretUnlockHeld).
  readonly property int armDelayMs: 800
  property bool armed: false
  readonly property bool shown: active && visible

  function rearm() {
    screen.armed = false
    if (!screen.shown) {
      armTimer.stop()
      return
    }
    armTimer.restart()
    keyGuard.forceActiveFocus()
  }

  function focusDefault() {
    if (!screen.active || !screen.visible) return
    screen.vault.prepareUnlock()
    screen.vault.armPresenceUnlock()
    screen.focusField()
  }

  // The unlock field once armed; the guard until then (the timer comes back).
  function focusField() {
    if (!screen.armed) {
      keyGuard.forceActiveFocus()
      return
    }
    Qt.callLater(function() {
      if (!screen.active || !screen.armed || !unlockForm.fieldsOffered) return
      if (unlockForm.focusField) unlockForm.focusField.forceActiveFocus()
    })
  }

  onShownChanged: rearm()
  Component.onCompleted: rearm()

  Connections {
    target: screen.vault
    function onSecretUnlockRequestChanged() { screen.rearm() }
    function onStatusChanged() { screen.rearm() }
  }

  Timer {
    id: armTimer
    interval: screen.armDelayMs
    onTriggered: {
      screen.armed = true
      if (keyGuard.activeFocus) screen.focusField()
    }
  }

  // Zero-sized, so the Column does not lay it out.
  Item {
    id: keyGuard
    width: 0
    height: 0
    Keys.onPressed: function(event) {
      if (event.key === Qt.Key_Escape) return
      if (!screen.armed) event.accepted = true
    }
  }

  UnlockForm {
    id: unlockForm
    panel: screen.panel
    vault: screen.vault
    buttonsFocusable: true
    fieldsOffered: screen.vault.status === "locked"
    onFieldsOfferedChanged: if (fieldsOffered) screen.focusDefault()

    context: [
      // Who is asking, and for what: as the requester typed it, since the
      // locked vault cannot look the items up yet. No website icons here:
      // a lock drops the panel's item list (dropVaultState()), so there is
      // nothing to match the items against until the card.
      SshCaption {
        panel: screen.panel
        text: screen.request ? screen.vault.t("Unlock to answer a request from %1").arg(screen.request.processName) : ""
        horizontalAlignment: Text.AlignHCenter
        color: screen.panel.fg
      },

      SshCaption {
        panel: screen.panel
        visible: screen.request !== null && screen.request.items.length > 0
        text: screen.request
          ? screen.request.items.map(function(entry) { return entry.label }).join(", ")
          : ""
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.WrapAnywhere
      },

      // Unlocked: the card comes once the vault's list is loaded.
      Rectangle {
        visible: screen.vault.status === "checking" || screen.vault.status === "unlocked"
        width: parent.width
        height: loadingText.implicitHeight + Style.space(20)
        radius: Style.cornerRadius
        color: Util.alpha(Commons.Color.popups.text, 0.06)

        Text {
          id: loadingText
          textFormat: Text.PlainText
          anchors.centerIn: parent
          width: parent.width - Style.space(24)
          text: screen.vault.status === "checking" ? screen.vault.t("Checking vault status...") : screen.vault.t("Loading the vault...")
          color: screen.panel.fg
          font.family: screen.panel.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.WordWrap
          horizontalAlignment: Text.AlignHCenter
        }
      }
    ]
  }

  SshCaption {
    panel: screen.panel
    visible: screen.vault.errorMessage !== ""
    text: screen.vault.t(screen.vault.errorMessage)
    color: screen.panel.urgent
    horizontalAlignment: Text.AlignHCenter
  }

  Row {
    width: parent.width
    spacing: Style.space(8)

    Button {
      text: screen.vault.t("Not now")
      iconText: "󰅖"
      tooltipText: screen.vault.t("Refuse every request waiting on this unlock (Esc)")
      fontFamily: screen.panel.fontFamily
      fontSize: Style.font.bodySmall
      focusable: true
      onClicked: screen.vault.denySecretUnlock()
    }

    Item {
      width: Math.max(0, parent.width - Style.space(screen.vault.secretUnlockHeld > 1 ? 250 : 160))
      height: 1
    }

    Text {
      textFormat: Text.PlainText
      visible: screen.vault.secretUnlockHeld > 1
      anchors.verticalCenter: parent.verticalCenter
      text: screen.vault.t("%1 waiting").arg(Commons.I18n.formatNumber(screen.vault.secretUnlockHeld))
      color: Commons.Color.accent
      font.family: screen.panel.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }

    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: screen.vault.t("%1s left").arg(Commons.I18n.formatNumber(screen.vault.secretUnlockRemainingSec))
      color: screen.vault.secretUnlockRemainingSec <= 5 ? screen.panel.urgent : screen.panel.dim
      font.family: screen.panel.fontFamily
      font.pixelSize: Style.font.caption
    }
  }
}
