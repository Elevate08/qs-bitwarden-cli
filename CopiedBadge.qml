import QtQuick
import qs.Commons

// The inline confirmation beside a copied value's buttons.
Text {
  textFormat: Text.PlainText
  anchors.verticalCenter: parent ? parent.verticalCenter : undefined
  text: "Copied"
  color: Color.accent
  font.pixelSize: Style.font.caption
  font.bold: true
}
