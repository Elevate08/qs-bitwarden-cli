import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// SCREEN: FIDO2 unlock setup, from the Security settings. Asks for the master
// password once and adds a FIDO2 way into the quick-unlock envelope, opened
// later by a key touch. Without an Omarchy key registration it hands off to
// `omarchy setup security fido2`, which also wires the system's own prompts.
// Stateless: edits the vault's setup fields and calls back.
Column {
  id: screen

  required property var panel
  required property var vault
  property bool active: vault.activeScreen === "fido"

  // Focuses its own field (restoreScreenFocus leaves setup forms alone).
  onActiveChanged: {
    if (!active) return
    Qt.callLater(function() {
      if (!screen.active || !screen.visible) return
      if (screen.vault.fidoAvailable) masterField.forceActiveFocus()
    })
  }

  visible: active
  width: parent.width
  spacing: Style.space(12)

  PanelSeparator { width: parent.width }

  ScreenIntro {
    panel: screen.panel
    width: parent.width
    title: screen.vault.t("Enable FIDO2 unlock")
    body: screen.vault.t("Your master password is already stored encrypted and sealed to this machine; this lets a touch of the key open it, so unlocking needs the key itself.")
  }

  // No key registered by Omarchy yet.
  Column {
    visible: !vault.fidoAvailable
    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      width: parent.width
      text: screen.vault.t("No FIDO2 key is registered on this machine yet. Omarchy's setup registers it, for the system's own authentication prompts too.")
      color: panel.dim
      font.family: panel.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WordWrap
    }

    Row {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: screen.vault.t("Set up FIDO2")
        iconText: "󰟵"
        selected: true
        accent: Commons.Color.accent
        fontFamily: panel.fontFamily
        onClicked: vault.runFidoSetup()
      }

      Button {
        text: screen.vault.t("Cancel")
        iconText: "󰅖"
        fontFamily: panel.fontFamily
        onClicked: { vault.fidoSetupError = ""; vault.currentScreen = "settings" }
      }
    }
  }

  // A key is registered: take the master password once.
  Column {
    visible: vault.fidoAvailable
    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      text: screen.vault.t("MASTER PASSWORD")
      color: panel.dim
      font.family: panel.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }

    LineField {
      id: masterField
      width: parent.width
      placeholderText: screen.vault.t("Needed once, to store for FIDO2 unlock...")
      password: true
      inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
      text: vault.fidoSetupMaster
      onTextChanged: vault.fidoSetupMaster = text
      onAccepted: vault.submitFidoSetup()
      enabled: !vault.fidoBusy
    }

    Text {
      textFormat: Text.PlainText
      visible: vault.fidoSetupError !== ""
      width: parent.width
      text: vault.fidoSetupError
      color: Commons.Color.urgent
      font.family: panel.fontFamily
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WordWrap
    }

    Row {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: vault.fidoBusy ? screen.vault.t("Saving...") : screen.vault.t("Enable")
        iconText: vault.fidoBusy ? "󰑐" : "󰟵"
        iconSpinning: vault.fidoBusy
        selected: true
        accent: Commons.Color.accent
        fontFamily: panel.fontFamily
        enabled: !vault.fidoBusy
        onClicked: vault.submitFidoSetup()
      }

      Button {
        text: screen.vault.t("Cancel")
        iconText: "󰅖"
        fontFamily: panel.fontFamily
        enabled: !vault.fidoBusy
        onClicked: { vault.fidoSetupError = ""; vault.currentScreen = "settings" }
      }
    }
  }
}
