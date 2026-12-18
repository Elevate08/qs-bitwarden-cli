import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// One labeled, copyable field on the detail screen. Hidden when the value is
// empty, so callers can declare every field a type can have.
Column {
  id: root

  required property string label
  required property string value
  required property color foreground
  required property string fontFamily

  // Masked until revealed, per field (card numbers, codes, SSNs).
  property bool sensitive: false
  property bool revealed: false

  // How the copy flash message names the field.
  property string copyLabel: label
  // Shortcut hints appended to the copy and reveal tooltips, e.g. "(n)"; empty
  // when no key is bound.
  property string shortcutHint: ""
  property string revealHint: ""
  property string copyIcon: "󰈙"
  // Just copied: the field is tinted and says so.
  property bool copied: false
  // Words the parent translates: the copied badge and the eye's tooltips,
  // where %1 is the field's copy label.
  property string copiedText: "Copied"
  property string hideTemplate: "Hide %1"
  property string revealTemplate: "Reveal %1"
  property string largeTypeText: "Large Type"
  // %1 is the shortcut hint and %2 the copy label, filled last because a
  // custom field's label is vault data.
  property string copyTemplate: "Copy %1"
  property string copyHintTemplate: "Copy %2 (%1)"

  signal copyRequested()
  signal revealToggled()
  signal largeTypeRequested()

  readonly property bool masked: root.sensitive && !root.revealed

  visible: root.value !== ""
  width: parent ? parent.width : 0
  spacing: Style.space(4)

  PanelSectionHeader {
    text: root.label.toUpperCase()
    width: parent.width
    wrapMode: Text.Wrap
  }

  BorderSurface {
    width: parent.width
    implicitHeight: Style.space(34)
    radius: Style.cornerRadius
    color: Style.hoverFillFor(root.foreground, Commons.Color.accent)
    borderSpec: Border.controlSpec("normal", root.foreground, Commons.Color.accent)

    // Beneath the buttons, which take their own clicks.
    CopyArea {
      foreground: root.foreground
      copied: root.copied
      onClicked: root.copyRequested()
    }

    Row {
      anchors.fill: parent
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(6)

      Text {
        textFormat: Text.PlainText
        anchors.verticalCenter: parent.verticalCenter
        text: root.masked ? Model.maskString(root.value) : root.value
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.body
        elide: Text.ElideRight
        width: parent.width - fieldActions.width - Style.space(10)
      }

      Row {
        id: fieldActions
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(4)

        CopiedBadge {
          visible: root.copied
          text: root.copiedText
          font.family: root.fontFamily
        }

        PanelActionButton {
          visible: root.sensitive
          iconText: root.revealed ? "󰈉" : "󰈈"
          tooltipText: Model.plainLabel((root.revealed ? root.hideTemplate : root.revealTemplate).arg(root.copyLabel.toLowerCase())
            + (root.revealHint === "" ? "" : " (" + root.revealHint + ")"))
          fontFamily: root.fontFamily
          onClicked: root.revealToggled()
        }

        PanelActionButton {
          visible: root.sensitive
          iconText: "󰬴"
          tooltipText: root.largeTypeText
          fontFamily: root.fontFamily
          onClicked: root.largeTypeRequested()
        }

        PanelActionButton {
          iconText: root.copyIcon
          tooltipText: Model.plainLabel(root.shortcutHint === ""
            ? root.copyTemplate.arg(root.copyLabel.toLowerCase())
            : root.copyHintTemplate.arg(root.shortcutHint).arg(root.copyLabel.toLowerCase()))
          fontFamily: root.fontFamily
          onClicked: root.copyRequested()
        }
      }
    }
  }
}
