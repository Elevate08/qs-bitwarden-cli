import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The pills under a search box: starters on an empty one, completions while a
// filter is typed (the vault's searchSuggestions). Only while the box has the
// keyboard. Stateless: draws the vault, calls back.
Flow {
  id: bar

  required property var panel
  required property var vault
  // The search LineField above it.
  required property var field

  visible: bar.field.activeFocus && bar.vault.searchSuggestions.length > 0
  spacing: Style.space(6)

  // The cursor ends up after what was inserted. Applying rebuilds the pills
  // away mid-handler, so everything is held before the vault is called.
  function apply(suggestion) {
    var target = bar.field
    var owner = bar.vault
    owner.applySearchSuggestion(suggestion)
    target.forceActiveFocus()
    target.cursorPosition = target.length
  }

  // Tab: takes the first completion, never a starter. False leaves Tab alone.
  function complete() {
    var first = bar.vault.searchSuggestions[0]
    if (!first || first.starter) return false
    apply(first)
    return true
  }

  Repeater {
    model: bar.visible ? bar.vault.searchSuggestions : []

    delegate: BorderSurface {
      id: pill
      required property var modelData
      implicitWidth: Math.min(bar.width, pillText.implicitWidth + Style.space(16))
      implicitHeight: Style.space(22)
      radius: height / 2
      color: pillMouse.containsMouse ? Style.hoverFillFor(bar.panel.fg, Commons.Color.accent) : "transparent"
      borderSpec: Border.controlSpec("normal", bar.panel.fg, Commons.Color.accent)

      Text {
        id: pillText
        textFormat: Text.PlainText
        anchors.centerIn: parent
        width: Math.min(implicitWidth, pill.width - Style.space(16))
        elide: Text.ElideRight
        // Starters are the plugin's words; a completion can be a folder name.
        text: pill.modelData.starter ? bar.vault.t(pill.modelData.label) : pill.modelData.label
        color: bar.panel.fg
        font.family: bar.panel.fontFamily
        font.pixelSize: Style.font.caption
      }

      MouseArea {
        id: pillMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: bar.apply(pill.modelData)
      }
    }
  }
}
