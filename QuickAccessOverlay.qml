import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons

// Quick Access: a centered search over the whole vault on the focused
// monitor, summoned by the quickAccess IPC. The full-screen layer window
// supplies the scrim, the close-on-outside-click and keyboard focus, as
// SshApprovalPopup.qml does; QuickAccessCard.qml draws what is on it.
PanelWindow {
  id: overlay

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault
  required property Item anchorItem
  readonly property alias card: card

  // Every monitor's bar has one; only the presenting view shows it (two
  // would fight over exclusive keyboard focus). Not while pinentry or an SSH
  // approval has the keyboard: it comes back once they are answered.
  readonly property bool presenting: vault.presenter === panel
  readonly property bool open: presenting && vault.quickAccessOpen && vault.status === "unlocked"
    && !vault.pinentryActive && vault.sshPrompt === null && vault.sshUnlockRequest === null
  property bool focusPrimed: false

  readonly property int cardWidth: Math.max(1, Math.min(Style.space(860), width - Style.gapsOut * 2))
  readonly property int cardHeight: Math.max(1, Math.min(Style.space(540), height - Style.gapsOut * 2))

  function beginFocusPrime() {
    if (open && backingWindowVisible) focusPrimeTimer.restart()
  }

  screen: anchorItem && anchorItem.QsWindow.window ? anchorItem.QsWindow.window.screen : null
  visible: open
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore

  WlrLayershell.namespace: "qs-bitwarden-quick-access"
  WlrLayershell.layer: WlrLayer.Overlay
  // Prime focus briefly so a hotkey-summoned launcher reliably receives it,
  // then settle to OnDemand so another monitor is not pointer-blocked.
  WlrLayershell.keyboardFocus: open
    ? (focusPrimed ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.Exclusive)
    : WlrKeyboardFocus.None

  anchors {
    top: true
    bottom: true
    left: true
    right: true
  }

  onBackingWindowVisibleChanged: beginFocusPrime()
  onOpenChanged: {
    if (open) {
      focusPrimed = false
      beginFocusPrime()
      card.refocus()
    } else {
      focusPrimeTimer.stop()
      focusPrimed = false
      card.closePalette()
    }
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    repeat: false
    onTriggered: {
      overlay.focusPrimed = true
      card.refocus()
    }
  }

  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
  }

  // A click outside the card closes it.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.AllButtons
    onClicked: overlay.vault.closeQuickAccess()
  }

  QuickAccessCard {
    id: card
    width: overlay.cardWidth
    height: overlay.cardHeight
    anchors.centerIn: parent
    panel: overlay.panel
    vault: overlay.vault
    active: overlay.open
    LayoutMirroring.enabled: Commons.I18n.rightToLeft
    LayoutMirroring.childrenInherit: true
  }
}
