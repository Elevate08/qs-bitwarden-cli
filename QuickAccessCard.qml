import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// The Quick Access card (QuickAccessOverlay.qml puts it on a layer window):
// the search box, the result list on the left and the selected item's
// details on the right. Every secret stays masked until its eye or copy
// button asks the vault for it, behind the master password for an item that
// asks. The vault (Service.qml) owns the state: what is searched, the order,
// the recents, closing on lock. This only draws it and forwards keys.
BorderSurface {
  id: qa

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault
  // Set while the layer window shows the card.
  property bool active: false
  // Read by RepromptConfirm.qml, which this hosts.
  readonly property string fontFamily: panel.fontFamily
  readonly property color fg: panel.fg
  readonly property color dim: panel.dim
  readonly property color urgent: panel.urgent
  readonly property color accent: Commons.Color.accent

  readonly property real rowHeight: Style.space(44)
  // The selected row, and whether the detail beside it has loaded for it:
  // until then the preview shows the row's own public fields and every
  // secret control is off, so nothing acts on the item shown before.
  readonly property var selected: active ? vault.getSelectedItem() : null
  readonly property bool previewReady: selected !== null && vault.detailItem !== null
    && String(vault.detailItem.id) === String(selected.id)
  readonly property bool asksPassword: selected !== null && Number(selected.reprompt) === 1
  readonly property bool selectedIsLogin: selected !== null && Model.isLoginItem(selected)
  readonly property bool selectedHasPassword: selectedIsLogin
    && Boolean(selected.hasPassword)
  readonly property var selectedUris: selected && selected.uris ? selected.uris : []
  readonly property string mask: "••••••••"

  // Ctrl+K: the selected row's actions, filtered as typed.
  property bool paletteShown: false
  property string paletteQuery: ""
  property int paletteCursor: 0
  property string paletteItemId: ""
  property var paletteAll: []
  // Labels in the panel's language, so the box filters what is shown; a
  // custom field's row carries the field's name (Model.itemActions()).
  readonly property var paletteActions: paletteShown ? Model.filterActions(paletteAll.map(function(action) {
    return { id: action.id, key: action.key, label: action.name !== undefined
      ? qa.vault.t("Copy field: %1").arg(action.name) : qa.vault.t(String(action.label || "")) }
  }), paletteQuery) : []
  onPaletteQueryChanged: paletteCursor = 0

  function refocus() {
    if (!active) return
    Qt.callLater(function() {
      if (!qa.active || qa.vault.repromptPending) return
      if (qa.paletteShown) paletteField.forceActiveFocus()
      else searchBox.forceActiveFocus()
    })
  }

  function openPalette() {
    if (paletteShown || !selected) return
    paletteItemId = String(selected.id || "")
    paletteAll = vault.quickAccessActions()
    paletteQuery = ""
    paletteCursor = 0
    paletteShown = true
    refocus()
  }

  function closePalette() {
    if (!paletteShown) return
    paletteShown = false
    paletteAll = []
    paletteItemId = ""
    refocus()
  }

  function movePalette(delta) {
    if (paletteActions.length === 0) return
    paletteCursor = (paletteCursor + delta + paletteActions.length) % paletteActions.length
    paletteList.positionViewAtIndex(paletteCursor, ListView.Contain)
  }

  function runPaletteAt(index) {
    if (index < 0 || index >= paletteActions.length) return
    var action = paletteActions[index]
    var itemId = paletteItemId
    closePalette()
    vault.runQuickAccessAction(action.id, itemId)
  }

  // Alt+letter in the search box, keyed on event.key: Alt can change the
  // text a key produces.
  function altLetter(key) {
    switch (key) {
      case Qt.Key_P: return "p"
      case Qt.Key_U: return "u"
      case Qt.Key_M: return "m"
      case Qt.Key_W: return "w"
      case Qt.Key_E: return "e"
    }
    return ""
  }

  function formatTotp(code) {
    var c = String(code || "")
    return c.length === 6 ? c.slice(0, 3) + " " + c.slice(3) : c
  }


  Connections {
    target: qa.vault
    function onRepromptPendingChanged() { if (!qa.vault.repromptPending) qa.refocus() }
    function onSelectedIndexChanged() {
      if (qa.active) resultList.positionViewAtIndex(qa.vault.selectedIndex, ListView.Contain)
    }
    // A row picked for the palette that has gone from the list.
    function onFilteredItemsChanged() {
      if (qa.paletteShown && !Model.findItemById(qa.vault.filteredItems, qa.paletteItemId)) qa.closePalette()
    }
  }

  // Text drawn here is the vault's own and never markup.
  component QaText: Text {
    textFormat: Text.PlainText
    font.family: qa.fontFamily
    color: qa.fg
    elide: Text.ElideRight
  }

  component QaCaption: Text {
    textFormat: Text.PlainText
    font.family: qa.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    color: qa.dim
  }

  component QaButton: PanelActionButton {
    fontFamily: qa.fontFamily
    size: Style.space(24)
    fontSize: Style.font.bodySmall
  }

  // One labeled value of the preview, with its buttons on the right.
  component QaField: Column {
    id: field
    property string caption: ""
    property string value: ""
    property bool monospace: false
    default property alias buttons: buttonRow.data
    width: parent ? parent.width : 0
    spacing: Style.space(2)

    QaCaption { text: field.caption }

    Item {
      width: field.width
      height: Math.max(valueText.implicitHeight, buttonRow.implicitHeight)

      QaText {
        id: valueText
        anchors.left: parent.left
        anchors.right: buttonRow.left
        anchors.rightMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        text: field.value
        font.pixelSize: Style.font.body
        font.letterSpacing: field.monospace ? 1.5 : 0
      }

      Row {
        id: buttonRow
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)
      }
    }
  }

  radius: Style.cornerRadius
  color: Commons.Color.popups.background
  borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.popups.border,
    Math.max(1, Style.space(2)))
  padding: Style.spacing.panelPadding

  // Clicks on the card itself do not close it.
  MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onClicked: {} }

  Item {
    id: content
    anchors.fill: parent
    anchors.topMargin: qa.contentTopInset
    anchors.rightMargin: qa.contentRightInset
    anchors.bottomMargin: qa.contentBottomInset
    anchors.leftMargin: qa.contentLeftInset

    Column {
      id: header
      width: parent.width
      spacing: Style.space(6)

      Row {
        width: parent.width
        spacing: Style.space(8)

        QaText {
          id: searchGlyph
          anchors.verticalCenter: parent.verticalCenter
          text: "\u{F0349}"
          color: qa.accent
          font.pixelSize: Style.font.title
        }

        LineField {
          id: searchBox
          width: parent.width - searchGlyph.width - parent.spacing
          fontFamily: qa.fontFamily
          placeholderText: qa.vault.t("Search or filter  (type:login  has:totp  is:fav  folder:\u2026)")
          submitsForm: false
          // Bound, never assigned here: the vault clears it.
          text: qa.vault.searchQuery
          onTextChanged: {
            if (qa.vault.searchQuery === text) return
            qa.vault.searchQuery = text
            qa.vault.selectedIndex = 0
            qa.vault.scheduleFilterRebuild()
          }
          onAccepted: qa.vault.quickAccessEnter()
          tabHandler: function() { return suggestionBar.complete() }
          Keys.onPressed: function(event) {
            var mods = event.modifiers & ~Qt.KeypadModifier
            // Ctrl+C arms auto-type for the selected login; a selection's
            // Ctrl+C is the editor's copy.
            if (mods === Qt.ControlModifier && event.key === Qt.Key_C) {
              if (searchBox.selectedText === "" && qa.vault.autoTypeEnabled && qa.vault.quickAccessArm()) {
                event.accepted = true
              }
              return
            }
            if (mods === Qt.ControlModifier && event.key === Qt.Key_K) {
              qa.openPalette()
              event.accepted = true
              return
            }
            if (mods === Qt.AltModifier) {
              var letter = qa.altLetter(event.key)
              if (letter !== "" && qa.vault.quickAccessShortcut(letter)) event.accepted = true
            }
          }
          Keys.onUpPressed: function(event) {
            qa.vault.quickAccessMove(-1)
            event.accepted = true
          }
          Keys.onDownPressed: function(event) {
            qa.vault.quickAccessMove(1)
            event.accepted = true
          }
          // The first Escape clears the search, the next closes.
          Keys.onEscapePressed: function(event) {
            event.accepted = true
            if (text) qa.vault.clearSearch()
            else qa.vault.closeQuickAccess()
          }
        }
      }

      SearchSuggestionBar {
        id: suggestionBar
        width: parent.width
        panel: qa
        vault: qa.vault
        field: searchBox
      }

      // The query's filter tokens; a click takes one out.
      Flow {
        width: parent.width
        spacing: Style.space(6)
        visible: qa.vault.searchParsed.tokens.length > 0

        Repeater {
          model: qa.active ? qa.vault.searchParsed.tokens : []

          delegate: BorderSurface {
            required property var modelData
            required property int index
            implicitWidth: chipText.implicitWidth + Style.space(16)
            implicitHeight: Style.space(22)
            radius: height / 2
            color: chipMouse.containsMouse ? Style.hoverFillFor(qa.fg, qa.accent) : Style.selectedFillFor(qa.fg, qa.accent)
            borderSpec: Border.controlSpec("normal", qa.accent, qa.accent)

            QaText {
              id: chipText
              anchors.centerIn: parent
              text: Model.fill(qa.vault.tr, String(modelData.template || modelData.label || ""), [modelData.name]) + "  ×"
              color: qa.accent
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            MouseArea {
              id: chipMouse
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              // Taking the token out rebuilds this chip away mid-handler,
              // so the card is held before it goes.
              onClicked: {
                var card = qa
                card.vault.removeSearchToken(index)
                card.refocus()
              }
            }
          }
        }
      }
    }

    Item {
      id: body
      anchors.top: header.bottom
      anchors.topMargin: Style.space(10)
      anchors.bottom: footer.top
      anchors.bottomMargin: Style.space(8)
      width: parent.width

      // The results.
      ListView {
        id: resultList
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Math.round(parent.width * 0.44)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        model: qa.active ? qa.vault.filteredItems : []
        currentIndex: qa.vault.selectedIndex
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        BitwardenWheelScroll { view: resultList }

        delegate: BorderSurface {
          id: row
          required property var modelData
          required property int index
          readonly property bool current: index === qa.vault.selectedIndex
          width: resultList.width - Style.space(10)
          implicitHeight: qa.rowHeight
          radius: Style.cornerRadius
          color: current ? Style.selectedFillFor(qa.fg, qa.accent)
            : (rowMouse.containsMouse ? Style.hoverFillFor(qa.fg, qa.accent) : "transparent")
          borderSpec: Border.surfaceSpec("menu", "border", current ? qa.accent : "transparent", current ? 1 : 0)

          MouseArea {
            id: rowMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              qa.vault.selectedIndex = row.index
              qa.refocus()
            }
            onDoubleClicked: {
              qa.vault.selectedIndex = row.index
              qa.vault.quickAccessEnter()
            }
          }

          ItemIcon {
            id: rowIcon
            anchors.left: parent.left
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            item: row.modelData
            showWebsiteIcons: qa.vault.showWebsiteIcons
            serverUrl: qa.vault.accountServer
            color: row.modelData.favorite ? qa.accent : qa.fg
            fontFamily: qa.fontFamily
            size: Style.space(24)
          }

          Column {
            anchors.left: rowIcon.right
            anchors.leftMargin: Style.space(8)
            anchors.right: badges.left
            anchors.rightMargin: Style.space(6)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(1)

            QaText {
              width: parent.width
              text: row.modelData.name || qa.vault.t("Untitled")
              color: row.current ? qa.accent : qa.fg
              font.pixelSize: Style.font.bodySmall
              font.bold: row.current
            }

            QaText {
              width: parent.width
              text: row.modelData.subtitle || qa.vault.t(Model.itemTypeLabel(row.modelData.type))
              color: qa.dim
              font.pixelSize: Style.font.caption
            }
          }

          Row {
            id: badges
            anchors.right: parent.right
            anchors.rightMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(4)

            QaText {
              visible: Boolean(row.modelData.isSuggested || row.modelData.isRecent)
              anchors.verticalCenter: parent.verticalCenter
              text: row.modelData.isSuggested ? qa.vault.t("Suggested") : qa.vault.t("Recent")
              color: qa.accent
              font.pixelSize: Style.font.caption
            }

            QaText {
              visible: Number(row.modelData.reprompt) === 1
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{F033E}"
              color: qa.dim
              font.pixelSize: Style.font.caption
            }

            QaText {
              visible: Boolean(row.modelData.favorite)
              anchors.verticalCenter: parent.verticalCenter
              text: "\u{F04CE}"
              color: qa.accent
              font.pixelSize: Style.font.caption
            }
          }
        }
      }

      QaText {
        anchors.centerIn: resultList
        width: resultList.width - Style.space(20)
        visible: qa.active && qa.vault.filteredItems.length === 0
        horizontalAlignment: Text.AlignHCenter
        wrapMode: Text.Wrap
        text: qa.vault.isLoading && qa.vault.items.length === 0 ? qa.vault.t("Loading the vault...") : qa.vault.emptyListMessage()
        color: qa.dim
        font.pixelSize: Style.font.bodySmall
      }

      Rectangle {
        id: divider
        anchors.left: resultList.right
        anchors.leftMargin: Style.space(6)
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: 1
        color: Qt.rgba(qa.fg.r, qa.fg.g, qa.fg.b, 0.15)
      }

      // The selected item. Bound to the row's public fields and to the
      // vault's reveal state only, never to a secret value.
      Flickable {
        id: preview
        anchors.left: divider.right
        anchors.leftMargin: Style.space(12)
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        contentWidth: width
        contentHeight: previewColumn.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        BitwardenWheelScroll { view: preview }

        Column {
          id: previewColumn
          width: preview.width - Style.space(10)
          spacing: Style.space(10)
          visible: qa.selected !== null

          Row {
            width: parent.width
            spacing: Style.space(10)

            ItemIcon {
              id: previewIcon
              anchors.verticalCenter: parent.verticalCenter
              item: qa.selected
              showWebsiteIcons: qa.vault.showWebsiteIcons
              serverUrl: qa.vault.accountServer
              color: qa.accent
              fontFamily: qa.fontFamily
              size: Style.space(36)
            }

            Column {
              width: parent.width - previewIcon.width - parent.spacing
              anchors.verticalCenter: parent.verticalCenter

              QaText {
                width: parent.width
                text: qa.selected ? (qa.selected.name || qa.vault.t("Untitled")) : ""
                font.pixelSize: Style.font.title
                font.bold: true
              }

              QaText {
                width: parent.width
                text: qa.selected ? qa.vault.t(Model.itemTypeLabel(qa.selected.type))
                  + (qa.asksPassword ? "  ·  " + qa.vault.t("asks for your master password") : "") : ""
                color: qa.dim
                font.pixelSize: Style.font.caption
              }
            }
          }

          QaField {
            visible: Boolean(qa.selected && qa.selected.username)
            caption: qa.vault.t("USERNAME")
            value: qa.selected ? String(qa.selected.username || "") : ""

            QaButton {
              iconText: "\u{F018F}"
              tooltipText: qa.vault.t("Copy username (Alt+U)")
              onClicked: qa.vault.copyUsername(qa.selected)
            }
          }

          QaField {
            visible: qa.selectedHasPassword
            caption: qa.vault.t("PASSWORD")
            monospace: true
            value: qa.previewReady ? qa.vault.shownSecret("password", qa.mask) : qa.mask

            QaButton {
              iconText: qa.previewReady && qa.vault.isFieldRevealed("password") ? "\u{F0209}" : "\u{F0208}"
              tooltipText: qa.previewReady && qa.vault.isFieldRevealed("password") ? qa.vault.t("Hide password") : qa.vault.t("Reveal password")
              enabled: qa.previewReady
              onClicked: qa.vault.toggleFieldReveal("password")
            }
            QaButton {
              iconText: "\u{F018F}"
              tooltipText: qa.vault.t("Copy password (Enter)")
              onClicked: qa.vault.copyPassword(qa.selected)
            }
          }

          // The live code, computed in the vault helper; an item that asks
          // for the master password keeps it hidden until revealed.
          Column {
            visible: Boolean(qa.selectedIsLogin && qa.selected.hasTotp)
            width: parent.width
            spacing: Style.space(4)

            QaField {
              caption: qa.vault.t("VERIFICATION CODE  ·  %1s").arg(Commons.I18n.formatNumber(qa.vault.totpSecRemaining))
              monospace: true
              value: !qa.previewReady || (qa.asksPassword && !qa.vault.isFieldRevealed("totp"))
                ? "••• •••"
                : (qa.vault.liveTotp ? qa.formatTotp(qa.vault.liveTotp) : qa.vault.t("Loading..."))

              QaButton {
                visible: qa.asksPassword
                iconText: qa.previewReady && qa.vault.isFieldRevealed("totp") ? "\u{F0209}" : "\u{F0208}"
                tooltipText: qa.vault.t("Reveal code")
                enabled: qa.previewReady
                onClicked: qa.vault.toggleFieldReveal("totp")
              }
              QaButton {
                iconText: "󰥔"
                tooltipText: qa.vault.t("Copy code (Alt+M)")
                onClicked: qa.vault.copyTotpCode(qa.selected)
              }
            }

            Rectangle {
              width: parent.width * Math.max(0, Math.min(1, qa.vault.totpSecRemaining / 30.0))
              height: Style.space(3)
              radius: height / 2
              color: qa.accent
            }
          }

          QaField {
            visible: Boolean(qa.selected && Number(qa.selected.typeCode) === 3)
            caption: qa.vault.t("CARD NUMBER")
            monospace: true
            value: qa.previewReady ? qa.vault.shownSecret("cardNumber", qa.mask) : qa.mask

            QaButton {
              iconText: qa.previewReady && qa.vault.isFieldRevealed("cardNumber") ? "\u{F0209}" : "\u{F0208}"
              tooltipText: qa.vault.t("Reveal card number")
              enabled: qa.previewReady
              onClicked: qa.vault.toggleFieldReveal("cardNumber")
            }
            QaButton {
              iconText: "\u{F018F}"
              tooltipText: qa.vault.t("Copy card number")
              enabled: qa.previewReady
              onClicked: qa.vault.copyDetailField("cardNumber", qa.vault.t("Card number"))
            }
          }

          QaField {
            visible: Boolean(qa.previewReady && Number(qa.selected.typeCode) === 3 && qa.vault.detailCardExpiry !== "")
            caption: qa.vault.t("EXPIRES")
            value: qa.previewReady ? qa.vault.detailCardExpiry : ""
          }

          QaField {
            visible: Boolean(qa.previewReady && Number(qa.selected.typeCode) === 4 && qa.vault.detailIdentityName !== "")
            caption: qa.vault.t("NAME")
            value: qa.previewReady ? qa.vault.detailIdentityName : ""
          }

          QaField {
            visible: Boolean(qa.selected && Number(qa.selected.typeCode) === 5 && qa.selected.fingerprint)
            caption: qa.vault.t("FINGERPRINT")
            value: qa.selected ? String(qa.selected.fingerprint || "") : ""
          }

          QaField {
            visible: Boolean(qa.selected && Number(qa.selected.typeCode) !== 5 && qa.selected.hasNotes)
            caption: qa.vault.t("NOTES")
            value: !qa.previewReady || !qa.vault.isFieldRevealed("notes")
              ? (qa.asksPassword ? qa.vault.t("Hidden: asks for your master password first") : qa.vault.t("Hidden"))
              : qa.vault.shownSecret("notes", "")

            QaButton {
              iconText: qa.previewReady && qa.vault.isFieldRevealed("notes") ? "\u{F0209}" : "\u{F0208}"
              tooltipText: qa.vault.t("Show notes")
              enabled: qa.previewReady
              onClicked: qa.vault.toggleFieldReveal("notes")
            }
            QaButton {
              iconText: "\u{F018F}"
              tooltipText: qa.vault.t("Copy notes")
              enabled: qa.previewReady
              onClicked: qa.vault.copyDetailField("notes", qa.vault.t("Notes"))
            }
          }

          Column {
            visible: qa.selectedUris.length > 0
            width: parent.width
            spacing: Style.space(2)

            QaCaption { text: qa.vault.t("WEBSITES") }

            Repeater {
              model: qa.selectedUris

              delegate: Item {
                required property var modelData
                required property int index
                width: parent ? parent.width : 0
                height: Math.max(uriText.implicitHeight, uriButton.height)

                QaText {
                  id: uriText
                  anchors.left: parent.left
                  anchors.right: uriButton.left
                  anchors.rightMargin: Style.space(6)
                  anchors.verticalCenter: parent.verticalCenter
                  text: String(modelData)
                  color: qa.accent
                  font.pixelSize: Style.font.bodySmall
                }

                QaButton {
                  id: uriButton
                  anchors.right: parent.right
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "\u{F03CC}"
                  tooltipText: index === 0 ? qa.vault.t("Open website (Alt+W)") : qa.vault.t("Open website")
                  onClicked: {
                    qa.vault.noteRecentItem(qa.selected)
                    qa.vault.openUrl(String(modelData))
                  }
                }
              }
            }
          }
        }

        QaText {
          visible: qa.selected === null
          width: preview.width
          horizontalAlignment: Text.AlignHCenter
          y: Style.space(40)
          text: qa.vault.t("Nothing selected")
          color: qa.dim
          font.pixelSize: Style.font.bodySmall
        }
      }
    }

    Column {
      id: footer
      anchors.bottom: parent.bottom
      width: parent.width
      spacing: Style.space(2)

      QaText {
        width: parent.width
        visible: text !== ""
        text: qa.vault.errorMessage !== "" ? qa.vault.t(qa.vault.errorMessage) : qa.vault.flashMessage
        color: qa.vault.errorMessage !== "" ? qa.urgent : qa.accent
        font.pixelSize: Style.font.caption
      }

      QaText {
        width: parent.width
        text: qa.vault.autoTypeEnabled
          ? qa.vault.t("Enter copy  ·  Alt+U username  ·  Alt+M code  ·  Alt+W website  ·  Ctrl+C auto-type  ·  Ctrl+K actions  ·  Esc close")
          : qa.vault.t("Enter copy  ·  Alt+U username  ·  Alt+M code  ·  Alt+W website  ·  Ctrl+K actions  ·  Esc close")
        color: qa.dim
        font.pixelSize: Style.font.caption
      }
    }

    // Ctrl+K: the selected row's actions.
    Item {
      id: palette
      anchors.fill: parent
      z: 20
      visible: qa.paletteShown

      Rectangle {
        anchors.fill: parent
        color: Commons.Color.menu.scrim
        radius: Style.cornerRadius
      }

      MouseArea {
        anchors.fill: parent
        acceptedButtons: Qt.AllButtons
        hoverEnabled: true
        onClicked: qa.closePalette()
      }

      BorderSurface {
        anchors.horizontalCenter: parent.horizontalCenter
        y: Style.space(48)
        width: Math.min(parent.width - Style.space(24), Style.space(380))
        implicitHeight: paletteContent.implicitHeight + Style.space(24)
        radius: Style.cornerRadius
        color: Commons.Color.popups.background
        borderSpec: Border.surfaceSpec("popups", "border", qa.accent, 1)

        MouseArea { anchors.fill: parent }

        Column {
          id: paletteContent
          width: parent.width - Style.space(24)
          spacing: Style.space(8)

          QaText {
            width: parent.width
            text: "\u{F0AE7}  " + qa.vault.t("Actions")
            color: qa.accent
            font.pixelSize: Style.font.body
            font.bold: true
          }

          LineField {
            id: paletteField
            width: parent.width
            fontFamily: qa.fontFamily
            placeholderText: qa.vault.t("Type to filter actions...")
            submitsForm: false
            text: qa.paletteQuery
            onTextChanged: qa.paletteQuery = text
            onAccepted: qa.runPaletteAt(qa.paletteCursor)
            Keys.onUpPressed: function(event) { qa.movePalette(-1); event.accepted = true }
            Keys.onDownPressed: function(event) { qa.movePalette(1); event.accepted = true }
            Keys.onEscapePressed: function(event) {
              event.accepted = true
              qa.closePalette()
            }
          }

          QaText {
            visible: qa.paletteActions.length === 0
            width: parent.width
            text: qa.paletteAll.length === 0 ? qa.vault.t("This item has no actions.") : qa.vault.t("No matching action.")
            color: qa.dim
            font.pixelSize: Style.font.bodySmall
          }

          ListView {
            id: paletteList
            visible: qa.paletteActions.length > 0
            width: parent.width
            height: Math.min(8, qa.paletteActions.length) * Style.space(30)
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: qa.paletteActions
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

            BitwardenWheelScroll { view: paletteList }

            delegate: BorderSurface {
              required property var modelData
              required property int index
              readonly property bool cursored: index === qa.paletteCursor
              width: paletteList.width
              implicitHeight: Style.space(30)
              radius: Style.cornerRadius
              color: (cursored || actionMouse.containsMouse) ? Style.hoverFillFor(qa.fg, qa.accent) : "transparent"
              borderSpec: Border.surfaceSpec("menu", "border", cursored ? qa.accent : "transparent", cursored ? 1 : 0)

              MouseArea {
                id: actionMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onEntered: qa.paletteCursor = index
                onClicked: qa.runPaletteAt(index)
              }

              QaText {
                anchors.verticalCenter: parent.verticalCenter
                anchors.left: parent.left
                anchors.leftMargin: Style.space(10)
                anchors.right: parent.right
                anchors.rightMargin: Style.space(10)
                text: modelData.label
                color: cursored ? qa.accent : qa.fg
                font.pixelSize: Style.font.bodySmall
                font.bold: cursored
              }
            }
          }
        }
      }
    }
  }

  // A flagged item asks for the master password here, over the card.
  RepromptConfirm {
    anchors.fill: parent
    panel: qa
    vault: qa.vault
  }
}
