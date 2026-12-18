import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model

// SCREEN: Watchtower, the vault health check (Alt+H, or the header's shield).
// Lists the vault's findings by tab -- breached, reused and weak passwords,
// expiring cards, plain-HTTP websites, logins without a second factor -- and
// offers the opt-in breach check and a guided rotation for each password
// finding. Stateless: everything it shows and does is the vault's (the
// Watchtower section of Service.qml); it holds no password or hash.
Column {
  id: screen

  required property var panel
  required property var vault
  readonly property bool active: vault.activeScreen === "watchtower"
  readonly property var rows: vault.watchtowerRows
  readonly property var counts: vault.watchtowerCounts

  visible: active
  width: parent.width
  spacing: Style.space(10)
  clip: true

  PanelSeparator { width: parent.width }

  ScreenIntro {
    panel: screen.panel
    width: parent.width
    title: screen.vault.t("Vault health")
    body: vault.watchtowerReport
      ? screen.vault.tn("Checked %1 items on this machine. Reports name items, never their passwords.", vault.watchtowerReport.scanned)
        .arg(Commons.I18n.formatNumber(vault.watchtowerReport.scanned))
      : screen.vault.t("Checks your items on this machine for reused and weak passwords, expiring cards and websites without HTTPS.")
  }

  Flow {
    width: parent.width
    spacing: Style.space(8)

    Button {
      text: screen.vault.t("Back (Esc)")
      iconText: "󰁍"
      fontFamily: panel.fontFamily
      fontSize: Style.font.bodySmall
      onClicked: vault.currentScreen = "main"
    }

    Button {
      text: vault.watchtowerBusy ? screen.vault.t("Checking...") : screen.vault.t("Check again")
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
        text: screen.vault.t("%1 (%2)").arg(screen.vault.t(modelData.label))
          .arg(Commons.I18n.formatNumber(screen.counts[modelData.id] || 0))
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
      text: screen.vault.t("The breach check asks Have I Been Pwned about your passwords by k-anonymity: only the first 5 characters of each password's SHA-1 hash are sent, with padding, and the match is made on this machine. It runs only when you start it.")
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
        text: vault.breachRan ? screen.vault.t("Check breaches again") : screen.vault.t("Check breaches (HIBP)")
        iconText: "󰒃"
        fontFamily: panel.fontFamily
        fontSize: Style.font.bodySmall
        onClicked: vault.startBreachCheck()
      }

      Button {
        id: breachCancel
        visible: vault.breachBusy
        text: screen.vault.t("Cancel")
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
          ? screen.vault.tn("Checking: %1 of %2 lookups", vault.breachTotal)
            .arg(Commons.I18n.formatNumber(vault.breachChecked)).arg(Commons.I18n.formatNumber(vault.breachTotal))
          : vault.breachFailed > 0
            ? screen.vault.tn("%1 of %2 lookups checked, %3 failed", vault.breachTotal)
              .arg(Commons.I18n.formatNumber(vault.breachChecked)).arg(Commons.I18n.formatNumber(vault.breachTotal))
              .arg(Commons.I18n.formatNumber(vault.breachFailed))
            : screen.vault.tn("%1 of %2 lookups checked", vault.breachTotal)
              .arg(Commons.I18n.formatNumber(vault.breachChecked)).arg(Commons.I18n.formatNumber(vault.breachTotal))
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
    text: vault.watchtowerFilter === "all" ? screen.vault.t("No issues found.") : screen.vault.t("Nothing in this tab.")
    color: panel.dim
    font.family: panel.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  PanelFlick {
    id: watchtowerFlick
    visible: screen.rows.length > 0
    width: parent.width
    // What the panel has left under everything above the list, banners
    // included, with a floor so a row stays reachable. Neither y depends on
    // this height.
    height: Math.min(watchtowerList.implicitHeight, Style.space(360),
      Math.max(Style.space(80), panel.screenHeightBudget - screen.y - y))
    contentHeight: watchtowerList.implicitHeight

    Column {
      id: watchtowerList
      width: watchtowerFlick.width - panel.scrollGutter
      spacing: Style.space(4)

      Repeater {
        model: screen.rows

        Item {
          id: row
          required property var modelData
          width: watchtowerList.width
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
              // A badge with a count or a date in it is only in English for now.
              text: row.modelData.badges.map(function(b) { return screen.vault.t(b) }).join("  ·  ")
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
            text: screen.vault.t("Rotate")
            iconText: "󰑓"
            fontFamily: panel.fontFamily
            fontSize: Style.font.caption
            enabled: !vault.rotationSaving
            onClicked: vault.startRotation(row.modelData.item)
          }
        }
      }
    }
  }
}
