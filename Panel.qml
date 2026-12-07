import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "BitwardenModel.js" as Model
import qs.Commons as Omarchy
import "Russian.js" as Russian

Panel {
  id: root
  moduleName: "io.github.elevate08.qs-bitwarden-cli"
  ipcTarget: "io.github.elevate08.qs-bitwarden-cli"
  manageIpc: false
  // =========================================================================
  // View
  // =========================================================================
  // Everything here draws; the vault (state, commands, timers, IPC) is
  // Service.qml. tests/service-host.test.js enforces that neither side names
  // the other's controls.

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // -------------------------------------------------------------------------
  // View contract
  // -------------------------------------------------------------------------
  // What the vault may ask of a view, via `presenter` or eachView(); it names
  // no control by id (enforced by tests/service-host.test.js).

  // The monitor this copy of the bar is on, for choosing a presenter.
  readonly property string screenName: root.QsWindow && root.QsWindow.window && root.QsWindow.window.screen
    ? String(root.QsWindow.window.screen.name || "") : ""

  function showPopout() { root.controller.show() }
  function hidePopout() { root.controller.hide() }

  // The controls the logic moves the cursor to, by name.
  function fieldFor(name) {
    switch (name) {
      case "search": return searchField
      case "pass": return unlockForm.passwordField
      case "pin": return unlockForm.pinField
      case "email": return emailField
      case "loginPass": return loginPassField
      case "code2fa": return code2faField
      case "deviceCode": return deviceCodeField
      case "sendName": return sendNameField
      case "formName": return formNameField
      case "formPass": return formPassField
      case "pinSetupPin": return pinSetupPinField
      case "fpMaster": return fpMasterField
      case "keyCatcher": return keyCatcher
    }
    return null
  }

  function focusField(name) {
    // Not armed for an SSH request yet: the field is focused when it is.
    if (!root.sshKeysArmed) {
      root.sshDeferredField = name
      sshKeyGuard.forceActiveFocus()
      return
    }
    var field = fieldFor(name)
    if (field) field.forceActiveFocus()
  }

  // SSH requests drawn in the panel itself (the centered card turned off) arm
  // like the card does (SshApprovalScreen.qml): the panel opens while the user
  // may be typing elsewhere, and on a locked vault stray keys and an Enter
  // would submit a wrong PIN or part of another password to the unlock field.
  // Until armed, a guard holds the keyboard and drops every key but Escape; a
  // field the vault asks to focus meanwhile gets focus once armed.
  readonly property int sshArmDelayMs: 800
  readonly property bool sshRequestInPanel: root.opened && !root.vault.sshAgentApprovalPopup
    && (root.vault.sshPrompt !== null || root.vault.sshUnlockRequest !== null)
  property bool sshKeysArmed: true
  property string sshDeferredField: ""

  function rearmSshKeys() {
    if (root.sshRequestInPanel) {
      root.sshKeysArmed = false
      sshArmTimer.restart()
      sshKeyGuard.forceActiveFocus()
      return
    }
    // Nothing on screen to guard any more.
    sshArmTimer.stop()
    var wasArmed = root.sshKeysArmed
    var name = root.sshDeferredField
    root.sshKeysArmed = true
    root.sshDeferredField = ""
    if (!wasArmed && name !== "") root.focusField(name)
  }

  onSshRequestInPanelChanged: rearmSshKeys()

  Connections {
    target: root.vault
    function onSshPromptChanged() { root.rearmSshKeys() }
    function onSshUnlockRequestChanged() { root.rearmSshKeys() }
    function onStatusChanged() { if (root.sshRequestInPanel) root.rearmSshKeys() }
  }

  Timer {
    id: sshArmTimer
    interval: root.sshArmDelayMs
    onTriggered: {
      root.sshKeysArmed = true
      var name = root.sshDeferredField
      root.sshDeferredField = ""
      // Only if nothing else took the keyboard meanwhile.
      if (!sshKeyGuard.activeFocus) return
      if (name !== "") root.focusField(name)
      else if (panel.focusTarget) panel.focusTarget.forceActiveFocus()
    }
  }

  function fieldHasFocus(name) {
    var field = fieldFor(name)
    return !!field && field.activeFocus
  }

  // Desktop test/diagnostic contract: state only, never field contents.
  function focusState() {
    return {
      opened: root.opened,
      visible: panel.visible,
      windowFocused: keyCatcher.Window.active,
      targetFocused: !!panel.focusTarget && panel.focusTarget.activeFocus,
      searchFocused: searchField.activeFocus,
      keysArmed: root.sshKeysArmed,
      method: unlockForm.method,
      passwordFocused: unlockForm.passwordField.activeFocus,
      pinFocused: unlockForm.pinField.activeFocus
    }
  }

  function revealListIndex(index) {
    if (itemsListView) itemsListView.positionViewAtIndex(index, ListView.Contain)
  }

  // Whether a login/unlock field has focus; focusAppropriateField() asks.
  function loginFieldHasFocus() {
    return emailField.activeFocus || loginPassField.activeFocus
      || code2faField.activeFocus || deviceCodeField.activeFocus
      || serverUrlField.activeFocus
      || apiClientIdField.activeFocus || apiClientSecretField.activeFocus
      || apiMasterField.activeFocus
  }

  function unlockFieldHasFocus() {
    return unlockForm.passwordField.activeFocus || unlockForm.pinField.activeFocus
  }

  // Re-point each field at its property with Qt.binding, never assign a value:
  // an imperative `text =` breaks the binding, and the field would keep showing
  // text the property no longer holds. See tests/qml/tst_field_binding.qml.
  function syncLoginFields() {
    code2faField.text = Qt.binding(function() { return root.vault.login2faCode })
    deviceCodeField.text = Qt.binding(function() { return root.vault.loginDeviceCode })
    loginPassField.text = Qt.binding(function() { return root.vault.loginPassword })
    apiMasterField.text = Qt.binding(function() { return root.vault.loginPassword })
    apiClientIdField.text = Qt.binding(function() { return root.vault.loginClientId })
    apiClientSecretField.text = Qt.binding(function() { return root.vault.loginClientSecret })
    // A cleared password takes its "Show password" with it, so the next one
    // typed is not shown in the clear.
    if (!root.vault.loginPassword) eyeBtnLogin.revealed = false
  }

  // Nor does a revealed password outlive the panel.
  onOpenedChanged: if (!root.opened) eyeBtnLogin.revealed = false

  // Leave a second-factor stage for the credentials form.
  function backToCredentials() {
    root.vault.errorMessage = ""
    root.vault.resetEmailLoginSecondFactor()
    root.vault.invalidateEmailLoginPrewarm()
    Qt.callLater(function() { loginPassField.forceActiveFocus() })
  }

  // Master password re-prompt: Bitwarden's per-item flag that asks for the
  // master password before a secret of that item is shown, copied or edited.
  // Every such action goes through the vault's withReprompt(), which runs a
  // flagged item's only after the password is confirmed (RepromptConfirm.qml).
  // Protected: password, TOTP, card number and code, SSN, passport and license
  // numbers, hidden custom fields, notes, attachments, and editing.
  function protect(item, action) {
    root.vault.withReprompt(item, action)
  }

  // Revealing asks; hiding never does.
  function toggleProtectedReveal(key) {
    // A previewed item is opened before anything of it is shown.
    root.vault.engagePreview()
    if (root.vault.isFieldRevealed(key)) root.vault.toggleFieldReveal(key)
    else root.protect(root.vault.detailItem, function() { root.vault.toggleFieldReveal(key) })
  }

  // Copies a protected value of the item on the detail screen. `field` names
  // it as the helper does ("password", "cardNumber", "customField:2"); with the
  // helper it goes from there to the clipboard and not through the panel.
  function copyDetailSecret(field, label) {
    root.vault.copyDetailField(field, label)
  }

  // Enter, `y`, `p` on the detail: a card's number, else a login's password.
  function copyPrimarySecret() {
    if (root.vault.detailIsCard) {
      if (root.vault.detailCard && root.vault.detailCard.number) {
        root.copyDetailSecret("cardNumber", "Card number")
      }
    } else if (root.vault.detailIsLoginLike && root.vault.detailItem && root.vault.detailItem.hasPassword) {
      root.copyDetailSecret("password", "Password")
    }
  }

  function editDetailItem() {
    root.vault.engagePreview()
    var item = root.vault.detailItem
    if (item) root.protect(item, function() { root.vault.startEditItem(item) })
  }

  // The detail screen's letters, from the key catcher and the action palette.
  function runDetailShortcut(lower) {
    if (lower === "y" || lower === "p") {
      root.copyPrimarySecret()
    } else if (lower === "n") {
      if (root.vault.detailIsCard && root.vault.detailCard && root.vault.detailCard.number) {
        root.copyDetailSecret("cardNumber", "Card number")
      }
    } else if (lower === "k") {
      if (root.vault.detailIsCard && root.vault.detailCard && root.vault.detailCard.code) {
        root.copyDetailSecret("cardCode", "Security code")
      }
    } else if (lower === "u" || lower === "c") {
      // `u` copies the identifier, `c` the contact address (both the
      // username on a login).
      if (root.vault.detailIsIdentity && root.vault.detailIdentity) {
        if (lower === "c" && root.vault.detailIdentity.email) {
          root.vault.copyToClipboard(root.vault.detailIdentity.email, "Email")
        } else if (root.vault.detailIdentity.username) {
          root.vault.copyToClipboard(root.vault.detailIdentity.username, "Username")
        }
      } else if (root.vault.detailItem && root.vault.detailItem.username) {
        root.vault.copyToClipboard(root.vault.detailItem.username, "Username")
      }
    } else if (lower === "*") {
      root.vault.toggleFavorite(root.vault.detailItem)
    } else if (lower === "m") {
      root.vault.copyDetailTotp()
    } else if (lower === "e") {
      root.editDetailItem()
    } else if (lower === "v") {
      if (root.vault.primaryRevealKey !== "") root.toggleProtectedReveal(root.vault.primaryRevealKey)
    } else if (lower === "a") {
      root.protect(root.vault.detailItem, function() { root.vault.saveAllAttachments() })
    } else if (lower === "h") {
      root.vault.openHistory()
    } else if (lower === "b" || lower === "q") {
      root.vault.currentScreen = "main"
    }
  }

  // Ctrl+K: the commands of the highlighted row, or of the open item.
  function openActionPalette() {
    actionPalette.openFor()
  }

  // The item the palette was opened for, as the vault holds it now: the
  // list's item with that id, or on the detail screen the open detail if it
  // is still that item; null when a sync removed or replaced it. The open
  // detail is an earlier copy, so it must also agree with the list about the
  // re-prompt: a sync that turned it on must not leave the old answer in use.
  function paletteItem(screen, itemId) {
    if (itemId === "") return null
    var fresh = null
    var list = root.vault.items || []
    for (var i = 0; i < list.length && !fresh; i++) {
      if (list[i] && String(list[i].id) === itemId) fresh = list[i]
    }
    if (!fresh || screen !== "detail") return fresh
    var detail = root.vault.detailItem
    if (!detail || String(detail.id) !== itemId) return null
    if (root.vault.itemNeedsReprompt(fresh) !== root.vault.itemNeedsReprompt(detail)) return null
    return detail
  }

  // Runs a palette action through what its letter, or its field's copy button,
  // runs. `screen` is the one the palette was opened from and `itemId` the
  // item it was opened for: the action runs on that item, never on whatever
  // row or detail is current by now, and does nothing if it is gone.
  function runPaletteAction(action, screen, itemId) {
    var item = root.paletteItem(screen, itemId)
    if (!item) return
    switch (action.id) {
      case "largePassword": root.vault.openLargeType(item, "password", "Password"); return
      case "largeCard": root.vault.openLargeType(item, "cardNumber", "Card number"); return
      case "largeTotp": root.vault.openLargeType(item, "totp", "Verification code"); return
    }
    // A reference names a value without holding it: a plain copy, with no
    // re-prompt and no timed clear.
    if (String(action.id).indexOf("secretRef:") === 0) {
      var uri = Model.secretReferenceUri(item, String(action.id).slice("secretRef:".length), root.vault.items)
      if (uri) root.vault.copySetupSnippet(uri, "bw:// reference")
      return
    }
    if (screen !== "detail") {
      // The list's letters (p u m w e), on this item rather than the cursor's.
      // Its copies close the panel as Enter's does (closeOnCopy), after any
      // re-prompt; the letters themselves leave it open.
      switch (action.id) {
        case "copyPassword": root.vault.copyPassword(item, true); return
        case "copyUsername": root.vault.copyUsername(item, true); return
        case "copyTotp": if (item.hasTotp) root.vault.copyTotpCode(item, true); return
        case "openWebsite": if (item.uris && item.uris.length > 0) root.vault.openUrl(item.uris[0]); return
        case "openDetail": root.vault.openDetail(item); return
        case "openAndArm": root.vault.openAndArm(item); return
        case "toggleFavorite": root.vault.toggleFavorite(item); return
        // The confirmation is on the detail screen.
        case "share": root.vault.openDetail(item); root.vault.prepareShareViaSend(item); return
      }
      return
    }
    // Like x: asks first, and an SSH key has no Delete.
    if (action.id === "delete") {
      if (item.typeCode !== 5) root.vault.showDeleteConfirm = true
      return
    }
    if (action.key) {
      root.runDetailShortcut(action.key)
      return
    }
    switch (action.id) {
      case "share": root.vault.prepareShareViaSend(item); return
      case "openWebsite": if (item.uris && item.uris.length > 0) root.vault.openUrl(item.uris[0]); return
      case "openAndArm": root.vault.openAndArm(item); return
      case "copyPublicKey": root.vault.copyToClipboard(item.publicKey, "Public key", "", "publicKey"); return
      case "copyFingerprint": root.vault.copyToClipboard(item.fingerprint, "Fingerprint", "", "fingerprint"); return
      case "copyCardholder": root.vault.copyToClipboard(root.vault.detailCard ? root.vault.detailCard.cardholderName : "", "Cardholder name"); return
      case "copyCardBrand": root.vault.copyToClipboard(root.vault.detailCard ? root.vault.detailCard.brand : "", "Brand"); return
      case "copyCardExpiry": root.vault.copyToClipboard(root.vault.detailCardExpiry, "Expiry"); return
      case "copyIdentityName": root.vault.copyToClipboard(root.vault.detailIdentityName, "Name"); return
      case "copyCompany": root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.company : "", "Company"); return
      case "copyPhone": root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.phone : "", "Phone"); return
      case "copyAddress": root.vault.copyToClipboard(root.vault.detailIdentityAddress, "Address"); return
      case "copySsn": root.copyDetailSecret("ssn", "SSN"); return
      case "copyPassport": root.copyDetailSecret("passportNumber", "Passport number"); return
      case "copyLicense": root.copyDetailSecret("licenseNumber", "License number"); return
      case "copyNotes": root.copyDetailSecret("notes", "Notes"); return
    }
    if (String(action.id).indexOf("customField:") === 0) {
      var index = Number(String(action.id).slice("customField:".length))
      var fields = item.fields || []
      for (var i = 0; i < fields.length; i++) {
        if (fields[i].index !== index) continue
        // Hidden fields are protected; plain ones are not.
        var modelData = fields[i]
        if (modelData.sensitive) root.copyDetailSecret(action.id, modelData.name)
        else root.vault.copyToClipboard(modelData.value, modelData.name)
        return
      }
    }
  }

  // A value of the open item in large type; the vault asks any re-prompt.
  function showDetailLargeType(key, label) {
    root.vault.openLargeType(root.vault.detailItem, key, label)
  }

  // Whether an item carries the flag, for the lock glyph and masking.
  function asksMasterPassword(item) {
    return !!item && Number(item.reprompt) === 1
  }

  // Enter and the row's key button: a login's password (and its TOTP after),
  // which is protected; anything else opens the item, which is not. Mirrors
  // the vault's handleSmartEnter().
  function smartEnter(item) {
    if (!item) return
    if (Model.isLoginItem(item) && (item.hasPassword !== undefined ? item.hasPassword : Boolean(item.password))) {
      root.protect(item, function() { root.vault.handleSmartEnter(item) })
    } else {
      root.vault.handleSmartEnter(item)
    }
  }

  // Shift+Enter: open the website and arm (or copy) the password; anything
  // that is not such a login does what Enter does.
  function openAndArmOrEnter(item) {
    if (item && !root.vault.openAndArm(item) && root.vault.currentScreen === "main") root.smartEnter(item)
  }

  // Ctrl+C (Control alone) with auto-type on: copy and arm the login Enter
  // acts on -- the open item on the detail screen, else the highlighted row.
  // Through copyPasswordAndArm(), so after any re-prompt. True when it took
  // the key: something was armed, or its prompt shown. The callers say where
  // it may run (the catcher unblocked, a search box with no selection).
  function armAutoTypeFromKey(event) {
    if ((event.modifiers & ~Qt.KeypadModifier) !== Qt.ControlModifier || event.key !== Qt.Key_C) return false
    if (!root.vault.autoTypeEnabled) return false
    var onScreen = root.vault.currentScreen
    var picked = onScreen === "detail" ? root.vault.detailItem
      : (onScreen === "main" ? root.vault.getSelectedItem() : null)
    return Boolean(picked) && root.vault.copyPasswordAndArm(picked)
  }

  // The same guarantee for the unlock, item-form and Send secrets.
  function syncSensitiveFields() {
    syncLoginFields()
    unlockForm.syncFromVault()
    sshApprovalPopup.unlockScreen.syncFromVault()
    formPassField.text = Qt.binding(function() { return root.vault.formPassword })
    formNameField.text = Qt.binding(function() { return root.vault.formName })
    sendNameField.text = Qt.binding(function() { return root.vault.sendFormName })
    sendTextField.text = Qt.binding(function() { return root.vault.sendFormText })
    sendPasswordField.text = Qt.binding(function() { return root.vault.sendFormPassword })
  }

  // Visual styles
  readonly property color fg: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color accent: Commons.Color.accent
  readonly property color dim: Qt.darker(fg, 1.5)
  readonly property color barIconColor: {
    var base = bar ? bar.barForeground : Commons.Color.foreground
    if (root.vault.status === "unlocked") return Commons.Color.accent
    if (root.vault.status === "locked" || root.vault.status === "checking") return base
    return bar ? bar.urgent : Commons.Color.urgent
  }
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // A sync the user asked for, or took over by asking during an automatic
  // one (syncVault()). An automatic sync that succeeds says nothing, so the
  // header stays quiet and the sync button stays usable while one runs.
  readonly property bool userSyncing: root.vault.isSyncing && !root.vault.backgroundSync

  // -------------------------------------------------------------------------
  // Vault host
  // -------------------------------------------------------------------------
  // This widget exists per monitor; `vault` is the shared Service.qml, or a
  // private one when the shell does not provide it (Model.vaultHostDecision()).
  // Never null: until resolved it is the bar's own inert standby vault.
  //
  // A private vault may only mean the shell was slow to publish the service,
  // and with one per monitor a lock on one monitor is not a lock on the
  // others. So a private host keeps asking, slowly, and hands over when the
  // service appears: the private vault is locked (nothing it held crosses
  // over), the view moves to the shared vault, and the private one is retired
  // (see Model.vaultHandOverStep() and handOverVault()).
  property var resolvedVault: null
  readonly property var vault: resolvedVault !== null ? resolvedVault : localVault

  // "pending" until decided, then "shared" or "private".
  property string vaultHost: "pending"
  property double vaultResolveStartedMs: 0

  // The shared service, or null while the shell has not published it.
  function findSharedVault() {
    var host = root.bar ? root.bar.shell : null
    return host && typeof host.serviceFor === "function"
      ? host.serviceFor(root.moduleName) : null
  }

  function resolveVault() {
    if (root.resolvedVault) return
    if (root.vaultResolveStartedMs === 0) root.vaultResolveStartedMs = Date.now()
    var shared = root.findSharedVault()
    var decision = Model.vaultHostDecision(!!shared,
      Date.now() - root.vaultResolveStartedMs, Model.vaultHostTimeoutMs())
    if (decision === "wait") return
    root.resolvedVault = decision === "shared" ? shared : localVault
    root.vaultHost = decision
    root.resolvedVault.attachView(root)
  }

  // Polled: serviceFor() is a call, so nothing notifies a binding.
  Timer {
    id: vaultResolveTimer
    interval: 50
    repeat: true
    running: root.resolvedVault === null && root.vaultHost === "pending"
    triggeredOnStart: true
    onTriggered: root.resolveVault()
  }

  // One poll of the slow lookup. Locking and adopting are two polls apart:
  // the lock runs in the private vault's helper, which retiring would kill.
  function handOverVault() {
    if (root.vaultHost !== "private") return
    var shared = root.findSharedVault()
    var step = Model.vaultHandOverStep(!!shared, {
      busy: localVault.pinentryActive || localVault.authAttemptInFlight(),
      held: localVault.vaultStatePresent() || localVault.isUnlocking,
      locking: localVault.lockRun !== null || localVault.lockQueue.length > 0
    })
    if (step === "wait" || step === "none") return
    // The popout belongs to the vault being left; shown again, it is the
    // shared vault's.
    if (localVault.opened) localVault.close()
    if (step === "lock") {
      localVault.lockVault()
      return
    }
    localVault.detachView(root)
    // Detached, nothing in the private vault runs on its own, but the helpers
    // its start launched do: stop them as an unload does, so the shared
    // vault's SSH agent can take the runtime lock.
    localVault.releaseVaultHelper()
    localVault.applySshAgentEvent({ kind: "enabled", value: false, nowMs: Date.now() })
    root.resolvedVault = shared
    root.vaultHost = "shared"
    // attachView() pushes root.settings first, as onSettingsChanged does.
    shared.attachView(root)
  }

  // Stops once shared: only a private host has anything to hand over.
  Timer {
    id: vaultHandOverTimer
    interval: Model.vaultHandOverPollMs()
    repeat: true
    running: root.vaultHost === "private"
    onTriggered: root.handOverVault()
  }

  onSettingsChanged: if (root.resolvedVault) root.resolvedVault.updateSettings(root.settings)

  // The standby and fallback vault. Inert unless this view attaches to it.
  Service {
    id: localVault
    privateHost: true
  }

  // The bar button and the shell's panel routing call these on the widget.
  function open() { root.vault.open(root) }
  function close() { root.vault.close() }
  function toggle() { root.vault.toggle(root) }

  // Called when another popout replaces this one. If it is this plugin on
  // another monitor, the vault is moving there: close only this copy.
  function closeForPopoutSwitch() {
    root.popoutSwitchClosing = true
    root.hidePopout()
    if (!root.vault.opened) root.vault.close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  // A private vault is this view's child and goes with it; the shared one stays.
  Component.onDestruction: if (root.resolvedVault) root.resolvedVault.detachView(root)

  // The height the main column can have: the panel's cap less the card's own
  // padding and border. A screen sizes its scrolling list from it.
  readonly property real screenHeightBudget:
    panel.fittedContentHeight(Style.space(640), Style.space(640)) - panel.verticalContentInset

  // The setting whose details the keyboard opened (`i`); "" for none.
  property string settingDetailsKey: ""

  // Width reserved for the overlay scrollbar, so it never covers controls at
  // the right edge. Measured from a real scrollbar, with a floor for before it
  // has a size.
  readonly property real scrollGutter:
    Math.max(settingsScrollBar ? settingsScrollBar.implicitWidth : 0, Style.space(10))

  // Scrolls the settings view just enough to show `row`, a row of its column
  // (a category or a setting the keyboard moved to).
  function revealSettingsRow(row) {
    if (!row || !settingsFlick) return
    if (row.y < settingsFlick.contentY) {
      settingsFlick.contentY = Math.max(0, row.y - Style.space(8))
    } else if (row.y + row.height > settingsFlick.contentY + settingsFlick.height) {
      settingsFlick.contentY = Math.min(
        Math.max(0, settingsFlick.contentHeight - settingsFlick.height),
        row.y + row.height - settingsFlick.height + Style.space(8))
    }
  }

  function openDependencies() {
    root.vault.setupDismissed = false
    root.vault.checkDependencies()
    root.vault.currentScreen = "setup"
  }

  // DetailField in the bar's foreground and font.
  component VaultField: DetailField {
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  // FormPickerRow in the bar's foreground and font.
  component PickerRow: FormPickerRow {
    foreground: root.fg
    fontFamily: root.fontFamily
  }

  // Text in the bar's font. Plain: vault values are untrusted and Text would
  // otherwise render markup in them.
  component PanelText: Text {
    textFormat: Text.PlainText
    font.family: root.fontFamily
  }

  // The kit's Button in the bar's font.
  component PanelButton: Button {
    fontFamily: root.fontFamily
  }

  // A paragraph as wide as what it sits in, wrapped at words.
  component PanelNote: PanelText {
    width: parent ? parent.width : 0
    wrapMode: Text.WordWrap
  }

  // The box a value of the open item or a generated one is shown in.
  component ValueBox: BorderSurface {
    radius: Style.cornerRadius
    color: Style.hoverFillFor(root.fg, Commons.Color.accent)
    borderSpec: Border.controlSpec("normal", root.fg, Commons.Color.accent)
  }

  // An item-form caption.
  component FormCaption: PanelText {
    color: root.dim; font.pixelSize: Style.font.caption; font.bold: true
  }

  // An item-form field: a caption over a LineField bound both ways by the
  // caller (`text:` and `onTextChanged:`).
  component FormLine: Column {
    property alias label: formLineCaption.text
    property alias placeholderText: formLineField.placeholderText
    property alias text: formLineField.text
    width: parent ? parent.width : 0
    spacing: Style.space(3)
    FormCaption { id: formLineCaption }
    LineField { id: formLineField; width: parent.width }
  }

  // The same over a SecretField, for values the form keeps masked.
  component FormSecret: Column {
    id: formSecret
    property alias label: formSecretCaption.text
    property alias placeholderText: formSecretField.placeholderText
    property alias text: formSecretField.text
    property string iconFontFamily: root.fontFamily
    width: parent ? parent.width : 0
    spacing: Style.space(3)
    FormCaption { id: formSecretCaption }
    SecretField { id: formSecretField; width: parent.width; iconFontFamily: formSecret.iconFontFamily }
  }

  // A form row: label, optional caption note, and a NumberEntry.
  component NumberRow: Row {
    id: numberRow
    property string label: ""
    property string note: ""
    property int value: 0
    property int from: 0
    property int to: 0
    signal modified(int v)

    width: parent ? parent.width : 0
    spacing: Style.space(10)

    PanelText {
      anchors.verticalCenter: parent.verticalCenter
      width: parent.width - Style.space(170)
      text: numberRow.label
      color: root.fg
      font.pixelSize: Style.font.body
    }
    PanelText {
      anchors.verticalCenter: parent.verticalCenter
      visible: numberRow.note !== ""
      text: numberRow.note
      color: root.dim
      font.pixelSize: Style.font.caption
    }
    NumberEntry {
      anchors.verticalCenter: parent.verticalCenter
      value: numberRow.value
      from: numberRow.from
      to: numberRow.to
      stepSize: 1
      foreground: root.fg
      accent: Commons.Color.accent
      fontFamily: root.fontFamily
      onModified: function(v) { numberRow.modified(v) }
    }
  }

  // A collapsed vault filter at the foot of the list, showing its name and
  // value (three "All"s alone would be ambiguous). The value is clipped, since
  // Ui.Button cannot elide.
  component VaultFilterButton: Button {
    required property string group
    required property string glyph
    required property string name
    required property string value
    required property string shortcut

    // Clip, then neutralize (plainLabel may add a <span>).
    text: Model.plainLabel(name + ": " + Model.clipLabel(value, 20))
    iconText: root.vault.openFilterGroup === group ? "󰅀" : glyph
    selected: root.vault.openFilterGroup === group
    accent: Commons.Color.accent
    fontFamily: root.fontFamily
    fontSize: Style.font.caption
    horizontalPadding: Style.space(10)
    // The full value in the tooltip, neutralized too.
    tooltipText: Model.plainLabel(name + " filter (" + shortcut + "; Alt+" + shortcut.toUpperCase() + " cycles): " + value)
    onClicked: root.vault.toggleFilterGroup(group)
  }

  Component {
    id: shieldIconComp

    // The shell scales this item so its painted bounds fill the bar's icon
    // size, and counts every child in those bounds. So the item is sized to
    // the shield's ink, plus room at the bottom right while a badge shows:
    // the badge sits in that corner instead of being measured off a
    // zero-sized parent (which put it top left and shrank the shield).
    Item {
      id: shieldIcon

      readonly property bool badged: root.vault.missingRequired.length > 0
        || root.vault.status === "locked"
      readonly property rect ink: shieldGlyphMetrics.tightBoundingRect
      readonly property real badgeSize: Math.round(ink.height * 0.55)
      readonly property real overhang: badged ? Math.round(badgeSize * 0.35) : 0

      width: ink.width + overhang
      height: ink.height + overhang

      // Fixes the measured bounds to the item, overhang included.
      Rectangle {
        anchors.fill: parent
        color: "transparent"
      }

      // Constant Base Shield
      TextMetrics {
        id: shieldGlyphMetrics
        font.family: root.fontFamily
        font.pixelSize: Style.bar.iconFont
        text: "󰞀"
      }

      PanelText {
        id: shieldGlyph
        // Ink at the item's top-left corner.
        x: -shieldIcon.ink.x
        y: -(shieldGlyph.baselineOffset + shieldIcon.ink.y)
        text: "󰞀"
        font.pixelSize: Style.bar.iconFont
        color: root.vault.colorizeIcon ? Commons.Color.accent : (bar ? bar.barForeground : Commons.Color.foreground)
        // NativeRendering, like Omarchy's own glyphs; QtRendering fringed the
        // edges with color.
        renderType: Text.NativeRendering
      }

      // Install badge while a required tool is missing; outranks the padlock.
      Item {
        visible: root.vault.missingRequired.length > 0
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: shieldIcon.badgeSize
        height: shieldIcon.badgeSize

        Rectangle {
          anchors.fill: parent
          radius: width / 2
          color: bar ? bar.background : Commons.Color.background
        }

        PanelText {
          anchors.centerIn: parent
          text: "󰐕"
          font.pixelSize: Math.round(shieldIcon.badgeSize * 0.8)
          color: bar ? bar.urgent : Commons.Color.urgent
          renderType: Text.NativeRendering
        }
      }

      // Mini Padlock Badge in Bottom-Right Corner when locked
      Item {
        visible: root.vault.status === "locked" && root.vault.missingRequired.length === 0
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        width: shieldIcon.badgeSize
        height: shieldIcon.badgeSize

        Rectangle {
          anchors.fill: parent
          radius: width / 2
          color: bar ? bar.background : Commons.Color.background
        }

        PanelText {
          anchors.centerIn: parent
          text: "󰌾"
          font.pixelSize: Math.round(shieldIcon.badgeSize * 0.8)
          color: bar ? bar.barForeground : Commons.Color.foreground
          renderType: Text.NativeRendering
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // Bar button
  // -------------------------------------------------------------------------

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    iconComponent: shieldIconComp
    useActiveColor: false
    dimmed: root.vault.status === "unauthenticated" || root.vault.status === "checking"
    tooltipText: {
      // A missing required tool outranks any vault status.
      if (root.vault.missingRequired.length > 0) {
        return "Bitwarden (Click to finish setup)"
      }
      if (root.vault.status === "unlocked") {
        return "Bitwarden (" + (root.vault.items.length > 0 ? root.vault.items.length + " items" : "Unlocked") + ")"
          + (root.vault.liveStatusSummary !== "" ? " · " + root.vault.liveStatusSummary : "")
      }
      if (root.vault.status === "locked") {
        return "Bitwarden (Locked)"
      }
      return "Bitwarden (Not Logged In)"
    }
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) {
        if (root.vault.status === "unlocked") root.vault.lockVault()
        else root.open()
      } else if (buttonCode === Qt.MiddleButton) {
        root.vault.syncVault()
      } else {
        root.toggle()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Panel width
  // -------------------------------------------------------------------------
  // The vault list and an item's detail side by side (the `sideBySide`
  // setting), as Bitwarden desktop draws them, in a panel wide enough for
  // both. Only while unlocked: the lock and login screens keep the compact
  // panel. A screen that cannot fit the split gets the compact layout instead.
  readonly property int compactPanelWidth: Style.space(450)
  readonly property int splitPanelWidth: Style.space(470)
  readonly property bool splitView: root.vault.sideBySide && root.vault.status === "unlocked"
    && panel.fittedContentWidth(root.splitPanelWidth) >= Style.space(440)
  // Half each, less the gaps and divider.
  readonly property int splitGutter: vaultSplit.spacing * 2 + 1
  readonly property int splitListWidth: Math.round((vaultSplit.width - root.splitGutter) * 0.5)
  readonly property int splitDetailWidth: vaultSplit.width - root.splitGutter - root.splitListWidth

  // The view on screen says whether it draws a pane to preview into.
  Binding {
    target: root.vault
    property: "previewPane"
    value: root.splitView
    when: root.opened
    restoreMode: Binding.RestoreNone
  }

  // -------------------------------------------------------------------------
  // Popup window
  // -------------------------------------------------------------------------

  LargeTypeOverlay {
    panel: root
    vault: root.vault
    anchorItem: button
  }

  SshApprovalPopup {
    id: sshApprovalPopup
    panel: root
    vault: root.vault
    anchorItem: button
  }

  // The quickAccess IPC's centered launcher, on this bar's monitor when it
  // presents. The vault keeps it and this panel from showing at once.
  QuickAccessOverlay {
    id: quickAccessOverlay
    panel: root
    vault: root.vault
    anchorItem: button
  }

  SecretApprovalPopup {
    id: secretApprovalPopup
    panel: root
    vault: root.vault
    anchorItem: button
  }

  // Alt+F / Alt+O / Alt+T step the folder, vault scope and type without a
  // drawer (Shift reverses); Ctrl+Alt+<letter> opens that drawer, the same
  // letters as the bare drawer keys. From the search box too, where bare
  // letters are text. Keyed on event.key: Ctrl turns event.text into a
  // control character.
  function cycleFilterFromKey(event) {
    if (root.vault.status !== "unlocked" || root.vault.currentScreen !== "main") return false
    var group = event.key === Qt.Key_F ? "folders"
      : event.key === Qt.Key_O ? "organizations"
      : event.key === Qt.Key_T ? "types" : ""
    if (group === "") return false
    if (event.modifiers & Qt.ControlModifier) {
      root.vault.toggleFilterGroup(group)
      // The catcher drives an open drawer; in the box, the arrows would not.
      if (root.vault.openFilterGroup !== "") keyCatcher.forceActiveFocus()
      return true
    }
    var dir = (event.modifiers & Qt.ShiftModifier) ? -1 : 1
    if (group === "types") {
      root.vault.closeFilterGroup()
      root.vault.cycleCategory(dir)
    } else {
      root.vault.cycleFilter(group, dir)
    }
    return true
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    // The key catcher drives every unlocked screen but the two text-entry
    // ones, and setup (all buttons) outright. The SSH guard first, until an
    // SSH request shown here is armed.
    focusTarget: !root.sshKeysArmed ? sshKeyGuard : (root.vault.currentScreen === "setup" || root.vault.currentScreen === "accounts")
      ? keyCatcher
      : ((root.vault.status === "unlocked"
          && root.vault.currentScreen !== "edit"
          && root.vault.currentScreen !== "pin"
          && root.vault.currentScreen !== "fido"
          && root.vault.currentScreen !== "fingerprint")
        ? keyCatcher
        : (root.vault.status === "unauthenticated"
          ? (root.vault.show2faField ? code2faField : emailField)
          : (unlockForm.focusField ? unlockForm.focusField : keyCatcher)))
    contentWidth: panel.fittedContentWidth(root.splitView ? root.splitPanelWidth : root.compactPanelWidth)
    contentHeight: panel.fittedContentHeight(mainColumn.implicitHeight, Style.space(640) + root.vault.filterDrawerHeight)

    // Our letter shortcuts get the first look: PanelKeyCatcher would consume
    // h/j/k/l (including l, lock) as navigation.
    Item {
      id: shortcutInterceptor
      Keys.onPressed: function(event) {
        // The re-prompt question takes the keyboard; Escape cancels it.
        if (repromptConfirm.shown) {
          if (event.key === Qt.Key_Escape) {
            repromptConfirm.cancel()
            event.accepted = true
          }
          return
        }

        // Escape here, since the catcher is blocked on text-entry screens and
        // would swallow it.
        if (event.key === Qt.Key_Escape && !(event.modifiers & ~Qt.KeypadModifier)) {
          root.vault.handleEscape()
          event.accepted = true
          return
        }

        // Backspace steps back a level in Settings, as Escape does. Only
        // while the catcher has the keys: in a field it deletes.
        if (event.key === Qt.Key_Backspace && !(event.modifiers & ~Qt.KeypadModifier)
            && root.vault.currentScreen === "settings" && !keyCatcher.blocked) {
          root.vault.settingsBack()
          event.accepted = true
          return
        }

        // `i` shows the highlighted setting's details, as hovering its info
        // icon does, and hides them again.
        if (event.key === Qt.Key_I && !(event.modifiers & ~Qt.KeypadModifier)
            && root.vault.currentScreen === "settings" && root.vault.settingsPage !== ""
            && !keyCatcher.blocked) {
          var detailed = root.vault.settingsEntries[root.vault.settingsIndex]
          root.settingDetailsKey = detailed && detailed.details && root.settingDetailsKey !== detailed.key
            ? detailed.key : ""
          event.accepted = true
          return
        }

        // Alt may arrive without text; fall back to the key code for A-Z.
        var t = event.text ? String(event.text).toLowerCase() : ""
        if (!t && event.key >= Qt.Key_A && event.key <= Qt.Key_Z) {
          t = String.fromCharCode(event.key).toLowerCase()
        }

        if ((event.modifiers & Qt.AltModifier) && root.cycleFilterFromKey(event)) {
          event.accepted = true
          return
        }

        if (event.modifiers & Qt.AltModifier) {
          if (t && root.vault.status === "unlocked" && root.vault.runAltShortcut(t)) event.accepted = true
          return
        }

        // Ctrl+K: the action palette for the highlighted row or open item.
        if ((event.modifiers & ~Qt.KeypadModifier) === Qt.ControlModifier && event.key === Qt.Key_K) {
          root.openActionPalette()
          event.accepted = true
          return
        }

        // Shift+Enter, ahead of the catcher's plain Enter.
        if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter)
            && (event.modifiers & ~Qt.KeypadModifier) === Qt.ShiftModifier
            && !keyCatcher.blocked && root.vault.openFilterGroup === ""
            && (root.vault.currentScreen === "main" || root.vault.currentScreen === "detail")) {
          root.openAndArmOrEnter(root.vault.currentScreen === "main"
            ? root.vault.getSelectedItem() : root.vault.detailItem)
          event.accepted = true
          return
        }

        // Ctrl+L: the primary secret in large type.
        if ((event.modifiers & ~Qt.KeypadModifier) === Qt.ControlModifier && event.key === Qt.Key_L) {
          if (!actionPalette.shown) root.vault.showPrimaryLargeType()
          event.accepted = true
          return
        }

        // With auto-type on, Ctrl+C arms the highlighted login. Only while the
        // catcher has the keys: in a field it stays the field's own copy,
        // except in the search box, which arms from its own handler.
        if (!keyCatcher.blocked && root.armAutoTypeFromKey(event)) {
          event.accepted = true
          return
        }

        if (event.modifiers & ~Qt.KeypadModifier) return
        if (!t || root.vault.currentScreen !== "main") return
        if (root.vault.openFilterGroup !== "") return
        if (t !== "h" && t !== "j" && t !== "k" && t !== "l") return
        if (root.vault.runShortcut(t)) event.accepted = true
      }
    }

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      Keys.forwardTo: [shortcutInterceptor]
      blocked: repromptConfirm.shown
        || searchField.activeFocus
        || emailField.activeFocus
        || loginPassField.activeFocus
        || code2faField.activeFocus
        || unlockForm.passwordField.activeFocus
        || unlockForm.pinField.activeFocus
        || (root.vault.currentScreen === "edit")
        || (root.vault.currentScreen === "pin")
        || (root.vault.currentScreen === "fido")
        || (root.vault.currentScreen === "fingerprint")
        || (root.vault.currentScreen === "sends" && root.vault.sendMode === "create")
        || actionPalette.shown

      // Holds the keyboard until an SSH request shown in the panel is armed
      // (see rearmSshKeys()). Escape is left to the dispatch, which denies.
      Item {
        id: sshKeyGuard
        width: 0
        height: 0
        Keys.onPressed: function(event) {
          if (!root.sshKeysArmed && event.key !== Qt.Key_Escape) event.accepted = true
        }
      }

      // Only where the catcher is not blocked; same dispatch as the interceptor.
      onCloseRequested: root.vault.handleEscape()
      onTabRequested: function(direction) {
        if (root.vault.currentScreen === "main") {
          root.vault.cycleCategory(direction)
        } else {
          root.switchPanel(direction)
        }
      }
      onMoveRequested: function(dx, dy) {
        if (root.vault.currentScreen === "sends" && root.vault.sendMode === "list") {
          if (dy !== 0) root.vault.moveSendCursor(dy)
          return
        }
        if (root.vault.currentScreen === "settings") {
          root.vault.settingsMove(dx, dy)
          return
        }
        if (root.vault.currentScreen === "accounts") {
          if (dy !== 0) root.vault.moveAccountCursor(dy)
          return
        }
        // While a filter drawer is open the arrows drive it, not the item list.
        if (root.vault.openFilterGroup !== "" && root.vault.currentScreen === "main") {
          if (dy !== 0) root.vault.moveFilterCursor(dy)
          return
        }
        if (!root.vault.cursorActive) {
          root.vault.cursorActive = true
          return
        }
        if (root.vault.currentScreen === "main") {
          if (dy !== 0) root.vault.moveCursor(dy)
          else if (dx !== 0) root.vault.cycleCategory(dx)
        } else if (root.vault.currentScreen === "detail" && root.splitView) {
          // The list is beside the detail: the arrows walk it, and the
          // detail follows.
          if (dy !== 0) root.vault.browseDetail(dy)
        }
      }
      onActivateRequested: {
        // Pinentry takes the typing: Enter opens it, as it submits a field.
        if (root.vault.status === "locked" && unlockForm.pinentryOffered) {
          unlockForm.submitCurrentMethod()
          return
        }
        if (root.vault.currentScreen === "generator" && root.vault.generatorFeedsForm) {
          root.vault.useGeneratedPassword()
          return
        }
        // Watchtower's Rotate: Enter accepts, copied and saved.
        if (root.vault.currentScreen === "generator" && root.vault.rotationActive) {
          root.vault.acceptRotationPassword(false)
          return
        }
        if (root.vault.currentScreen === "sends" && root.vault.sendMode === "list") {
          if (root.vault.sendIndex < root.vault.sends.length) root.vault.copySendLink(root.vault.sends[root.vault.sendIndex])
          return
        }
        if (root.vault.currentScreen === "settings") {
          root.vault.settingsActivate()
          return
        }
        if (root.vault.currentScreen === "accounts") {
          root.vault.activateAccountRow()
          return
        }
        if (root.vault.openFilterGroup !== "" && root.vault.currentScreen === "main") {
          root.vault.activateFilterOption()
          return
        }
        if (root.vault.currentScreen === "main") {
          root.smartEnter(root.vault.getSelectedItem())
          return
        }
        // The share question takes 1 or 2, not Enter.
        if (root.vault.pendingShare) return
        // Enter copies the item's primary secret, like `y`: a login's password,
        // a card's number. Nothing on notes and identities.
        if (root.vault.currentScreen === "detail") root.copyPrimarySecret()
      }
      // The kit turns x (and Delete) into this signal, never a text key.
      onDeleteRequested: {
        if (root.vault.currentScreen === "sends" && root.vault.sendMode === "list") {
          if (root.vault.sendIndex < root.vault.sends.length) root.vault.deleteSend(root.vault.sends[root.vault.sendIndex])
        } else if (root.vault.currentScreen === "detail") {
          // Asks first (the confirmation banner).
          if (root.vault.detailItem && root.vault.detailItem.typeCode !== 5) root.vault.showDeleteConfirm = true
        }
      }
      onTextKey: function(key) {
        var lower = String(key).toLowerCase()
        if (root.vault.pendingShare && root.vault.currentScreen === "detail") {
          var choice = root.vault.pendingShare.options[Number(lower) - 1]
          if (choice) root.vault.confirmShareViaSend(choice.id)
          return
        }
        if (root.vault.currentScreen === "sends" && root.vault.sendMode === "list") {
          if (lower === "n") root.vault.beginCreateSend()
          else if (lower === "r") root.vault.loadSends()
          return
        }
        if (root.vault.currentScreen === "main") {
          if (lower === "/") searchField.forceActiveFocus()
          else root.vault.runShortcut(lower)
        } else if (root.vault.currentScreen === "detail") {
          root.runDetailShortcut(lower)
        } else if (root.vault.currentScreen === "history") {
          if (lower === "b" || lower === "q") root.vault.closeHistory()
        }
      }

      Column {
        id: mainColumn
        anchors.fill: parent
        spacing: Style.space(12)

        // -------------------------------------------------------------------
        // Header
        // -------------------------------------------------------------------
        PanelHero {
          width: parent.width
          title: "Bitwarden"
          meta: {
            if (root.vault.status === "unlocked") {
              if (root.userSyncing) return "Syncing..."
              if (root.vault.isLoading && root.vault.items.length === 0) return "Loading items..."
              // `bw status` can lag the list; show the count meanwhile.
              // The wide header has room for the sync time too; the compact
              // one leaves it to the footer.
              return (root.vault.userEmail || (root.vault.filteredItems.length + " items"))
                + (root.splitView && root.vault.lastSyncLabel !== "" ? " · Synced " + root.vault.lastSyncLabel : "")
            }
            if (root.vault.status === "locked") return "Vault Locked"
            if (root.vault.status === "checking") return "Checking status..."
            return "Log In"
          }
          foreground: root.fg
          fontFamily: root.fontFamily

          iconComponent: Text {
            textFormat: Text.PlainText
            text: "󰞀"
            color: root.barIconColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }

          trailingControl: Row {
            spacing: Style.space(6)

            // New Item Button
            PanelActionButton {
              visible: root.vault.status === "unlocked"
                && (root.vault.activeScreen === "main" || (root.splitView && root.vault.activeScreen === "detail"))
              iconText: "󰐕"
              tooltipText: "New item (n)"
              fontFamily: root.fontFamily
              onClicked: root.vault.startAddNewItem()
            }

            // Sync Vault Button
            PanelActionButton {
              visible: root.vault.status === "unlocked"
              iconText: "󰑐"
              tooltipText: root.userSyncing ? Russian.translate(Omarchy.I18n.language, "Syncing...") : "Sync vault (r)"
                + (root.vault.lastSyncLabel !== "" ? " · Last synced " + root.vault.lastSyncLabel : "")
              fontFamily: root.fontFamily
              enabled: !root.userSyncing
              onClicked: root.vault.syncVault()
            }

            // Send Button
            PanelActionButton {
              visible: root.vault.status === "unlocked" && root.vault.activeScreen !== "sends"
              iconText: "󰒗"
              tooltipText: "Bitwarden Send (Alt+S)"
              fontFamily: root.fontFamily
              onClicked: root.vault.openSends()
            }

            // Watchtower (vault health) Button
            PanelActionButton {
              visible: root.vault.status === "unlocked" && root.vault.activeScreen !== "watchtower"
              iconText: "󰒃"
              tooltipText: "Vault health (Alt+H)"
              fontFamily: root.fontFamily
              onClicked: root.vault.openWatchtower()
            }

            // Generator Button
            PanelActionButton {
              visible: root.vault.status === "unlocked" && root.vault.activeScreen !== "generator"
              iconText: "󰌆"
              tooltipText: "Password generator (g)"
              fontFamily: root.fontFamily
              onClicked: root.vault.openGenerator()
            }

            // Accounts Button
            PanelActionButton {
              visible: root.vault.activeScreen !== "accounts" && root.vault.activeScreen !== "setup"
                && root.vault.accountsLoaded && (root.vault.accountCount > 1 || root.vault.status !== "unauthenticated")
              iconText: "󰀉"
              tooltipText: Russian.translate(Omarchy.I18n.language, "Accounts")
              fontFamily: root.fontFamily
              onClicked: root.vault.openAccounts()
            }

            // Settings Button
            PanelActionButton {
              visible: root.vault.activeScreen !== "settings" && root.vault.activeScreen !== "setup" && root.vault.activeScreen !== "pin"
              iconText: "󰒓"
              tooltipText: "Settings (s)"
              fontFamily: root.fontFamily
              onClicked: root.vault.openSettings()
            }

            // Lock Vault Button
            PanelActionButton {
              visible: root.vault.status === "unlocked"
              iconText: "󰌾"
              tooltipText: "Lock vault (l)"
              fontFamily: root.fontFamily
              onClicked: root.vault.lockVault()
            }

            // Close Panel Button
            PanelActionButton {
              iconText: "󰅖"
              tooltipText: Russian.translate(Omarchy.I18n.language, "Close (Esc)")
              fontFamily: root.fontFamily
              onClicked: root.close()
            }
          }
        }

        LiveStatusStrip {
          panel: root
          vault: root.vault
        }

        // -------------------------------------------------------------------
        // TOTP follow-up banner
        // -------------------------------------------------------------------
        BorderSurface {
          visible: root.vault.totpFollowupActive && root.vault.totpFollowupItem !== null
          width: parent.width
          implicitHeight: Style.space(42)
          color: Util.alpha(Commons.Color.accent, 0.2)
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.accent, 1)

          Row {
            anchors.fill: parent
            anchors.leftMargin: Style.space(10)
            anchors.rightMargin: Style.space(10)
            spacing: Style.space(8)

            PanelText {
              anchors.verticalCenter: parent.verticalCenter
              text: "󰄬"
              color: Commons.Color.accent
              font.pixelSize: Style.font.body
            }

            Column {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - copyFollowupTotpBtn.width - Style.space(40)
              spacing: 1

              PanelText {
                text: Russian.translate(Omarchy.I18n.language, "Password copied! Press Enter for TOTP")
                color: root.fg
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              PanelText {
                text: root.vault.totpFollowupCode ? ("Code: " + root.vault.totpFollowupCode + " (expires in " + root.vault.totpSecRemaining + "s)") : "Fetching 2FA code..."
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
              }
            }

            PanelButton {
              id: copyFollowupTotpBtn
              anchors.verticalCenter: parent.verticalCenter
              text: Russian.translate(Omarchy.I18n.language, "Copy TOTP (Enter)")
              selected: true
              accent: Commons.Color.accent
              fontSize: Style.font.caption
              onClicked: {
                var item = root.vault.totpFollowupItem
                if (item) root.protect(item, function() { root.vault.copyTotpCode(item) })
                root.vault.totpFollowupActive = false
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // Guided rotation banner (Watchtower's Rotate)
        // -------------------------------------------------------------------
        // On every screen while a rotation is open, so a password that did
        // not save is retried or discarded and never forgotten about; then
        // the confirmation, with the website to change it on.
        BorderSurface {
          id: rotationBanner
          readonly property var saved: root.vault.rotationActive ? null : root.vault.rotationSaved
          visible: root.vault.status === "unlocked" && (root.vault.rotationActive || saved !== null)
          width: parent.width
          implicitHeight: rotationBannerRow.implicitHeight + Style.space(12)
          color: Util.alpha(Commons.Color.accent, 0.2)
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.accent, 1)

          Row {
            id: rotationBannerRow
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            spacing: Style.space(8)

            Column {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - rotationDiscardBtn.width - Style.space(8)
                - (rotationRetryBtn.visible ? rotationRetryBtn.width + Style.space(8) : 0)
                - (rotationOpenBtn.visible ? rotationOpenBtn.width + Style.space(8) : 0)
              spacing: 1

              PanelText {
                width: parent.width
                text: rotationBanner.saved ? "Saved new password for " + rotationBanner.saved.name
                  : "Rotating password for " + root.vault.rotationItemName
                color: root.fg
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                elide: Text.ElideRight
              }

              PanelText {
                width: parent.width
                text: rotationBanner.saved
                  ? "Saved to vault -- old password kept in history (h on the login). Change it on the website now."
                  : root.vault.rotationSaving ? "Saving to vault..."
                  : root.vault.rotationStaged
                  ? "Not saved yet. It is still in the clipboard: Retry save, or Discard. Locking first discards it."
                  : "Generate a password and accept it: it is copied and saved to the vault, the old one kept in history."
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                wrapMode: Text.WordWrap
              }
            }

            // Only after a save that did not go through.
            PanelButton {
              id: rotationRetryBtn
              visible: !rotationBanner.saved && root.vault.rotationStaged && !root.vault.rotationSaving
              anchors.verticalCenter: parent.verticalCenter
              text: Russian.translate(Omarchy.I18n.language, "Retry save")
              selected: true
              accent: Commons.Color.accent
              fontSize: Style.font.caption
              onClicked: root.vault.saveRotation()
            }

            PanelButton {
              id: rotationOpenBtn
              visible: rotationBanner.saved !== null && rotationBanner.saved.url !== ""
              anchors.verticalCenter: parent.verticalCenter
              text: Russian.translate(Omarchy.I18n.language, "Open Site")
              iconText: "󰏌"
              selected: true
              accent: Commons.Color.accent
              fontSize: Style.font.caption
              onClicked: root.vault.openUrl(rotationBanner.saved.url)
            }

            PanelButton {
              id: rotationDiscardBtn
              anchors.verticalCenter: parent.verticalCenter
              text: rotationBanner.saved ? Russian.translate(Omarchy.I18n.language, "Dismiss") : Russian.translate(Omarchy.I18n.language, "Discard")
              fontSize: Style.font.caption
              enabled: rotationBanner.saved !== null || !root.vault.rotationSaving
              onClicked: rotationBanner.saved ? root.vault.dismissRotationSaved() : root.vault.discardRotation()
            }
          }
        }

        // -------------------------------------------------------------------
        // Development helper banner
        // -------------------------------------------------------------------
        // Shown on every screen while an unverified local build signs.
        BorderSurface {
          visible: root.vault.sshAgentHelper.source === "development" && root.vault.activeScreen !== "settings"
          width: parent.width
          implicitHeight: sshDevHelperText.implicitHeight + Style.space(12)
          color: Util.alpha(Commons.Color.urgent, 0.15)
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.urgent, 1)

          Row {
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            spacing: Style.space(8)
            PanelText {
              text: "󰀪"
              color: Commons.Color.urgent
              font.pixelSize: Style.font.body
            }
            PanelText {
              id: sshDevHelperText
              text: Model.sshAgentDevelopmentHelperWarning(root.vault.sshAgentHelper)
              color: root.fg
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
              width: parent.width - Style.space(24)
            }
          }
        }

        // -------------------------------------------------------------------
        // Crash protection banner
        // -------------------------------------------------------------------
        // Shown while the vault helper is unavailable: the vault stays locked,
        // or, with allowVaultWithoutHelper, is held in the shell instead
        // (Service.qml "The vault helper").
        BorderSurface {
          visible: root.vault.vaultHelperWarning !== "" && root.vault.activeScreen !== "settings"
          width: parent.width
          implicitHeight: vaultHelperText.implicitHeight + Style.space(12)
          color: Util.alpha(Commons.Color.urgent, 0.15)
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.urgent, 1)

          // A helper left stopped (Service.qml stopVaultHelper(), or one that
          // could not be used at start) can be tried again.
          MouseArea {
            anchors.fill: parent
            enabled: root.vault.vaultHelperState === "stopped"
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: root.vault.retryVaultHelper()
          }

          Row {
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            spacing: Style.space(8)
            PanelText {
              text: "󰀪"
              color: Commons.Color.urgent
              font.pixelSize: Style.font.body
            }
            PanelText {
              id: vaultHelperText
              text: root.vault.vaultHelperWarning
              color: root.fg
              font.pixelSize: Style.font.bodySmall
              wrapMode: Text.Wrap
              width: parent.width - Style.space(24)
            }
          }
        }

        // -------------------------------------------------------------------
        // SSH signing cooldown banner
        // -------------------------------------------------------------------
        // On every screen, since refused requests arrive while the panel
        // shows something else; carries the only early resume.
        BorderSurface {
          visible: root.vault.sshCooldownStatus.active
          width: parent.width
          implicitHeight: sshCooldownBannerBody.implicitHeight + Style.space(12)
          color: Util.alpha(Commons.Color.urgent, 0.15)
          radius: Style.cornerRadius
          borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.urgent, 1)

          Row {
            anchors.centerIn: parent
            width: parent.width - Style.space(16)
            spacing: Style.space(8)
            PanelText {
              text: "󰀪"
              color: Commons.Color.urgent
              font.pixelSize: Style.font.body
            }
            Column {
              id: sshCooldownBannerBody
              width: parent.width - Style.space(24)
              spacing: Style.space(8)

              PanelText {
                text: root.vault.sshCooldownStatus.message
                color: root.fg
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
                width: parent.width
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Resume Signing Now")
                iconText: "󰐊"
                tooltipText: "End the cooldown; the next signing request asks again"
                fontSize: Style.font.bodySmall
                onClicked: root.vault.resumeSshSigning()
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 0f: BITWARDEN SEND
        // -------------------------------------------------------------------
        PanelFlick {
          id: sendFlick
          visible: root.vault.activeScreen === "sends"
          width: parent.width
          height: Math.min(Style.space(520), sendCol.implicitHeight)
          contentHeight: sendCol.implicitHeight

          Column {
            id: sendCol
            width: sendFlick.width - root.scrollGutter
            spacing: Style.space(10)

            PanelSeparator { width: parent.width }

            Row {
              width: parent.width
              spacing: Style.space(8)

              PanelButton {
                text: root.vault.sendMode === "create" ? Russian.translate(Omarchy.I18n.language, "Back to Sends") : Russian.translate(Omarchy.I18n.language, "Back (Esc)")
                iconText: "󰁍"
                fontSize: Style.font.bodySmall
                onClicked: {
                  if (root.vault.sendMode === "create") { root.vault.sendError = ""; root.vault.sendMode = "list" }
                  else root.vault.currentScreen = "main"
                }
              }

              PanelButton {
                visible: root.vault.sendMode === "list"
                text: Russian.translate(Omarchy.I18n.language, "New Send")
                iconText: "󰐕"
                selected: true
                accent: Commons.Color.accent
                fontSize: Style.font.bodySmall
                onClicked: root.vault.beginCreateSend()
              }

              PanelButton {
                visible: root.vault.sendMode === "list"
                text: Russian.translate(Omarchy.I18n.language, "Refresh")
                iconText: "󰑐"
                iconSpinning: root.vault.sendsLoading
                fontSize: Style.font.bodySmall
                onClicked: root.vault.loadSends()
              }
            }

            PanelNote {
              visible: root.vault.sendError !== ""
              text: root.vault.sendError
              color: root.urgent
              font.pixelSize: Style.font.bodySmall
            }

            // ---------------- list ----------------
            Column {
              visible: root.vault.sendMode === "list"
              width: parent.width
              spacing: Style.space(8)

              PanelNote {
                visible: !root.vault.sendsLoading && root.vault.sends.length === 0
                text: Russian.translate(Omarchy.I18n.language, "No Sends yet. A Send shares a secret through a link that expires on its own -- useful for handing someone a credential without it living in a chat log.")
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }

              PanelText {
                visible: root.vault.sendsLoading
                text: Russian.translate(Omarchy.I18n.language, "Loading Sends...")
                color: root.dim
                font.pixelSize: Style.font.bodySmall
              }

              Repeater {
                model: root.vault.sends

                delegate: BorderSurface {
                  required property var modelData
                  required property int index
                  width: parent.width
                  implicitHeight: sendRowCol.implicitHeight + Style.space(16)
                  radius: Style.cornerRadius
                  readonly property bool cursored: index === root.vault.sendIndex
                  color: cursored ? Style.hoverFillFor(root.fg, Commons.Color.accent) : "transparent"
                  borderSpec: Border.surfaceSpec("menu", "border",
                    cursored ? Commons.Color.accent : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.18), 1)

                  MouseArea {
                    anchors.fill: parent
                    hoverEnabled: true
                    onEntered: root.vault.sendIndex = index
                  }

                  Row {
                    anchors.fill: parent
                    anchors.margins: Style.space(8)
                    spacing: Style.space(8)

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.isFile ? "󰈤" : "󰈙"
                      color: Commons.Color.accent
                      font.pixelSize: Style.font.subtitle
                    }

                    Column {
                      id: sendRowCol
                      width: parent.width - Style.space(110)
                      spacing: Style.space(2)

                      PanelText {
                        width: parent.width
                        text: modelData.name
                        color: root.fg
                        font.pixelSize: Style.font.body
                        font.bold: true
                        elide: Text.ElideRight
                      }

                      Row {
                        spacing: Style.space(6)

                        PanelText {
                          text: Model.sendExpiryLabel(modelData, Date.now())
                          color: Model.sendExpiryLabel(modelData, Date.now()) === "expired" ? root.urgent : root.dim
                          font.pixelSize: Style.font.caption
                        }
                        PanelText {
                          text: "\u00b7 " + Model.sendAccessLabel(modelData)
                          color: root.dim
                          font.pixelSize: Style.font.caption
                        }
                        PanelText {
                          visible: modelData.passwordSet
                          text: "\u00b7 󰌾 password"
                          color: Commons.Color.accent
                          font.pixelSize: Style.font.caption
                        }
                      }
                    }

                    PanelActionButton {
                      anchors.verticalCenter: parent.verticalCenter
                      iconText: "󰆏"
                      tooltipText: "Copy Send link"
                      fontFamily: root.fontFamily
                      onClicked: root.vault.copySendLink(modelData)
                    }

                    PanelActionButton {
                      anchors.verticalCenter: parent.verticalCenter
                      iconText: "󰆴"
                      tooltipText: "Delete this Send"
                      fontFamily: root.fontFamily
                      enabled: !root.vault.sendBusy
                      onClicked: root.vault.deleteSend(modelData)
                    }
                  }
                }
              }
            }

            // ---------------- create ----------------
            Column {
              visible: root.vault.sendMode === "create"
              width: parent.width
              spacing: Style.space(8)

              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "NAME"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: sendNameField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "What is this? (optional)")
                text: root.vault.sendFormName
                onTextChanged: root.vault.sendFormName = text
                enabled: !root.vault.sendBusy
              }

              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "TEXT TO SEND"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: sendTextField
                width: parent.width
                // A shared item's text has several lines, all to be reviewed.
                height: Math.max(implicitHeight, contentHeight + 2 * verticalPadding + Style.space(4))
                placeholderText: Russian.translate(Omarchy.I18n.language, "The secret to share...")
                text: root.vault.sendFormText
                onTextChanged: root.vault.sendFormText = text
                enabled: !root.vault.sendBusy
              }

              Row {
                width: parent.width
                spacing: Style.space(6)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Hide text by default")
                  tooltipText: "The recipient must click to reveal it"
                  selected: root.vault.sendFormHidden
                  accent: Commons.Color.accent
                  fontSize: Style.font.caption
                  onClicked: root.vault.sendFormHidden = !root.vault.sendFormHidden
                }
              }

              NumberRow {
                label: Russian.translate(Omarchy.I18n.language, "Delete after")
                note: "days"
                value: root.vault.sendFormDays
                from: 1
                to: 31
                onModified: function(v) { root.vault.sendFormDays = v }
              }

              NumberRow {
                label: Russian.translate(Omarchy.I18n.language, "Maximum views")
                note: root.vault.sendFormMaxAccess === 0 ? "unlimited" : ""
                value: root.vault.sendFormMaxAccess
                from: 0
                to: 100
                onModified: function(v) { root.vault.sendFormMaxAccess = v }
              }

              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "PASSWORD (OPTIONAL)"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: sendPasswordField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "Recipient must enter this to open the Send...")
                password: true
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                text: root.vault.sendFormPassword
                onTextChanged: root.vault.sendFormPassword = text
                enabled: !root.vault.sendBusy
              }

              PanelButton {
                width: parent.width
                text: root.vault.sendBusy ? Russian.translate(Omarchy.I18n.language, "Creating...") : Russian.translate(Omarchy.I18n.language, "Create Send & Copy Link")
                iconText: root.vault.sendBusy ? "󰑐" : "󰒗"
                iconSpinning: root.vault.sendBusy
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.sendBusy
                onClicked: root.vault.submitCreateSend()
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 0h: ACCOUNTS
        // -------------------------------------------------------------------
        Column {
          visible: root.vault.activeScreen === "accounts"
          width: parent.width
          spacing: Style.space(10)

          PanelSeparator { width: parent.width }

          ScreenIntro {
            panel: root
            width: parent.width
            title: Russian.translate(Omarchy.I18n.language, "Accounts")
            body: "Each account keeps its own sign-in and its own PIN, fingerprint and FIDO2 unlock. "
              + "Only one is unlocked at a time: switching locks the current one."
          }

          Repeater {
            model: root.vault.accountRows
            delegate: Button {
              required property var modelData
              required property int index
              width: parent ? parent.width : 0
              text: modelData.label + (modelData.active ? Russian.translate(Omarchy.I18n.language, "  (current)") : "")
              iconText: modelData.active ? "󰄬" : "󰀄"
              selected: root.vault.accountIndex === index
              accent: Commons.Color.accent
              fontFamily: root.fontFamily
              enabled: root.vault.canChangeAccount()
              onClicked: root.vault.switchAccount(modelData.slot)
            }
          }

          PanelNote {
            visible: root.vault.accountRows.length === 0
            text: Russian.translate(Omarchy.I18n.language, "No accounts yet. Log in to add the first one.")
            color: root.dim
            font.pixelSize: Style.font.bodySmall
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Add Account")
              iconText: "󰐕"
              selected: root.vault.accountIndex === root.vault.accountRows.length
              accent: Commons.Color.accent
              enabled: root.vault.canChangeAccount() && !root.vault.accountsFull
              onClicked: root.vault.beginAddAccount()
            }

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Back")
              iconText: "󰁍"
              onClicked: root.vault.closeAccounts()
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 0e: FINGERPRINT SETUP
        // -------------------------------------------------------------------
        PanelFlick {
          id: fpFlick
          visible: root.vault.activeScreen === "fingerprint"
          width: parent.width
          height: Math.min(Style.space(520), fpCol.implicitHeight)
          contentHeight: fpCol.implicitHeight

          Column {
            id: fpCol
            width: fpFlick.width - root.scrollGutter
            spacing: Style.space(12)

            PanelSeparator { width: parent.width }

            ScreenIntro {
              panel: root
              width: parent.width
              title: Russian.translate(Omarchy.I18n.language, "Enable fingerprint unlock")
              body: "Your master password is already stored encrypted and sealed to this machine; this lets a verified fingerprint open it."

              PanelNote {
                text: "A fingerprint releases no secret: a program running as you while you are logged in can open the stored password without your finger. A PIN or a FIDO2 key cannot be bypassed that way."
                color: root.urgent
                font.pixelSize: Style.font.caption
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(8)

              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "MASTER PASSWORD"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

              LineField {
                id: fpMasterField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "Confirm your master password...")
                password: true
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                text: root.vault.fpSetupMaster
                onTextChanged: root.vault.fpSetupMaster = text
                onAccepted: root.vault.submitFingerprintSetup()
                enabled: !root.vault.fpBusy
              }

              PanelNote {
                visible: root.vault.fpError !== ""
                text: root.vault.fpError
                color: root.urgent
                font.pixelSize: Style.font.bodySmall
              }

              Row {
                width: parent.width
                spacing: Style.space(8)

                PanelButton {
                  text: root.vault.fpBusy ? Russian.translate(Omarchy.I18n.language, "Checking...") : Russian.translate(Omarchy.I18n.language, "Enable")
                  iconText: root.vault.fpBusy ? "󰑐" : "󰈷"
                  iconSpinning: root.vault.fpBusy
                  selected: true
                  accent: Commons.Color.accent
                  enabled: !root.vault.fpBusy
                  onClicked: root.vault.submitFingerprintSetup()
                }

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Cancel")
                  iconText: "󰅖"
                  enabled: !root.vault.fpBusy
                  onClicked: { root.vault.fpError = ""; root.vault.currentScreen = "settings" }
                }
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 0w: WATCHTOWER (vault health), in WatchtowerScreen.qml.
        // -------------------------------------------------------------------
        WatchtowerScreen {
          panel: root
          vault: root.vault
        }

        // -------------------------------------------------------------------
        // SCREEN 0g: FIDO2 SETUP, in FidoSetupScreen.qml.
        // -------------------------------------------------------------------
        FidoSetupScreen {
          panel: root
          vault: root.vault
        }

        // -------------------------------------------------------------------
        // SCREEN 0d: GENERATOR
        // -------------------------------------------------------------------
        PanelFlick {
          id: genFlick
          visible: root.vault.activeScreen === "generator"
          width: parent.width
          height: Math.min(Style.space(520), genCol.implicitHeight)
          contentHeight: genCol.implicitHeight

          Column {
            id: genCol
            width: genFlick.width - root.scrollGutter
            spacing: Style.space(10)

            PanelSeparator { width: parent.width }

            Flow {
              width: parent.width
              spacing: Style.space(8)

              // A rotation (Watchtower's Rotate): accepting the value copies
              // it and saves it to the vault; this one also opens the
              // login's website.
              PanelButton {
                visible: root.vault.rotationActive && !root.vault.generatorFeedsForm
                text: Russian.translate(Omarchy.I18n.language, "Copy, Save & Open Site")
                iconText: "󰏌"
                fontSize: Style.font.bodySmall
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.genBusy && root.vault.genValue !== "" && !root.vault.rotationSaving && !root.vault.rotationStaged
                onClicked: root.vault.acceptRotationPassword(true)
              }

              PanelButton {
                visible: root.vault.rotationActive && !root.vault.generatorFeedsForm
                text: Russian.translate(Omarchy.I18n.language, "Copy & Save (Enter)")
                iconText: "󰆓"
                fontSize: Style.font.bodySmall
                enabled: !root.vault.genBusy && root.vault.genValue !== "" && !root.vault.rotationSaving && !root.vault.rotationStaged
                onClicked: root.vault.acceptRotationPassword(false)
              }

              PanelButton {
                text: root.vault.generatorFeedsForm ? Russian.translate(Omarchy.I18n.language, "Back to item (Esc)") : Russian.translate(Omarchy.I18n.language, "Back (Esc)")
                iconText: "󰁍"
                fontSize: Style.font.bodySmall
                onClicked: root.vault.closeGenerator()
              }

              // Only when opened from the item form: fill its password field
              // and return.
              PanelButton {
                visible: root.vault.generatorFeedsForm
                text: Russian.translate(Omarchy.I18n.language, "Use this password (Enter)")
                iconText: "󰄬"
                fontSize: Style.font.bodySmall
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.genBusy && root.vault.genValue !== ""
                onClicked: root.vault.useGeneratedPassword()
              }
            }

            // Generated value
            ValueBox {
              width: parent.width
              implicitHeight: Style.space(58)

              Row {
                anchors.fill: parent
                anchors.leftMargin: Style.space(12)
                anchors.rightMargin: Style.space(6)
                spacing: Style.space(4)

                PanelText {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(90)
                  text: root.vault.genBusy ? Russian.translate(Omarchy.I18n.language, "Generating...") : (root.vault.genValue || "-")
                  color: Commons.Color.accent
                  font.pixelSize: Style.font.subtitle
                  font.bold: true
                  wrapMode: Text.WrapAnywhere
                  maximumLineCount: 2
                  elide: Text.ElideRight
                }

                PanelActionButton {
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "󰑐"
                  tooltipText: "Regenerate"
                  fontFamily: root.fontFamily
                  enabled: !root.vault.genBusy
                  onClicked: root.vault.regenerate()
                }

                PanelActionButton {
                  anchors.verticalCenter: parent.verticalCenter
                  iconText: "󰆏"
                  tooltipText: root.vault.rotationActive && !root.vault.generatorFeedsForm ? "Copy & save to vault" : Russian.translate(Omarchy.I18n.language, "Copy")
                  fontFamily: root.fontFamily
                  enabled: !root.vault.genBusy && root.vault.genValue !== ""
                  onClicked: root.vault.copyGenerated()
                }
              }
            }

            // Strength meter
            Column {
              width: parent.width
              spacing: Style.space(3)

              readonly property var strength: Model.generatorStrength(root.vault.genOpts)

              Row {
                width: parent.width
                PanelText {
                  text: parent.parent.strength.label
                  color: Commons.Color.accent
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
                Item { width: Style.space(6); height: 1 }
                PanelText {
                  text: "~" + parent.parent.strength.bits + " bits of entropy"
                  color: root.dim
                  font.pixelSize: Style.font.caption
                }
              }

              Rectangle {
                width: parent.width
                height: Style.space(4)
                radius: height / 2
                color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.15)

                Rectangle {
                  width: parent.width * parent.parent.strength.fraction
                  height: parent.height
                  radius: height / 2
                  color: Commons.Color.accent
                }
              }
            }

            PanelSeparator { width: parent.width }

            // Type
            Row {
              width: parent.width
              spacing: Style.space(8)

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Password")
                iconText: "󰌆"
                selected: root.vault.genOpts.type === "password"
                accent: Commons.Color.accent
                fontSize: Style.font.bodySmall
                onClicked: root.vault.setGenOpt("type", "password")
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Passphrase")
                iconText: "󰈚"
                selected: root.vault.genOpts.type === "passphrase"
                accent: Commons.Color.accent
                fontSize: Style.font.bodySmall
                onClicked: root.vault.setGenOpt("type", "passphrase")
              }
            }

            // ---- Password options ----
            Column {
              visible: root.vault.genOpts.type === "password"
              width: parent.width
              spacing: Style.space(8)

              NumberRow {
                label: Russian.translate(Omarchy.I18n.language, "Length")
                value: root.vault.genOpts.length
                from: 5
                to: 128
                onModified: function(v) { root.vault.setGenOpt("length", v) }
              }

              Flow {
                width: parent.width
                spacing: Style.space(6)

                PanelButton {
                  text: "A-Z"
                  selected: root.vault.genOpts.uppercase
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("uppercase", !root.vault.genOpts.uppercase)
                }
                PanelButton {
                  text: "a-z"
                  selected: root.vault.genOpts.lowercase
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("lowercase", !root.vault.genOpts.lowercase)
                }
                PanelButton {
                  text: "0-9"
                  selected: root.vault.genOpts.numbers
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("numbers", !root.vault.genOpts.numbers)
                }
                PanelButton {
                  text: "!@#$%^&*"
                  selected: root.vault.genOpts.special
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("special", !root.vault.genOpts.special)
                }
                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Avoid ambiguous")
                  tooltipText: "Exclude characters that are easy to confuse, such as l, 1, I, O and 0"
                  selected: root.vault.genOpts.ambiguous
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("ambiguous", !root.vault.genOpts.ambiguous)
                }
              }

              NumberRow {
                visible: root.vault.genOpts.numbers
                label: Russian.translate(Omarchy.I18n.language, "Minimum numbers")
                value: root.vault.genOpts.minNumber
                from: 0
                to: 9
                onModified: function(v) { root.vault.setGenOpt("minNumber", v) }
              }

              NumberRow {
                visible: root.vault.genOpts.special
                label: Russian.translate(Omarchy.I18n.language, "Minimum special")
                value: root.vault.genOpts.minSpecial
                from: 0
                to: 9
                onModified: function(v) { root.vault.setGenOpt("minSpecial", v) }
              }
            }

            // ---- Passphrase options ----
            Column {
              visible: root.vault.genOpts.type === "passphrase"
              width: parent.width
              spacing: Style.space(8)

              NumberRow {
                label: Russian.translate(Omarchy.I18n.language, "Number of words")
                value: root.vault.genOpts.words
                from: 3
                to: 20
                onModified: function(v) { root.vault.setGenOpt("words", v) }
              }

              Row {
                width: parent.width
                spacing: Style.space(10)
                PanelText {
                  anchors.verticalCenter: parent.verticalCenter
                  width: parent.width - Style.space(170)
                  text: Russian.translate(Omarchy.I18n.language, "Word separator")
                  color: root.fg
                  font.pixelSize: Style.font.body
                }
                LineField {
                  anchors.verticalCenter: parent.verticalCenter
                  width: Style.space(90)
                  text: root.vault.genOpts.separator
                  onTextChanged: if (text && text !== root.vault.genOpts.separator) root.vault.setGenOpt("separator", text.charAt(0))
                }
              }

              Flow {
                width: parent.width
                spacing: Style.space(6)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Capitalize")
                  selected: root.vault.genOpts.capitalize
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("capitalize", !root.vault.genOpts.capitalize)
                }
                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Include number")
                  selected: root.vault.genOpts.includeNumber
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.setGenOpt("includeNumber", !root.vault.genOpts.includeNumber)
                }
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 0c: PIN SETUP (scrolls: taller than the popup on small displays)
        // -------------------------------------------------------------------
        PanelFlick {
          id: pinFlick
          visible: root.vault.activeScreen === "pin"
          width: parent.width
          height: Math.min(Style.space(520), pinCol.implicitHeight)
          contentHeight: pinCol.implicitHeight

          Column {
            id: pinCol
            width: pinFlick.width - root.scrollGutter
          spacing: Style.space(12)

          PanelSeparator { width: parent.width }

          ScreenIntro {
            panel: root
            width: parent.width
            title: Russian.translate(Omarchy.I18n.language, "Set an unlock PIN")
            body: "Your master password is already stored encrypted and sealed to this machine; this lets the PIN "
              + "open it. Use " + Model.pinRecommendedLength()
              + " digits or more; " + Model.pinMinLength()
              + " is the floor, and every extra digit multiplies an attacker's work by ten."
          }

          Column {
            width: parent.width
            spacing: Style.space(8)

            Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "MASTER PASSWORD"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
            LineField {
              width: parent.width
              placeholderText: Russian.translate(Omarchy.I18n.language, "Confirm your master password...")
              password: true
              inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
              text: root.vault.pinSetupMaster
              onTextChanged: root.vault.pinSetupMaster = text
              enabled: !root.vault.pinBusy
            }

            PanelText {
              text: "PIN"
              // The label turns red too, visible while typing in Confirm.
              color: root.vault.pinSetupWeak ? root.urgent : root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }
            LineField {
              id: pinSetupPinField
              width: parent.width
              placeholderText: Model.pinRecommendedLength() + " digits or more..."
              password: true
              inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
              text: root.vault.pinSetupPin
              onTextChanged: root.vault.pinSetupPin = text.replace(/[^0-9]/g, "")
              enabled: !root.vault.pinBusy
              // A short PIN is allowed but flagged in red.
              accent: root.vault.pinSetupWeak ? root.urgent : Commons.Color.accent
              foreground: root.vault.pinSetupWeak ? root.urgent : root.fg
            }

            PanelNote {
              visible: root.vault.pinSetupWeak
              text: "󰀪  " + Model.pinWeakWarning(root.vault.pinSetupPin)
              color: root.urgent
              font.pixelSize: Style.font.bodySmall
            }

            Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "CONFIRM PIN"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
            LineField {
              width: parent.width
              placeholderText: Russian.translate(Omarchy.I18n.language, "Repeat the PIN...")
              password: true
              inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
              text: root.vault.pinSetupConfirm
              onTextChanged: root.vault.pinSetupConfirm = text.replace(/[^0-9]/g, "")
              onAccepted: root.vault.submitPinSetup()
              enabled: !root.vault.pinBusy
            }

            PanelNote {
              visible: root.vault.pinError !== ""
              text: root.vault.pinError
              color: root.urgent
              font.pixelSize: Style.font.bodySmall
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              PanelButton {
                text: root.vault.pinBusy ? Russian.translate(Omarchy.I18n.language, "Checking...") : Russian.translate(Omarchy.I18n.language, "Save PIN")
                iconText: root.vault.pinBusy ? "󰑐" : "󰄬"
                iconSpinning: root.vault.pinBusy
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.pinBusy
                onClicked: root.vault.submitPinSetup()
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Cancel")
                iconText: "󰅖"
                enabled: !root.vault.pinBusy
                onClicked: { root.vault.pinError = ""; root.vault.currentScreen = "settings" }
              }
            }
          }
                  }
        }

        // -------------------------------------------------------------------
        // SCREEN 0a: SETUP WIZARD (missing dependencies; scrolls)
        // -------------------------------------------------------------------
        PanelFlick {
          id: setupFlick
          visible: root.vault.activeScreen === "setup"
          width: parent.width
          height: Math.min(Style.space(520), setupCol.implicitHeight)
          contentHeight: setupCol.implicitHeight

          Column {
            id: setupCol
            width: setupFlick.width - root.scrollGutter
          spacing: Style.space(12)

          PanelSeparator { width: parent.width }

          ScreenIntro {
            panel: root
            width: parent.width
            title: root.vault.missingRequired.length > 0 ? Russian.translate(Omarchy.I18n.language, "One more step") : Russian.translate(Omarchy.I18n.language, "All set")
            body: root.vault.missingRequired.length > 0
              ? "Install the required tools below; the panel picks them up on its own."
              : "Every required tool is installed. Optional ones add features."
          }

          Repeater {
            // Only rows this machine can act on (no reader, no fingerprint row).
            model: Model.applicableDependencies(root.vault.dependencies)

            delegate: BorderSurface {
              id: depCard
              required property var modelData
              width: parent.width
              implicitHeight: depRow.implicitHeight + Style.space(16)
              radius: Style.cornerRadius
              color: modelData.ready ? "transparent" : Util.alpha(root.urgent, 0.12)
              borderSpec: Border.surfaceSpec("menu", "border",
                modelData.ready ? Commons.Color.accent : root.urgent, 1)

              Row {
                id: depRow
                anchors.fill: parent
                anchors.margins: Style.space(8)
                spacing: Style.space(10)

                PanelText {
                  anchors.verticalCenter: parent.verticalCenter
                  text: modelData.ready ? "󰄬" : (modelData.required ? "󰅖" : "󰋗")
                  color: modelData.ready ? Commons.Color.accent : (modelData.required ? root.urgent : root.dim)
                  font.pixelSize: Style.font.subtitle
                }

                Column {
                  width: parent.width - Style.space(170)
                  spacing: Style.space(2)

                  Row {
                    spacing: Style.space(6)
                    PanelText {
                      text: modelData.label
                      color: root.fg
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      text: modelData.required ? Russian.translate(Omarchy.I18n.language, "required") : Russian.translate(Omarchy.I18n.language, "optional")
                      color: root.dim
                      font.pixelSize: Style.font.caption
                    }
                  }

                  PanelNote {
                    text: modelData.purpose
                    color: root.dim
                    font.pixelSize: Style.font.caption
                  }

                  PanelNote {
                    visible: !!modelData.note
                    text: modelData.note
                    color: root.urgent
                    font.pixelSize: Style.font.caption
                  }

                  // Auto-type needs a key as well as wtype; registering one
                  // is under its setting.
                  PanelNote {
                    visible: depCard.modelData.key === "wtype" && root.vault.autoTypeKeybind.setupNote !== ""
                    text: root.vault.autoTypeKeybind.setupNote
                    color: root.vault.autoTypeKeybind.bound ? root.dim : root.urgent
                    font.pixelSize: Style.font.caption
                  }

                  // A setup row needs more than the package (an enrolled
                  // finger, the PAM stack); only the setup command does that.
                  PanelNote {
                    visible: modelData.setup && modelData.installed && !modelData.ready
                    text: Russian.translate(Omarchy.I18n.language, "Reader stack is installed, but no finger is enrolled yet.")
                    color: root.urgent
                    font.pixelSize: Style.font.caption
                  }
                }

                // One button per row, whichever door this row goes through.
                PanelButton {
                  anchors.verticalCenter: parent.verticalCenter
                  visible: modelData.setup ? !modelData.ready : !modelData.installed
                  text: modelData.setup ? Russian.translate(Omarchy.I18n.language, "Set up") : Russian.translate(Omarchy.I18n.language, "Install")
                  iconText: modelData.setup ? "󰈷" : "󰐕"
                  tooltipText: modelData.setup
                    ? "omarchy setup security fingerprint"
                    : root.vault.installHint([modelData.pkg])
                  fontSize: Style.font.caption
                  onClicked: root.vault.installOne(modelData)
                }
              }
            }
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Re-check")
              iconText: "󰑐"
              fontSize: Style.font.bodySmall
              onClicked: root.vault.checkDependencies()
            }

            // Installs every missing package, optional ones included.
            PanelButton {
              visible: root.vault.installablePackages.length > 0
              text: root.vault.installablePackages.length > 1 ? Russian.translate(Omarchy.I18n.language, "Install all missing") : Russian.translate(Omarchy.I18n.language, "Install")
              iconText: "󰐕"
              selected: true
              accent: Commons.Color.accent
              tooltipText: root.vault.installHint(root.vault.installablePackages)
              fontSize: Style.font.bodySmall
              onClicked: root.vault.installMissing()
            }

            PanelButton {
              text: root.vault.missingRequired.length > 0 ? Russian.translate(Omarchy.I18n.language, "Continue anyway") : Russian.translate(Omarchy.I18n.language, "Done")
              iconText: "󰁍"
              fontSize: Style.font.bodySmall
              onClicked: root.vault.dismissSetup()
            }
          }
                  }
        }

        // -------------------------------------------------------------------
        // SCREEN 0b: SETTINGS (scrolls)
        // -------------------------------------------------------------------
        Column {
          id: settingsScreen
          visible: root.vault.activeScreen === "settings"
          width: parent.width
          spacing: Style.space(10)

          PanelSeparator { width: parent.width }

          // Pinned above the scroll area: where you are, and the way back.
          Item {
            width: parent.width
            height: Style.space(26)

            // An indicator, not a control: Settings, or Settings > its page.
            Row {
              id: settingsTitle
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(6)

              PanelSectionHeader {
                textFormat: Text.PlainText
                anchors.verticalCenter: parent.verticalCenter
                text: root.vault.settingsPageGroup
                  ? Russian.translate(Omarchy.I18n.language, "SETTINGS") + "  ›  " + Russian.translate(Omarchy.I18n.language, root.vault.settingsPageGroup.label).toUpperCase()
                  : Russian.translate(Omarchy.I18n.language, "SETTINGS")
                foreground: root.fg
                fontFamily: root.fontFamily
              }
            }

            Row {
              anchors.right: parent.right
              // Clear of the scrollbar, aligned with the rows below.
              anchors.rightMargin: root.scrollGutter
              anchors.verticalCenter: parent.verticalCenter
              spacing: Style.space(8)

              PanelText {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.vault.settingsFlash !== ""
                text: "󰄬 " + root.vault.settingsFlash
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Back (Esc)")
                iconText: "󰁍"
                tooltipText: root.vault.settingsPage !== "" ? Russian.translate(Omarchy.I18n.language, "Back to all settings (Esc, Backspace)") : Russian.translate(Omarchy.I18n.language, "Close settings (Esc)")
                fontSize: Style.font.bodySmall
                onClicked: root.vault.settingsBack()
              }
            }
          }


          Flickable {
            id: settingsFlick
            width: parent.width
            height: Math.min(Style.space(520), settingsCol.implicitHeight)
            contentWidth: width
            contentHeight: settingsCol.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            ScrollBar.vertical: ScrollBar {
              id: settingsScrollBar
              policy: ScrollBar.AsNeeded
            }

            BitwardenWheelScroll { view: settingsFlick }

            Column {
              id: settingsCol
              // Clear of the overlay scrollbar, reserved unconditionally so
              // rows do not reflow as it appears.
              width: settingsFlick.width - root.scrollGutter
            spacing: Style.space(10)

            Connections {
              target: root.vault
              function onSettingsIndexChanged() {
                root.settingDetailsKey = ""
                root.revealSettingsRow(settingsRepeater.itemAt(root.vault.settingsIndex))
              }
              function onSettingsCategoryIndexChanged() {
                root.revealSettingsRow(settingsCategoryRepeater.itemAt(root.vault.settingsCategoryIndex))
              }
              // A page opens at its top.
              function onSettingsPageChanged() {
                root.settingDetailsKey = ""
                settingsFlick.contentY = 0
              }
            }

            // ---------------- the categories ----------------
            // One row each: what it holds, and its state at a glance. Enter,
            // Right or a click opens its page.
            Repeater {
              id: settingsCategoryRepeater
              model: root.vault.settingsPage === "" ? root.vault.settingsCategories : []

              delegate: Column {
                id: categoryDelegate
                required property var modelData
                required property int index
                width: parent.width
                spacing: Style.space(4)
                readonly property bool cursored: index === root.vault.settingsCategoryIndex
                readonly property string status: root.vault.settingsCategoryStatus(modelData.id)

                Item {
                  width: parent.width
                  implicitHeight: Math.max(categoryTextCol.implicitHeight, Style.space(36))

                  Rectangle {
                    anchors.fill: parent
                    radius: Style.cornerRadius
                    color: categoryMouse.containsMouse ? Style.hoverFill : "transparent"
                  }

                  // Keyboard cursor: the bar the setting rows use.
                  Rectangle {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(3)
                    height: parent.height - Style.space(6)
                    radius: width / 2
                    color: Commons.Color.accent
                    visible: categoryDelegate.cursored
                  }

                  Text {
                    id: categoryIcon
                    textFormat: Text.PlainText
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(22)
                    text: categoryDelegate.modelData.icon
                    color: categoryDelegate.cursored ? Commons.Color.accent : root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.title
                  }

                  Column {
                    id: categoryTextCol
                    anchors.left: categoryIcon.right
                    anchors.leftMargin: Style.space(8)
                    anchors.right: categoryTrail.left
                    anchors.rightMargin: Style.space(12)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)

                    PanelText {
                      width: parent.width
                      text: Russian.translate(Omarchy.I18n.language, categoryDelegate.modelData.label)
                      color: root.fg
                      font.pixelSize: Style.font.body
                    }

                    PanelNote {
                      text: Russian.translate(Omarchy.I18n.language, categoryDelegate.modelData.summary)
                      color: root.dim
                      font.pixelSize: Style.font.caption
                    }
                  }

                  Row {
                    id: categoryTrail
                    anchors.right: parent.right
                    anchors.rightMargin: Style.space(4)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(8)

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: categoryDelegate.status !== ""
                      text: categoryDelegate.status
                      color: categoryDelegate.modelData.id === "about" ? Commons.Color.accent : root.dim
                      font.pixelSize: Style.font.caption
                    }

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      text: "󰅂"
                      color: categoryDelegate.cursored ? Commons.Color.accent : root.dim
                      font.pixelSize: Style.font.body
                    }
                  }

                  MouseArea {
                    id: categoryMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.vault.openSettingsPage(categoryDelegate.modelData.id)
                  }
                }

                PanelSeparator { width: parent.width }
              }
            }

            // ---------------- About: the version, above its one setting ----------------
            Column {
              visible: root.vault.settingsPage === "about"
              width: parent.width
              spacing: Style.space(4)

              PanelSectionHeader {
                textFormat: Text.PlainText
                text: Russian.translate(Omarchy.I18n.language, "VERSION")
                foreground: root.fg
                fontFamily: root.fontFamily
              }

              PanelNote {
                text: Russian.translate(Omarchy.I18n.language, "Plugin: ") + (root.vault.pluginVersionLabel || "checking...")
                color: root.fg
                font.pixelSize: Style.font.bodySmall
              }

              PanelNote {
                text: "bw CLI: " + (root.vault.dependencies && root.vault.dependencies.bwVersion
                  ? root.vault.dependencies.bwVersion : "unknown")
                color: root.fg
                font.pixelSize: Style.font.bodySmall
              }

              PanelNote {
                visible: root.vault.updateAvailableVersion !== ""
                text: Russian.translate(Omarchy.I18n.language, "Update available: ") + root.vault.updateAvailableVersion
                color: Commons.Color.accent
                font.pixelSize: Style.font.bodySmall
                font.bold: true
              }

              // Without a floating terminal helper there is nothing to
              // launch, so the command is shown to run by hand.
              PanelText {
                visible: root.vault.updateAvailableVersion !== "" && !root.vault.pluginUpdateCanLaunch
                width: parent.width
                text: Russian.translate(Omarchy.I18n.language, "Run: ") + root.vault.pluginUpdateCommandText
                color: root.dim
                font.pixelSize: Style.font.caption
                wrapMode: Text.WrapAnywhere
              }

              PanelButton {
                visible: root.vault.updateAvailableVersion !== "" && root.vault.pluginUpdateCanLaunch
                text: Russian.translate(Omarchy.I18n.language, "Update plugin")
                iconText: "󰚰"
                tooltipText: "Runs " + root.vault.pluginUpdateCommandText + " in a terminal"
                fontSize: Style.font.bodySmall
                onClicked: root.vault.runPluginUpdate()
              }

              Item { width: parent.width; height: Style.space(8) }
            }

            // ---------------- the open page's settings ----------------
            Repeater {
              id: settingsRepeater
              model: root.vault.settingsEntries

              delegate: Column {
                id: settingDelegate
                required property var modelData
                required property int index
                width: parent.width
                spacing: Style.space(4)
                readonly property bool cursored: index === root.vault.settingsIndex

                // Inert when its dependency is missing, with the reason shown.
                readonly property bool blocked: root.vault.settingBlocked(modelData)

                Item {
                  width: parent.width
                  implicitHeight: Math.max(settingTextCol.implicitHeight, settingControlRow.implicitHeight, Style.space(32))

                  // Keyboard cursor: a bar in the gutter.
                  Rectangle {
                    anchors.left: parent.left
                    anchors.verticalCenter: parent.verticalCenter
                    width: Style.space(3)
                    height: parent.height - Style.space(6)
                    radius: width / 2
                    color: Commons.Color.accent
                    visible: cursored
                  }

                  Column {
                    id: settingTextCol
                    anchors.left: parent.left
                    anchors.leftMargin: Style.space(10)
                    anchors.right: settingControlRow.left
                    anchors.rightMargin: Style.space(12)
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(2)

                    Row {
                      width: parent.width
                      spacing: Style.space(6)

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        width: Math.min(implicitWidth, parent.width
                          - (settingInfo.visible ? settingInfo.width + parent.spacing : 0))
                        elide: Text.ElideRight
                        text: Russian.translate(Omarchy.I18n.language, modelData.label)
                        color: blocked ? root.dim : root.fg
                        font.pixelSize: Style.font.body
                      }

                      // The rest of what there is to know, on hover or `i`.
                      InfoHint {
                        id: settingInfo
                        anchors.verticalCenter: parent.verticalCenter
                        panel: root
                        details: Russian.translate(Omarchy.I18n.language, modelData.details || "")
                        shown: cursored && root.settingDetailsKey === modelData.key
                        maxWidth: settingsCol.width - Style.space(24)
                      }
                    }

                    PanelNote {
                      // `|| ""`: a setting need not carry a description.
                      text: blocked
                        ? root.vault.settingBlockedReason(modelData)
                        : (Russian.translate(Omarchy.I18n.language, modelData.description || ""))
                          + (root.vault.settingNote(modelData) ? "\n\n" + root.vault.settingNote(modelData) : "")
                      color: root.dim
                      font.pixelSize: Style.font.caption
                    }
                  }

                  Row {
                    id: settingControlRow
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    spacing: Style.space(8)

                    // A blocked row's way forward (fingerprint: Set up), so
                    // its reason is not a dead end.
                    PanelButton {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: blocked && text !== ""
                      text: blocked ? Russian.translate(Omarchy.I18n.language, root.vault.settingSetupLabel(modelData)) : ""
                      iconText: "󰈷"
                      fontSize: Style.font.caption
                      onClicked: root.vault.runSettingSetup(modelData)
                    }

                    ToggleSwitch {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: modelData.type === "bool"
                      checked: modelData.type === "bool" && root.vault.settingValue(modelData)
                      interactive: !blocked
                      foreground: root.fg
                      accent: Commons.Color.accent
                      onToggled: {
                        if (blocked) return
                        // A PIN must be chosen, with the master password.
                        if (modelData.action === "pin") {
                          if (checked) root.vault.disablePinUnlock()
                          else root.vault.beginPinSetup()
                          return
                        }
                        if (modelData.action === "fingerprint") {
                          if (checked) root.vault.forgetFingerprintUnlock()
                          else root.vault.beginFingerprintSetup()
                          return
                        }
                        if (modelData.action === "fido") {
                          if (checked) root.vault.forgetFidoUnlock()
                          else root.vault.beginFidoSetup()
                          return
                        }
                        root.vault.toggleBoolSetting(modelData)
                      }
                    }

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: modelData.type === "int" && !!modelData.unit
                      text: Russian.translate(Omarchy.I18n.language, modelData.unit || "")
                      color: root.dim
                      font.pixelSize: Style.font.caption
                    }

                    NumberEntry {
                      anchors.verticalCenter: parent.verticalCenter
                      visible: modelData.type === "int"
                      value: modelData.type === "int" ? root.vault.settingValue(modelData) : 0
                      from: modelData.min || 0
                      to: modelData.max || 100
                      stepSize: modelData.step || 1
                      foreground: root.fg
                      accent: Commons.Color.accent
                      fontFamily: root.fontFamily
                      onModified: function(v) { root.vault.writeSetting(modelData.key, v, "int") }
                    }
                  }
                }

                PanelText {
                  visible: modelData.type === "int" && root.vault.settingValue(modelData) === 0 && !!modelData.zeroLabel
                  text: (Russian.translate(Omarchy.I18n.language, modelData.zeroLabel || "")) + " -- this is disabled."
                  color: root.urgent
                  font.pixelSize: Style.font.caption
                }

                // The key that runs auto-type, under its setting while it is
                // on (AutoTypeKeybind.qml).
                Loader {
                  width: parent.width
                  active: settingDelegate.modelData.key === "autoTypeEnabled"
                    && root.vault.autoTypeEnabled
                  visible: active
                  sourceComponent: AutoTypeKeybind { panel: root; vault: root.vault }
                }

                PanelSeparator { width: parent.width }
              }
            }

            // ---------------- what a page adds below its settings ----------------
            // Loaders, so a page's block is only built while it is open.

            // The Quick Access key and launcher (QuickAccessKeybind.qml).
            Loader {
              width: parent.width
              active: root.vault.settingsPage === "keys"
              visible: active
              sourceComponent: QuickAccessKeybind { panel: root; vault: root.vault }
            }

            // The SSH agent's status and routing block.
            Loader {
              width: parent.width
              active: root.vault.settingsPage === "sshAgent"
              visible: active
              sourceComponent: SshAgentSettings { panel: root; vault: root.vault }
            }

            // Secret injection's status, note and grants.
            Loader {
              width: parent.width
              active: root.vault.settingsPage === "secretInjection"
              visible: active
              sourceComponent: SecretInjectionSettings { panel: root; vault: root.vault }
            }

            // Fingerprint unlock needs system setup; a blocked row points
            // here.
            Row {
              visible: root.vault.settingsPage === "unlock"
              width: parent.width
              spacing: Style.space(8)

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Dependencies")
                iconText: "󰏗"
                tooltipText: "Check the tools this plugin needs, fingerprint setup among them"
                fontSize: Style.font.bodySmall
                onClicked: root.openDependencies()
              }
            }

            // About: maintenance, then the destructive action, set apart.
            Column {
              visible: root.vault.settingsPage === "about"
              width: parent.width
              spacing: Style.space(10)

              Item { width: parent.width; height: Style.space(8) }

              PanelSectionHeader {
                textFormat: Text.PlainText
                text: Russian.translate(Omarchy.I18n.language, "MAINTENANCE")
                foreground: root.fg
                fontFamily: root.fontFamily
              }

              Row {
                width: parent.width
                spacing: Style.space(8)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Dependencies")
                  iconText: "󰏗"
                  tooltipText: "Check the tools this plugin needs"
                  fontSize: Style.font.bodySmall
                  onClicked: root.openDependencies()
                }
              }

              Item { width: parent.width; height: Style.space(18) }

              PanelSeparator { width: parent.width }

              PanelSectionHeader {
                textFormat: Text.PlainText
                text: Russian.translate(Omarchy.I18n.language, "DANGER ZONE")
                foreground: Commons.Color.urgent
                fontFamily: root.fontFamily
              }

              // Its own row: with the confirmation's buttons it would overflow
              // and elide "Remove Plugin Data".
              Row {
                width: parent.width
                spacing: Style.space(8)

                PanelButton {
                  visible: !root.vault.pluginDataConfirmPending
                  text: Russian.translate(Omarchy.I18n.language, "Remove Plugin Data")
                  iconText: "󰩹"
                  tooltipText: "Clear the keyring entries, learned suggestions and exported public keys this plugin stored"
                  fontSize: Style.font.bodySmall
                  enabled: !root.vault.pluginDataBusy
                  onClicked: root.vault.beginPluginDataRemoval()
                }

                PanelButton {
                  visible: root.vault.pluginDataConfirmPending
                  text: Russian.translate(Omarchy.I18n.language, "Remove Everything")
                  iconText: "󰩹"
                  fontSize: Style.font.bodySmall
                  enabled: !root.vault.pluginDataBusy
                  onClicked: root.vault.beginPluginDataRemoval()
                }

                PanelButton {
                  visible: root.vault.pluginDataConfirmPending
                  text: Russian.translate(Omarchy.I18n.language, "Cancel")
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.cancelPluginDataRemoval()
                }
              }

              // Must run before removal: `omarchy plugin remove` has no
              // uninstall hook.
              PanelNote {
                visible: root.vault.pluginDataConfirmPending
                text: "This clears the stored master password, learned suggestions and exported public keys. "
                  + "Settings and your vault are untouched. It cannot be undone."
                color: root.urgent
                font.pixelSize: Style.font.caption
              }

              PanelNote {
                visible: root.vault.pluginDataFlash !== ""
                text: root.vault.pluginDataFlash
                color: root.fg
                font.pixelSize: Style.font.caption
              }
            }

            PanelNote {
              visible: root.vault.settingsPage === ""
              text: Russian.translate(Omarchy.I18n.language, "Saved in ~/.config/omarchy/shell.json.")
              color: root.dim
              font.pixelSize: Style.font.caption
            }
                    }
          }
        }

        // An SSH request waiting on an unlock, shown above the unlock controls.
        Column {
          // Stays through the key load that follows the unlock.
          visible: !root.vault.sshAgentApprovalPopup && root.vault.sshUnlockRequest !== null
            && (root.vault.status === "locked" || root.vault.sshAgentLoadActive)
          width: parent.width
          spacing: Style.space(6)

          PanelSeparator { width: parent.width }

          PanelText {
            width: parent.width
            text: "󰌆  An SSH key is needed"
            color: Commons.Color.accent
            font.pixelSize: Style.font.body
          }

          SshCaption {
            panel: root
            text: !root.vault.sshUnlockRequest
              ? ""
              : (root.vault.sshUnlockRequest.keyName !== ""
                  ? root.vault.sshUnlockRequest.keyName + " · requested by "
                    + root.vault.sshUnlockRequest.processName
                  // A listing names no key; it asks which keys exist.
                  : root.vault.sshUnlockRequest.processName
                    + " is asking which SSH keys are available")
            color: root.fg
          }

          SshCaption {
            panel: root
            text: root.vault.sshAgentLoadActive
              ? Model.sshAgentLoadingNote()
              : "Unlocking loads your keys. You will still be asked before anything is signed."
          }

          Row {
            width: parent.width
            spacing: Style.space(8)

            PanelButton {
              visible: !root.vault.sshAgentLoadActive
              text: Russian.translate(Omarchy.I18n.language, "Not now")
              iconText: "󰅖"
              tooltipText: "Refuse this request (Esc)"
              fontSize: Style.font.caption
              onClicked: root.vault.denySshRequest()
            }

            PanelText {
              anchors.verticalCenter: parent.verticalCenter
              text: root.vault.sshPromptRemainingSec + "s left"
              color: root.vault.sshPromptRemainingSec <= 5 ? root.urgent : root.dim
              font.pixelSize: Style.font.caption
            }
          }
        }

        // SCREEN: SSH signing approval, in SshApprovalScreen.qml.
        SshApprovalScreen {
          panel: root
          vault: root.vault
          active: !root.vault.sshAgentApprovalPopup && root.vault.activeScreen === "sshApproval"
        }

        // -------------------------------------------------------------------
        // SCREEN 1: LOGIN (unauthenticated)
        // -------------------------------------------------------------------
        Column {
          visible: root.vault.status === "unauthenticated" && root.vault.activeScreen !== "settings" && root.vault.activeScreen !== "setup" && root.vault.activeScreen !== "pin" && root.vault.activeScreen !== "fido" && root.vault.activeScreen !== "fingerprint"
            && root.vault.activeScreen !== "accounts"
          width: parent.width
          spacing: Style.space(12)

          PanelSeparator { width: parent.width }

          // Adding an account: say so, and offer the way back.
          Row {
            visible: root.vault.addingAccount || root.vault.accountCount > 0
            width: parent.width
            spacing: Style.space(8)

            PanelText {
              anchors.verticalCenter: parent.verticalCenter
              width: parent.width - accountBackBtn.width - Style.space(8)
              text: root.vault.addingAccount ? Russian.translate(Omarchy.I18n.language, "Sign in to add another account.") : Russian.translate(Omarchy.I18n.language, "This account is signed out.")
              color: root.dim
              font.pixelSize: Style.font.bodySmall
              elide: Text.ElideRight
            }

            PanelButton {
              id: accountBackBtn
              text: root.vault.addingAccount && root.vault.slotBeforeAdd !== "" ? Russian.translate(Omarchy.I18n.language, "Cancel") : Russian.translate(Omarchy.I18n.language, "Accounts")
              iconText: root.vault.addingAccount && root.vault.slotBeforeAdd !== "" ? "󰅖" : "󰀉"
              fontSize: Style.font.caption
              enabled: root.vault.canChangeAccount()
              onClicked: root.vault.addingAccount && root.vault.slotBeforeAdd !== ""
                ? root.vault.cancelAddAccount() : root.vault.openAccounts()
            }
          }

          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(8)

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Email & Password")
              iconText: "󰇮"
              selected: root.vault.loginMethod === "email"
              fontSize: Style.font.caption
              onClicked: {
                root.vault.invalidateEmailLoginPrewarm()
                root.vault.resetEmailLoginSecondFactor()
                root.vault.loginMethod = "email"
              }
            }

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "API Key")
              iconText: "󰌋"
              selected: root.vault.loginMethod === "apikey"
              fontSize: Style.font.caption
              onClicked: {
                root.vault.invalidateEmailLoginPrewarm()
                root.vault.resetEmailLoginSecondFactor()
                root.vault.loginMethod = "apikey"
              }
            }
          }

          Column {
            visible: root.vault.loginMethod !== "email" || root.vault.loginCredentialsStage
            width: parent.width
            spacing: Style.space(5)

            PanelText {
              text: Russian.translate(Omarchy.I18n.language, "SERVER REGION")
              color: root.dim
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            Row {
              anchors.horizontalCenter: parent.horizontalCenter
              spacing: Style.space(6)

              PanelButton {
                text: "US"
                selected: root.vault.loginServerRegion === "us"
                fontSize: Style.font.caption
                onClicked: root.vault.selectLoginServerRegion("us")
              }

              PanelButton {
                text: "EU"
                selected: root.vault.loginServerRegion === "eu"
                fontSize: Style.font.caption
                onClicked: root.vault.selectLoginServerRegion("eu")
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Custom")
                selected: root.vault.loginServerRegion === "custom"
                fontSize: Style.font.caption
                onClicked: root.vault.selectLoginServerRegion("custom")
              }
            }

            LineField {
              id: serverUrlField
              visible: root.vault.loginServerRegion === "custom"
              width: parent.width
              placeholderText: "https://vault.example.com"
              text: root.vault.loginServerUrl
              onTextChanged: root.vault.loginServerUrl = text
              onTextEdited: {
                root.vault.loginServerUrl = text
                root.vault.resetEmailLoginSecondFactor()
                root.vault.invalidateEmailLoginPrewarm()
              }
            }
          }

          // METHOD A: Email & Password
          Column {
            visible: root.vault.loginMethod === "email"
            width: parent.width
            spacing: Style.space(10)

            Column {
              visible: root.vault.loginCredentialsStage
              width: parent.width
              spacing: Style.space(3)
              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "EMAIL ADDRESS"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: emailField
                width: parent.width
                placeholderText: "you@example.com"
                text: root.vault.loginEmail
                onTextChanged: root.vault.loginEmail = text
                onTextEdited: {
                  root.vault.loginEmail = text
                  root.vault.resetEmailLoginSecondFactor()
                  root.vault.invalidateEmailLoginPrewarm()
                }
                onAccepted: loginPassField.forceActiveFocus()
              }
            }

            Column {
              visible: root.vault.loginCredentialsStage
              width: parent.width
              spacing: Style.space(3)
              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "MASTER PASSWORD"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              Row {
                width: parent.width
                spacing: Style.space(6)
                LineField {
                  id: loginPassField
                  width: parent.width - eyeBtnLogin.width - Style.space(6)
                  placeholderText: Russian.translate(Omarchy.I18n.language, "Master password...")
                  password: !eyeBtnLogin.revealed
                  text: root.vault.loginPassword
                  onTextChanged: root.vault.loginPassword = text
                  onTextEdited: {
                    root.vault.loginPassword = text
                    if (root.vault.show2faField) {
                      root.vault.resetEmailLoginSecondFactor()
                      root.vault.invalidateEmailLoginPrewarm()
                    }
                  }
                  onActiveFocusChanged: {
                    if (activeFocus) root.vault.prepareEmailLogin()
                  }
                  onAccepted: root.vault.show2faField ? code2faField.forceActiveFocus() : root.vault.submitLogin()
                  // Kept from input methods while shown, too.
                  inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                }
                PanelButton {
                  id: eyeBtnLogin
                  property bool revealed: false
                  iconText: revealed ? "󰈉" : "󰈈"
                  tooltipText: revealed ? Russian.translate(Omarchy.I18n.language, "Hide password") : Russian.translate(Omarchy.I18n.language, "Show password")
                  onClicked: revealed = !revealed
                }
              }
            }

            // New-device verification: bw takes this code only from a prompt;
            // see deviceVerificationLoginCommand().
            Column {
              visible: root.vault.showDeviceCodeField
              width: parent.width
              spacing: Style.space(3)

              PanelText {
                text: Russian.translate(Omarchy.I18n.language, "NEW DEVICE VERIFICATION")
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              PanelNote {
                text: Russian.translate(Omarchy.I18n.language, "Bitwarden has not seen this machine before and emailed a code to ")
                  + "your login address. This is asked once per device."
                color: root.dim
                font.pixelSize: Style.font.caption
              }

              LineField {
                id: deviceCodeField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "Code from your email...")
                text: root.vault.loginDeviceCode
                onTextChanged: root.vault.loginDeviceCode = text
                onAccepted: root.vault.submitDeviceVerification()
              }

              PanelButton {
                width: parent.width
                text: root.vault.isLoading ? Russian.translate(Omarchy.I18n.language, "Verifying device...") : Russian.translate(Omarchy.I18n.language, "Verify Device & Unlock")
                iconText: root.vault.isLoading ? "󰑐" : "󰌋"
                iconSpinning: root.vault.isLoading
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.isLoading
                onClicked: root.vault.submitDeviceVerification()
              }

              Row {
                width: parent.width
                spacing: Style.space(6)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Back to credentials")
                  iconText: "󰁍"
                  fontSize: Style.font.caption
                  onClicked: root.backToCredentials()
                }

                // A real terminal can answer anything this path cannot.
                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Use Terminal Instead")
                  iconText: "󰞷"
                  fontSize: Style.font.caption
                  onClicked: root.vault.launchTerminalLogin()
                }
              }
            }

            // bw's method question (asked when several are usable). The pick is
            // sent before any code is typed.
            Column {
              visible: root.vault.show2faMethodPicker
              width: parent.width
              spacing: Style.space(6)

              PanelText {
                text: Russian.translate(Omarchy.I18n.language, "TWO-STEP METHOD")
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              PanelNote {
                text: "Which one do you use for this account? Bitwarden is asked for a code "
                  + "only after you choose, and the choice is remembered for next time."
                color: root.dim
                font.pixelSize: Style.font.caption
              }

              Repeater {
                model: Model.twoFactorMethods()

                Column {
                  width: parent.width
                  spacing: Style.space(2)

                  PanelButton {
                    width: parent.width
                    text: modelData.label
                    iconText: "󰌋"
                    enabled: !root.vault.isLoading
                    onClicked: root.vault.chooseTwoFactorMethod(modelData.method)
                  }

                  PanelNote {
                    text: modelData.hint
                    color: root.dim
                    font.pixelSize: Style.font.caption
                  }
                }
              }

              PanelButton {
                text: Russian.translate(Omarchy.I18n.language, "Back to credentials")
                iconText: "󰁍"
                fontSize: Style.font.caption
                onClicked: root.backToCredentials()
              }
            }

            // Bitwarden tells us whether this account needs a second factor.
            Column {
              visible: root.vault.show2faField
              width: parent.width
              spacing: Style.space(3)

              PanelText {
                text: root.vault.login2faMethodLabel
                  ? "TWO-STEP CODE (" + root.vault.login2faMethodLabel.toUpperCase() + ")"
                  : "TWO-STEP VERIFICATION CODE (2FA)"
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              LineField {
                id: code2faField
                width: parent.width
                placeholderText: "6-digit Authenticator / Email verification code..."
                text: root.vault.login2faCode
                onTextChanged: {
                  root.vault.login2faCode = text
                  root.vault.invalidateEmailLoginPrewarm()
                }
                onAccepted: root.vault.submitLogin()
              }

              Row {
                width: parent.width
                spacing: Style.space(6)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Back to credentials")
                  iconText: "󰁍"
                  fontSize: Style.font.caption
                  onClicked: root.backToCredentials()
                }

                // The only way back to the question once remembered.
                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Change method")
                  iconText: "󰑐"
                  fontSize: Style.font.caption
                  onClicked: {
                    root.vault.invalidateEmailLoginPrewarm()
                    root.vault.reopenTwoFactorMethodPicker()
                  }
                }
              }
            }

            PanelButton {
              // For the stages that use the ordinary login command.
              visible: !root.vault.show2faMethodPicker && !root.vault.showDeviceCodeField
              width: parent.width
              text: root.vault.emailLoginButtonText()
              iconText: root.vault.logoutCleanupFailed ? "󰑐" : ((root.vault.logoutPending || root.vault.isLoading) ? "󰑐" : "󰌋")
              iconSpinning: !root.vault.logoutCleanupFailed && (root.vault.logoutPending || root.vault.isLoading)
              selected: true
              accent: Commons.Color.accent
              enabled: root.vault.logoutCleanupFailed || (!root.vault.logoutPending && !root.vault.isLoading)
              onClicked: root.vault.logoutCleanupFailed ? root.vault.retryLogoutCleanup() : root.vault.submitLogin()
            }
          }

          // METHOD B: API Key
          Column {
            visible: root.vault.loginMethod === "apikey"
            width: parent.width
            spacing: Style.space(10)

            Column {
              width: parent.width
              spacing: Style.space(3)
              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "CLIENT ID"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: apiClientIdField
                width: parent.width
                placeholderText: "user.xxxxxxxx-xxxx-xxxx..."
                text: root.vault.loginClientId
                onTextChanged: root.vault.loginClientId = text
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(3)
              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "CLIENT SECRET"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: apiClientSecretField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "Client secret string...")
                password: true
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                text: root.vault.loginClientSecret
                onTextChanged: root.vault.loginClientSecret = text
              }
            }

            Column {
              width: parent.width
              spacing: Style.space(3)
              Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "MASTER PASSWORD"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
              LineField {
                id: apiMasterField
                width: parent.width
                placeholderText: Russian.translate(Omarchy.I18n.language, "Master password to unlock vault...")
                password: true
                inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                text: root.vault.loginPassword
                onTextChanged: root.vault.loginPassword = text
                onAccepted: root.vault.submitLogin()
              }
            }

            PanelButton {
              width: parent.width
              text: root.vault.logoutCleanupFailed ? "Retry Logout Cleanup" : (root.vault.logoutPending ? "Finishing logout..." : (root.vault.isLoading ? Russian.translate(Omarchy.I18n.language, "Logging in...") : Russian.translate(Omarchy.I18n.language, "Log In with API Key")))
              iconText: root.vault.logoutCleanupFailed ? "󰑐" : ((root.vault.logoutPending || root.vault.isLoading) ? "󰑐" : "󰌋")
              iconSpinning: !root.vault.logoutCleanupFailed && (root.vault.logoutPending || root.vault.isLoading)
              selected: true
              accent: Commons.Color.accent
              enabled: root.vault.logoutCleanupFailed || (!root.vault.logoutPending && !root.vault.isLoading)
              onClicked: root.vault.logoutCleanupFailed ? root.vault.retryLogoutCleanup() : root.vault.submitLogin()
            }
          }

          // The terminal login; prominent when device verification needs it.
          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(6)
            PanelText {
              text: root.vault.loginDeviceVerification
                ? "Device verification needs a terminal:"
                : "Prefer interactive TTY login?"
              color: root.vault.loginDeviceVerification ? Commons.Color.accent : root.dim
              font.pixelSize: Style.font.caption
              font.bold: root.vault.loginDeviceVerification
              anchors.verticalCenter: parent.verticalCenter
            }
            PanelButton {
              text: root.vault.loginDeviceVerification ? Russian.translate(Omarchy.I18n.language, "Finish in Terminal") : Russian.translate(Omarchy.I18n.language, "Launch Terminal")
              iconText: "󰞷"
              selected: root.vault.loginDeviceVerification
              accent: Commons.Color.accent
              fontSize: Style.font.caption
              onClicked: root.vault.launchTerminalLogin()
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 2: LOCKED VIEW (logged in, vault locked)
        // -------------------------------------------------------------------
        Column {
          visible: (root.vault.status === "locked" || root.vault.status === "checking")
            && root.vault.currentScreen !== "settings" && root.vault.currentScreen !== "setup" && root.vault.currentScreen !== "pin" && root.vault.currentScreen !== "fido" && root.vault.currentScreen !== "fingerprint"
            && root.vault.currentScreen !== "accounts"
          width: parent.width
          spacing: Style.space(14)

          PanelSeparator { width: parent.width }

          UnlockForm {
            id: unlockForm
            panel: root
            vault: root.vault
          }

          Row {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(8)

            PanelButton {
              text: root.vault.accountCount > 1 ? Russian.translate(Omarchy.I18n.language, "Switch Account") : Russian.translate(Omarchy.I18n.language, "Add Account")
              iconText: "󰀉"
              tooltipText: root.vault.accountCount > 1
                ? "Unlock another account; each keeps its own unlock methods"
                : "Sign in to another account beside this one"
              fontSize: Style.font.caption
              enabled: root.vault.canChangeAccount()
              onClicked: root.vault.accountCount > 1 ? root.vault.openAccounts() : root.vault.beginAddAccount()
            }

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Log Out")
              iconText: "󰍃"
              tooltipText: "Sign this account out and forget its unlock methods"
              fontSize: Style.font.caption
              onClicked: root.vault.logoutAccount()
            }
          }
        }

        // Search, and the window-title suggestion, over both panes when they
        // are side by side. Shown wherever the list is.
        Column {
          id: vaultSearchBar
          visible: root.vault.status === "unlocked"
            && (root.vault.activeScreen === "main" || (root.splitView && root.vault.activeScreen === "detail"))
          width: parent.width
          spacing: Style.space(8)

          // Search Field
          Row {
            width: parent.width
            spacing: Style.space(6)

            LineField {
              id: searchField
              width: parent.width - quickAccessBtn.width - parent.spacing
                - (root.vault.searchQuery ? clearSearchBtn.width + parent.spacing : 0)
              placeholderText: Russian.translate(Omarchy.I18n.language, "Search or filter (type: has: is:fav folder:)")
              // Bound, never assigned here: an assignment breaks the binding,
              // and a later clear (panel closed, lock) leaves old text behind.
              text: root.vault.searchQuery
              onTextChanged: {
                if (root.vault.searchQuery === text) return
                root.vault.searchQuery = text
                root.vault.selectedIndex = 0
                root.vault.closeFilterGroup()
                root.vault.scheduleFilterRebuild()
              }
              Keys.onPressed: function(event) {
                // Ctrl+C arms the highlighted login: the box has focus when the
                // panel opens, and the catcher never sees a key while it does.
                // Only with nothing selected; a selection's Ctrl+C copies it.
                if (searchField.selectedText === "" && root.armAutoTypeFromKey(event)) {
                  event.accepted = true
                  return
                }
                if ((event.modifiers & Qt.AltModifier) && root.cycleFilterFromKey(event)) {
                  event.accepted = true
                  return
                }
                // Ctrl+K opens the action palette from the box too.
                if ((event.modifiers & ~Qt.KeypadModifier) === Qt.ControlModifier && event.key === Qt.Key_K) {
                  root.openActionPalette()
                  event.accepted = true
                  return
                }
                if ((event.modifiers & ~Qt.KeypadModifier) === Qt.ControlModifier && event.key === Qt.Key_L) {
                  root.vault.showPrimaryLargeType()
                  event.accepted = true
                  return
                }
                // Alt+letter runs the same shortcuts without leaving the box.
                if (!(event.modifiers & Qt.AltModifier)) return
                if (!event.text) return
                if (root.vault.runAltShortcut(String(event.text).toLowerCase())) {
                  event.accepted = true
                }
              }
              Keys.onDownPressed: {
                keyCatcher.forceActiveFocus()
                root.vault.moveCursor(1)
              }
              tabHandler: function() { return searchSuggestionBar.complete() }
              Keys.onReturnPressed: function(event) {
                if (event.modifiers & Qt.ShiftModifier) root.openAndArmOrEnter(root.vault.getSelectedItem())
                else root.smartEnter(root.vault.getSelectedItem())
              }
              Keys.onEnterPressed: function(event) {
                if (event.modifiers & Qt.ShiftModifier) root.openAndArmOrEnter(root.vault.getSelectedItem())
                else event.accepted = false
              }
              // Only while the list is showing: Qt keeps focus on hidden
              // items, so Escape from the item form would close the panel.
              Keys.onEscapePressed: function(event) {
                if (root.vault.currentScreen !== "main") {
                  event.accepted = false   // let it reach the panel's dispatch
                  return
                }
                if (text) root.vault.clearSearch()
                else root.vault.handleEscape()
              }
            }

            PanelActionButton {
              id: clearSearchBtn
              visible: root.vault.searchQuery !== ""
              iconText: "󰅖"
              tooltipText: Russian.translate(Omarchy.I18n.language, "Clear search")
              fontFamily: root.fontFamily
              onClicked: root.vault.clearSearch()
            }

            PanelActionButton {
              id: quickAccessBtn
              anchors.verticalCenter: parent.verticalCenter
              iconText: "\u{F140B}"
              tooltipText: "Open Quick Access spotlight"
              fontFamily: root.fontFamily
              onClicked: root.vault.toggleQuickAccess()
            }
          }

          SearchSuggestionBar {
            id: searchSuggestionBar
            width: parent.width
            panel: root
            vault: root.vault
            field: searchField
          }

          // The search's filter tokens (type:, folder:, org:, has:, is:fav),
          // each a chip whose click takes its token out of the text.
          Flow {
            id: searchTokenChips
            visible: root.vault.searchParsed.tokens.length > 0
            width: parent.width
            spacing: Style.space(6)

            Repeater {
              model: root.vault.searchParsed.tokens

              delegate: BorderSurface {
                required property var modelData
                required property int index
                implicitWidth: searchChipText.implicitWidth + Style.space(16)
                implicitHeight: Style.space(22)
                radius: height / 2
                color: searchChipMouse.containsMouse ? Style.hoverFillFor(root.fg, Commons.Color.accent) : Style.selectedFillFor(root.fg, Commons.Color.accent)
                borderSpec: Border.controlSpec("normal", Commons.Color.accent, Commons.Color.accent)

                PanelText {
                  id: searchChipText
                  anchors.centerIn: parent
                  text: modelData.label + "  \u00D7"
                  color: Commons.Color.accent
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }

                MouseArea {
                  id: searchChipMouse
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  // Taking the token out rebuilds this chip away mid-handler,
                  // so the field is held before it goes.
                  onClicked: {
                    var field = searchField
                    root.vault.removeSearchToken(index)
                    field.forceActiveFocus()
                  }
                }
              }
            }
          }

          // Contextual Suggestion Banner
          BorderSurface {
            visible: Boolean(root.vault.suggestedItems.length > 0 && !root.vault.suggestionsDismissed && root.vault.searchQuery.trim() === "" && root.vault.detectedContext && root.vault.detectedContext.displayName)
            width: parent.width
            implicitHeight: Style.space(28)
            radius: Style.cornerRadius
            color: Style.selectedFillFor(root.fg, Commons.Color.accent)
            borderSpec: Border.controlSpec("normal", Commons.Color.accent, Commons.Color.accent)

            // A RowLayout, so the label (a window title) takes whatever width
            // is left.
            RowLayout {
              anchors.fill: parent
              anchors.leftMargin: Style.space(8)
              anchors.rightMargin: Style.space(6)
              spacing: Style.space(6)

              PanelText {
                Layout.alignment: Qt.AlignVCenter
                text: "󰌠"
                color: Commons.Color.accent
                font.pixelSize: Style.font.bodySmall
              }

              PanelText {
                Layout.alignment: Qt.AlignVCenter
                Layout.fillWidth: true
                // "Title", not "site": a page writes its own title, so this
                // names what the title says, never a verified address.
                text: Russian.translate(Omarchy.I18n.language, "Matches window title: ") + (root.vault.detectedContext ? root.vault.detectedContext.displayName : "active window")
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
                elide: Text.ElideRight
              }

              PanelActionButton {
                Layout.alignment: Qt.AlignVCenter
                iconText: "󰅖"
                tooltipText: "Dismiss suggestion"
                fontFamily: root.fontFamily
                size: Style.space(18)
                fontSize: Style.font.caption
                onClicked: {
                  root.vault.suggestionsDismissed = true
                  root.vault.rebuildFilter()
                }
              }
            }
          }

          PanelSeparator { width: parent.width }
        }

        // -------------------------------------------------------------------
        // SCREENS 3 + 4: the vault list and an item's detail. Side by side
        // with root.splitView, as Bitwarden desktop draws them; otherwise the
        // detail replaces the list.
        // -------------------------------------------------------------------
        Row {
          id: vaultSplit
          visible: root.vault.status === "unlocked"
            && (root.vault.activeScreen === "main" || root.vault.activeScreen === "detail")
          width: parent.width
          spacing: root.splitView ? Style.space(8) : 0
          // -------------------------------------------------------------------
          // SCREEN 3: ITEM LIST
          // -------------------------------------------------------------------
          Column {
            id: vaultListColumn
            // Beside the detail too, when there is room for both.
            visible: root.vault.activeScreen === "main" || root.splitView
            width: root.splitView ? root.splitListWidth : parent.width
            spacing: Style.space(8)

            // Item List View (Fast Virtualized ListView with Delegate Recycling)
            Item {
              width: parent.width
              // Both leave the footer and suggestion pills their room, so the
              // panel stays inside its height.
              height: (root.splitView ? Style.space(342) : Style.space(286))
                - (searchSuggestionBar.visible ? searchSuggestionBar.height + vaultSearchBar.spacing : 0)

              ListView {
                id: itemsListView
                anchors.fill: parent
                clip: true
                model: root.vault.filteredItems
                spacing: Style.space(4)
                boundsBehavior: Flickable.StopAtBounds
                reuseItems: true
                currentIndex: root.vault.selectedIndex
                ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

                BitwardenWheelScroll { view: itemsListView }

                // One quick-action button's width, for the rows that have
                // not built theirs.
                PanelActionButton { id: rowButtonProbe; visible: false }

                delegate: BorderSurface {
                  id: itemRow
                  required property var modelData
                  required property int index

                  readonly property var itemData: modelData
                  readonly property bool isSelected: root.vault.cursorActive && root.vault.selectedIndex === index
                  readonly property bool isHovered: rowMouseArea.containsMouse

                  // Which quick-action buttons the row has. Only the selected
                  // or hovered row builds them, so the name is given the room
                  // they take from this count and does not move when they
                  // appear. View / Edit is on every row.
                  readonly property bool canCopyPassword: itemData.typeCode !== 5 && itemData.hasPassword
                  readonly property bool canArm: root.vault.autoTypeEnabled && Model.isLoginItem(itemData) && itemData.hasPassword
                  readonly property bool canCopyUsername: itemData.typeCode !== 5 && itemData.username !== ""
                  readonly property bool canCopyTotp: itemData.typeCode !== 5 && itemData.hasTotp
                  readonly property bool canOpenUrl: itemData.typeCode !== 5 && Boolean(itemData.uris) && itemData.uris.length > 0
                  readonly property int actionButtonCount: 1 + (canCopyPassword ? 1 : 0) + (canArm ? 1 : 0)
                    + (canCopyUsername ? 1 : 0) + (canCopyTotp ? 1 : 0) + (canOpenUrl ? 1 : 0)
                  readonly property real actionButtonsWidth: actionButtonCount * rowButtonProbe.implicitWidth
                    + (actionButtonCount - 1) * Style.space(4)

                  width: ListView.view.width - root.scrollGutter
                  implicitHeight: Style.space(46)
                  radius: Style.cornerRadius
                  color: isSelected
                    ? Style.selectedFillFor(root.fg, Commons.Color.accent)
                    : (isHovered ? Style.hoverFillFor(root.fg, Commons.Color.accent) : "transparent")
                  borderSpec: isSelected
                    ? Border.controlSpec("selected", root.fg, Commons.Color.accent)
                    : Border.none()

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(10)
                    anchors.rightMargin: Style.space(8)
                    spacing: Style.space(10)

                    // Website icon or type glyph, spinning while the row is
                    // being saved.
                    ItemIcon {
                      anchors.verticalCenter: parent.verticalCenter
                      item: itemData
                      pending: Boolean(itemData.pending)
                      showWebsiteIcons: root.vault.showWebsiteIcons
                      serverUrl: root.vault.accountServer
                      color: itemData.favorite ? Commons.Color.accent : root.fg
                      pendingColor: root.dim
                      fontFamily: root.fontFamily
                      size: Style.space(24)
                      glyphSize: Style.font.title
                    }

                    // Labels (Title + Subtitle + Org Tag)
                    Column {
                      anchors.verticalCenter: parent.verticalCenter
                      // Beside the detail the buttons are not drawn, so
                      // they take no room from the name.
                      width: parent.width - Style.space(24)
                        - (root.splitView ? 0 : itemRow.actionButtonsWidth) - Style.space(28)
                      spacing: Style.space(1)

                      Row {
                        spacing: Style.space(4)
                        width: parent.width

                        PanelText {
                          text: itemData.name
                          color: root.fg
                          font.pixelSize: Style.font.body
                          font.bold: true
                          elide: Text.ElideRight
                          width: Math.min(implicitWidth, parent.width
                            - (itemData.favorite ? Style.space(16) : 0)
                            - (root.asksMasterPassword(itemData) ? Style.space(18) : 0)
                            - (itemData.hasAttachments ? Style.space(18) : 0))
                        }

                        Text {
                          textFormat: Text.PlainText
                          visible: itemData.favorite
                          text: "★"
                          color: Commons.Color.accent
                          font.pixelSize: Style.font.bodySmall
                          anchors.verticalCenter: parent.verticalCenter
                        }

                        // Asks for the master password before its secrets.
                        PanelText {
                          visible: root.asksMasterPassword(itemData)
                          text: "\u{F033E}"
                          color: root.dim
                          font.pixelSize: Style.font.bodySmall
                          anchors.verticalCenter: parent.verticalCenter
                        }

                        // Attachments badge; names are in the detail view.
                        PanelText {
                          visible: Boolean(itemData.hasAttachments)
                          text: "󰏢"
                          color: root.dim
                          font.pixelSize: Style.font.bodySmall
                          anchors.verticalCenter: parent.verticalCenter
                        }
                      }

                      Row {
                        spacing: Style.space(4)
                        width: parent.width

                        PanelText {
                          visible: Boolean(itemData.isSuggested)
                          text: root.vault.learnedIds[itemData.id] ? "󰐾 Suggested" : "󰌠 Suggested"
                          color: Commons.Color.accent
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }

                        PanelText {
                          visible: Boolean(itemData.organizationId)
                          text: "󰓹 Org"
                          color: Commons.Color.accent
                          font.pixelSize: Style.font.caption
                          font.bold: true
                        }

                        PanelText {
                          text: itemData.subtitle || Model.itemTypeLabel(itemData.typeCode)
                          color: root.dim
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                          // Only what it needs, so the folder tag keeps its place.
                          width: Math.min(implicitWidth,
                            parent.width
                              - (itemData.organizationId ? Style.space(40) : 0)
                              - (itemData.isSuggested ? Style.space(75) : 0)
                              - (rowFolderTag.visible ? Style.space(90) : 0))
                        }

                        PanelText {
                          id: rowFolderTag
                          // Only worth showing when it is not already implied by the filter.
                          // Not beside the detail, which names it: the pane is
                          // too narrow for it and the username both.
                          visible: Boolean(itemData.folderId) && root.vault.selectedFolder === "all" && !root.splitView
                          text: "· 󰉋 " + Model.folderName(root.vault.folders, itemData.folderId)
                          color: Qt.darker(root.dim, 1.1)
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                          width: Math.min(implicitWidth, Style.space(90))
                        }
                      }
                    }

                    // Quick Action Buttons: built for the selected or hovered
                    // row only. Hidden on every row they cost about 1 ms a row.
                    Loader {
                      id: actionButtonsRow
                      anchors.verticalCenter: parent.verticalCenter
                      // Not beside the detail: the pane is too narrow for
                      // them, and the detail has every copy button.
                      active: (isSelected || isHovered) && !root.splitView
                      visible: active

                      sourceComponent: Row {
                        spacing: Style.space(4)

                        PanelActionButton {
                          visible: itemRow.canCopyPassword
                          iconText: "󰌆"
                          tooltipText: "Copy password (Enter / y)"
                          fontFamily: root.fontFamily
                          onClicked: root.smartEnter(itemData)
                        }

                        // Re-prompt first, inside copyPasswordAndArm().
                        PanelActionButton {
                          visible: itemRow.canArm
                          iconText: ""
                          tooltipText: "Copy password and arm auto-type (Ctrl+C)"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.copyPasswordAndArm(itemRow.itemData)
                        }

                        PanelActionButton {
                          visible: itemRow.canCopyUsername
                          iconText: ""
                          tooltipText: "Copy username (u)"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.copyUsername(itemData)
                        }

                        PanelActionButton {
                          visible: itemRow.canCopyTotp
                          iconText: "󰥔"
                          tooltipText: "Copy TOTP code (m)"
                          fontFamily: root.fontFamily
                          onClicked: root.protect(itemData, function() { root.vault.copyTotpCode(itemData) })
                        }

                        PanelActionButton {
                          iconText: "󰏫"
                          tooltipText: itemData.typeCode === 5 ? "View public key" : "View / Edit item (e)"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.openDetail(itemData)
                        }

                        PanelActionButton {
                          visible: itemRow.canOpenUrl
                          iconText: "󰖟"
                          tooltipText: "Open URL (w)"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.openUrl(itemData.uris[0])
                        }
                      }
                    }
                  }

                  MouseArea {
                    id: rowMouseArea
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    propagateComposedEvents: true
                    onClicked: function(mouse) {
                      // This area is drawn over the row, buttons included: a
                      // click on a button is passed down (propagateComposedEvents)
                      // instead of opening the item. One in the gaps between
                      // them opens it, like the rest of the row.
                      if (actionButtonsRow.item) {
                        var at = rowMouseArea.mapToItem(actionButtonsRow.item, mouse.x, mouse.y)
                        var hit = actionButtonsRow.item.childAt(at.x, at.y)
                        if (hit && hit.visible) {
                          mouse.accepted = false
                          return
                        }
                      }
                      root.vault.cursorActive = true
                      root.vault.openFilterGroup = ""
                      root.vault.selectedIndex = index
                      root.vault.openDetail(itemData)
                    }
                  }
                }
              }

              // Empty state overlay
              Item {
                visible: root.vault.filteredItems.length === 0
                anchors.fill: parent

                Column {
                  anchors.centerIn: parent
                  spacing: Style.space(6)

                  PanelText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.vault.isLoading && root.vault.items.length === 0 ? "󰑐" : (root.vault.items.length === 0 ? "󰞀" : "󰍡")
                    color: root.dim
                    font.pixelSize: Style.space(36)
                    RotationAnimation on rotation {
                      running: root.vault.isLoading && root.vault.items.length === 0
                      from: 0
                      to: 360
                      duration: 900
                      loops: Animation.Infinite
                    }
                  }

                  PanelText {
                    anchors.horizontalCenter: parent.horizontalCenter
                    text: root.vault.isLoading && root.vault.items.length === 0
                      ? "Loading items..."
                      : root.vault.emptyListMessage()
                    color: root.dim
                    font.pixelSize: Style.font.body
                  }
                }
              }
            }

          }

          // The divider between the panes.
          Rectangle {
            visible: root.splitView
            width: 1
            height: vaultListColumn.height
            color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)
          }

          // -------------------------------------------------------------------
          // SCREEN 4: ITEM DETAIL
          // -------------------------------------------------------------------
          Column {
            id: vaultDetailColumn
            visible: root.vault.activeScreen === "detail"
              || (root.splitView && root.vault.activeScreen === "main" && root.vault.previewing)
            width: root.splitView ? root.splitDetailWidth : parent.width
            // Level with the list beside it.
            height: root.splitView ? vaultListColumn.height : implicitHeight
            spacing: Style.space(12)

            // Back and actions. A Flow, since the suggestion button appears at
            // runtime and the panel can be narrower than asked; it wraps rather
            // than pushing Delete off the edge.
            Flow {
              width: parent.width
              spacing: Style.space(8)

              PanelButton {
                // A preview has nothing to close.
                visible: !root.vault.previewing
                // Short, like the Sends screen's. Beside the list it closes the
                // pane, and is icon-only like the others: the pane is too
                // narrow for their labels on one line.
                text: root.splitView ? "" : Russian.translate(Omarchy.I18n.language, "Back (Esc)")
                iconText: root.splitView ? "󰅖" : "󰁍"
                tooltipText: root.splitView ? Russian.translate(Omarchy.I18n.language, "Close (Esc)") : ""
                fontSize: Style.font.bodySmall
                onClicked: root.vault.currentScreen = "main"
              }

              PanelButton {
                visible: Boolean(root.vault.detectedContext && root.vault.detectedContext.displayName && root.vault.detailItem && root.vault.detailItem.typeCode !== 5)
                readonly property bool pinned: Boolean(root.vault.detailItem
                  && Model.isAssociated(root.vault.associations, root.vault.detectedContext, root.vault.detailItem.id))
                text: root.splitView ? "" : (pinned ? Russian.translate(Omarchy.I18n.language, "Suggested here") : Russian.translate(Omarchy.I18n.language, "Suggest here"))
                iconText: pinned ? "󰐾" : "󰐽"
                selected: pinned
                accent: Commons.Color.accent
                // Window titles are untrusted; tooltips auto-detect markup.
                tooltipText: Model.plainLabel((pinned ? "Stop suggesting this for " : "Always suggest this for ")
                  + (root.vault.detectedContext ? root.vault.detectedContext.displayName : ""))
                fontSize: Style.font.bodySmall
                onClicked: root.vault.toggleAssociation(root.vault.detailItem)
              }

              // Previous passwords, as Bitwarden's own clients offer them.
              PanelButton {
                visible: root.vault.detailHistoryCount > 0
                text: root.splitView ? "" : "Password history (" + root.vault.detailHistoryCount + ")"
                iconText: "󰋚"
                tooltipText: root.splitView ? "Password history (" + root.vault.detailHistoryCount + ") (h)" : ""
                fontSize: Style.font.bodySmall
                onClicked: {
                  root.vault.engagePreview()
                  root.vault.openHistory()
                }
              }

              PanelButton {
                visible: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode !== 5)
                text: root.splitView ? "" : Russian.translate(Omarchy.I18n.language, "Edit")
                iconText: "󰏫"
                tooltipText: root.splitView ? "Edit (e)" : ""
                fontSize: Style.font.bodySmall
                onClicked: root.editDetailItem()
              }

              PanelButton {
                visible: Model.shareSendOptions(root.vault.detailItem).length > 0
                text: root.splitView ? "" : Russian.translate(Omarchy.I18n.language, "Share via Send")
                iconText: "󰒗"
                tooltipText: root.splitView ? Russian.translate(Omarchy.I18n.language, "Share via Send") : ""
                fontSize: Style.font.bodySmall
                onClicked: {
                  root.vault.engagePreview()
                  root.vault.prepareShareViaSend(root.vault.detailItem)
                }
              }

              PanelButton {
                visible: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode !== 5)
                text: root.splitView ? "" : Russian.translate(Omarchy.I18n.language, "Delete")
                iconText: "󰆴"
                tooltipText: root.splitView ? "Delete (x)" : ""
                accent: Commons.Color.urgent
                fontSize: Style.font.bodySmall
                onClicked: {
                  root.vault.engagePreview()
                  root.vault.showDeleteConfirm = true
                }
              }
            }

            // Delete Confirmation Banner
            BorderSurface {
              visible: root.vault.showDeleteConfirm
              width: parent.width
              implicitHeight: deleteConfirmLayout.implicitHeight + Style.space(28)
              color: Util.alpha(Commons.Color.urgent, 0.15)
              radius: Style.cornerRadius
              borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.urgent, 1)

              // One line normally; beside the list the pane is too narrow, so
              // the question sits above its buttons.
              Grid {
                id: deleteConfirmLayout
                anchors.centerIn: parent
                columns: root.splitView ? 1 : 3
                rowSpacing: Style.space(8)
                columnSpacing: Style.space(12)
                horizontalItemAlignment: Grid.AlignHCenter
                verticalItemAlignment: Grid.AlignVCenter

                PanelText {
                  text: Russian.translate(Omarchy.I18n.language, "Permanently delete this item?")
                  color: root.fg
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                }

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Confirm Delete")
                  iconText: "󰆴"
                  selected: true
                  accent: Commons.Color.urgent
                  fontSize: Style.font.caption
                  onClicked: root.vault.deleteCurrentItem()
                }

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Cancel")
                  fontSize: Style.font.caption
                  onClicked: root.vault.showDeleteConfirm = false
                }
              }
            }

            // Share Confirmation Banner. Nothing secret is read until one of
            // its choices is taken.
            BorderSurface {
              visible: root.vault.pendingShare !== null
              width: parent.width
              implicitHeight: shareConfirmColumn.implicitHeight + Style.space(28)
              color: Util.alpha(Commons.Color.accent, 0.12)
              radius: Style.cornerRadius
              borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.accent, 1)

              Column {
                id: shareConfirmColumn
                anchors.centerIn: parent
                width: parent.width - Style.space(28)
                spacing: Style.space(8)

                PanelText {
                  width: parent.width
                  text: Russian.translate(Omarchy.I18n.language, "Share secret via Bitwarden Send?")
                  color: root.fg
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                  wrapMode: Text.WordWrap
                }

                Repeater {
                  model: root.vault.pendingShare ? root.vault.pendingShare.options : []
                  PanelText {
                    width: shareConfirmColumn.width
                    text: (index + 1) + ": includes " + modelData.includes
                    color: root.dim
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.WordWrap
                  }
                }

                Flow {
                  width: parent.width
                  spacing: Style.space(8)

                  Repeater {
                    model: root.vault.pendingShare ? root.vault.pendingShare.options : []
                    PanelButton {
                      text: modelData.label + " (" + (index + 1) + ")"
                      iconText: "󰒗"
                      selected: true
                      accent: Commons.Color.accent
                      fontSize: Style.font.caption
                      onClicked: root.vault.confirmShareViaSend(modelData.id)
                    }
                  }

                  PanelButton {
                    text: Russian.translate(Omarchy.I18n.language, "Cancel (Esc)")
                    fontSize: Style.font.caption
                    onClicked: root.vault.cancelShareViaSend()
                  }
                }
              }
            }

            PanelSeparator { width: parent.width }

            PanelFlick {
              id: detailFlickable
              width: parent.width
              // Beside the list it fills the pane, so the list does not
              // jump with the item's length.
              height: root.splitView
                ? Math.max(Style.space(120), vaultDetailColumn.height - y)
                : Math.min(Style.space(346), detailContentColumn.implicitHeight)
              contentHeight: detailContentColumn.implicitHeight

              // Another item previewed starts at its top.
              readonly property string previewedId: root.vault.previewing && root.vault.detailItem
                ? String(root.vault.detailItem.id) : ""
              onPreviewedIdChanged: contentY = 0

              Column {
                id: detailContentColumn
                width: detailFlickable.width - root.scrollGutter
                spacing: Style.space(12)

                // Item Header
                Row {
                  width: parent.width
                  spacing: Style.space(10)

                  ItemIcon {
                    anchors.verticalCenter: parent.verticalCenter
                    item: root.vault.detailItem
                    showWebsiteIcons: root.vault.showWebsiteIcons
                    serverUrl: root.vault.accountServer
                    color: (root.vault.detailItem && root.vault.detailItem.favorite) ? Commons.Color.accent : root.fg
                    fontFamily: root.fontFamily
                    size: Style.space(36)
                    glyphSize: Style.space(31)
                  }

                  Column {
                    anchors.verticalCenter: parent.verticalCenter
                    width: parent.width - Style.space(46)
                    spacing: Style.space(2)

                    Row {
                      spacing: Style.space(6)
                      width: parent.width

                      PanelText {
                        text: root.vault.detailItem ? root.vault.detailItem.name : Russian.translate(Omarchy.I18n.language, "Loading...")
                        color: root.fg
                        font.pixelSize: Style.font.title
                        font.bold: true
                        elide: Text.ElideRight
                        width: Math.min(implicitWidth, parent.width - Style.space(20)
                          - (root.asksMasterPassword(root.vault.detailItem) ? Style.space(20) : 0))
                      }

                      Text {
                        readonly property bool starred: Boolean(root.vault.detailItem && root.vault.detailItem.favorite)
                        textFormat: Text.PlainText
                        // An SSH key is read-only: its star only reports.
                        visible: Boolean(root.vault.detailItem && (starred || root.vault.detailItem.typeCode !== 5))
                        text: starred ? "★" : "☆"
                        color: starred ? Commons.Color.accent : root.dim
                        font.pixelSize: Style.font.body

                        MouseArea {
                          anchors.fill: parent
                          anchors.margins: -Style.space(4)
                          enabled: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode !== 5)
                          cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                          onClicked: root.vault.toggleFavorite(root.vault.detailItem)
                        }
                      }

                      PanelText {
                        visible: root.asksMasterPassword(root.vault.detailItem)
                        text: "\u{F033E}"
                        color: root.dim
                        font.pixelSize: Style.font.body
                      }
                    }

                    Row {
                      spacing: Style.space(6)
                      PanelText {
                        text: root.vault.detailItem ? Russian.translate(Omarchy.I18n.language, Model.itemTypeLabel(root.vault.detailItem.typeCode)) : ""
                        color: root.dim
                        font.pixelSize: Style.font.caption
                      }
                      PanelText {
                        visible: Boolean(root.vault.detailItem && root.vault.detailItem.organizationId)
                        text: "• Shared Organization"
                        color: Commons.Color.accent
                        font.pixelSize: Style.font.caption
                      }
                      PanelText {
                        visible: Boolean(root.vault.detailItem && root.vault.detailItem.folderId)
                        text: root.vault.detailItem
                          ? "• 󰉋 " + Model.folderName(root.vault.folders, root.vault.detailItem.folderId)
                          : ""
                        color: root.dim
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }

                // FIELD: Public SSH key (type 5 is deliberately read-only)
                Column {
                  visible: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode === 5)
                  width: parent.width
                  spacing: Style.space(4)
                  PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "PUBLIC KEY") }
                  ValueBox {
                    width: parent.width
                    implicitHeight: Math.max(Style.space(54), sshPublicKeyText.implicitHeight + Style.space(20))
                    CopyArea {
                      foreground: root.fg
                      copied: root.vault.isCopied("publicKey")
                      onClicked: root.vault.copyToClipboard(root.vault.detailItem ? root.vault.detailItem.publicKey : "", "Public key", "", "publicKey")
                    }
                    Row {
                      anchors.fill: parent
                      anchors.margins: Style.space(8)
                      spacing: Style.space(6)

                      PanelText {
                        id: sshPublicKeyText
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - publicKeyActions.width - Style.space(6)
                        text: root.vault.detailItem ? (root.vault.detailItem.publicKey || Russian.translate(Omarchy.I18n.language, "No public key")) : ""
                        color: root.fg
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WrapAnywhere
                      }

                      Row {
                        id: publicKeyActions
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(4)
                        CopiedBadge { visible: root.vault.isCopied("publicKey"); font.family: root.fontFamily }
                        PanelActionButton {
                          iconText: "󰈙"
                          tooltipText: "Copy public key"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.copyToClipboard(root.vault.detailItem ? root.vault.detailItem.publicKey : "", "Public key", "", "publicKey")
                        }
                      }
                    }
                  }
                  ValueBox {
                    visible: Boolean(root.vault.detailItem && root.vault.detailItem.fingerprint)
                    width: parent.width
                    implicitHeight: Math.max(Style.space(34), fingerprintText.implicitHeight + Style.space(16))
                    CopyArea {
                      foreground: root.fg
                      copied: root.vault.isCopied("fingerprint")
                      onClicked: root.vault.copyToClipboard(root.vault.detailItem ? root.vault.detailItem.fingerprint : "", "Fingerprint", "", "fingerprint")
                    }
                    Row {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(8)
                      anchors.rightMargin: Style.space(8)
                      spacing: Style.space(6)

                      PanelText {
                        id: fingerprintText
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - fingerprintActions.width - Style.space(6)
                        text: Russian.translate(Omarchy.I18n.language, "Fingerprint: ") + (root.vault.detailItem ? root.vault.detailItem.fingerprint : "")
                        color: root.dim
                        font.pixelSize: Style.font.caption
                        wrapMode: Text.WrapAnywhere
                      }

                      Row {
                        id: fingerprintActions
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(4)
                        CopiedBadge { visible: root.vault.isCopied("fingerprint"); font.family: root.fontFamily }
                        PanelActionButton {
                          iconText: "󰈙"
                          tooltipText: "Copy fingerprint"
                          fontFamily: root.fontFamily
                          onClicked: root.vault.copyToClipboard(root.vault.detailItem ? root.vault.detailItem.fingerprint : "", "Fingerprint", "", "fingerprint")
                        }
                      }
                    }
                  }
                  SshConfigSnippets {
                    panel: root
                    vault: root.vault
                  }
                }

                // FIELD: Username
                VaultField {
                  visible: root.vault.detailIsLoginLike && Boolean(root.vault.detailItem) && root.vault.detailItem.username !== ""
                  label: Russian.translate(Omarchy.I18n.language, "Username / Email")
                  copyLabel: "Username"
                  shortcutHint: "u"
                  copyIcon: ""
                  value: root.vault.detailItem ? root.vault.detailItem.username : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailItem ? root.vault.detailItem.username : "", "Username", "", "username")
                  copied: root.vault.isCopied("username")
                }

                // FIELD: Password
                Column {
                  visible: root.vault.detailIsLoginLike && Boolean(root.vault.detailItem) && (root.vault.detailPassword !== "" || root.vault.detailItem.hasPassword)
                  width: parent.width
                  spacing: Style.space(4)

                  PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "PASSWORD") }

                  ValueBox {
                    width: parent.width
                    implicitHeight: Style.space(34)

                    CopyArea {
                      foreground: root.fg
                      copied: root.vault.isCopied("password")
                      onClicked: root.copyDetailSecret("password", "Password")
                    }

                    Row {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(10)
                      anchors.rightMargin: Style.space(6)

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        text: root.vault.isFieldRevealed("password")
                          ? root.vault.shownSecret("password", "") : Model.maskString(root.vault.detailPassword || "password")
                        color: root.fg
                        font.pixelSize: Style.font.body
                        elide: Text.ElideRight
                        width: parent.width - passActions.width - Style.space(10)
                      }

                      Row {
                        id: passActions
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(4)

                        CopiedBadge { visible: root.vault.isCopied("password"); font.family: root.fontFamily }

                        PanelActionButton {
                          iconText: root.vault.isFieldRevealed("password") ? "󰈉" : "󰈈"
                          tooltipText: root.vault.isFieldRevealed("password") ? "Hide password (v)" : "Reveal password (v)"
                          fontFamily: root.fontFamily
                          onClicked: root.toggleProtectedReveal("password")
                        }

                        PanelActionButton {
                          iconText: "󰬴"
                          tooltipText: "Large Type (Ctrl+L)"
                          fontFamily: root.fontFamily
                          onClicked: root.showDetailLargeType("password", "Password")
                        }

                        PanelActionButton {
                          iconText: "󰌆"
                          tooltipText: "Copy password (y / Enter)"
                          fontFamily: root.fontFamily
                          onClicked: root.copyDetailSecret("password", "Password")
                        }
                      }
                    }
                  }
                }

                // FIELD: TOTP (2FA Code)
                Column {
                  visible: root.vault.detailIsLoginLike && Boolean(root.vault.detailItem) && root.vault.detailItem.hasTotp
                  width: parent.width
                  spacing: Style.space(4)

                  RowLayout {
                    width: parent.width
                    PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "VERIFICATION CODE (TOTP)") }
                    Item { Layout.fillWidth: true }
                    PanelText {
                      text: root.vault.totpSecRemaining + "s"
                      color: Commons.Color.accent
                      font.pixelSize: Style.font.caption
                      font.bold: true
                      Layout.alignment: Qt.AlignVCenter
                    }
                  }

                  ValueBox {
                    width: parent.width
                    implicitHeight: Style.space(44)

                    Rectangle {
                      anchors.left: parent.left
                      anchors.bottom: parent.bottom
                      height: Style.space(3)
                      radius: Style.cornerRadius
                      width: parent.width * (root.vault.totpSecRemaining / 30.0)
                      color: Commons.Color.accent
                    }

                    Row {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(12)
                      anchors.rightMargin: Style.space(6)

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        // A flagged item's code stays hidden until revealed.
                        text: root.asksMasterPassword(root.vault.detailItem) && !root.vault.isFieldRevealed("totp")
                          ? "\u2022\u2022\u2022 \u2022\u2022\u2022"
                          : (root.vault.liveTotp ? (root.vault.liveTotp.length === 6 ? root.vault.liveTotp.slice(0, 3) + " " + root.vault.liveTotp.slice(3) : root.vault.liveTotp) : "Loading...")
                        color: Commons.Color.accent
                        font.pixelSize: Style.font.title
                        font.bold: true
                        font.letterSpacing: 2.0
                        width: parent.width - totpActions.width - Style.space(10)
                      }

                      Row {
                        id: totpActions
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(4)

                        PanelActionButton {
                          visible: root.asksMasterPassword(root.vault.detailItem)
                          iconText: root.vault.isFieldRevealed("totp") ? "󰈉" : "󰈈"
                          tooltipText: root.vault.isFieldRevealed("totp") ? "Hide code" : "Reveal code"
                          fontFamily: root.fontFamily
                          onClicked: root.toggleProtectedReveal("totp")
                        }

                        PanelActionButton {
                          iconText: "󰬴"
                          tooltipText: "Large Type"
                          fontFamily: root.fontFamily
                          onClicked: root.showDetailLargeType("totp", "Verification code")
                        }

                        PanelActionButton {
                          id: copyTotpBtn
                          iconText: "󰥔"
                          tooltipText: "Copy TOTP code (m)"
                          fontFamily: root.fontFamily
                          // A flagged item's code comes after the prompt.
                          enabled: root.vault.liveTotp !== "" || root.asksMasterPassword(root.vault.detailItem)
                          onClicked: root.vault.copyDetailTotp()
                        }
                      }
                    }
                  }
                }

                // FIELD: Website / URIs
                Column {
                  visible: root.vault.detailIsLoginLike && Boolean(root.vault.detailItem) && root.vault.detailItem.uris && root.vault.detailItem.uris.length > 0
                  width: parent.width
                  spacing: Style.space(4)

                  PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "WEBSITE") }

                  Repeater {
                    model: root.vault.detailItem ? root.vault.detailItem.uris : []
                    delegate: ValueBox {
                      id: uriRow
                      required property var modelData
                      required property int index
                      readonly property string copyKey: "uri:" + index

                      width: detailContentColumn.width
                      implicitHeight: Style.space(34)

                      CopyArea {
                        foreground: root.fg
                        copied: root.vault.isCopied(uriRow.copyKey)
                        onClicked: root.vault.copyToClipboard(uriRow.modelData, "URL", "", uriRow.copyKey)
                      }

                      Row {
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(10)
                        anchors.rightMargin: Style.space(6)

                        PanelText {
                          anchors.verticalCenter: parent.verticalCenter
                          text: uriRow.modelData
                          color: root.fg
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                          width: parent.width - uriActions.width - Style.space(10)
                        }

                        Row {
                          id: uriActions
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(4)

                          CopiedBadge { visible: root.vault.isCopied(uriRow.copyKey); font.family: root.fontFamily }

                          PanelActionButton {
                            iconText: "󰈙"
                            tooltipText: "Copy URL"
                            fontFamily: root.fontFamily
                            onClicked: root.vault.copyToClipboard(uriRow.modelData, "URL", "", uriRow.copyKey)
                          }

                          PanelActionButton {
                            iconText: "󰖟"
                            tooltipText: "Open in browser (w)"
                            fontFamily: root.fontFamily
                            onClicked: root.vault.openUrl(uriRow.modelData)
                          }
                        }
                      }
                    }
                  }
                }

                // FIELD: Attachments. Listed from the item's metadata; bytes are
                // fetched on request. Above NOTES, which grows with its text and
                // would push the files below the fold.
                Column {
                  visible: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode !== 5 && root.vault.detailItem.hasAttachments)
                  width: parent.width
                  spacing: Style.space(4)

                  RowLayout {
                    width: parent.width
                    spacing: Style.space(6)
                    PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "ATTACHMENTS") }
                    Item { Layout.fillWidth: true }
                    PanelActionButton {
                      visible: Boolean(root.vault.detailItem && root.vault.detailItem.attachments
                        && root.vault.detailItem.attachments.length > 1)
                      iconText: "󰇚"
                      tooltipText: "Save all attachments (a)"
                      size: Style.space(20)
                      fontFamily: root.fontFamily
                      onClicked: root.protect(root.vault.detailItem, function() { root.vault.saveAllAttachments() })
                    }
                  }

                  Repeater {
                    model: root.vault.detailItem ? root.vault.detailItem.attachments : []
                    delegate: ValueBox {
                      readonly property string savedPath: root.vault.attachmentSavedPath(modelData.id)
                      readonly property bool busy: root.vault.attachmentBusyId === modelData.id
                      readonly property bool queued: root.vault.isAttachmentQueued(modelData.id)

                      width: detailContentColumn.width
                      implicitHeight: Style.space(34)

                      Row {
                        anchors.fill: parent
                        anchors.leftMargin: Style.space(10)
                        anchors.rightMargin: Style.space(6)
                        spacing: Style.space(6)

                        PanelText {
                          id: attachmentGlyph
                          anchors.verticalCenter: parent.verticalCenter
                          text: "󰈔"
                          color: root.dim
                          font.pixelSize: Style.font.bodySmall
                        }

                        // The file name is vault text, so it is drawn as text.
                        PanelText {
                          anchors.verticalCenter: parent.verticalCenter
                          text: modelData.fileName
                          color: root.fg
                          font.pixelSize: Style.font.bodySmall
                          elide: Text.ElideRight
                          width: Math.max(0, parent.width - attachmentGlyph.width
                            - attachmentStatus.width - attachmentActions.width - Style.space(34))
                        }

                        PanelText {
                          id: attachmentStatus
                          anchors.verticalCenter: parent.verticalCenter
                          text: busy ? Russian.translate(Omarchy.I18n.language, "Saving...") : queued ? Russian.translate(Omarchy.I18n.language, "Queued") : modelData.sizeName
                          color: root.dim
                          font.pixelSize: Style.font.caption
                        }

                        Row {
                          id: attachmentActions
                          anchors.verticalCenter: parent.verticalCenter
                          spacing: Style.space(2)

                          PanelActionButton {
                            visible: savedPath === ""
                            enabled: !busy && !queued
                            iconText: "󰇚"
                            tooltipText: "Save to your download folder"
                            fontFamily: root.fontFamily
                            onClicked: {
                              var attachment = modelData
                              root.protect(root.vault.detailItem, function() { root.vault.queueAttachment(attachment) })
                            }
                          }

                          PanelActionButton {
                            visible: savedPath !== ""
                            iconText: "󰏌"
                            tooltipText: "Open the saved file"
                            fontFamily: root.fontFamily
                            onClicked: root.vault.openSavedAttachment(modelData.id)
                          }

                          PanelActionButton {
                            visible: savedPath !== ""
                            iconText: "󰝰"
                            // Our own path, still drawn as text.
                            tooltipText: Model.plainLabel("Show in " + Model.parentDirectory(savedPath))
                            fontFamily: root.fontFamily
                            onClicked: root.vault.revealSavedAttachment(modelData.id)
                          }
                        }
                      }
                    }
                  }
                }

                // FIELD: Notes
                Column {
                  visible: Boolean(root.vault.detailItem && root.vault.detailItem.typeCode !== 5
                    && (root.vault.detailItem.notes !== "" || root.vault.detailItem.hasNotes))
                  width: parent.width
                  spacing: Style.space(4)

                  RowLayout {
                    width: parent.width
                    PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "NOTES") }
                    Item { Layout.fillWidth: true }
                    PanelActionButton {
                      iconText: root.vault.isFieldRevealed("notes") ? "󰈉" : "󰈈"
                      tooltipText: root.vault.isFieldRevealed("notes") ? "Hide notes" : "Show notes"
                      size: Style.space(20)
                      fontFamily: root.fontFamily
                      onClicked: root.toggleProtectedReveal("notes")
                    }
                    PanelActionButton {
                      iconText: "󰈙"
                      tooltipText: "Copy notes"
                      size: Style.space(20)
                      fontFamily: root.fontFamily
                      onClicked: root.copyDetailSecret("notes", "Notes")
                    }
                  }

                  ValueBox {
                    width: parent.width
                    implicitHeight: notesText.implicitHeight + Style.space(16)

                    PanelText {
                      id: notesText
                      anchors.fill: parent
                      anchors.margins: Style.space(10)
                      // Notes (a Secure Note's whole content) stay hidden until
                      // shown, and are fetched from the helper only then.
                      text: !root.vault.detailItem ? ""
                        : (!root.vault.isFieldRevealed("notes")
                          ? (root.asksMasterPassword(root.vault.detailItem)
                            ? "Hidden: this item asks for your master password first."
                            : "Hidden. Use the eye button to show the notes.")
                          : root.vault.shownSecret("notes", ""))
                      color: root.fg
                      font.pixelSize: Style.font.bodySmall
                      wrapMode: Text.Wrap
                    }
                  }
                }

                // -----------------------------------------------------------
                // FIELDS: Card
                // -----------------------------------------------------------
                // Expiry shown as one value.
                VaultField {
                  visible: root.vault.detailIsCard
                  label: Russian.translate(Omarchy.I18n.language, "Cardholder Name")
                  value: root.vault.detailCard ? root.vault.detailCard.cardholderName : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailCard ? root.vault.detailCard.cardholderName : "", "Cardholder name", "", "cardholderName")
                  copied: root.vault.isCopied("cardholderName")
                }

                VaultField {
                  visible: root.vault.detailIsCard
                  label: Russian.translate(Omarchy.I18n.language, "Brand")
                  value: root.vault.detailCard ? root.vault.detailCard.brand : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailCard ? root.vault.detailCard.brand : "", "Brand", "", "brand")
                  copied: root.vault.isCopied("brand")
                }

                VaultField {
                  visible: root.vault.detailIsCard
                  label: Russian.translate(Omarchy.I18n.language, "Card Number")
                  copyLabel: "Card number"
                  shortcutHint: "n / Enter"
                  revealHint: "v"
                  sensitive: true
                  revealed: root.vault.isFieldRevealed("cardNumber")
                  value: root.vault.shownSecret("cardNumber", root.vault.detailCard ? root.vault.detailCard.number : "")
                  onRevealToggled: root.toggleProtectedReveal("cardNumber")
                  onCopyRequested: root.copyDetailSecret("cardNumber", "Card number")
                  copied: root.vault.isCopied("cardNumber")
                  onLargeTypeRequested: root.showDetailLargeType("cardNumber", "Card number")
                }

                VaultField {
                  visible: root.vault.detailIsCard
                  label: Russian.translate(Omarchy.I18n.language, "Expires")
                  value: root.vault.detailCardExpiry
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailCardExpiry, "Expiry", "", "expiry")
                  copied: root.vault.isCopied("expiry")
                }

                VaultField {
                  visible: root.vault.detailIsCard
                  label: Russian.translate(Omarchy.I18n.language, "Security Code")
                  copyLabel: "Security code"
                  shortcutHint: "k"
                  sensitive: true
                  revealed: root.vault.isFieldRevealed("cardCode")
                  value: root.vault.shownSecret("cardCode", root.vault.detailCard ? root.vault.detailCard.code : "")
                  onRevealToggled: root.toggleProtectedReveal("cardCode")
                  onCopyRequested: root.copyDetailSecret("cardCode", "Security code")
                  copied: root.vault.isCopied("cardCode")
                  onLargeTypeRequested: root.showDetailLargeType("cardCode", "Security code")
                }

                // -----------------------------------------------------------
                // FIELDS: Identity
                // -----------------------------------------------------------
                // Every field is declared; DetailField hides the empty ones.
                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Name")
                  value: root.vault.detailIdentityName
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailIdentityName, "Name", "", "name")
                  copied: root.vault.isCopied("name")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Username")
                  shortcutHint: "u"
                  value: root.vault.detailIdentity ? root.vault.detailIdentity.username : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.username : "", "Username", "", "username")
                  copied: root.vault.isCopied("username")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Company")
                  value: root.vault.detailIdentity ? root.vault.detailIdentity.company : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.company : "", "Company", "", "company")
                  copied: root.vault.isCopied("company")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Email")
                  shortcutHint: "c"
                  value: root.vault.detailIdentity ? root.vault.detailIdentity.email : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.email : "", "Email", "", "email")
                  copied: root.vault.isCopied("email")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Phone")
                  value: root.vault.detailIdentity ? root.vault.detailIdentity.phone : ""
                  onCopyRequested: root.vault.copyToClipboard(root.vault.detailIdentity ? root.vault.detailIdentity.phone : "", "Phone", "", "phone")
                  copied: root.vault.isCopied("phone")
                }

                // Masked like a password (and unlike one, not rotatable).
                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Social Security Number")
                  copyLabel: "SSN"
                  sensitive: true
                  revealed: root.vault.isFieldRevealed("ssn")
                  value: root.vault.shownSecret("ssn", root.vault.detailIdentity ? root.vault.detailIdentity.ssn : "")
                  onRevealToggled: root.toggleProtectedReveal("ssn")
                  onCopyRequested: root.copyDetailSecret("ssn", "SSN")
                  copied: root.vault.isCopied("ssn")
                  onLargeTypeRequested: root.showDetailLargeType("ssn", "SSN")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "Passport Number")
                  copyLabel: "Passport number"
                  sensitive: true
                  revealed: root.vault.isFieldRevealed("passportNumber")
                  value: root.vault.shownSecret("passportNumber", root.vault.detailIdentity ? root.vault.detailIdentity.passportNumber : "")
                  onRevealToggled: root.toggleProtectedReveal("passportNumber")
                  onCopyRequested: root.copyDetailSecret("passportNumber", "Passport number")
                  copied: root.vault.isCopied("passportNumber")
                  onLargeTypeRequested: root.showDetailLargeType("passportNumber", "Passport number")
                }

                VaultField {
                  visible: root.vault.detailIsIdentity
                  label: Russian.translate(Omarchy.I18n.language, "License Number")
                  copyLabel: "License number"
                  sensitive: true
                  revealed: root.vault.isFieldRevealed("licenseNumber")
                  value: root.vault.shownSecret("licenseNumber", root.vault.detailIdentity ? root.vault.detailIdentity.licenseNumber : "")
                  onRevealToggled: root.toggleProtectedReveal("licenseNumber")
                  onCopyRequested: root.copyDetailSecret("licenseNumber", "License number")
                  copied: root.vault.isCopied("licenseNumber")
                  onLargeTypeRequested: root.showDetailLargeType("licenseNumber", "License number")
                }

                PanelSectionHeader {
                  visible: root.vault.detailIsIdentity && root.vault.detailIdentityAddress !== ""
                  text: Russian.translate(Omarchy.I18n.language, "ADDRESS")
                }

                // One block, not seven rows. An address is copied as an address.
                ValueBox {
                  visible: root.vault.detailIsIdentity && root.vault.detailIdentityAddress !== ""
                  width: parent.width
                  implicitHeight: addressText.implicitHeight + Style.space(16)

                  Row {
                    anchors.fill: parent
                    anchors.margins: Style.space(8)
                    spacing: Style.space(6)

                    PanelText {
                      id: addressText
                      anchors.verticalCenter: parent.verticalCenter
                      text: root.vault.detailIdentityAddress
                      color: root.fg
                      font.pixelSize: Style.font.body
                      wrapMode: Text.Wrap
                      width: parent.width - copyAddressBtn.width - Style.space(10)
                    }

                    PanelActionButton {
                      id: copyAddressBtn
                      anchors.verticalCenter: parent.verticalCenter
                      iconText: "󰈙"
                      tooltipText: "Copy address"
                      fontFamily: root.fontFamily
                      onClicked: root.vault.copyToClipboard(root.vault.detailIdentityAddress, "Address")
                    }
                  }
                }

                // -----------------------------------------------------------
                // FIELDS: Custom
                // -----------------------------------------------------------
                // Hidden fields use the same per-field reveal and copy as the
                // built-in secrets.
                Column {
                  id: customFieldsSection
                  visible: Boolean(root.vault.detailItem && root.vault.detailItem.fields
                    && root.vault.detailItem.fields.length > 0)
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSectionHeader { text: Russian.translate(Omarchy.I18n.language, "CUSTOM FIELDS") }

                  Repeater {
                    id: customFieldRepeater
                    model: root.vault.detailItem ? root.vault.detailItem.fields : []

                    delegate: VaultField {
                      required property var modelData
                      required property int index
                      // The helper names a field by its place in the item's own list.
                      readonly property string revealKey: "customField:" + modelData.index

                      label: modelData.name
                      copyLabel: modelData.name
                      value: root.vault.shownSecret(revealKey, modelData.value)
                      sensitive: Boolean(modelData.sensitive)
                      revealed: root.vault.isFieldRevealed(revealKey)
                      onRevealToggled: root.toggleProtectedReveal(revealKey)
                      onLargeTypeRequested: root.showDetailLargeType(revealKey, modelData.name)
                      // Hidden fields are protected; plain ones are not.
                      onCopyRequested: {
                        if (sensitive) root.copyDetailSecret(revealKey, modelData.name)
                        else root.vault.copyToClipboard(modelData.value, modelData.name, "", revealKey)
                      }
                      copied: root.vault.isCopied(revealKey)
                    }
                  }
                }

                // Collapsed to one button until asked for.
                SecretInjectionSnippets {
                  panel: root
                  vault: root.vault
                }
              }
            }

          }

          // An empty list has nothing to preview: the right pane says so.
          Item {
            visible: root.splitView && root.vault.activeScreen === "main" && !root.vault.previewing
            width: root.splitDetailWidth
            height: vaultListColumn.height

            Column {
              anchors.centerIn: parent
              width: parent.width - Style.space(24)
              spacing: Style.space(8)

              PanelText {
                anchors.horizontalCenter: parent.horizontalCenter
                text: "󰞀"
                color: root.dim
                font.pixelSize: Style.space(40)
              }

              PanelText {
                width: parent.width
                horizontalAlignment: Text.AlignHCenter
                text: Russian.translate(Omarchy.I18n.language, "No item selected")
                color: root.fg
                font.pixelSize: Style.font.body
                font.bold: true
              }

              PanelNote {
                horizontalAlignment: Text.AlignHCenter
                text: Russian.translate(Omarchy.I18n.language, "The highlighted item's details show here.")
                color: root.dim
                font.pixelSize: Style.font.caption
              }
            }
          }
        }

        // The filter bar, under both panes when they are side by side.
        Column {
          // Wherever the list is drawn. Stated outright: reading the panes'
          // own `visible` made a binding loop.
          visible: root.vault.status === "unlocked"
            && (root.vault.activeScreen === "main" || (root.splitView && root.vault.activeScreen === "detail"))
          width: parent.width
          spacing: Style.space(8)

          // -----------------------------------------------------------------
          // Bottom filter bar: Folders / Vaults / Types
          // -----------------------------------------------------------------
          // Each collapsed button opens a list in place; the item list gives
          // back that height, so the panel does not jump.

          PanelSeparator { width: parent.width }

          // The open group: a pinned header, then up to five scrolling rows.
          Column {
            width: parent.width
            height: root.vault.filterDrawerHeight
            visible: height > 0
            clip: true
            spacing: 0

            Behavior on height { NumberAnimation { duration: 130; easing.type: Easing.OutQuad } }

            // Pinned header -- stays put while the options scroll.
            Row {
              width: parent.width
              height: Style.space(30)
              spacing: Style.space(8)

              PanelText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.vault.openFilterGroup === "folders" ? "󰉋"
                    : root.vault.openFilterGroup === "organizations" ? "󰦑"
                    : "󰀻"
                color: Commons.Color.accent
                font.pixelSize: Style.font.bodySmall
              }

              PanelText {
                anchors.verticalCenter: parent.verticalCenter
                text: root.vault.openFilterGroup === "folders" ? Russian.translate(Omarchy.I18n.language, "FOLDERS")
                    : root.vault.openFilterGroup === "organizations" ? "ORGANIZATIONS"
                    : "TYPES"
                color: Commons.Color.accent
                font.pixelSize: Style.font.caption
                font.bold: true
              }

              Item { width: parent.width - Style.space(190); height: 1 }

              PanelText {
                anchors.verticalCenter: parent.verticalCenter
                visible: root.vault.currentFilterOptions.length > root.vault.currentFilterVisibleRows
                text: root.vault.currentFilterOptions.length + " total"
                color: root.dim
                font.pixelSize: Style.font.caption
              }
            }

            PanelFlick {
              id: filterOptionsList
              width: parent.width
              height: Math.min(root.vault.currentFilterVisibleRows, root.vault.currentFilterOptions.length) * root.vault.filterRowHeight
              contentHeight: filterOptionsCol.implicitHeight

              // Keep the keyboard cursor in view when it runs past the fold.
              function revealCursor() {
                var y = root.vault.filterOptionIndex * root.vault.filterRowHeight
                if (y < contentY) contentY = y
                else if (y + root.vault.filterRowHeight > contentY + height) {
                  contentY = y + root.vault.filterRowHeight - height
                }
              }

              Connections {
                target: root.vault
                function onFilterOptionIndexChanged() { filterOptionsList.revealCursor() }
              }

              Column {
                id: filterOptionsCol
                width: filterOptionsList.width - root.scrollGutter
                spacing: 0

                Repeater {
                  model: root.vault.currentFilterOptions

                  delegate: BorderSurface {
                    required property var modelData
                    required property int index
                    width: filterOptionsCol.width
                    implicitHeight: root.vault.filterRowHeight
                    radius: Style.cornerRadius
                    readonly property bool cursored: index === root.vault.filterOptionIndex
                    color: modelData.active ? Style.selectedFillFor(root.fg, Commons.Color.accent)
                         : (cursored || optionMouse.containsMouse) ? Style.hoverFillFor(root.fg, Commons.Color.accent)
                         : "transparent"
                    borderSpec: Border.surfaceSpec("menu", "border",
                      (modelData.active || cursored) ? Commons.Color.accent : "transparent",
                      (modelData.active || cursored) ? 1 : 0)

                    MouseArea {
                      id: optionMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onEntered: root.vault.filterOptionIndex = index
                      onClicked: root.vault.applyFilterOption(root.vault.openFilterGroup, modelData.id)
                    }

                    Row {
                      anchors.fill: parent
                      anchors.leftMargin: Style.space(10)
                      anchors.rightMargin: Style.space(10)
                      spacing: Style.space(8)

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.icon
                        color: modelData.active ? Commons.Color.accent : root.dim
                        font.pixelSize: Style.font.body
                      }

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        width: parent.width - Style.space(50)
                        text: modelData.label
                        color: modelData.active ? Commons.Color.accent : root.fg
                        font.pixelSize: Style.font.bodySmall
                        font.bold: modelData.active
                        elide: Text.ElideRight
                      }

                      PanelText {
                        anchors.verticalCenter: parent.verticalCenter
                        visible: modelData.active
                        text: "󰄬"
                        color: Commons.Color.accent
                        font.pixelSize: Style.font.bodySmall
                      }
                    }
                  }
                }
              }
            }
          }

          // The three collapsed filter buttons. A Flow, since vault names make
          // their widths unpredictable and a Row would overflow the panel: one
          // centered line normally, two when needed. `width` reads implicit
          // widths only, so it never depends on its own result.
          Flow {
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: Style.space(6)
            readonly property real naturalWidth: folderFilterButton.implicitWidth
              + organizationFilterButton.implicitWidth
              + typeFilterButton.implicitWidth
              + spacing * 2
            width: Math.min(parent.width, naturalWidth)

            VaultFilterButton {
              id: folderFilterButton
              group: "folders"
              glyph: "󰉋"
              name: "Folders"
              value: root.vault.folderFilterLabel()
              shortcut: "f"
            }

            VaultFilterButton {
              id: organizationFilterButton
              group: "organizations"
              glyph: "󰦑"
              name: "Organizations"
              value: root.vault.organizationFilterLabel()
              shortcut: "o"
            }

            VaultFilterButton {
              id: typeFilterButton
              group: "types"
              glyph: "󰀻"
              name: "Types"
              value: root.vault.typeFilterLabel()
              shortcut: "t"
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 4b: PASSWORD HISTORY (a sub-screen of the detail)
        // -------------------------------------------------------------------
        Column {
          visible: root.vault.status === "unlocked" && root.vault.activeScreen === "history"
          width: parent.width
          spacing: Style.space(12)

          Flow {
            width: parent.width
            spacing: Style.space(8)

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Back (Esc)")
              iconText: "󰁍"
              fontSize: Style.font.bodySmall
              onClicked: root.vault.closeHistory()
            }
          }

          PanelText {
            width: parent.width
            text: root.vault.detailItem ? "Password history: " + root.vault.detailItem.name : "Password history"
            color: root.fg
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
          }

          PanelSeparator { width: parent.width }

          // Bitwarden keeps at most five, so it needs no scrolling.
          Column {
            id: historyColumn
            width: parent.width
            spacing: Style.space(8)

            Repeater {
              model: root.vault.detailItem && root.vault.detailItem.passwordHistory ? root.vault.detailItem.passwordHistory : []

              Column {
                id: historyEntry
                required property var modelData
                readonly property string revealKey: "passwordHistory:" + modelData.index
                width: historyColumn.width
                spacing: Style.space(4)

                PanelSectionHeader { text: Model.formatHistoryDate(modelData.date).toUpperCase() }

                ValueBox {
                  width: parent.width
                  implicitHeight: Style.space(34)

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(10)
                    anchors.rightMargin: Style.space(6)

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      text: root.vault.isFieldRevealed(historyEntry.revealKey)
                        ? root.vault.shownSecret(historyEntry.revealKey, "") : Model.maskString(historyEntry.modelData.password || "password")
                      color: root.fg
                      font.pixelSize: Style.font.body
                      elide: Text.ElideRight
                      width: parent.width - historyActions.width - Style.space(10)
                    }

                    Row {
                      id: historyActions
                      anchors.verticalCenter: parent.verticalCenter
                      spacing: Style.space(4)

                      PanelActionButton {
                        iconText: root.vault.isFieldRevealed(historyEntry.revealKey) ? "󰈉" : "󰈈"
                        tooltipText: root.vault.isFieldRevealed(historyEntry.revealKey) ? Russian.translate(Omarchy.I18n.language, "Hide password") : "Reveal password"
                        fontFamily: root.fontFamily
                        onClicked: root.toggleProtectedReveal(historyEntry.revealKey)
                      }

                      PanelActionButton {
                        iconText: "󰌆"
                        tooltipText: Russian.translate(Omarchy.I18n.language, "Copy password")
                        fontFamily: root.fontFamily
                        onClicked: root.copyDetailSecret(historyEntry.revealKey, "Previous password")
                      }
                    }
                  }
                }
              }
            }
          }
        }

        // -------------------------------------------------------------------
        // SCREEN 5: ADD / EDIT ITEM FORM
        // -------------------------------------------------------------------
        Column {
          visible: root.vault.status === "unlocked" && root.vault.activeScreen === "edit"
          width: parent.width
          spacing: Style.space(10)

          RowLayout {
            width: parent.width
            spacing: Style.space(8)

            PanelButton {
              text: Russian.translate(Omarchy.I18n.language, "Cancel (Esc)")
              iconText: "󰁍"
              fontSize: Style.font.bodySmall
              onClicked: root.vault.currentScreen = root.vault.formIsEditing ? "detail" : "main"
            }

            Item { Layout.fillWidth: true }

            PanelText {
              Layout.alignment: Qt.AlignVCenter
              text: root.vault.formIsEditing ? Russian.translate(Omarchy.I18n.language, "Edit Item") : "New Vault Item"
              color: root.fg
              font.pixelSize: Style.font.title
              font.bold: true
            }
          }

          PanelSeparator { width: parent.width }

          PanelFlick {
            id: editFlickable
            width: parent.width
            height: Math.min(Style.space(420), editFormCol.implicitHeight)
            contentHeight: editFormCol.implicitHeight

            Column {
              id: editFormCol
              width: editFlickable.width - root.scrollGutter
              spacing: Style.space(10)

              // Enter's save, with the Save button's guards. A form field's
              // Return lands here (LineField.submitsForm), so the next field
              // added saves without wiring of its own.
              function submitForm() {
                if (root.vault.activeScreen !== "edit" || root.vault.formPicker !== "" || root.vault.isLoading) return
                root.vault.saveItemForm()
              }

              // Item Type Selector (only for new items)
              Row {
                visible: !root.vault.formIsEditing
                spacing: Style.space(8)

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Login")
                  iconText: "󰌋"
                  selected: root.vault.formTypeCode === 1
                  fontSize: Style.font.caption
                  onClicked: root.vault.changeFormType(1)
                }

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Secure Note")
                  iconText: "󰈙"
                  selected: root.vault.formTypeCode === 2
                  fontSize: Style.font.caption
                  onClicked: root.vault.changeFormType(2)
                }
                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Card")
                  iconText: "󰿯"
                  selected: root.vault.formTypeCode === 3
                  fontSize: Style.font.caption
                  onClicked: root.vault.changeFormType(3)
                }

                PanelButton {
                  text: Russian.translate(Omarchy.I18n.language, "Identity")
                  iconText: ""
                  selected: root.vault.formTypeCode === 4
                  fontSize: Style.font.caption
                  onClicked: root.vault.changeFormType(4)
                }
              }

              // FIELD: Title / Name
              Column {
                width: parent.width
                spacing: Style.space(3)
                Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "TITLE / NAME *"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                LineField {
                  id: formNameField
                  width: parent.width
                  placeholderText: "e.g. GitHub, Google, Work Server..."
                  text: root.vault.formName
                  onTextChanged: root.vault.formName = text
                }
              }

              // FIELD: Folder -- an expandable list.
              Column {
                width: parent.width
                spacing: Style.space(3)
                Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "FOLDER"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                PanelButton {
                  width: parent.width
                  text: Model.plainLabel(root.vault.formFolderLabel())
                  iconText: root.vault.formPicker === "folder" ? "\u{F0140}" : "\u{F024B}"
                  selected: root.vault.formPicker === "folder"
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  leftAlign: true
                  onClicked: root.vault.toggleFormPicker("folder")
                }

                PanelFlick {
                  id: folderPickList
                  visible: root.vault.formPicker === "folder"
                  width: parent.width
                  height: visible ? Math.min(Style.space(150), folderPickCol.implicitHeight) : 0
                  contentHeight: folderPickCol.implicitHeight

                  Column {
                    id: folderPickCol
                    width: folderPickList.width - root.scrollGutter
                    spacing: Style.space(2)

                    PickerRow {
                      width: parent.width
                      label: Russian.translate(Omarchy.I18n.language, "No Folder")
                      glyph: "\u{F0256}"
                      picked: !root.vault.formFolderId
                      onActivated: root.vault.setFormFolder("")
                    }

                    Repeater {
                      model: root.vault.folders
                      delegate: PickerRow {
                        required property var modelData
                        width: parent.width
                        label: modelData.name
                        glyph: "\u{F024B}"
                        picked: root.vault.formFolderId === modelData.id
                        onActivated: root.vault.setFormFolder(modelData.id)
                      }
                    }
                  }
                }

                // Creating a folder here saves leaving the form to make one.
                Row {
                  width: parent.width
                  spacing: Style.space(6)

                  LineField {
                    width: parent.width - Style.space(96)
                    placeholderText: Russian.translate(Omarchy.I18n.language, "New folder name...")
                    text: root.vault.newFolderName
                    onTextChanged: root.vault.newFolderName = text
                    // Enter adds the folder; it does not save the item.
                    submitsForm: false
                    onAccepted: root.vault.submitNewFolder()
                    enabled: !root.vault.creatingFolder
                  }

                  PanelButton {
                    text: root.vault.creatingFolder ? "Adding..." : Russian.translate(Omarchy.I18n.language, "Add")
                    iconText: root.vault.creatingFolder ? "\u{F0450}" : "\u{F0415}"
                    iconSpinning: root.vault.creatingFolder
                    fontSize: Style.font.caption
                    enabled: !root.vault.creatingFolder && root.vault.newFolderName.trim() !== ""
                    onClicked: root.vault.submitNewFolder()
                  }
                }
              }

              // FIELD: Organization, and the collections it files items into.
              Column {
                visible: root.vault.organizations.length > 0
                width: parent.width
                spacing: Style.space(3)
                Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "ORGANIZATION"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                PanelButton {
                  width: parent.width
                  text: Model.plainLabel(root.vault.formOrgLabel())
                  iconText: root.vault.formPicker === "organization" ? "\u{F0140}" : "\u{F0991}"
                  selected: root.vault.formPicker === "organization"
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  leftAlign: true
                  onClicked: root.vault.toggleFormPicker("organization")
                }

                PanelFlick {
                  id: orgPickList
                  visible: root.vault.formPicker === "organization"
                  width: parent.width
                  height: visible ? Math.min(Style.space(150), orgPickCol.implicitHeight) : 0
                  contentHeight: orgPickCol.implicitHeight

                  Column {
                    id: orgPickCol
                    width: orgPickList.width - root.scrollGutter
                    spacing: Style.space(2)

                    PickerRow {
                      width: parent.width
                      label: Russian.translate(Omarchy.I18n.language, "My Vault")
                      glyph: "\u{F0004}"
                      picked: !root.vault.formOrgId || root.vault.formOrgId === "personal"
                      onActivated: root.vault.setFormOrganization("")
                    }

                    Repeater {
                      model: root.vault.organizations
                      delegate: PickerRow {
                        required property var modelData
                        width: parent.width
                        label: modelData.name
                        glyph: "\u{F0991}"
                        picked: root.vault.formOrgId === modelData.id
                        onActivated: root.vault.setFormOrganization(modelData.id)
                      }
                    }
                  }
                }

                // Only for org-owned items, which need at least one.
                Column {
                  visible: Boolean(root.vault.formOrgId) && root.vault.formOrgId !== "personal"
                  width: parent.width
                  spacing: Style.space(3)

                  Item { width: 1; height: Style.space(4) }

                  Row {
                    width: parent.width
                    spacing: Style.space(6)
                    PanelText {
                      text: Russian.translate(Omarchy.I18n.language, "COLLECTIONS")
                      color: root.vault.formCollectionIds.length === 0 ? root.urgent : root.dim
                      font.pixelSize: Style.font.caption
                      font.bold: true
                    }
                    PanelText {
                      text: root.vault.formCollectionsLoading
                        ? "loading..."
                        : (root.vault.formCollectionIds.length === 0
                            ? "pick at least one"
                            : root.vault.formCollectionIds.length + " selected")
                      color: root.vault.formCollectionIds.length === 0 ? root.urgent : root.dim
                      font.pixelSize: Style.font.caption
                    }
                  }

                  PanelFlick {
                    id: collectionList
                    width: parent.width
                    height: Math.min(Style.space(150), collectionCol.implicitHeight)
                    contentHeight: collectionCol.implicitHeight

                    Column {
                      id: collectionCol
                      width: collectionList.width - root.scrollGutter
                      spacing: Style.space(2)

                      PanelNote {
                        visible: !root.vault.formCollectionsLoading && root.vault.formCollections.length === 0
                        text: Russian.translate(Omarchy.I18n.language, "No collections available in this organization.")
                        color: root.dim
                        font.pixelSize: Style.font.caption
                      }

                      Repeater {
                        model: root.vault.formCollections
                        delegate: PickerRow {
                          required property var modelData
                          width: parent.width
                          label: modelData.name
                          glyph: "\u{F0290}"
                          picked: root.vault.isFormCollectionSelected(modelData.id)
                          // An item can be in several collections.
                          multi: true
                          onActivated: root.vault.toggleFormCollection(modelData.id)
                        }
                      }
                    }
                  }
                }
              }

              // FIELD: Username (Login only)
              FormLine {
                visible: root.vault.formTypeCode === 1
                label: Russian.translate(Omarchy.I18n.language, "USERNAME / EMAIL")
                placeholderText: "username or email address..."
                text: root.vault.formUsername
                onTextChanged: root.vault.formUsername = text
              }

              // FIELD: Password with Generator (Login only)
              Column {
                visible: root.vault.formTypeCode === 1
                width: parent.width
                spacing: Style.space(3)
                RowLayout {
                  width: parent.width
                  Text { textFormat: Text.PlainText; text: Russian.translate(Omarchy.I18n.language, "PASSWORD"); color: root.dim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }
                  Item { Layout.fillWidth: true }
                  // Opens the generator, which fills this field and returns.
                  PanelButton {
                    text: Russian.translate(Omarchy.I18n.language, "Generate...")
                    iconText: "󰌆"
                    fontSize: Style.font.caption
                    onClicked: root.vault.openGenerator()
                  }
                }
                Row {
                  width: parent.width
                  spacing: Style.space(6)
                  LineField {
                    id: formPassField
                    width: parent.width - eyeBtnForm.width - Style.space(6)
                    placeholderText: Russian.translate(Omarchy.I18n.language, "Password...")
                    password: !root.vault.formPasswordRevealed
                    inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
                    text: root.vault.formPassword
                    onTextChanged: root.vault.formPassword = text
                  }
                  PanelButton {
                    id: eyeBtnForm
                    iconText: root.vault.formPasswordRevealed ? "󰈉" : "󰈈"
                    tooltipText: root.vault.formPasswordRevealed ? Russian.translate(Omarchy.I18n.language, "Hide password") : Russian.translate(Omarchy.I18n.language, "Show password")
                    onClicked: root.vault.formPasswordRevealed = !root.vault.formPasswordRevealed
                  }
                }
              }

              // FIELD: TOTP Authenticator Key (Login only)
              FormSecret {
                visible: root.vault.formTypeCode === 1
                label: Russian.translate(Omarchy.I18n.language, "AUTHENTICATOR KEY (TOTP SECRET)")
                placeholderText: "e.g. JBSWY3DPEHPK3PXP (optional)..."
                text: root.vault.formTotp
                onTextChanged: root.vault.formTotp = text
              }

              // FIELD: Website URL (Login only)
              FormLine {
                visible: root.vault.formTypeCode === 1
                label: Russian.translate(Omarchy.I18n.language, "WEBSITE URL")
                placeholderText: "https://example.com/login..."
                text: root.vault.formUri
                onTextChanged: root.vault.formUri = text
              }

              // -----------------------------------------------------------
              // FORM FIELDS: Card
              // -----------------------------------------------------------
              // Expiry as two boxes here: the vault stores two values.
              FormLine {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "CARDHOLDER NAME")
                placeholderText: Russian.translate(Omarchy.I18n.language, "Name as printed on the card")
                text: root.vault.formCardholderName
                onTextChanged: root.vault.formCardholderName = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "BRAND")
                placeholderText: "Visa, Mastercard, Amex..."
                text: root.vault.formCardBrand
                onTextChanged: root.vault.formCardBrand = text
              }
              FormSecret {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "CARD NUMBER")
                placeholderText: "1234 5678 9012 3456"
                text: root.vault.formCardNumber
                onTextChanged: root.vault.formCardNumber = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "EXPIRY MONTH")
                placeholderText: Russian.translate(Omarchy.I18n.language, "MM")
                text: root.vault.formCardExpMonth
                onTextChanged: root.vault.formCardExpMonth = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "EXPIRY YEAR")
                placeholderText: Russian.translate(Omarchy.I18n.language, "YYYY")
                text: root.vault.formCardExpYear
                onTextChanged: root.vault.formCardExpYear = text
              }
              FormSecret {
                visible: root.vault.formTypeCode === 3
                label: Russian.translate(Omarchy.I18n.language, "SECURITY CODE")
                placeholderText: "CVV / CVC"
                text: root.vault.formCardCode
                onTextChanged: root.vault.formCardCode = text
              }

              // -----------------------------------------------------------
              // FORM FIELDS: Identity
              // -----------------------------------------------------------
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "TITLE")
                placeholderText: Russian.translate(Omarchy.I18n.language, "Mr, Ms, Dr...")
                text: root.vault.formIdTitle
                onTextChanged: root.vault.formIdTitle = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "FIRST NAME")
                text: root.vault.formIdFirstName
                onTextChanged: root.vault.formIdFirstName = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "MIDDLE NAME")
                text: root.vault.formIdMiddleName
                onTextChanged: root.vault.formIdMiddleName = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "LAST NAME")
                text: root.vault.formIdLastName
                onTextChanged: root.vault.formIdLastName = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "USERNAME")
                text: root.vault.formIdUsername
                onTextChanged: root.vault.formIdUsername = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "COMPANY")
                text: root.vault.formIdCompany
                onTextChanged: root.vault.formIdCompany = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "EMAIL")
                placeholderText: "name@example.com"
                text: root.vault.formIdEmail
                onTextChanged: root.vault.formIdEmail = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "PHONE")
                text: root.vault.formIdPhone
                onTextChanged: root.vault.formIdPhone = text
              }
              FormSecret {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "SOCIAL SECURITY NUMBER")
                text: root.vault.formIdSsn
                onTextChanged: root.vault.formIdSsn = text
              }
              FormSecret {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "PASSPORT NUMBER")
                text: root.vault.formIdPassport
                onTextChanged: root.vault.formIdPassport = text
              }
              FormSecret {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "LICENSE NUMBER")
                text: root.vault.formIdLicense
                onTextChanged: root.vault.formIdLicense = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "ADDRESS LINE 1")
                text: root.vault.formIdAddress1
                onTextChanged: root.vault.formIdAddress1 = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "ADDRESS LINE 2")
                text: root.vault.formIdAddress2
                onTextChanged: root.vault.formIdAddress2 = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "ADDRESS LINE 3")
                text: root.vault.formIdAddress3
                onTextChanged: root.vault.formIdAddress3 = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "CITY / TOWN")
                text: root.vault.formIdCity
                onTextChanged: root.vault.formIdCity = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "STATE / COUNTY")
                text: root.vault.formIdState
                onTextChanged: root.vault.formIdState = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "POSTAL CODE")
                text: root.vault.formIdPostalCode
                onTextChanged: root.vault.formIdPostalCode = text
              }
              FormLine {
                visible: root.vault.formTypeCode === 4
                label: Russian.translate(Omarchy.I18n.language, "COUNTRY")
                text: root.vault.formIdCountry
                onTextChanged: root.vault.formIdCountry = text
              }

              CustomFieldsEditor {
                vault: root.vault
                width: parent.width
                panel: root
              }

              // FIELD: Notes
              FormLine {
                label: Russian.translate(Omarchy.I18n.language, "NOTES")
                placeholderText: Russian.translate(Omarchy.I18n.language, "Additional secure notes...")
                text: root.vault.formNotes
                onTextChanged: root.vault.formNotes = text
              }

              // Favorite Star Toggle
              Row {
                spacing: Style.space(8)
                PanelButton {
                  text: root.vault.formFavorite ? "★ In Favorites" : "☆ Add to Favorites"
                  selected: root.vault.formFavorite
                  accent: Commons.Color.accent
                  fontSize: Style.font.bodySmall
                  onClicked: root.vault.formFavorite = !root.vault.formFavorite
                }
              }

              // Enter saves from anywhere in the form, except while a picker
              // has it. An editable field claims Return before any Shortcut and
              // calls submitForm() itself; this covers a masked field, or none.
              Shortcut {
                sequences: ["Return", "Enter"]
                enabled: root.vault.activeScreen === "edit" && root.vault.formPicker === "" && !root.vault.isLoading
                onActivated: editFormCol.submitForm()
              }

              // Save Action Button
              PanelButton {
                width: parent.width
                text: root.vault.isLoading
                  ? "Saving..."
                  : (root.vault.formIsEditing ? "Save Changes (Enter)" : "Create Item (Enter)")
                iconText: root.vault.isLoading ? "󰑐" : "󰄬"
                iconSpinning: root.vault.isLoading
                selected: true
                accent: Commons.Color.accent
                enabled: !root.vault.isLoading && root.vault.formPicker === ""
                onClicked: root.vault.saveItemForm()
              }

              Item { height: Style.space(12); width: 1 }
            }
          }
        }

        SyncStatusFooter {
          id: syncFooter
          panel: root
          vault: root.vault
        }
      }

      // Asks for the master password of a flagged item (see protect()).
      RepromptConfirm {
        id: repromptConfirm
        anchors.fill: parent
        panel: root
        vault: root.vault
      }

      // Ctrl+K: a searchable list of what the highlighted row or open item
      // can do (Model.itemActions()), each with its letter. Escape returns to
      // where the key was pressed. Overlaid with a scrim, like the re-prompt.
      Item {
        id: actionPalette
        anchors.fill: parent
        z: 25
        visible: shown

        property bool shown: false
        property string query: ""
        property int cursor: 0
        // Where Ctrl+K was pressed: the screen, and whether from the search box.
        property string fromScreen: "main"
        property bool fromSearch: false
        // The item Ctrl+K was pressed on. Actions run on this id, not the
        // cursor's row: a sync can reorder the list while the palette is open.
        property string itemId: ""
        property var all: []
        readonly property var actions: shown ? Model.filterActions(all, query) : []
        readonly property real rowHeight: Style.space(30)
        readonly property int visibleRows: 8

        onQueryChanged: cursor = 0

        function openFor() {
          var v = root.vault
          if (actionPalette.shown || repromptConfirm.shown || v.status !== "unlocked") return
          var screen = v.currentScreen
          var item = screen === "detail" ? v.detailItem : (screen === "main" ? v.getSelectedItem() : null)
          if (!item) return
          actionPalette.fromScreen = screen
          actionPalette.itemId = String(item.id || "")
          actionPalette.fromSearch = searchField.activeFocus
          actionPalette.all = Model.itemActions(item, {
            screen: screen,
            autoType: v.autoTypeEnabled,
            revealed: v.primaryRevealKey !== "" && v.isFieldRevealed(v.primaryRevealKey)
          })
          if (v.secretInjectionEnabled) {
            actionPalette.all = actionPalette.all.concat(Model.secretReferenceActions(item, v.items))
          }
          actionPalette.query = ""
          actionPalette.cursor = 0
          actionPalette.shown = true
          Qt.callLater(function() { if (actionPalette.shown) paletteField.forceActiveFocus() })
        }

        // Back to where it was opened.
        function close() {
          if (!actionPalette.shown) return
          actionPalette.shown = false
          actionPalette.all = []
          actionPalette.itemId = ""
          if (actionPalette.fromScreen === "main" && actionPalette.fromSearch) searchField.forceActiveFocus()
          else keyCatcher.forceActiveFocus()
        }

        function move(delta) {
          if (actions.length === 0) return
          cursor = (cursor + delta + actions.length) % actions.length
          var y = cursor * rowHeight
          if (y < paletteList.contentY) paletteList.contentY = y
          else if (y + rowHeight > paletteList.contentY + paletteList.height) {
            paletteList.contentY = y + rowHeight - paletteList.height
          }
        }

        function runAt(index) {
          if (index < 0 || index >= actions.length) return
          var action = actions[index]
          var screen = actionPalette.fromScreen
          var itemId = actionPalette.itemId
          // Closed first: an action may open a screen, a prompt or a form
          // that takes the keyboard itself.
          actionPalette.close()
          root.runPaletteAction(action, screen, itemId)
        }

        // Closed when the vault locks or the screen changes underneath it.
        Connections {
          target: root.vault
          function onStatusChanged() { if (root.vault.status !== "unlocked") actionPalette.close() }
          function onCurrentScreenChanged() { if (root.vault.currentScreen !== actionPalette.fromScreen) actionPalette.close() }
          // The open item was replaced (a new item's saved copy, a browse):
          // its actions were listed for the item before.
          function onDetailItemChanged() {
            if (!actionPalette.shown || actionPalette.fromScreen !== "detail") return
            var detail = root.vault.detailItem
            if (!detail || String(detail.id) !== actionPalette.itemId) actionPalette.close()
          }
        }

        Rectangle {
          anchors.fill: parent
          color: Commons.Color.menu.scrim
        }

        // Nothing underneath is reachable while it is open; a click outside
        // the card closes it.
        MouseArea {
          anchors.fill: parent
          acceptedButtons: Qt.AllButtons
          hoverEnabled: true
          onClicked: actionPalette.close()
        }

        BorderSurface {
          anchors.horizontalCenter: parent.horizontalCenter
          y: Style.space(56)
          width: Math.min(parent.width - Style.space(24), Style.space(380))
          implicitHeight: paletteContent.implicitHeight + Style.space(24)
          radius: Style.cornerRadius
          color: Commons.Color.popups.background
          borderSpec: Border.surfaceSpec("popups", "border", Commons.Color.accent, 1)

          MouseArea { anchors.fill: parent }

          Column {
            id: paletteContent
            anchors.centerIn: parent
            width: parent.width - Style.space(24)
            spacing: Style.space(8)

            PanelText {
              text: "\u{F0AE7}  Actions"
              color: Commons.Color.accent
              font.pixelSize: Style.font.body
              font.bold: true
            }

            LineField {
              id: paletteField
              width: parent.width
              placeholderText: Russian.translate(Omarchy.I18n.language, "Type to filter actions...")
              text: actionPalette.query
              onTextChanged: actionPalette.query = text
              onAccepted: actionPalette.runAt(actionPalette.cursor)
              Keys.onUpPressed: function(event) { actionPalette.move(-1); event.accepted = true }
              Keys.onDownPressed: function(event) { actionPalette.move(1); event.accepted = true }
              // Taken here: the panel's own Escape would leave the screen.
              Keys.onEscapePressed: function(event) {
                event.accepted = true
                actionPalette.close()
              }
            }

            PanelText {
              visible: actionPalette.actions.length === 0
              width: parent.width
              text: actionPalette.all.length === 0 ? "This item has no actions." : "No matching action."
              color: root.dim
              font.pixelSize: Style.font.bodySmall
            }

            PanelFlick {
              id: paletteList
              visible: actionPalette.actions.length > 0
              width: parent.width
              height: Math.min(actionPalette.visibleRows, actionPalette.actions.length) * actionPalette.rowHeight
              contentHeight: paletteRows.implicitHeight

              Column {
                id: paletteRows
                width: paletteList.width - root.scrollGutter
                spacing: 0

                Repeater {
                  model: actionPalette.actions

                  delegate: BorderSurface {
                    required property var modelData
                    required property int index
                    width: paletteRows.width
                    implicitHeight: actionPalette.rowHeight
                    radius: Style.cornerRadius
                    readonly property bool cursored: index === actionPalette.cursor
                    color: (cursored || rowMouse.containsMouse) ? Style.hoverFillFor(root.fg, Commons.Color.accent) : "transparent"
                    borderSpec: Border.surfaceSpec("menu", "border",
                      cursored ? Commons.Color.accent : "transparent", cursored ? 1 : 0)

                    MouseArea {
                      id: rowMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onEntered: actionPalette.cursor = index
                      onClicked: actionPalette.runAt(index)
                    }

                    PanelText {
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.left: parent.left
                      anchors.leftMargin: Style.space(10)
                      anchors.right: keyHint.left
                      anchors.rightMargin: Style.space(8)
                      text: modelData.label
                      color: cursored ? Commons.Color.accent : root.fg
                      font.pixelSize: Style.font.bodySmall
                      font.bold: cursored
                      elide: Text.ElideRight
                    }

                    PanelText {
                      id: keyHint
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.right: parent.right
                      anchors.rightMargin: Style.space(10)
                      text: modelData.key
                      color: root.dim
                      font.pixelSize: Style.font.caption
                    }
                  }
                }
              }
            }

            PanelText {
              width: parent.width
              text: Russian.translate(Omarchy.I18n.language, "Enter runs  ·  ↑↓ moves  ·  Esc closes")
              color: root.dim
              font.pixelSize: Style.font.caption
            }
          }
        }
      }

      // Overlaid beside mainColumn, outside the layout, so messages never
      // shift the active screen.
      StatusNotice {
        id: statusNotice
        // Above the footer, which an error that stays up would otherwise hide.
        anchors.bottomMargin: Style.space(10) + (syncFooter.shown ? syncFooter.height : 0)
        statusMessage: root.vault.flashMessage
        errorMessage: root.vault.errorMessage
        statusSuppressed: root.vault.totpFollowupActive
        foreground: root.fg
        surfaceColor: root.bar ? root.bar.background : Commons.Color.background
        accentColor: root.accent
        urgentColor: root.urgent
        fontFamily: root.fontFamily
        // Only while unlocked: a failed save outlives a lock or an account
        // switch, and reopening it then would put its form over another
        // vault (or none).
        actionLabel: root.vault.status === "unlocked" && root.vault.failedSave
          ? Model.plainLabel("Reopen " + Model.clipLabel(root.vault.failedSave.name, 24))
          : ""
        onActionRequested: root.vault.reopenFailedSave()
        onErrorDismissed: {
          // Dismissing also drops the Reopen recovery.
          root.vault.failedSave = null
          root.vault.errorMessage = ""
        }
      }
    }
  }
}
