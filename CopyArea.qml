import QtQuick
import qs.Commons
import qs.Commons as Commons

// Makes the box it is put in copy on a click, with a hover tint and a tint
// while `copied`. Declared before the box's content, so buttons there stay on
// top and take their own clicks.
Rectangle {
  id: root

  required property color foreground
  property bool copied: false
  signal clicked()

  anchors.fill: parent
  radius: Style.cornerRadius
  color: root.copied ? Util.alpha(Commons.Color.accent, 0.18)
    : (area.containsMouse ? Util.alpha(root.foreground, 0.06) : "transparent")

  MouseArea {
    id: area
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: root.clicked()
  }
}
