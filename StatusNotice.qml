import QtQuick
import qs.Commons
import qs.Ui

// A transient notice overlaid at the bottom of its parent; it takes no space
// in the parent's layout.
BorderSurface {
  id: root

  required property string statusMessage
  required property string errorMessage
  required property bool statusSuppressed
  required property color foreground
  required property color surfaceColor
  required property color accentColor
  required property color urgentColor
  required property string fontFamily

  readonly property bool showsError: root.errorMessage !== ""
  readonly property bool showsStatus: root.statusMessage !== "" && !root.statusSuppressed
  readonly property bool shown: showsError || showsStatus
  readonly property color tone: showsError ? root.urgentColor : root.accentColor

  // Optional recovery offered alongside an error. Empty means none.
  property string actionLabel: ""
  // Words the parent translates; %1 is the notice's message.
  property string errorHeading: "NEEDS ATTENTION"
  property string statusHeading: "STATUS"
  property string dismissText: "Dismiss message"
  property string errorAccessibleTemplate: "Needs attention: %1"
  property string statusAccessibleTemplate: "Status: %1"

  signal errorDismissed()
  signal actionRequested()

  anchors.horizontalCenter: parent.horizontalCenter
  anchors.bottom: parent.bottom
  anchors.bottomMargin: Style.space(10)
  width: Math.min(parent.width - Style.space(20), Style.space(390))
  implicitHeight: noticeRow.implicitHeight + Style.space(16)
  z: 20
  visible: opacity > 0
  enabled: shown
  opacity: shown ? 1 : 0
  color: root.surfaceColor
  radius: Style.cornerRadius
  borderSpec: Border.surfaceSpec("menu", "border", root.tone, 1)

  Accessible.role: Accessible.AlertMessage
  Accessible.name: (root.showsError ? root.errorAccessibleTemplate : root.statusAccessibleTemplate).arg(noticeMessage.text)
  Accessible.ignored: !root.shown

  Behavior on opacity {
    NumberAnimation { duration: 140; easing.type: Easing.OutQuad }
  }

  // Swallow clicks so controls underneath cannot be activated through it.
  MouseArea {
    anchors.fill: parent
    acceptedButtons: Qt.AllButtons
  }

  Row {
    id: noticeRow
    anchors.fill: parent
    anchors.margins: Style.space(8)
    spacing: Style.space(8)

    Text {
      id: noticeIcon
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: root.showsError ? "󰅚" : "󰋼"
      color: root.tone
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }

    Column {
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - noticeIcon.implicitWidth - Style.space(8)
        - (noticeActionButton.visible
          ? noticeActionButton.implicitWidth + Style.space(8)
          : 0)
        - (dismissNoticeButton.visible
          ? dismissNoticeButton.implicitWidth + Style.space(8)
          : 0)
      spacing: Style.space(2)

      Text {
        textFormat: Text.PlainText
        width: parent.width
        text: root.showsError ? root.errorHeading : root.statusHeading
        color: root.tone
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
      }

      Text {
        id: noticeMessage
        textFormat: Text.PlainText
        width: parent.width
        text: root.showsError ? root.errorMessage : root.statusMessage
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        wrapMode: Text.Wrap
      }
    }

    PanelActionButton {
      id: noticeActionButton
      visible: root.showsError && root.actionLabel !== ""
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰑌"
      tooltipText: root.actionLabel
      fontFamily: root.fontFamily
      onClicked: root.actionRequested()
    }

    PanelActionButton {
      id: dismissNoticeButton
      visible: root.showsError
      anchors.verticalCenter: parent.verticalCenter
      iconText: "󰅖"
      tooltipText: root.dismissText
      fontFamily: root.fontFamily
      onClicked: root.errorDismissed()
    }
  }
}
