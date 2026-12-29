import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A centered card for a passkey sign-in (docs/passkeys.md): the site and the
// account. The full-screen layer window supplies the scrim,
// deny-on-outside-click and keyboard focus, as SshApprovalPopup.qml does.
// Stateless but for the account picked: draws vault.passkeyPrompt and calls
// back into the vault.
PanelWindow {
  id: popup

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault
  required property Item anchorItem

  // Every monitor's bar has this popup; only the presenting view shows it.
  readonly property bool presenting: vault.presenter === panel
  readonly property bool open: presenting && vault.passkeyPrompt !== null
    && !vault.sshApprovalPopupOpen && !vault.pinentryActive
  readonly property var prompt: vault.passkeyPrompt
  property int choice: 0
  property bool focusPrimed: false
  readonly property int cardWidth: Math.max(1, Math.min(Style.space(420), width - Style.gapsOut * 2))
  readonly property int cardHeight: Math.max(1, Math.min(
    content.implicitHeight + card.contentTopInset + card.contentBottomInset,
    height - Style.gapsOut * 2))

  // The card can appear while the user is typing elsewhere: keys but Escape
  // are dropped and signing in is disabled for this long
  // (SshApprovalScreen.qml).
  readonly property int armDelayMs: 800
  property bool armed: false

  function rearm() {
    popup.armed = false
    if (!popup.open) {
      armTimer.stop()
      return
    }
    armTimer.restart()
    keyGuard.forceActiveFocus()
  }

  screen: anchorItem && anchorItem.QsWindow.window ? anchorItem.QsWindow.window.screen : null
  visible: open
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore

  WlrLayershell.namespace: "qs-bitwarden-passkey-approval"
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: open
    ? (focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
    : WlrKeyboardFocus.None

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  onBackingWindowVisibleChanged: if (open && backingWindowVisible) focusPrimeTimer.restart()
  onPromptChanged: {
    choice = 0
    rearm()
  }
  onOpenChanged: {
    focusPrimed = false
    if (open && backingWindowVisible) focusPrimeTimer.restart()
    rearm()
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    onTriggered: {
      popup.focusPrimed = true
      popup.rearm()
    }
  }

  Timer {
    id: armTimer
    interval: popup.armDelayMs
    onTriggered: {
      popup.armed = true
      // Never with the affirmative action focused.
      if (keyGuard.activeFocus) cancelButton.forceActiveFocus()
    }
  }

  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
  }

  MouseArea {
    anchors.fill: parent
    onClicked: popup.vault.decidePasskey(null)
  }

  BorderSurface {
    id: card
    width: popup.cardWidth
    height: popup.cardHeight
    anchors.centerIn: parent
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border,
      Math.max(1, Style.space(2)))
    padding: Style.spacing.panelPadding

    // Clicks on the card itself are not a refusal.
    MouseArea { anchors.fill: parent; onClicked: {} }

    Item {
      anchors.fill: parent
      anchors.topMargin: card.contentTopInset
      anchors.rightMargin: card.contentRightInset
      anchors.bottomMargin: card.contentBottomInset
      anchors.leftMargin: card.contentLeftInset
      focus: popup.open

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          popup.vault.decidePasskey(null)
          event.accepted = true
          return
        }
        if (!popup.armed) event.accepted = true
      }

      // Holds the keyboard until armed, and drops auto-repeat after.
      Item {
        id: keyGuard
        width: 0
        height: 0
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) return
          if (!popup.armed || event.isAutoRepeat) event.accepted = true
        }
      }

      Column {
        id: content
        width: parent.width
        spacing: Style.space(12)

        Row {
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            anchors.verticalCenter: parent.verticalCenter
            text: "󰌆"
            color: Commons.Color.accent
            font.family: popup.panel.fontFamily
            font.pixelSize: Style.font.body
          }

          Text {
            textFormat: Text.PlainText
            anchors.verticalCenter: parent.verticalCenter
            text: "Passkey sign-in"
            color: popup.panel.fg
            font.family: popup.panel.fontFamily
            font.pixelSize: Style.font.body
          }
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: popup.prompt ? popup.prompt.rpId : ""
          color: popup.panel.fg
          font.family: popup.panel.fontFamily
          font.pixelSize: Style.font.title
          font.bold: true
          wrapMode: Text.WrapAnywhere
        }

        SshSectionHeader {
          panel: popup.panel
          text: popup.prompt && popup.prompt.accounts.length > 1 ? "CHOOSE AN ACCOUNT" : "ACCOUNT"
        }

        Repeater {
          model: popup.prompt ? popup.prompt.accounts : []

          delegate: Button {
            required property var modelData
            required property int index
            width: content.width
            bordered: true
            selected: popup.choice === index
            accent: Commons.Color.accent
            fontFamily: popup.panel.fontFamily
            fontSize: Style.font.bodySmall
            text: modelData.user + (modelData.item !== "" ? "  ·  " + modelData.item : "")
            focusable: popup.armed
            Keys.forwardTo: [keyGuard]
            onClicked: popup.choice = index
          }
        }

        Row {
          id: decisionRow
          width: parent.width
          spacing: Style.space(6)
          readonly property real tileWidth: (width - spacing) / 2

          ChoiceTile {
            id: cancelButton
            panel: popup.panel
            width: decisionRow.tileWidth
            glyph: "󰅖"
            label: "Cancel"
            tooltipText: "Do not sign in (Esc)"
            focusable: true
            Keys.forwardTo: [keyGuard]
            onClicked: popup.vault.decidePasskey(null)
          }

          ChoiceTile {
            panel: popup.panel
            width: decisionRow.tileWidth
            glyph: "󰄬"
            label: "Sign in"
            tooltipText: "Sign in with this passkey"
            enabled: popup.armed
            focusable: popup.armed
            opacity: popup.armed ? 1 : 0.45
            Keys.forwardTo: [keyGuard]
            onClicked: popup.vault.decidePasskey(popup.choice)
          }
        }
      }
    }
  }
}
