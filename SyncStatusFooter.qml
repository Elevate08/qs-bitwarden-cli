import QtQuick
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// One line under the vault list and detail: the item count, when the vault last
// synced (a click syncs), and a shortcut hint in whatever width is left.
// Stateless: the vault holds the state.
Item {
  id: footer

  required property var panel
  // The vault this panel shows (Service.qml); `panel` is the view that draws it.
  required property var vault

  // Where it is drawn, apart from `visible`, which also follows the parents.
  readonly property bool shown: vault.status === "unlocked"
    && (vault.activeScreen === "main" || vault.activeScreen === "detail")
  readonly property bool failed: !panel.userSyncing && vault.errorMessage === vault.autoSyncError

  visible: shown
  width: parent ? parent.width : implicitWidth
  height: Style.space(22)

  component Line: Text {
    textFormat: Text.PlainText
    color: footer.panel.dim
    font.family: footer.panel.fontFamily
    font.pixelSize: Style.font.caption
  }

  RowLayout {
    anchors.fill: parent
    spacing: 0

    Line {
      id: count
      // No "0 items" while the first list is still being read.
      visible: !(footer.vault.isLoading && footer.vault.items.length === 0)
      text: footer.vault.tn("%1 items", footer.vault.items.length)
        .arg(Commons.I18n.formatNumber(footer.vault.items.length))
        + (footer.vault.syncStatusText !== "" ? " · " : "")
    }

    Line {
      id: status
      visible: footer.vault.syncStatusText !== ""
      text: footer.vault.syncStatusText
      color: footer.failed ? footer.panel.urgent
        : (statusMouse.containsMouse ? footer.panel.fg : footer.panel.dim)

      MouseArea {
        id: statusMouse
        anchors.fill: parent
        hoverEnabled: true
        enabled: !footer.panel.userSyncing
        cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
        onClicked: footer.vault.syncVault()
      }

      PanelToolTip {
        visible: statusMouse.containsMouse
        // `r` syncs from the list only.
        text: footer.vault.activeScreen === "main" ? footer.vault.t("Click to sync now (r)") : footer.vault.t("Click to sync now")
        fontFamily: footer.panel.fontFamily
      }
    }

    // Takes only what the left side leaves, and elides in it.
    Line {
      id: hint
      Layout.fillWidth: true
      Layout.minimumWidth: 0
      Layout.leftMargin: Style.space(12)
      horizontalAlignment: Text.AlignRight
      elide: Text.ElideRight
      // `/` focuses the search box from the list only.
      text: footer.vault.activeScreen === "main" ? footer.vault.t("/ filter · Ctrl+K actions") : footer.vault.t("Ctrl+K actions")
    }
  }
}
