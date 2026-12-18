import QtQuick
import qs.Commons
import qs.Ui
import "BitwardenModel.js" as Model

// The foot of an item's detail while secret injection is on: one button until
// opened, then wrapping a CLI tool with this item and the .env, MCP and bw://
// text for it. References only, never a value. Stateless; reads the vault and
// calls back into it.
Column {
  id: section

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  readonly property var item: vault.secretInjectionEnabled && vault.detailItem && vault.detailItem.typeCode !== 5
    && Model.secretRefPrimaryField(vault.detailItem) !== "" ? vault.detailItem : null
  readonly property bool expanded: item !== null && vault.secretSnippetsItemId === String(item.id)
  readonly property var fields: expanded ? Model.secretRefFields(item) : []
  readonly property string field: !expanded ? ""
    : fields.some(function(f) { return f.field === vault.secretSnippetsField }) ? vault.secretSnippetsField
    : Model.secretRefPrimaryField(item)
  readonly property var bound: expanded ? Model.shellPluginCommandsFor(vault.shellPlugins.bindings, item.id) : []
  readonly property string suggested: expanded ? Model.shellPluginSuggest(item) : ""
  readonly property var snippets: !expanded ? [] : [
    { title: section.vault.t(".ENV.SECRETS LINE"), label: section.vault.t(".env line"), text: Model.secretEnvLine(item, field, vault.items) },
    { title: section.vault.t("MCP SERVER"), label: section.vault.t("MCP snippet"), text: Model.secretMcpSnippet(item, field, vault.items) },
    { title: section.vault.t("BW:// REFERENCE"), label: section.vault.t("bw:// reference"), text: Model.secretReferenceUri(item, field, vault.items) }
  ]

  visible: item !== null
  width: parent ? parent.width : 0
  spacing: Style.space(6)

  Button {
    text: section.vault.t("Use in CLI, .env & MCP %1").arg(section.expanded ? "▾" : "▸")
    fontFamily: section.panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: section.vault.toggleSecretSnippets(section.item.id)
  }

  SshSectionHeader {
    panel: section.panel
    visible: section.expanded
    text: section.vault.t("BIND TO CLI TOOL")
  }

  Repeater {
    model: section.bound

    delegate: Row {
      id: boundRow
      required property string modelData
      width: section.width
      spacing: Style.space(8)

      SshCaption {
        panel: section.panel
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - unbind.width - parent.spacing
        text: section.vault.t("Bound to %1").arg(boundRow.modelData)
        color: section.panel.fg
      }

      Button {
        id: unbind
        anchors.verticalCenter: parent.verticalCenter
        text: section.vault.t("Remove")
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.unbindShellPlugin(boundRow.modelData)
      }
    }
  }

  Button {
    visible: section.suggested !== "" && section.bound.indexOf(section.suggested) === -1
    text: section.vault.t("Wrap %1 with this item").arg(section.suggested)
    iconText: "󰌘"
    bordered: true
    fontFamily: section.panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: section.vault.bindShellPlugin(section.suggested, section.item.id, "", "", "")
  }

  Flow {
    visible: section.expanded
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      model: section.expanded ? Model.SHELL_PLUGIN_PRESETS : []

      delegate: Button {
        required property var modelData
        text: modelData.id
        tooltipText: section.vault.t("Wrap %1 with this item").arg(modelData.command)
        bordered: true
        selected: section.bound.indexOf(modelData.command) >= 0
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        // The field chosen below applies to a tool that takes one value.
        onClicked: section.vault.bindShellPlugin(modelData.id, section.item.id, "", "", section.vault.secretSnippetsField)
      }
    }
  }

  SshCaption {
    panel: section.panel
    visible: section.expanded && section.vault.shellPluginFlash !== ""
    text: section.vault.shellPluginFlash
    color: section.panel.fg
  }

  SshSectionHeader {
    panel: section.panel
    visible: section.expanded
    text: section.vault.t("FIELD")
  }

  Flow {
    visible: section.expanded
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      model: section.fields

      delegate: Button {
        required property var modelData
        // Custom fields are named by the vault; the others are words.
        text: modelData.field.indexOf("custom:") === 0
          ? section.vault.t("field: %1").arg(modelData.field.slice(7)) : section.vault.t(modelData.label)
        bordered: true
        selected: section.field === modelData.field
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.secretSnippetsField = modelData.field
      }
    }
  }

  Repeater {
    model: section.snippets

    delegate: Column {
      id: snippet
      required property var modelData
      visible: modelData.text !== ""
      width: section.width
      spacing: Style.space(4)

      SshSectionHeader {
        panel: section.panel
        text: snippet.modelData.title
      }

      SshCaption {
        panel: section.panel
        text: snippet.modelData.text
        color: section.panel.fg
        wrapMode: Text.WrapAnywhere
      }

      Button {
        text: section.vault.t("Copy")
        iconText: "󰆏"
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.copySetupSnippet(snippet.modelData.text, snippet.modelData.label)
      }
    }
  }
}
