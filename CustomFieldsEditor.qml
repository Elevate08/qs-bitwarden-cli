import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model
import qs.Commons as Omarchy
import "Russian.js" as Russian

// Item-form custom fields. Bitwarden fixes a field's type when it is added;
// the value control then follows that type (text, masked, checkbox, or linked
// native field). Its label is read-only until the row's pencil action opens
// the separate rename controls, matching Bitwarden's browser form.
Column {
  id: editor

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  spacing: Style.space(7)

  PanelSectionHeader {
    text: Russian.translate(Omarchy.I18n.language, "CUSTOM FIELDS")
    textFormat: Text.PlainText
    foreground: editor.panel.fg
    fontFamily: editor.panel.fontFamily
  }

  Repeater {
    id: customFieldEditorRepeater
    model: editor.vault.formCustomFields

    delegate: Column {
      id: fieldRow
      required property var modelData
      required property int index
      property bool booleanValue: editor.vault.customFieldBooleanValue(modelData.value)
      property bool hiddenRevealed: Boolean(modelData.revealed)
      property int linkedTarget: modelData.linkedId === undefined || modelData.linkedId === null
        ? -1 : Number(modelData.linkedId)
      readonly property bool editingLabel: editor.vault.formPicker === "customLabel:" + index
      width: editor.width
      spacing: Style.space(4)

      Row {
        visible: !fieldRow.editingLabel
        width: parent.width
        spacing: Style.space(6)

        Column {
          width: parent.width - editLabelButton.width - Style.space(6)
          spacing: Style.space(2)

          Text {
            textFormat: Text.PlainText
            width: parent.width
            text: String(fieldRow.modelData.name || "")
            color: editor.panel.fg
            font.family: editor.panel.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.bold: true
            wrapMode: Text.Wrap
          }

          Text {
            textFormat: Text.PlainText
            text: editor.vault.customFieldTypeLabel(fieldRow.modelData.type) + " field"
            color: editor.panel.dim
            font.family: editor.panel.fontFamily
            font.pixelSize: Style.font.caption
          }
        }

        Button {
          id: editLabelButton
          anchors.verticalCenter: parent.verticalCenter
          iconText: "󰏫"
          tooltipText: Model.plainLabel("Edit label for " + String(fieldRow.modelData.name || "custom field"))
          fontFamily: editor.panel.fontFamily
          fontSize: Style.font.caption
          onClicked: editor.vault.beginCustomFieldLabelEdit(fieldRow.index)
        }
      }

      Column {
        visible: fieldRow.editingLabel
        width: parent.width
        spacing: Style.space(5)

        Text {
          textFormat: Text.PlainText
          text: Russian.translate(Omarchy.I18n.language, "EDIT FIELD LABEL")
          color: editor.panel.dim
          font.family: editor.panel.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }

        LineField {
          width: parent.width
          placeholderText: Russian.translate(Omarchy.I18n.language, "Field label")
          text: editor.vault.formCustomFieldLabelDraft
          onTextChanged: editor.vault.formCustomFieldLabelDraft = text
          submitsForm: false
          onAccepted: editor.vault.saveCustomFieldLabel(fieldRow.index)
        }

        Row {
          width: parent.width
          spacing: Style.space(5)

          Button {
            text: Russian.translate(Omarchy.I18n.language, "Save label")
            iconText: "󰄬"
            selected: true
            accent: Commons.Color.accent
            enabled: editor.vault.formCustomFieldLabelDraft.trim() !== ""
            fontFamily: editor.panel.fontFamily
            fontSize: Style.font.caption
            onClicked: editor.vault.saveCustomFieldLabel(fieldRow.index)
          }

          Button {
            text: Russian.translate(Omarchy.I18n.language, "Cancel")
            fontFamily: editor.panel.fontFamily
            fontSize: Style.font.caption
            onClicked: editor.vault.cancelCustomFieldLabelEdit()
          }

          Item { width: Style.space(4); height: 1 }

          Button {
            iconText: "󰆴"
            tooltipText: Model.plainLabel("Delete " + String(fieldRow.modelData.name || "custom field"))
            fontFamily: editor.panel.fontFamily
            fontSize: Style.font.caption
            onClicked: editor.vault.removeFormCustomField(fieldRow.index)
          }
        }
      }

      LineField {
        id: customValue
        visible: !fieldRow.editingLabel
          && (Number(fieldRow.modelData.type) === 0 || Number(fieldRow.modelData.type) === 1)
        width: parent.width
        placeholderText: Number(fieldRow.modelData.type) === 1 ? Russian.translate(Omarchy.I18n.language, "Hidden value") : Russian.translate(Omarchy.I18n.language, "Value")
        password: Number(fieldRow.modelData.type) === 1 && !fieldRow.hiddenRevealed
        // A hidden field is a secret: kept from input methods while shown too.
        inputMethodHints: Number(fieldRow.modelData.type) === 1
          ? Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase : Qt.ImhNone
        text: fieldRow.modelData.value === undefined || fieldRow.modelData.value === null
          ? "" : String(fieldRow.modelData.value)
        rightPadding: Number(fieldRow.modelData.type) === 1
          ? revealButton.width + Style.space(12) : horizontalPadding
        onTextChanged: editor.vault.setFormCustomFieldValue(fieldRow.index, text)

        Button {
          id: revealButton
          parent: customValue
          visible: Number(fieldRow.modelData.type) === 1
          anchors.right: parent.right
          anchors.rightMargin: Style.space(3)
          anchors.verticalCenter: parent.verticalCenter
          iconText: fieldRow.hiddenRevealed ? "󰈉" : "󰈈"
          tooltipText: fieldRow.hiddenRevealed ? Russian.translate(Omarchy.I18n.language, "Hide value") : Russian.translate(Omarchy.I18n.language, "Show value")
          fontFamily: editor.panel.fontFamily
          onClicked: {
            fieldRow.hiddenRevealed = !fieldRow.hiddenRevealed
            fieldRow.modelData.revealed = fieldRow.hiddenRevealed
          }
        }
      }

      Button {
        visible: !fieldRow.editingLabel && Number(fieldRow.modelData.type) === 2
        width: parent.width
        text: fieldRow.booleanValue ? Russian.translate(Omarchy.I18n.language, "Checked") : Russian.translate(Omarchy.I18n.language, "Unchecked")
        iconText: fieldRow.booleanValue ? "󰄲" : "󰄱"
        selected: fieldRow.booleanValue
        accent: Commons.Color.accent
        leftAlign: true
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.bodySmall
        onClicked: {
          fieldRow.booleanValue = !fieldRow.booleanValue
          editor.vault.setFormCustomFieldValue(fieldRow.index, fieldRow.booleanValue)
        }
      }

      Button {
        visible: !fieldRow.editingLabel && Number(fieldRow.modelData.type) === 3
        width: parent.width
        text: editor.vault.customFieldLinkedLabel(fieldRow.linkedTarget)
        iconText: editor.vault.formPicker === "customLinked:" + fieldRow.index
          ? "\u{F0140}" : "\u{F0337}"
        selected: editor.vault.formPicker === "customLinked:" + fieldRow.index
        accent: Commons.Color.accent
        leftAlign: true
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.bodySmall
        onClicked: editor.vault.toggleFormPicker("customLinked:" + fieldRow.index)
      }

      Column {
        visible: !fieldRow.editingLabel && Number(fieldRow.modelData.type) === 3
          && editor.vault.formPicker === "customLinked:" + fieldRow.index
        width: parent.width
        spacing: Style.space(2)

        Repeater {
          model: editor.vault.customFieldLinkedOptions(editor.vault.formTypeCode)
          delegate: FormPickerRow {
            required property var modelData
            width: fieldRow.width
            foreground: editor.panel.fg
            fontFamily: editor.panel.fontFamily
            label: modelData.label
            glyph: "\u{F0337}"
            picked: fieldRow.linkedTarget === Number(modelData.id)
            onActivated: {
              fieldRow.linkedTarget = Number(modelData.id)
              editor.vault.setFormCustomFieldLinkedId(fieldRow.index, modelData.id)
              editor.vault.formPicker = ""
            }
          }
        }
      }

      PanelSeparator { width: parent.width }
    }
  }

  Button {
    visible: editor.vault.formPicker !== "customAdd"
    text: Russian.translate(Omarchy.I18n.language, "Add custom field")
    iconText: "\u{F0415}"
    fontFamily: editor.panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: editor.vault.formPicker = "customAdd"
  }

  Column {
    visible: editor.vault.formPicker === "customAdd"
    width: parent.width
    spacing: Style.space(6)

    Text {
      textFormat: Text.PlainText
      text: Russian.translate(Omarchy.I18n.language, "FIELD TYPE")
      color: editor.panel.dim
      font.family: editor.panel.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
    }

    Flow {
      width: parent.width
      spacing: Style.space(5)

      Button {
        text: Russian.translate(Omarchy.I18n.language, "Text")
        selected: editor.vault.formNewCustomFieldType === 0
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: editor.vault.formNewCustomFieldType = 0
      }
      Button {
        text: Russian.translate(Omarchy.I18n.language, "Hidden")
        selected: editor.vault.formNewCustomFieldType === 1
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: editor.vault.formNewCustomFieldType = 1
      }
      Button {
        text: Russian.translate(Omarchy.I18n.language, "Boolean")
        selected: editor.vault.formNewCustomFieldType === 2
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: editor.vault.formNewCustomFieldType = 2
      }
      Button {
        visible: editor.vault.customFieldLinkedOptions(editor.vault.formTypeCode).length > 0
        text: Russian.translate(Omarchy.I18n.language, "Linked")
        selected: editor.vault.formNewCustomFieldType === 3
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: editor.vault.formNewCustomFieldType = 3
      }
    }

    Row {
      width: parent.width
      spacing: Style.space(6)

      LineField {
        width: parent.width - addButton.width - Style.space(6)
        placeholderText: Russian.translate(Omarchy.I18n.language, "Field label")
        text: editor.vault.formNewCustomFieldName
        onTextChanged: editor.vault.formNewCustomFieldName = text
        submitsForm: false
        onAccepted: editor.vault.addFormCustomField()
      }

      Button {
        id: addButton
        text: Russian.translate(Omarchy.I18n.language, "Add")
        iconText: "\u{F0415}"
        selected: true
        accent: Commons.Color.accent
        fontFamily: editor.panel.fontFamily
        fontSize: Style.font.caption
        enabled: editor.vault.formNewCustomFieldName.trim() !== ""
        onClicked: editor.vault.addFormCustomField()
      }
    }

    Button {
      text: Russian.translate(Omarchy.I18n.language, "Cancel")
      fontFamily: editor.panel.fontFamily
      fontSize: Style.font.caption
      onClicked: {
        editor.vault.formNewCustomFieldName = ""
        editor.vault.formNewCustomFieldType = 0
        editor.vault.formPicker = ""
      }
    }
  }
}
