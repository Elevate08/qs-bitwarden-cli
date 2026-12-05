import QtQuick
import qs.Commons
import qs.Ui

// The info icon at the end of a settings label: what there is to know beyond
// the row's one line (what it costs, what it needs), in a tooltip on hover.
// `shown` opens it without the pointer, for the keyboard.
Text {
  id: hint

  required property var panel
  property string details: ""
  property bool shown: false
  // The tooltip wraps at this width; the panel passes what its column allows.
  property real maxWidth: Style.space(360)

  visible: details !== ""
  textFormat: Text.PlainText
  text: "\u{F02FD}"
  color: hintHover.hovered || shown ? panel.fg : panel.dim
  font.family: panel.fontFamily
  font.pixelSize: Style.font.bodySmall

  HoverHandler { id: hintHover }

  PanelToolTip {
    id: tip
    visible: hint.visible && (hintHover.hovered || hint.shown)
    text: hint.details
    fontFamily: hint.panel.fontFamily
    // Stays open while it is being read, and inside the panel's window.
    timeout: -1
    margins: Style.space(4)
    width: Math.min(implicitWidth, hint.maxWidth)
    x: (hint.width - width) / 2
    // Above the icon, or below it where there is no room above: never over
    // it, which would end the hover that opened it.
    y: {
      tip.visible
      var room = hint.mapToItem(null, 0, 0).y - margins
      return room > height + Style.space(3) ? -height - Style.space(3) : hint.height + Style.space(3)
    }

    // PanelToolTip's own text is one unwrapped line.
    contentItem: Text {
      textFormat: Text.PlainText
      text: tip.text
      color: tip.panelForeground
      font.family: tip.fontFamily
      font.pixelSize: tip.fontSize
      wrapMode: Text.WordWrap
      leftPadding: Border.left(tip.panelBorderSpec) + Style.spacing.controlPaddingX
      rightPadding: Border.right(tip.panelBorderSpec) + Style.spacing.controlPaddingX
      topPadding: Border.top(tip.panelBorderSpec) + Style.spacing.controlPaddingY
      bottomPadding: Border.bottom(tip.panelBorderSpec) + Style.spacing.controlPaddingY
    }
  }
}
