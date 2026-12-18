import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// The end of the Secret Injection settings section: whether the socket is
// open, the command to run, and the live grants (what the feature does not
// protect is in its setting's details). Stateless; reads the vault and calls back into it.
Column {
  id: section

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  width: parent.width
  spacing: Style.space(6)

  Item { width: parent.width; height: Style.space(10) }

  SshSectionHeader {
    panel: section.panel
    text: section.vault.t("SECRET INJECTION STATUS")
  }

  Row {
    width: parent.width
    spacing: Style.space(8)

    Text {
      textFormat: Text.PlainText
      anchors.verticalCenter: parent.verticalCenter
      text: section.vault.secretSocketStatus.tone === "ok" ? "󰄬"
        : (section.vault.secretSocketStatus.tone === "error" ? "󰀪" : "󰅘")
      color: section.vault.secretSocketStatus.tone === "error" ? section.panel.urgent
        : (section.vault.secretSocketStatus.tone === "ok" ? Commons.Color.accent : section.panel.dim)
      font.family: section.panel.fontFamily
      font.pixelSize: Style.font.body
    }

    SshCaption {
      panel: section.panel
      width: parent.width - Style.space(30)
      text: section.vault.t(section.vault.secretSocketStatus.text)
      color: section.vault.secretSocketStatus.tone === "error" ? section.panel.urgent : section.panel.dim
      wrapMode: Text.WrapAnywhere
    }
  }

  // The short path once linked; Copy Path below gives the full one.
  SshCaption {
    panel: section.panel
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunPath !== ""
      && section.vault.secretRunLink.message !== ""
    text: (section.vault.secretRunHelper.source === "development"
        ? section.vault.t("%1 (a local build, not the shipped one)") : "%1")
      .arg(section.vault.secretRunLink.state === "installed"
        ? section.vault.t("Command: %1").arg(Model.secretRunLinkDisplayPath())
        : section.vault.secretRunLink.message)
    color: section.vault.secretRunLink.state === "conflict" ? section.panel.urgent : section.panel.dim
  }

  // Also shown with the feature off: turning it off removes the link.
  SshCaption {
    panel: section.panel
    visible: section.vault.secretLinkFlash !== ""
    text: section.vault.secretLinkFlash
    color: section.panel.fg
  }

  Flow {
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunPath !== ""
    width: parent.width
    spacing: Style.space(8)

    Button {
      visible: section.vault.secretRunLink.installable
      text: section.vault.secretRunLink.state === "stale" ? section.vault.t("Update PATH Link") : section.vault.t("Install on PATH")
      iconText: "󰌘"
      tooltipText: section.vault.t("Link %1 to this command").arg(Model.secretRunLinkDisplayPath())
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      enabled: !section.vault.secretLinkBusy
      onClicked: section.vault.installSecretRunLink()
    }

    Button {
      visible: section.vault.secretRunLink.removable
      text: section.vault.t("Remove from PATH")
      iconText: "󰩹"
      tooltipText: section.vault.t("Delete the %1 link").arg(Model.secretRunLinkDisplayPath())
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      enabled: !section.vault.secretLinkBusy
      onClicked: section.vault.removeSecretRunLink()
    }

    Button {
      text: section.vault.t("Copy Path")
      iconText: "󰆏"
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: section.vault.copySetupSnippet(section.vault.secretRunPath, section.vault.t("Command path"))
    }
  }

  SshCaption {
    panel: section.panel
    visible: section.vault.secretInjectionEnabled && section.vault.secretRunHelper.state !== "ok"
      && section.vault.secretRunHelper.state !== "unknown"
    text: section.vault.secretRunHelper.message
    color: section.panel.urgent
  }

  Column {
    id: tools

    readonly property var plugins: section.vault.shellPlugins
    readonly property bool adding: section.vault.shellPluginAdding
    readonly property bool custom: section.vault.shellPluginTool === "custom"
    readonly property var preset: Model.shellPluginPreset(section.vault.shellPluginTool)
    readonly property var picked: Model.findItemById(section.vault.items, section.vault.shellPluginItemId)
    // A few matches by name; typing narrows them.
    readonly property var matches: {
      if (!tools.adding) return []
      var query = section.vault.shellPluginQuery.toLowerCase()
      return section.vault.items.filter(function(item) {
        return item.typeCode !== 5 && String(item.name || "").toLowerCase().indexOf(query) >= 0
      }).slice(0, 5)
    }

    visible: section.vault.secretInjectionEnabled
    width: parent.width
    spacing: Style.space(6)

    Item { width: parent.width; height: Style.space(4) }

    SshSectionHeader {
      panel: section.panel
      text: section.vault.t("CLI TOOL INTEGRATIONS")
    }

    SshCaption {
      panel: section.panel
      visible: tools.plugins.bindings.length === 0
      text: section.vault.t("No tools yet. Add one and it asks Bitwarden for its key each time you run it.")
    }

    Repeater {
      model: tools.plugins.bindings

      delegate: Row {
        id: bindingRow
        required property var modelData
        width: tools.width
        spacing: Style.space(8)

        SshCaption {
          panel: section.panel
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - unbind.width - parent.spacing
          text: Model.shellPluginSummary(bindingRow.modelData, section.vault.items)
          color: section.panel.fg
          wrapMode: Text.WrapAnywhere
        }

        Button {
          id: unbind
          anchors.verticalCenter: parent.verticalCenter
          text: section.vault.t("Remove")
          fontFamily: section.panel.fontFamily
          fontSize: Style.font.caption
          onClicked: section.vault.unbindShellPlugin(bindingRow.modelData.command)
        }
      }
    }

    SshCaption {
      panel: section.panel
      visible: tools.plugins.message !== ""
      text: tools.plugins.message
      color: section.panel.urgent
    }

    Button {
      visible: tools.plugins.usable
      text: tools.adding ? section.vault.t("Cancel") : section.vault.t("+ Add CLI tool")
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: section.vault.openShellPluginPicker(!tools.adding)
    }

    Flow {
      visible: tools.adding
      width: parent.width
      spacing: Style.space(6)

      Repeater {
        model: Model.SHELL_PLUGIN_PRESETS.map(function(p) { return p.id }).concat(["custom"])

        delegate: Button {
          required property string modelData
          // The presets are command names; only "custom" is a word.
          text: modelData === "custom" ? section.vault.t("custom") : modelData
          bordered: true
          selected: section.vault.shellPluginTool === modelData
          fontFamily: section.panel.fontFamily
          fontSize: Style.font.caption
          onClicked: {
            section.vault.shellPluginTool = modelData
            section.vault.shellPluginField = ""
          }
        }
      }
    }

    LineField {
      visible: tools.adding && tools.custom
      width: parent.width
      placeholderText: section.vault.t("Command name, e.g. mytool")
      text: section.vault.shellPluginCommand
      onTextChanged: section.vault.shellPluginCommand = text
      submitsForm: false
      Keys.onEscapePressed: function(event) { section.vault.restoreScreenFocus(); event.accepted = true }
    }

    LineField {
      visible: tools.adding && tools.custom
      width: parent.width
      placeholderText: section.vault.t("Variable name, e.g. MYTOOL_TOKEN")
      text: section.vault.shellPluginVar
      onTextChanged: section.vault.shellPluginVar = text
      submitsForm: false
      Keys.onEscapePressed: function(event) { section.vault.restoreScreenFocus(); event.accepted = true }
    }

    LineField {
      visible: tools.adding
      width: parent.width
      placeholderText: section.vault.status === "unlocked" ? section.vault.t("Find the item that holds the key") : section.vault.t("Unlock the vault to pick an item")
      text: section.vault.shellPluginQuery
      onTextChanged: section.vault.shellPluginQuery = text
      submitsForm: false
      Keys.onEscapePressed: function(event) { section.vault.restoreScreenFocus(); event.accepted = true }
    }

    Repeater {
      model: tools.matches

      delegate: FormPickerRow {
        required property var modelData
        width: tools.width
        label: String(modelData.name || "") + (modelData.username ? "  ·  " + modelData.username : "")
        glyph: picked ? "󰄬" : "󰌋"
        picked: section.vault.shellPluginItemId === String(modelData.id)
        foreground: section.panel.fg
        fontFamily: section.panel.fontFamily
        onActivated: {
          section.vault.shellPluginItemId = String(modelData.id)
          section.vault.shellPluginField = ""
        }
      }
    }

    // Which field, for a tool that takes one value.
    Flow {
      visible: tools.adding && Boolean(tools.picked) && (tools.custom || Boolean(tools.preset && tools.preset.envs.length === 1))
      width: parent.width
      spacing: Style.space(6)

      Repeater {
        model: tools.adding ? Model.secretRefFields(tools.picked) : []

        delegate: Button {
          required property var modelData
          // Custom fields are named by the vault; the others are words.
          text: modelData.field.indexOf("custom:") === 0
            ? section.vault.t("field: %1").arg(modelData.field.slice(7)) : section.vault.t(modelData.label)
          bordered: true
          selected: section.vault.shellPluginField === modelData.field
          fontFamily: section.panel.fontFamily
          fontSize: Style.font.caption
          onClicked: section.vault.shellPluginField = modelData.field
        }
      }
    }

    Button {
      visible: tools.adding
      enabled: section.vault.shellPluginTool !== "" && Boolean(tools.picked)
      text: section.vault.t("Add")
      iconText: "󰄬"
      fontFamily: section.panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: section.vault.addShellPluginFromPicker()
    }

    SshCaption {
      panel: section.panel
      visible: section.vault.shellPluginFlash !== ""
      text: section.vault.t(section.vault.shellPluginFlash)
      color: section.panel.fg
    }

    // bash always; zsh only where there is a ~/.zshrc.
    Repeater {
      model: [{ shell: "bash", file: ".bashrc", state: tools.plugins.bash },
              { shell: "zsh", file: ".zshrc", state: tools.plugins.zsh }]

      delegate: Row {
        id: shellRow
        required property var modelData
        readonly property bool connected: modelData.state === "ours" || modelData.state === "connected"
        visible: tools.plugins.checked && (modelData.shell === "bash" || modelData.state !== "absent")
        width: tools.width
        spacing: Style.space(8)

        SshCaption {
          panel: section.panel
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - (shellAction.visible ? shellAction.width + parent.spacing : 0)
          text: (shellRow.connected ? section.vault.t("%1: connected")
            : shellRow.modelData.state === "symlink" ? section.vault.t("%1 is a symlink, so it is left alone: add the line yourself")
            : section.vault.t("%1: not connected")).arg("~/" + shellRow.modelData.file)
        }

        Button {
          id: shellAction
          anchors.verticalCenter: parent.verticalCenter
          // Connected by a line the user wrote: nothing of ours to remove.
          visible: shellRow.modelData.state !== "connected"
          text: shellRow.modelData.state === "ours" ? section.vault.t("Disconnect")
            : shellRow.modelData.state === "available" ? section.vault.t("Connect to %1").arg(shellRow.modelData.shell)
            : section.vault.t("Copy source line")
          fontFamily: section.panel.fontFamily
          fontSize: Style.font.caption
          onClicked: {
            if (shellRow.modelData.state === "ours") section.vault.connectShell(shellRow.modelData.file, false)
            else if (shellRow.modelData.state === "available") section.vault.connectShell(shellRow.modelData.file, true)
            else section.vault.copyShellSourceLine()
          }
        }
      }
    }

    SshCaption {
      panel: section.panel
      text: tools.plugins.fish
        ? section.vault.t("fish loads the commands by itself. Also adds bw-run <command>, which uses ./.env.secrets when there is one.")
        : section.vault.t("Also adds bw-run <command>, which uses ./.env.secrets when there is one.")
    }
  }

  Item {
    visible: section.vault.secretGrants.length > 0
    width: parent.width
    height: visible ? Style.space(10) : 0
  }

  SshSectionHeader {
    panel: section.panel
    visible: section.vault.secretGrants.length > 0
    text: section.vault.t("ACTIVE SECRET APPROVALS")
  }

  // A live grant answers without a card, so each is listed and revocable.
  Repeater {
    model: section.vault.secretGrants

    delegate: Row {
      id: grantRow
      required property var modelData
      width: section.width
      spacing: Style.space(8)

      SshCaption {
        panel: section.panel
        anchors.verticalCenter: parent.verticalCenter
        width: parent.width - revoke.width - parent.spacing
        text: grantRow.modelData.processName
          + (grantRow.modelData.commandName ? "  ·  " + grantRow.modelData.commandName : "")
          + "  ·  " + grantRow.modelData.itemsLabel
          + "  ·  " + grantRow.modelData.remainingLabel
        wrapMode: Text.WrapAnywhere
      }

      Button {
        id: revoke
        anchors.verticalCenter: parent.verticalCenter
        text: section.vault.t("Revoke")
        iconText: "󰩹"
        fontFamily: section.panel.fontFamily
        fontSize: Style.font.caption
        onClicked: section.vault.revokeSecretGrant(grantRow.modelData.grantId)
      }
    }
  }

  Button {
    visible: section.vault.secretGrants.length > 1
    text: section.vault.t("Revoke All Secret Approvals")
    iconText: "󰩹"
    tooltipText: section.vault.t("Drop every live approval; the next request asks again")
    fontFamily: section.panel.fontFamily
    fontSize: Style.font.bodySmall
    onClicked: section.vault.revokeSecretGrants()
  }
}
