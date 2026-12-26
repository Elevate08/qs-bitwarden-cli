import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// SCREEN: Watchtower, the vault health check (Alt+H, or the header's shield).
// Lists the vault's findings by tab -- breached, reused and weak passwords,
// expiring cards, plain-HTTP websites, logins without a second factor -- and
// offers the opt-in breach check and a guided rotation for each password
// finding. Everything it shows and does is the vault's (the Watchtower
// section of ServiceCore.qml); it keeps only where its list was scrolled to,
// and holds no password or hash.
Column {
  id: screen

  required property var panel
  required property var vault
  readonly property bool active: vault.activeScreen === "watchtower"
  readonly property var rows: vault.watchtowerRows
  readonly property var counts: vault.watchtowerCounts
  // The finding at the top of the list and how far into it the list is
  // scrolled. A lock forgets it.
  property int keptIndex: 0
  property real keptOffset: 0

  Connections {
    target: vault
    function onWatchtowerReportChanged() {
      if (vault.watchtowerReport) return
      screen.keptIndex = 0
      screen.keptOffset = 0
    }
  }

  visible: active
  width: parent.width
  spacing: Style.space(10)
  clip: true

  PanelSeparator { width: parent.width }

  ScreenIntro {
    panel: screen.panel
    width: parent.width
    title: "Vault health"
    body: vault.watchtowerReport
      ? "Checked " + vault.watchtowerReport.scanned + " items on this machine. Reports name items, never their passwords."
      : "Checks your items on this machine for reused and weak passwords, expiring cards and websites without HTTPS."
  }

  Flow {
    width: parent.width
    spacing: Style.space(8)

    Button {
      text: "Back (Esc)"
      iconText: "󰁍"
      fontFamily: panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: vault.currentScreen = "main"
    }

    Button {
      text: vault.watchtowerBusy ? "Checking..." : "Check again"
      iconText: "󰑐"
      fontFamily: panel.fontFamily
      fontSize: Style.font.bodySmall
      enabled: !vault.watchtowerBusy
      onClicked: vault.runAudit()
    }
  }

  Text {
    textFormat: Text.PlainText
    visible: vault.watchtowerError !== ""
    width: parent.width
    text: vault.watchtowerError
    color: Commons.Color.urgent
    font.family: panel.fontFamily
    font.pixelSize: Style.font.bodySmall
    wrapMode: Text.WordWrap
  }

  // The tabs, each with its count. Breached appears once a check has run.
  Flow {
    visible: vault.watchtowerReport !== null
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      model: Model.watchtowerFilters()

      Button {
        required property var modelData
        visible: modelData.id !== "breached" || vault.breachRan || vault.breachBusy
        text: modelData.label + " (" + (screen.counts[modelData.id] || 0) + ")"
        selected: vault.watchtowerFilter === modelData.id
        accent: Commons.Color.accent
        fontFamily: panel.fontFamily
        fontSize: Style.font.caption
        onClicked: vault.setWatchtowerFilter(modelData.id)
      }
    }
  }

  // The breach check: never run unless asked here.
  Column {
    visible: vault.watchtowerReport !== null
    width: parent.width
    spacing: Style.space(6)

    // Read before the first check; afterwards the list needs the room.
    Text {
      textFormat: Text.PlainText
      visible: !vault.breachRan && !vault.breachBusy
      width: parent.width
      text: "The breach check asks Have I Been Pwned about your passwords by k-anonymity: only the first 5 characters of each password's SHA-1 hash are sent, with padding, and the match is made on this machine. It runs only when you start it."
      color: panel.dim
      font.family: panel.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }

    // The status wraps under the button when both do not fit on one line.
    Flow {
      width: parent.width
      spacing: Style.space(8)

      Button {
        id: breachButton
        visible: !vault.breachBusy
        text: vault.breachRan ? "Check breaches again" : "Check breaches (HIBP)"
        iconText: "󰒃"
        fontFamily: panel.fontFamily
        fontSize: Style.font.bodySmall
        onClicked: vault.startBreachCheck()
      }

      Button {
        id: breachCancel
        visible: vault.breachBusy
        text: "Cancel"
        iconText: "󰅖"
        fontFamily: panel.fontFamily
        fontSize: Style.font.bodySmall
        onClicked: vault.cancelBreachCheck()
      }

      Text {
        textFormat: Text.PlainText
        visible: vault.breachBusy || vault.breachRan
        width: Math.min(implicitWidth, parent.width)
        height: Math.max(implicitHeight, vault.breachBusy ? breachCancel.height : breachButton.height)
        verticalAlignment: Text.AlignVCenter
        wrapMode: Text.WordWrap
        text: vault.breachBusy
          ? "Checking: " + vault.breachChecked + " of " + vault.breachTotal + " lookups"
          : vault.breachChecked + " of " + vault.breachTotal + " lookups checked"
            + (vault.breachFailed > 0 ? ", " + vault.breachFailed + " failed" : "")
        color: vault.breachFailed > 0 ? Commons.Color.urgent : panel.dim
        font.family: panel.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Text {
      textFormat: Text.PlainText
      visible: vault.breachError !== ""
      width: parent.width
      text: vault.breachError
      color: Commons.Color.urgent
      font.family: panel.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }

  Text {
    textFormat: Text.PlainText
    visible: vault.watchtowerReport !== null && screen.rows.length === 0
    width: parent.width
    text: vault.watchtowerFilter === "all" ? "No issues found." : "Nothing in this tab."
    color: panel.dim
    font.family: panel.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  // Virtualized: only the rows on screen are built, so a vault with
  // thousands of findings opens and refreshes without stalling the shell.
  // Scrolls as PanelFlick does: clipped, stopping at its bounds, with the
  // panel's scrollbar and wheel rate.
  ListView {
    id: watchtowerFlick
    visible: screen.rows.length > 0
    width: parent.width
    // What the panel has left under everything above the list, banners
    // included, with a floor so a row stays reachable. Neither y depends on
    // this height.
    height: Math.min(contentHeight, Style.space(360),
      Math.max(Style.space(80), panel.screenHeightBudget - screen.y - y))
    clip: true
    spacing: Style.space(4)
    reuseItems: true
    boundsBehavior: Flickable.StopAtBounds
    flickableDirection: Flickable.VerticalFlick
    ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

    BitwardenWheelScroll { view: watchtowerFlick }

    // A new set of rows (a sync, a save, a new report, another tab) keeps
    // the list where it was: the same row at the top, scrolled as far into
    // it. Rows differ in height and only those on screen are built, so a
    // distance would be an estimate; the place is a row and an offset. The
    // rows the vault keeps while the screen is away come back as they were,
    // not rebuilt. A new model first lays out from the top, so the return
    // waits a turn.
    property bool restoring: false
    property var shownRows: null
    function showRows() {
      if (screen.rows === shownRows) return
      shownRows = screen.rows
      restoring = true
      model = screen.rows
      Qt.callLater(function() {
        if (count > 0 && (screen.keptIndex > 0 || screen.keptOffset > 0)) {
          positionViewAtIndex(Math.min(screen.keptIndex, count - 1), ListView.Beginning)
          contentY = Math.min(contentY + screen.keptOffset, originY + Math.max(0, contentHeight - height))
        }
        restoring = false
        keepTop()
      })
    }
    function keepTop() {
      if (restoring || count === 0) return
      var top = indexAt(width / 2, contentY + 1)
      if (top < 0) top = indexAt(width / 2, contentY + spacing + 1)
      var row = top >= 0 ? itemAtIndex(top) : null
      if (!row) return
      screen.keptIndex = top
      screen.keptOffset = Math.max(0, contentY - row.y)
    }
    Component.onCompleted: showRows()
    Connections {
      target: screen
      function onRowsChanged() { watchtowerFlick.showRows() }
    }
    onContentYChanged: keepTop()

    delegate: Item {
      id: row
      required property var modelData
      width: ListView.view.width - panel.scrollGutter
      implicitHeight: Math.max(Style.space(40), rowText.implicitHeight + Style.space(10))

      Rectangle {
        anchors.fill: parent
        radius: Style.cornerRadius
        color: rowMouse.containsMouse ? Util.alpha(Commons.Color.accent, 0.12) : "transparent"
      }

      // A click opens the item, as from the list.
      MouseArea {
        id: rowMouse
        anchors.fill: parent
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: vault.openDetail(row.modelData.item)
      }

      ItemIcon {
        id: rowIcon
        anchors.left: parent.left
        anchors.leftMargin: Style.space(6)
        anchors.verticalCenter: parent.verticalCenter
        item: row.modelData.item
        pending: Boolean(row.modelData.item.pending)
        showWebsiteIcons: vault.showWebsiteIcons
        serverUrl: vault.accountServer
        color: panel.fg
        pendingColor: panel.dim
        fontFamily: panel.fontFamily
        size: Style.space(24)
      }

      Column {
        id: rowText
        anchors.left: rowIcon.right
        anchors.leftMargin: Style.space(8)
        anchors.right: rotateButton.visible ? rotateButton.left : parent.right
        anchors.rightMargin: Style.space(8)
        anchors.verticalCenter: parent.verticalCenter
        spacing: 1

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: row.modelData.name
          color: panel.fg
          font.family: panel.fontFamily
          font.pixelSize: Style.font.bodySmall
          font.bold: true
          elide: Text.ElideRight
        }

        Text {
          textFormat: Text.PlainText
          width: parent.width
          text: row.modelData.badges.join("  ·  ")
          color: row.modelData.rank <= 2 ? Commons.Color.urgent : panel.dim
          font.family: panel.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Button {
        id: rotateButton
        visible: row.modelData.rotatable
        anchors.right: parent.right
        anchors.rightMargin: Style.space(4)
        anchors.verticalCenter: parent.verticalCenter
        text: "Rotate"
        iconText: "󰑓"
        fontFamily: panel.fontFamily
        fontSize: Style.font.caption
        enabled: !vault.rotationSaving
        onClicked: vault.startRotation(row.modelData.item)
      }
    }
  }
}
