import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A centered card for a qs-bitwarden-run request (docs/secret-injection.md):
// the program that asks, the command the values are for, and every item and
// field -- never a value. The full-screen layer window supplies the scrim,
// deny-on-outside-click and keyboard focus, as SshApprovalPopup.qml does.
// On a locked vault the request comes first as an unlock step
// (SecretUnlockScreen.qml, vault.secretUnlockRequest), and the same request
// becomes the card once the vault is ready. Stateless: draws
// vault.secretPrompt or the unlock step and calls back into the vault.
PanelWindow {
  id: popup

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault
  required property Item anchorItem

  // Every monitor's bar has this popup; only the presenting view shows it (two
  // would fight over exclusive keyboard focus).
  readonly property bool presenting: vault.presenter === panel
  // The SSH card and the unlock prompt go first, for the same reason. The
  // panel hidden for pinentry is not an answer: the step comes back after it.
  readonly property bool open: presenting && (vault.secretPrompt !== null || vault.secretUnlockPopupOpen)
    && !vault.sshApprovalPopupOpen && !vault.pinentryActive
  readonly property var prompt: vault.secretPrompt
  // The unlock step is on the card instead of a request.
  readonly property bool unlockStep: vault.secretPrompt === null && vault.secretUnlockPopupOpen
  // Keys typed at the card are dropped until what it shows has armed.
  readonly property bool keysArmed: unlockStep ? unlockScreen.armed : armed
  property bool focusPrimed: false
  readonly property int cardWidth: Math.max(1, Math.min(Style.space(480), width - Style.gapsOut * 2))
  readonly property int cardHeight: Math.max(1, Math.min(
    content.implicitHeight + card.contentTopInset + card.contentBottomInset,
    height - Style.gapsOut * 2))

  // The card appears while the user may still be typing in another window.
  // For armDelayMs after it appears, after its request changes and after the
  // popup takes keyboard focus, every key but Escape is dropped and the
  // approve tiles are disabled; then Deny takes focus (SshApprovalScreen.qml).
  readonly property int armDelayMs: 800
  property bool armed: false

  function beginFocusPrime() {
    if (open && backingWindowVisible) focusPrimeTimer.restart()
  }

  function rearm() {
    popup.armed = false
    if (!popup.open || popup.unlockStep) {
      armTimer.stop()
      return
    }
    armTimer.restart()
    keyGuard.forceActiveFocus()
  }

  // Never with an affirmative action focused.
  function focusDefault() {
    if (!popup.open) return
    if (popup.unlockStep) unlockScreen.focusDefault()
    else if (popup.armed) denyButton.forceActiveFocus()
    else keyGuard.forceActiveFocus()
  }

  function refocus() {
    if (!open) return
    Qt.callLater(function() {
      if (!popup.open) return
      if (popup.unlockStep) unlockScreen.rearm()
      else popup.rearm()
      popup.focusDefault()
    })
  }

  screen: anchorItem && anchorItem.QsWindow.window ? anchorItem.QsWindow.window.screen : null
  visible: open
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore

  WlrLayershell.namespace: "qs-bitwarden-secret-approval"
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

  onBackingWindowVisibleChanged: beginFocusPrime()
  onOpenChanged: {
    if (open) {
      focusPrimed = false
      beginFocusPrime()
      refocus()
    } else {
      focusPrimeTimer.stop()
      armTimer.stop()
      focusPrimed = false
      armed = false
    }
  }

  Connections {
    target: popup.vault
    // Disarmed at once: a second click or key already on its way must not
    // answer a queued request that has just taken the card.
    function onSecretPromptChanged() {
      popup.rearm()
      popup.refocus()
    }
    function onSecretUnlockRequestChanged() { popup.refocus() }
    function onStatusChanged() { popup.refocus() }
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    repeat: false
    onTriggered: {
      popup.focusPrimed = true
      popup.refocus()
    }
  }

  Timer {
    id: armTimer
    interval: popup.armDelayMs
    onTriggered: {
      popup.armed = true
      if (keyGuard.activeFocus && !popup.unlockStep) popup.focusDefault()
    }
  }

  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
  }

  MouseArea {
    anchors.fill: parent
    onClicked: popup.vault.denySecretRequest()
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
    LayoutMirroring.enabled: Commons.I18n.rightToLeft
    LayoutMirroring.childrenInherit: true

    // Clicks on the card itself are not a denial.
    MouseArea { anchors.fill: parent; onClicked: {} }

    Item {
      id: keyScope
      anchors.fill: parent
      anchors.topMargin: card.contentTopInset
      anchors.rightMargin: card.contentRightInset
      anchors.bottomMargin: card.contentBottomInset
      anchors.leftMargin: card.contentLeftInset
      focus: popup.open

      Keys.priority: Keys.BeforeItem
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          popup.vault.denySecretRequest()
          event.accepted = true
          return
        }
        if (!popup.keysArmed) event.accepted = true
      }

      // Holds the keyboard until armed, and drops auto-repeat after: a key
      // held down from before the card appeared is not an answer.
      Item {
        id: keyGuard
        width: 0
        height: 0
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) return
          if (!popup.armed || event.isAutoRepeat) event.accepted = true
        }
      }

      Flickable {
        id: scroller
        anchors.fill: parent
        contentWidth: width
        contentHeight: content.implicitHeight
        clip: true
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        Column {
          id: content
          width: scroller.width

          SecretUnlockScreen {
            id: unlockScreen
            panel: popup.panel
            vault: popup.vault
            active: popup.open && popup.unlockStep
          }

          Column {
            width: parent.width
            visible: popup.prompt !== null
            spacing: Style.space(12)

            Row {
              width: parent.width
              spacing: Style.space(8)

              Text {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                text: "󰆍"
                color: Commons.Color.accent
                font.family: popup.panel.fontFamily
                font.pixelSize: Style.font.body
              }

              Text {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                text: popup.vault.t("Secret request")
                color: popup.panel.fg
                font.family: popup.panel.fontFamily
                font.pixelSize: Style.font.body
              }

              Item {
                width: Math.max(0, parent.width - Style.space(popup.vault.secretPendingCount > 1 ? 270 : 210))
                height: 1
              }

              Text {
                textFormat: Text.PlainText
                visible: popup.vault.secretPendingCount > 1
                anchors.verticalCenter: parent.verticalCenter
                text: popup.vault.t("1 of %1").arg(Commons.I18n.formatNumber(popup.vault.secretPendingCount))
                color: Commons.Color.accent
                font.family: popup.panel.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              Text {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                text: popup.vault.t("%1s left").arg(Commons.I18n.formatNumber(popup.vault.secretPromptRemainingSec))
                color: popup.vault.secretPromptRemainingSec <= 5 ? popup.panel.urgent : popup.panel.dim
                font.family: popup.panel.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            SshSectionHeader {
              panel: popup.panel
              text: popup.vault.t("REQUEST")
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: popup.prompt ? popup.vault.t(popup.prompt.modeLabel) : ""
              color: popup.panel.fg
              font.family: popup.panel.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }

            // `run` only: the command the values go to, as the requester named
            // it, resolved to its path.
            SshCaption {
              panel: popup.panel
              visible: popup.prompt !== null && popup.prompt.command !== ""
              text: popup.prompt ? popup.vault.t("Command: %1").arg(popup.prompt.command) : ""
              wrapMode: Text.WrapAnywhere
            }

            SshSectionHeader {
              panel: popup.panel
              text: popup.prompt && popup.prompt.items.length === 1 ? popup.vault.t("ITEM") : popup.vault.t("ITEMS")
            }

            // Names and fields only; a missing item is said here and refused
            // whatever the answer. A name several items share lists them
            // (from the panel's own list) to pick one: only here, by the
            // person at the card, never by the program asking.
            Repeater {
              model: popup.prompt ? popup.prompt.items : []

              delegate: Column {
                id: itemEntry
                required property var modelData
                required property int index
                width: content.width
                spacing: Style.space(4)

                Row {
                  width: parent.width
                  spacing: Style.space(8)

                  ItemIcon {
                    id: entryIcon
                    visible: itemEntry.modelData.row !== null
                    anchors.verticalCenter: parent.verticalCenter
                    item: itemEntry.modelData.row
                    showWebsiteIcons: popup.vault.showWebsiteIcons
                    serverUrl: popup.vault.accountServer
                    color: popup.panel.fg
                    fontFamily: popup.panel.fontFamily
                    size: Style.space(20)
                  }

                  Text {
                    textFormat: Text.PlainText
                    width: parent.width - (entryIcon.visible ? entryIcon.width + parent.spacing : 0)
                    anchors.verticalCenter: parent.verticalCenter
                    text: itemEntry.modelData.label
                    color: itemEntry.modelData.found || itemEntry.modelData.ambiguous ? popup.panel.fg : popup.panel.urgent
                    font.family: popup.panel.fontFamily
                    font.pixelSize: Style.font.body
                    wrapMode: Text.WrapAnywhere
                  }
                }

                SshCaption {
                  panel: popup.panel
                  readonly property bool picking: itemEntry.modelData.ambiguous
                  visible: picking || itemEntry.modelData.problem !== "" || itemEntry.modelData.reprompt
                  text: picking ? popup.vault.t("More than one item has this name: pick the one to give")
                    : (itemEntry.modelData.problem !== "" ? itemEntry.modelData.problem : popup.vault.t("Master password re-prompt"))
                  color: picking ? Commons.Color.accent : (itemEntry.modelData.problem !== "" ? popup.panel.urgent : Commons.Color.accent)
                }

                Repeater {
                  model: itemEntry.modelData.choices

                  delegate: Rectangle {
                    id: choice
                    required property var modelData
                    readonly property bool chosen: popup.vault.secretPromptPicks[String(itemEntry.index)] === modelData.id
                    // A pick waits for the arming delay, as the approvals do.
                    readonly property bool armed: popup.armed
                    width: itemEntry.width
                    height: choiceRow.implicitHeight + Style.space(12)
                    radius: Style.cornerRadius
                    color: chosen ? Util.alpha(Commons.Color.accent, 0.18)
                      : (choiceMouse.containsMouse || activeFocus ? Util.alpha(Commons.Color.popups.text, 0.08) : Util.alpha(Commons.Color.popups.text, 0.03))
                    border.width: chosen || activeFocus ? Math.max(1, Style.space(1)) : 0
                    border.color: Commons.Color.accent
                    opacity: armed ? 1 : 0.45
                    activeFocusOnTab: armed
                    Keys.forwardTo: [keyGuard]
                    Keys.onPressed: function(event) {
                      if (event.accepted) return
                      if (event.key === Qt.Key_Space || event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        popup.vault.pickSecretCandidate(itemEntry.index, choice.modelData.id)
                        event.accepted = true
                      }
                    }

                    Row {
                      id: choiceRow
                      anchors.verticalCenter: parent.verticalCenter
                      x: Style.space(8)
                      width: parent.width - Style.space(16)
                      spacing: Style.space(8)

                      ItemIcon {
                        id: choiceIcon
                        anchors.verticalCenter: parent.verticalCenter
                        item: choice.modelData.row
                        showWebsiteIcons: popup.vault.showWebsiteIcons
                        serverUrl: popup.vault.accountServer
                        color: choice.chosen ? Commons.Color.accent : popup.panel.fg
                        fontFamily: popup.panel.fontFamily
                        size: Style.space(24)
                      }

                      Column {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - choiceIcon.width - checkGlyph.width - parent.spacing * 2
                        spacing: Style.space(1)

                        Text {
                          textFormat: Text.PlainText
                          width: parent.width
                          text: choice.modelData.name
                          color: popup.panel.fg
                          font.family: popup.panel.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                        }

                        Text {
                          textFormat: Text.PlainText
                          width: parent.width
                          text: choice.modelData.subtitle + (choice.modelData.place !== "" ? " · " + choice.modelData.place : "")
                          color: popup.panel.dim
                          font.family: popup.panel.fontFamily
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                        }
                      }

                      Text {
                        id: checkGlyph
                        textFormat: Text.PlainText
                        anchors.verticalCenter: parent.verticalCenter
                        width: Style.space(18)
                        text: choice.chosen ? "󰄬" : ""
                        color: Commons.Color.accent
                        font.family: popup.panel.fontFamily
                        font.pixelSize: Style.font.body
                      }
                    }

                    MouseArea {
                      id: choiceMouse
                      anchors.fill: parent
                      enabled: choice.armed
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: popup.vault.pickSecretCandidate(itemEntry.index, choice.modelData.id)
                    }
                  }
                }
              }
            }

            SshCaption {
              panel: popup.panel
              visible: popup.prompt !== null && popup.prompt.repromptNote !== ""
              text: popup.prompt ? popup.vault.t(popup.prompt.repromptNote) : ""
              color: popup.panel.urgent
            }

            SshSectionHeader {
              panel: popup.panel
              text: popup.vault.t("REQUESTED BY")
            }

            Text {
              textFormat: Text.PlainText
              width: parent.width
              text: popup.prompt ? popup.prompt.processName : ""
              color: popup.panel.fg
              font.family: popup.panel.fontFamily
              font.pixelSize: Style.font.body
              wrapMode: Text.WordWrap
            }

            SshCaption {
              panel: popup.panel
              text: popup.prompt ? popup.prompt.processPath : ""
              wrapMode: Text.WrapAnywhere
            }

            SshCaption {
              panel: popup.panel
              text: popup.prompt ? popup.vault.t(popup.prompt.provenanceNote) : ""
            }

            // Deny first and focused; the approvals wait for the arming delay.
            Row {
              id: decisionRow
              width: parent.width
              spacing: Style.space(6)

              readonly property bool grantOffered: popup.prompt !== null && popup.prompt.grantOffered === true
              // Every name more than one item has, picked.
              readonly property bool picked: popup.vault.secretPicksComplete
              readonly property int count: grantOffered ? 3 : 2
              readonly property real tileWidth: (width - spacing * (count - 1)) / count

              ChoiceTile {
                id: denyButton
                panel: popup.panel
                width: decisionRow.tileWidth
                glyph: "󰅖"
                label: popup.vault.t("Deny")
                tooltipText: popup.vault.t("Refuse this request (Esc)")
                focusable: true
                Keys.forwardTo: [keyGuard]
                onClicked: popup.vault.denySecretRequest()
              }

              ChoiceTile {
                panel: popup.panel
                width: decisionRow.tileWidth
                glyph: "󰄬"
                label: popup.vault.t("Approve once")
                tooltipText: decisionRow.picked ? popup.vault.t("Give these values to this one request")
                  : popup.vault.t("Pick an item for each name more than one item has")
                enabled: popup.armed && decisionRow.picked
                focusable: popup.armed && decisionRow.picked
                opacity: popup.armed && decisionRow.picked ? 1 : 0.45
                Keys.forwardTo: [keyGuard]
                onClicked: popup.vault.approveSecretRequest(false)
              }

              ChoiceTile {
                visible: decisionRow.grantOffered
                panel: popup.panel
                width: decisionRow.tileWidth
                glyph: "󰔟"
                label: popup.prompt ? popup.prompt.grantShortLabel : ""
                tooltipText: popup.prompt
                  ? popup.vault.t("%1: give these same values to this same program and command again, without asking, until the window ends").arg(popup.prompt.grantLabel)
                  : popup.vault.t("Give these same values to this same program and command again, without asking, until the window ends")
                enabled: popup.armed && decisionRow.picked
                focusable: popup.armed && decisionRow.picked
                opacity: popup.armed && decisionRow.picked ? 1 : 0.45
                Keys.forwardTo: [keyGuard]
                onClicked: popup.vault.approveSecretRequest(true)
              }
            }
          }
        }
      }
    }
  }
}
