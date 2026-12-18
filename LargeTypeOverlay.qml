import QtQuick
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// One secret in large, numbered character cells, centered on the bar's screen,
// to be copied by hand. The vault holds the value and decides when it goes
// (Service.qml, "Large type"); this only draws it.
PanelWindow {
  id: overlay

  required property var panel
  required property var vault
  required property Item anchorItem

  // Only the presenting view shows it, as for SshApprovalPopup.qml.
  readonly property bool presenting: vault.presenter === panel
  readonly property bool open: presenting && vault.largeTypeActive && !vault.pinentryActive
  property bool focusPrimed: false
  readonly property int cardWidth: Math.max(1, Math.min(Style.space(720), width - Style.gapsOut * 2))
  readonly property int cardHeight: Math.max(1, Math.min(
    header.height + cells.implicitHeight + footer.height + Style.space(24)
      + card.contentTopInset + card.contentBottomInset,
    height - Style.gapsOut * 2))

  function beginFocusPrime() {
    if (open && backingWindowVisible) focusPrimeTimer.restart()
  }

  function kindColor(kind) {
    if (kind === "digit") return Commons.Color.accent
    if (kind === "letter") return Commons.Color.popups.text
    return Commons.Color.urgent
  }

  screen: anchorItem && anchorItem.QsWindow.window ? anchorItem.QsWindow.window.screen : null
  visible: open
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore

  WlrLayershell.namespace: "qs-bitwarden-large-type"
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
    focusPrimed = false
    if (open) {
      scroller.contentY = 0
      beginFocusPrime()
      Qt.callLater(function() { if (overlay.open) keyScope.forceActiveFocus() })
    } else {
      focusPrimeTimer.stop()
    }
  }

  Timer {
    id: focusPrimeTimer
    interval: 75
    repeat: false
    onTriggered: {
      overlay.focusPrimed = true
      keyScope.forceActiveFocus()
    }
  }

  Rectangle {
    anchors.fill: parent
    color: Commons.Color.menu.scrim
  }

  MouseArea {
    anchors.fill: parent
    onClicked: overlay.vault.closeLargeType()
  }

  BorderSurface {
    id: card
    width: overlay.cardWidth
    height: overlay.cardHeight
    anchors.centerIn: parent
    radius: Style.cornerRadius
    color: Commons.Color.popups.background
    borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border,
      Math.max(1, Style.space(2)))
    padding: Style.spacing.panelPadding
    LayoutMirroring.enabled: Commons.I18n.rightToLeft
    LayoutMirroring.childrenInherit: true

    // Clicks on the card itself do not dismiss it.
    MouseArea { anchors.fill: parent; onClicked: {} }

    Item {
      id: keyScope
      anchors.fill: parent
      anchors.topMargin: card.contentTopInset
      anchors.rightMargin: card.contentRightInset
      anchors.bottomMargin: card.contentBottomInset
      anchors.leftMargin: card.contentLeftInset
      focus: overlay.open

      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_Escape) {
          overlay.vault.closeLargeType()
          event.accepted = true
        }
      }

      Item {
        id: header
        width: parent.width
        height: Math.max(titles.implicitHeight, actions.implicitHeight)

        Column {
          id: titles
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - actions.width - Style.space(12)

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: overlay.vault.largeTypeTitle
            color: Commons.Color.popups.text
            font.family: overlay.panel.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
            elide: Text.ElideRight
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: overlay.vault.largeTypeLabel
            color: Commons.Color.accent
            font.family: overlay.panel.fontFamily
            font.pixelSize: Style.font.bodySmall
            elide: Text.ElideRight
          }
        }

        Row {
          id: actions
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(6)

          Button {
            text: overlay.vault.t("Copy")
            fontFamily: overlay.panel.fontFamily
            onClicked: overlay.vault.copyLargeType()
          }

          Button {
            text: overlay.vault.t("Close (Esc)")
            fontFamily: overlay.panel.fontFamily
            onClicked: overlay.vault.closeLargeType()
          }
        }
      }

      Flickable {
        id: scroller
        anchors.top: header.bottom
        anchors.topMargin: Style.space(12)
        anchors.bottom: footer.top
        anchors.bottomMargin: Style.space(12)
        width: parent.width
        contentWidth: width
        contentHeight: cells.implicitHeight
        clip: true
        flickableDirection: Flickable.VerticalFlick
        boundsBehavior: Flickable.StopAtBounds

        BitwardenWheelScroll { view: scroller }

        // The characters keep the secret's own left-to-right order.
        Flow {
          id: cells
          width: scroller.width
          LayoutMirroring.enabled: false
          LayoutMirroring.childrenInherit: true
          spacing: Style.space(4)

          Repeater {
            // Nothing is built, or kept, while the overlay is not showing.
            model: overlay.open ? Model.largeTypeCells(overlay.vault.largeTypeText) : []

            delegate: Rectangle {
              id: cell
              required property var modelData

              width: Style.space(40)
              height: Style.space(66)
              radius: Style.cornerRadius
              color: Style.hoverFillFor(Commons.Color.popups.text, Commons.Color.accent)
              border.width: modelData.kind === "space" ? 1 : 0
              border.color: Commons.Color.urgent

              Text {
                textFormat: Text.PlainText
                anchors.top: parent.top
                anchors.topMargin: Style.space(4)
                width: parent.width
                height: Style.space(42)
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                text: cell.modelData.display
                color: overlay.kindColor(cell.modelData.kind)
                font.family: "monospace"
                font.pixelSize: Style.space(32)
                // Hex stand-ins shrink to the cell.
                fontSizeMode: Text.HorizontalFit
                minimumPixelSize: 6
              }

              Text {
                textFormat: Text.PlainText
                anchors.bottom: parent.bottom
                anchors.bottomMargin: Style.space(4)
                anchors.horizontalCenter: parent.horizontalCenter
                text: Commons.I18n.formatNumber(cell.modelData.index)
                color: Commons.Color.popups.text
                opacity: 0.6
                font.family: "monospace"
                font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }

      Text {
        id: footer
        textFormat: Text.PlainText
        anchors.bottom: parent.bottom
        width: parent.width
        horizontalAlignment: Text.AlignRight
        text: overlay.vault.t("Closes in %1s").arg(Commons.I18n.formatNumber(overlay.vault.largeTypeSecondsLeft))
        color: Commons.Color.popups.text
        opacity: 0.6
        font.family: overlay.panel.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
  }
}
