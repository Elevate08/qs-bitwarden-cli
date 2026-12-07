import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Commons as Omarchy
import "Russian.js" as Russian

// The inline confirmation beside a copied value's buttons.
Text {
  textFormat: Text.PlainText
  anchors.verticalCenter: parent ? parent.verticalCenter : undefined
  text: Russian.translate(Omarchy.I18n.language, "Copied")
  color: Commons.Color.accent
  font.pixelSize: Style.font.caption
  font.bold: true
}
