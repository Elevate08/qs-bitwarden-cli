import QtQuick
import qs.Commons
import qs.Commons as Commons

// The inline confirmation beside a copied value's buttons. The parent sets
// text to the translated word.
Text {
  textFormat: Text.PlainText
  anchors.verticalCenter: parent ? parent.verticalCenter : undefined
  text: "Copied"
  color: Commons.Color.accent
  font.pixelSize: Style.font.caption
  font.bold: true
}
