import QtQuick
import qs.Commons
import qs.Ui
import qs.Commons as Omarchy
import "Russian.js" as Russian

// A form field for a secret that cannot be changed once it leaks (a card
// number or code, an SSN, a passport or license number, a TOTP seed): masked
// until its eye is pressed. A plain field draws it in the clear, offers its
// text to input methods (prediction learns it) and copies a selection to the
// primary selection. LineField masks the glyphs and publishes no selection;
// the hints below keep input methods out while revealed too.
LineField {
  id: field

  property bool revealed: false
  property string iconFontFamily: Style.font.family

  password: !revealed
  inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
  rightPadding: eye.width + Style.space(12)

  // A reveal lasts only while the field is on screen: leaving the form or
  // switching the item's type masks it again.
  onVisibleChanged: if (!visible) revealed = false

  Button {
    id: eye
    parent: field
    anchors.right: parent.right
    anchors.rightMargin: Style.space(3)
    anchors.verticalCenter: parent.verticalCenter
    iconText: field.revealed ? "󰈉" : "󰈈"
    tooltipText: field.revealed ? Russian.translate(Omarchy.I18n.language, "Hide") : Russian.translate(Omarchy.I18n.language, "Show")
    fontFamily: field.iconFontFamily
    onClicked: field.revealed = !field.revealed
  }
}
