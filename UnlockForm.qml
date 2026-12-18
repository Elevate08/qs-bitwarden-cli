import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// The lock-screen unlock controls (FIDO2, fingerprint, PIN, master password),
// shared by the panel lock screen and the SSH unlock popup.
Column {
  id: form

  required property var panel
  required property var vault

  // Text in the panel's font. Plain: what it shows may come from the vault.
  component FormText: Text {
    textFormat: Text.PlainText
    font.family: form.panel.fontFamily
  }

  // A centered line of it across the form, wrapped at words.
  component FormNote: FormText {
    width: parent ? parent.width : 0
    horizontalAlignment: Text.AlignHCenter
    wrapMode: Text.WordWrap
  }

  readonly property alias passwordField: passwordField
  readonly property alias pinField: pinField
  // The popup lets Tab reach the buttons; the panel keeps focus on the field.
  property bool buttonsFocusable: false
  // Whether the PIN/password controls are drawn: while locked or checking by
  // default; the SSH popup narrows it to "locked".
  property bool fieldsOffered: form.vault.status === "locked" || form.vault.status === "checking"
  // Drawn between the header and the controls (the SSH popup's request context).
  property alias context: contextSlot.data

  // One method at a time, first available of FIDO2, fingerprint, PIN, master
  // password. `chosen` (set by picking another method in the row) is ignored
  // once that method becomes unavailable (an exhausted PIN, a closed lid).
  property string chosen: ""
  readonly property string method: chosen !== "" && methodAvailable(chosen)
    ? chosen
    : (methodAvailable("fido") ? "fido"
      : (methodAvailable("fingerprint") ? "fingerprint"
        : (methodAvailable("pin") ? "pin" : "password")))
  // Every method set up and usable right now, in the order above; the row
  // offers each one, and a method turned off in settings is not in it.
  readonly property var availableMethods: ["fido", "fingerprint", "pin", "password"]
    .filter(function(name) { return methodAvailable(name) })
  // The master password and the PIN are typed into pinentry, a separate
  // process, when it is available; the fields below are used only where the
  // vault says (Model.typedSecretEntry()). Otherwise, while the vault helper
  // pinentry runs under is not up, the form waits for it with no field.
  readonly property bool typesHere: form.vault.typedSecretEntry === "field"
  readonly property bool pinentryOffered: form.vault.typedSecretEntry === "pinentry"
    && (method === "pin" || method === "password")
  readonly property bool waitingForHelper: !typesHere && !pinentryOffered
    && (method === "pin" || method === "password")
  // The field this method types into (none for fingerprint or FIDO2, nor
  // when pinentry takes the typing or the form waits for it).
  readonly property var focusField: !typesHere ? null : (method === "pin"
    ? pinField
    : (method === "password" ? passwordField : null))
  readonly property bool fidoBusy: form.vault.fidoScanning
    || form.vault.fidoAuthorized
    || (form.vault.isUnlocking && form.vault.pendingUnlockFrom === "fido")
  readonly property bool fingerprintBusy: form.vault.fingerprintScanning
    || form.vault.fingerprintAuthorized
    || (form.vault.isUnlocking && form.vault.pendingUnlockFrom === "fingerprint")
  // Submitting needs a known locked vault; typing does not.
  readonly property bool canSubmit: form.vault.status === "locked"
  readonly property bool busy: method === "pin"
    ? (form.vault.pinBusy || form.vault.isUnlocking)
    : form.vault.isUnlocking

  width: parent ? parent.width : 0
  spacing: Style.space(14)

  // Effective visibility, so this also runs when a parent hides the form. A
  // hand-picked method lasts as long as the screen that offered it.
  onVisibleChanged: {
    if (!visible) {
      resetReveal()
      // Hidden so pinentry can take the keyboard is not a close: the method
      // picked is still the one shown when the panel comes back, with
      // pinentry's notice if it failed.
      if (!form.vault.pinentryActive) form.chosen = ""
      return
    }
    armOfferedMethod()
  }

  // A method no longer offered must not leave its reader or key waiting.
  onMethodChanged: {
    if (method !== "fido") form.vault.releaseFidoUnlock()
    if (method !== "fingerprint") form.vault.cancelFingerprintUnlock()
    armOfferedMethod()
  }

  // Arms the offered presence method; every path that shows the form comes
  // through here.
  function armOfferedMethod() {
    if (!visible || !fieldsOffered || form.vault.status !== "locked") return
    if (form.vault.isUnlocking) return
    if (method === "fido") form.vault.startFidoUnlock()
    else if (method === "fingerprint") form.vault.startFingerprintUnlock()
    // A default PIN or password method: open pinentry, once per showing.
    else if (form.pinentryOffered && !form.vault.pinentryAutoAsked && !form.vault.pinentryActive) {
      form.vault.pinentryAutoAsked = true
      form.submitCurrentMethod()
    }
  }

  onFieldsOfferedChanged: armOfferedMethod()

  function methodAvailable(name) {
    if (name === "fido") return form.vault.fidoReady
    if (name === "fingerprint") return form.vault.fingerprintReady
    if (name === "pin") return form.vault.pinReady
    return name === "password"
  }

  function methodLabel(name) {
    if (name === "fido") return "FIDO2 Key"
    if (name === "fingerprint") return "Fingerprint"
    if (name === "pin") return "PIN"
    return "Password"
  }

  // English; the tile translates it.
  function methodTooltip(name) {
    if (name === "password") return "Unlock with your master password"
    if (name === "fido") return "Unlock with your FIDO2 key"
    if (name === "fingerprint") return "Unlock with fingerprint"
    return "Unlock with PIN"
  }

  function methodIcon(name) {
    if (name === "fido") return "󰟵"
    if (name === "fingerprint") return "󰈷"
    if (name === "pin") return "󰌿"
    return "󰌋"
  }

  function useMethod(name) {
    if (name === "" || !methodAvailable(name)) return
    form.chosen = name
    form.vault.cancelFingerprintUnlock()
    form.vault.releaseFidoUnlock()
    if (name === "fingerprint") {
      form.vault.startFingerprintUnlock()
      return
    }
    if (name === "fido") {
      form.vault.startFidoUnlock()
      return
    }
    // A typed method with pinentry: picking it is asking to type, so open it.
    if (form.pinentryOffered) {
      form.vault.pinentryAutoAsked = true
      form.submitCurrentMethod()
      return
    }
    if (form.focusField) form.focusField.forceActiveFocus()
  }

  function submitCurrentMethod() {
    if (form.waitingForHelper) return
    if (form.pinentryOffered) {
      if (form.method === "pin") form.vault.unlockPinWithPinentry()
      else form.vault.unlockWithPinentry()
    } else if (form.method === "pin") form.vault.submitPinUnlock()
    else form.vault.unlockVault()
  }

  // Re-point, never copy: see syncLoginFields() in Panel.qml.
  function syncFromVault() {
    pinField.text = Qt.binding(function() { return form.vault.pinEntry })
    passwordField.text = Qt.binding(function() { return form.vault.masterPassword })
    if (!form.vault.masterPassword) resetReveal()
  }

  function resetReveal() {
    eyeBtnUnlock.revealed = false
  }

  Column {
    anchors.horizontalCenter: parent.horizontalCenter
    spacing: Style.space(6)

    FormText {
      id: fingerprintIcon
      anchors.horizontalCenter: parent.horizontalCenter
      text: form.method === "fido" ? "󰟵" : (form.fingerprintBusy ? "󰈷" : "󰌋")
      // Accent the key glyph on the PIN and password screens too.
      color: Commons.Color.accent
      opacity: 0.85
      font.pixelSize: Style.space(38)

      SequentialAnimation on opacity {
        running: form.vault.fingerprintScanning || form.vault.fidoScanning
        loops: Animation.Infinite
        NumberAnimation { to: 0.35; duration: 700; easing.type: Easing.InOutQuad }
        NumberAnimation { to: 0.95; duration: 700; easing.type: Easing.InOutQuad }
        onStopped: fingerprintIcon.opacity = 0.85
      }
    }

    FormText {
      anchors.horizontalCenter: parent.horizontalCenter
      text: form.vault.status === "unlocked"
        ? form.vault.t("Loading SSH keys")
        : (form.method === "password" ? form.vault.t("Enter Master Password")
          : (form.method === "pin" ? form.vault.t("Enter PIN") : form.vault.t("Unlock Vault")))
      color: form.panel.fg
      font.pixelSize: Style.font.title
      font.bold: true
    }

    FormText {
      visible: form.vault.userEmail !== ""
      anchors.horizontalCenter: parent.horizontalCenter
      text: form.vault.userEmail
      color: form.panel.dim
      font.pixelSize: Style.font.bodySmall
    }
  }

  Column {
    id: contextSlot
    visible: children.length > 0
    width: parent.width
    spacing: Style.space(12)
  }

  // Only on the FIDO2 screen: no other has a key to touch.
  FormNote {
    visible: form.method === "fido" && form.vault.fidoMessage !== ""
    text: form.vault.fidoMessage
    color: form.fidoBusy ? Commons.Color.accent : form.panel.dim
    font.pixelSize: Style.font.bodySmall
  }

  FormNote {
    visible: form.method === "fingerprint" && form.vault.fingerprintMessage !== ""
    text: form.vault.fingerprintMessage
    // Accented for the whole attempt, verification included.
    color: form.fingerprintBusy ? Commons.Color.accent : form.panel.dim
    font.pixelSize: Style.font.bodySmall
  }

  // Why the last FIDO2 attempt failed, on every screen, so it follows the user
  // to the next method.
  FormNote {
    visible: form.vault.fidoError !== ""
    text: form.vault.fidoError
    color: form.panel.urgent
    font.pixelSize: Style.font.bodySmall
  }

  // Why the last fingerprint attempt failed, on every screen, likewise.
  FormNote {
    visible: form.vault.fingerprintError !== ""
    text: form.vault.fingerprintError
    color: form.panel.urgent
    font.pixelSize: Style.font.bodySmall
  }

  // Offered on the master-password screen, which can enroll.
  FormNote {
    visible: form.method === "password" && form.vault.fingerprintUnlock
      && form.vault.fingerprintAvailable && !form.vault.fingerprintStored
    text: "󰈷  " + form.vault.t("Unlock once with your master password to enable fingerprint unlock.")
    color: form.panel.dim
    font.pixelSize: Style.font.caption
  }

  // A rejected PIN stays shown after an exhausted PIN method disappears.
  FormNote {
    visible: form.fieldsOffered && form.method !== "pin" && form.vault.pinUnlockError !== ""
    text: form.vault.pinUnlockError
    color: form.panel.urgent
    font.pixelSize: Style.font.bodySmall
  }

  // Fingerprint needs no field and no Unlock button.
  Button {
    visible: form.fieldsOffered && form.method === "fingerprint"
    width: parent.width
    text: form.vault.isUnlocking
      ? form.vault.t("Unlocking...")
      : (form.vault.fingerprintScanning ? form.vault.t("Waiting for fingerprint...") : form.vault.t("Unlock with Fingerprint"))
    iconText: form.vault.isUnlocking ? "󰑐" : "󰈷"
    iconSpinning: form.vault.isUnlocking
    selected: true
    accent: Commons.Color.accent
    fontFamily: form.panel.fontFamily
    focusable: form.buttonsFocusable
    enabled: !form.vault.isUnlocking && !form.vault.fingerprintScanning
    onClicked: form.vault.startFingerprintUnlock()
  }

  Button {
    visible: form.fieldsOffered && form.method === "fido"
    width: parent.width
    text: (form.vault.fidoAuthorized || form.vault.isUnlocking)
      ? form.vault.t("Unlocking...")
      : (form.vault.fidoScanning ? form.vault.t("Waiting for your key...") : form.vault.t("Unlock with FIDO2 Key"))
    iconText: (form.vault.fidoAuthorized || form.vault.isUnlocking) ? "󰑐" : "󰟵"
    iconSpinning: form.vault.fidoAuthorized || form.vault.isUnlocking
    selected: true
    accent: Commons.Color.accent
    fontFamily: form.panel.fontFamily
    focusable: form.buttonsFocusable
    enabled: !form.vault.isUnlocking && !form.vault.fidoScanning
    onClicked: form.vault.startFidoUnlock()
  }

  Column {
    visible: form.fieldsOffered && form.method === "pin" && form.typesHere
    width: parent.width
    spacing: Style.space(8)

    FormText {
      text: "PIN"
      color: form.panel.dim
      font.pixelSize: Style.font.caption
      font.bold: true
    }

    LineField {
      id: pinField
      width: parent.width
      placeholderText: form.vault.t("Enter your PIN...")
      password: true
      inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
      text: form.vault.pinEntry
      onTextChanged: form.vault.pinEntry = text.replace(/[^0-9]/g, "")
      onAccepted: form.vault.submitPinUnlock()
      // Hidden is not enough: a hidden field keeps keys focus pushes to it.
      enabled: form.typesHere && !form.vault.pinBusy && !form.vault.isUnlocking
    }

    FormText {
      visible: form.vault.pinUnlockError !== ""
      width: parent.width
      text: form.vault.pinUnlockError
      color: form.panel.urgent
      font.pixelSize: Style.font.bodySmall
      wrapMode: Text.WordWrap
    }
  }

  Row {
    visible: form.fieldsOffered && form.method === "password" && form.typesHere
    width: parent.width
    spacing: Style.space(8)

    LineField {
      id: passwordField
      width: parent.width - eyeBtnUnlock.width - Style.space(8)
      placeholderText: form.vault.t("Master password...")
      password: !eyeBtnUnlock.revealed
      inputMethodHints: Qt.ImhSensitiveData | Qt.ImhNoPredictiveText | Qt.ImhNoAutoUppercase
      text: form.vault.masterPassword
      onTextChanged: form.vault.masterPassword = text
      onActiveFocusChanged: if (activeFocus) form.vault.prepareUnlock()
      onAccepted: form.vault.unlockVault()
      enabled: form.typesHere && !form.vault.isUnlocking
    }

    Button {
      id: eyeBtnUnlock
      property bool revealed: false
      iconText: revealed ? "󰈉" : "󰈈"
      tooltipText: revealed ? form.vault.t("Hide password") : form.vault.t("Show password")
      fontFamily: form.panel.fontFamily
      focusable: form.buttonsFocusable
      onClicked: revealed = !revealed
    }
  }

  // The PIN's own field shows this when pinentry takes the typing.
  FormNote {
    visible: form.fieldsOffered && form.method === "pin" && form.pinentryOffered
      && form.vault.pinUnlockError !== ""
    text: form.vault.pinUnlockError
    color: form.panel.urgent
    font.pixelSize: Style.font.bodySmall
  }

  // Where the typing happens, on the two typed methods.
  FormNote {
    visible: form.fieldsOffered && form.pinentryOffered && String(form.vault.pinentryNotice || "") === ""
    text: form.method === "pin"
      ? form.vault.t("Your PIN is typed in a separate window, not in this panel.")
      : form.vault.t("Your master password is typed in a separate window, not in this panel.")
    color: form.panel.dim
    font.pixelSize: Style.font.caption
  }

  // The same window, once the vault helper it runs under is up.
  FormNote {
    visible: form.fieldsOffered && form.waitingForHelper
    text: form.method === "pin"
      ? form.vault.t("Your PIN is typed in a separate window once the vault helper is running.")
      : form.vault.t("Your master password is typed in a separate window once the vault helper is running.")
    color: form.panel.dim
    font.pixelSize: Style.font.caption
  }

  // Pinentry failed (the Unlock button tries it again), or the panel's own
  // field was picked after that and what is typed stays in the shell.
  FormNote {
    visible: form.fieldsOffered && text !== ""
      && (form.method === "pin" || form.method === "password")
    text: String(form.vault.pinentryNotice || "")
    color: form.panel.dim
    font.pixelSize: Style.font.caption
  }

  // After a failed pinentry, typing here is the user's choice, never the
  // panel's: see pinentryDeclined in Service.qml.
  Button {
    visible: form.fieldsOffered && form.pinentryOffered && String(form.vault.pinentryNotice || "") !== ""
    width: parent.width
    text: form.vault.t("Type it here instead")
    iconText: "󰌌"
    fontFamily: form.panel.fontFamily
    focusable: form.buttonsFocusable
    enabled: !form.busy
    onClicked: {
      form.vault.declinePinentry()
      Qt.callLater(function() { if (form.focusField) form.focusField.forceActiveFocus() })
    }
  }

  Button {
    visible: form.fieldsOffered && form.method !== "fingerprint" && form.method !== "fido"
    width: parent.width
    text: form.busy ? (form.method === "pin" ? form.vault.t("Checking...") : form.vault.t("Unlocking..."))
      : (form.waitingForHelper ? form.vault.t("Waiting for the vault helper...")
        : (form.canSubmit ? form.vault.t("Unlock Vault") : form.vault.t("Checking vault status...")))
    iconText: form.busy || !form.canSubmit || form.waitingForHelper ? "󰑐" : "󰌋"
    iconSpinning: form.busy || !form.canSubmit || form.waitingForHelper
    selected: true
    accent: Commons.Color.accent
    fontFamily: form.panel.fontFamily
    focusable: form.buttonsFocusable
    enabled: !form.busy && form.canSubmit && !form.waitingForHelper
    onClicked: form.submitCurrentMethod()
  }

  // Every available method side by side, one column each; the current one
  // is selected. Only when there is a choice to make.
  Row {
    id: methodRow
    visible: form.fieldsOffered && form.availableMethods.length > 1
    width: parent.width
    spacing: Style.space(6)

    Repeater {
      model: form.availableMethods

      delegate: ChoiceTile {
        required property string modelData
        panel: form.panel
        width: (methodRow.width - methodRow.spacing * (form.availableMethods.length - 1))
          / Math.max(1, form.availableMethods.length)
        glyph: form.methodIcon(modelData)
        label: form.vault.t(form.methodLabel(modelData))
        selected: form.method === modelData
        tooltipText: form.vault.t(form.methodTooltip(modelData))
        focusable: form.buttonsFocusable
        onClicked: form.useMethod(modelData)
      }
    }
  }
}
