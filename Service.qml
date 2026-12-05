import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pam
import qs.Commons
import "BitwardenModel.js" as Model
import "TotpModel.js" as Totp

// The vault, once per shell. The bar (and Panel.qml) exists once per monitor;
// the shell loads this `service` entry point once and hands it to every bar
// via `bar.shell.serviceFor()`, and each Panel.qml is a view of it. A view
// that cannot reach it creates a private one (Model.vaultHostDecision), so
// this must also work as a single view's own vault.
Item {
  id: root

  // Injected by the shell's service loader. A private host has neither.
  property var shell: null
  property var manifest: null

  // Created by a view for itself because the shared service was unavailable.
  property bool privateHost: false

  // -------------------------------------------------------------------------
  // Views
  // -------------------------------------------------------------------------
  //
  // Attached bar copies, in attach order. A view detaches when destroyed (an
  // unplugged monitor), leaving the vault running.
  property var views: []
  readonly property int viewCount: views.length

  function attachView(view) {
    if (!view || views.indexOf(view) !== -1) return
    // Settings first: the first attach starts the vault, with these settings.
    if (view.settings) updateSettings(view.settings)
    views = views.concat([view])
  }

  // The view that acts when the vault needs the screen; see
  // Model.presenterIndex().
  readonly property string focusedScreen: Hyprland.focusedMonitor
    ? String(Hyprland.focusedMonitor.name || "") : ""
  readonly property var presenter: {
    var summaries = []
    for (var i = 0; i < views.length; i++) {
      summaries.push({ opened: views[i].opened === true, screen: views[i].screenName })
    }
    var index = Model.presenterIndex(summaries, focusedScreen)
    return index >= 0 ? views[index] : nullPresenter
  }

  // Runs fn on every attached view.
  function eachView(fn) {
    var list = views.slice()
    for (var i = 0; i < list.length; i++) fn(list[i])
  }

  // Whether any view's popout is open.
  readonly property bool opened: {
    for (var i = 0; i < views.length; i++) {
      if (views[i].opened === true) return true
    }
    return false
  }

  // Live once a view is attached; see onLiveChanged.
  readonly property bool live: viewCount > 0
  property bool started: false

  // Presenter stand-in when no view is attached, so late callbacks are safe.
  QtObject {
    id: nullPresenter
    readonly property bool opened: false
    readonly property string screenName: ""
    function showPopout() {}
    function hidePopout() {}
    function focusField(name) {}
    function fieldHasFocus(name) { return false }
    function focusState() { return null }
    function loginFieldHasFocus() { return false }
    function unlockFieldHasFocus() { return false }
    function syncLoginFields() {}
    function syncSensitiveFields() {}
    function revealListIndex(index) {}
  }

  function detachView(view) {
    var index = views.indexOf(view)
    if (index === -1) return
    var next = views.slice()
    next.splice(index, 1)
    views = next
  }

  // -------------------------------------------------------------------------
  // Settings
  // -------------------------------------------------------------------------
  //
  // The bar entry's inline object in shell.json. A service only gets a load-time
  // snapshot, so views (whose `settings` the bar keeps current) push them here;
  // every view carries the same entry.
  property var settings: ({})

  function updateSettings(next) {
    settings = next || ({})
  }

  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }


  // Settings, validated on the way in (nothing validates shell.json); see
  // intSetting() in BitwardenModel.js.
  readonly property int autoSyncMinutes: Model.intSetting("autoSyncMinutes", setting("autoSyncMinutes"))
  readonly property int autoLockMinutes: Model.intSetting("autoLockMinutes", setting("autoLockMinutes"))
  readonly property int clearClipboardSec: Model.intSetting("clearClipboardSec", setting("clearClipboardSec"))
  readonly property bool lockOnScreenLock: Model.boolSetting("lockOnScreenLock", setting("lockOnScreenLock", true))
  readonly property bool lockOnSuspend: Model.boolSetting("lockOnSuspend", setting("lockOnSuspend", true))
  readonly property bool rememberSession: Model.boolSetting("rememberSession", setting("rememberSession", true))
  readonly property int autoCopyTotpSec: Model.intSetting("autoCopyTotpSec", setting("autoCopyTotpSec"))
  readonly property bool closeOnCopy: Model.boolSetting("closeOnCopy", setting("closeOnCopy", true))
  readonly property bool autoTypeEnabled: Model.boolSetting("autoTypeEnabled", setting("autoTypeEnabled", false))
  readonly property bool colorizeIcon: Model.boolSetting("colorizeIcon", setting("colorizeIcon", false))
  readonly property bool suggestOnOpen: Model.boolSetting("suggestOnOpen", setting("suggestOnOpen", true))
  // Bitwarden's "Show website icons", on by default as there; see
  // websiteIconUrl() in BitwardenModel.js.
  readonly property bool showWebsiteIcons: Model.boolSetting("showWebsiteIcons", setting("showWebsiteIcons", false))
  // The vault list and an item's detail side by side (the view decides
  // whether the screen is wide enough).
  readonly property bool sideBySide: Model.boolSetting("sideBySide", setting("sideBySide", true))
  // One request a day to GitHub's releases API; off makes none.
  readonly property bool checkForUpdates: Model.boolSetting("checkForUpdates", setting("checkForUpdates", true))
  // Node's compile cache for `bw`, off unless asked for; see
  // probeBwCompileCache().
  readonly property bool bwCompileCache: Model.boolSetting("bwCompileCache", setting("bwCompileCache", false))
  // { checkedAt, latest } of the last release check, kept in update-check.json
  // in the plugin's state directory (not shell.json: writing a setting reloads
  // the shell) and read when Settings opens.
  property var updateCheckState: null
  // Where this copy came from (parsePluginVersionProbe()), read on opening Settings.
  property var pluginVersionInfo: null
  readonly property string pluginVersionLabel: pluginVersionInfo ? Model.versionLabel(pluginVersionInfo) : ""
  readonly property string updateAvailableVersion:
    Model.updateAvailable(pluginVersionInfo, updateCheckState, checkForUpdates)
  readonly property string pluginUpdateCommandText: Model.pluginUpdateCommandText()
  readonly property bool pluginUpdateCanLaunch: Boolean(pluginVersionInfo && pluginVersionInfo.terminal)
  readonly property bool fingerprintUnlock: Model.boolSetting("fingerprintUnlock", setting("fingerprintUnlock", false))
  readonly property bool fidoUnlock: Model.boolSetting("fidoUnlock", setting("fidoUnlock", false))
  readonly property bool pinUnlock: Model.boolSetting("pinUnlock", setting("pinUnlock", false))
  // Type the master password and PIN into the plugin's own pinentry, a
  // separate process, rather than the panel. It is the only one: a
  // `pinentryProgram` or `omarchyPinentry` left in shell.json is ignored.
  readonly property bool usePinentry: Model.boolSetting("usePinentry", setting("usePinentry", true))
  // pinentry/omarchy-pinentry by absolute path from this file's directory.
  readonly property string omarchyPinentryPath: Model.omarchyPinentryPath(sshAgentPluginDir)
  // Opt-in: nothing starts, binds or opens a FIFO while false.
  readonly property bool sshAgentEnabled: Model.boolSetting("sshAgentEnabled", setting("sshAgentEnabled", false))
  readonly property bool sshAgentUnlockOnDemand: Model.boolSetting("sshAgentUnlockOnDemand", setting("sshAgentUnlockOnDemand", false))
  readonly property bool sshAgentApprovalPopup: Model.boolSetting("sshAgentApprovalPopup", setting("sshAgentApprovalPopup", true))
  readonly property bool sshAgentNotifyFallback: Model.boolSetting("sshAgentNotifyFallback", setting("sshAgentNotifyFallback", true))
  readonly property bool sshAgentTerminalApproval: Model.boolSetting("sshAgentTerminalApproval", setting("sshAgentTerminalApproval", false))
  readonly property int sshAgentApprovalWindowSec: Model.intSetting("sshAgentApprovalWindowSec", setting("sshAgentApprovalWindowSec"))
  // Opt-in: the helper opens no secret socket while false.
  readonly property bool secretInjectionEnabled: Model.boolSetting("secretInjectionEnabled", setting("secretInjectionEnabled", false))
  readonly property bool secretInjectionHeadlessUnlock: Model.boolSetting("secretInjectionHeadlessUnlock", setting("secretInjectionHeadlessUnlock", false))
  readonly property int secretInjectionApprovalWindowSec: Model.intSetting("secretInjectionApprovalWindowSec", setting("secretInjectionApprovalWindowSec"))

  // State
  // status: "checking" | "unauthenticated" | "locked" | "unlocked"
  property string status: "checking"
  property string userEmail: ""
  property string session: ""
  property string masterPassword: ""

  // Login form state
  property string loginMethod: "email" // "email" | "apikey"
  property string loginEmail: ""
  property string loginPassword: ""
  property string login2faCode: ""
  property string loginServerRegion: "us" // "us" | "eu" | "custom"
  property string loginServerUrl: ""
  property string loginClientId: ""
  property string loginClientSecret: ""
  property bool show2faField: false
  // Whether the running attempt carries --code; distinguishes a rejected code
  // from new-device verification (loginNeedsDeviceVerification()).
  property bool loginAttemptHadCode: false
  // Bitwarden asked for new-device verification.
  property bool loginDeviceVerification: false

  // The two-step method passed to bw, or -1 to let bw decide (right when the
  // account has one). See TWO_FACTOR_METHODS.
  property int login2faMethod: rememberedTwoFactorMethod
  // Picked in this login rather than remembered. A remembered method may be
  // stale, so an unconfirmed one is dropped and retried without.
  property bool login2faMethodConfirmed: false
  property bool show2faMethodPicker: false
  // New-device verification has its own code stage and login path; see
  // deviceVerificationLoginCommand().
  property string loginDeviceCode: ""
  property bool showDeviceCodeField: false
  // The one login with bw's prompts enabled is in flight.
  property bool deviceVerificationAttempt: false
  property bool deviceVerificationPending: false
  // When the login began waiting on a second factor (epoch ms, 0 if not). A
  // closed panel keeps it alive for SECOND_FACTOR_WINDOW_MS.
  property double secondFactorStartedAt: 0
  // This login's one automatic retry at delivering the password is spent.
  property bool loginPasswordRetryUsed: false
  // Email login stages: credentials, method picker, two-step code, device
  // verification. One at a time.
  readonly property bool loginCredentialsStage:
    !show2faField && !show2faMethodPicker && !showDeviceCodeField
  readonly property string login2faMethodLabel: Model.twoFactorMethodLabel(login2faMethod)
  // The method the last attempt sent.
  property int loginAttemptMethod: -1
  // Per login email; follows loginEmail as it is typed.
  readonly property var twoFactorMethodStore: setting("twoFactorMethods", null)
  readonly property int rememberedTwoFactorMethod:
    Model.rememberedTwoFactorMethodFor(twoFactorMethodStore, loginEmail)

  // When the panel last launched a terminal login (epoch ms, 0 if never); a
  // handoff is only read shortly after. See sessionHandoffReadCommand().
  property double terminalLoginStartedAt: 0

  // Navigation: "main" | "detail" | "history" | "edit" | "settings" | "setup" | "pin" |
  // "fingerprint" | "generator" | "sends" | "sshApproval" | "locked". Lock and
  // login screens follow `status`; "locked" only moves off the open screen.
  property string currentScreen: "main"
  property string screenBeforeSettings: "main"

  // Dependency / setup state
  property var dependencies: ({ items: [], hasOmarchy: true })
  property bool depsChecked: false
  property bool setupDismissed: false
  // The last dependency probe's output, and `bw -v` cached by the binary's
  // identity (dependencyBwId()) so opening the panel does not start Node.
  property string depsRaw: ""
  property bool bwVersionKnown: false
  property string bwVersionId: ""
  property string bwVersionValue: ""
  property string listReadMode: "sanitized"
  property var sshCapability: Model.defaultSshCapability()
  // Show setup instead of probing `bw`; see setupGateActive().
  readonly property bool setupGated: Model.setupGateActive(dependencies, depsChecked, setupDismissed)
  // The first `bw status` was started; on a fresh install it waits for setup.
  property bool statusProbeStarted: false
  // A required tool was seen missing; cleared after the post-install probe.
  property bool setupWasGated: false
  property string settingsFlash: ""
  // Settings opens on its categories (settingsPage ""); a category opens a
  // page of its own. The highlighted category is kept by id across opens, so
  // Enter goes back to where you were, and a category appearing once the
  // probe finishes (SSH agent) does not move it.
  property string settingsPage: ""
  property string settingsCategoryId: Model.SETTINGS_GROUPS[0].id
  readonly property var settingsCategories: Model.settingsCategories(dependencies, depsChecked)
  readonly property int settingsCategoryIndex: Math.max(0,
    settingsCategories.findIndex(function(c) { return c.id === settingsCategoryId }))
  readonly property var settingsPageGroup: Model.settingsGroup(settingsPage)
  property int settingsIndex: 0
  // The open page's rows; none on the category list.
  readonly property var settingsEntries: Model.pageSettings(settingsPage, dependencies, depsChecked,
    { secretInjectionEnabled: secretInjectionEnabled })

  // Vault data
  property var items: []
  // Reuse loaded data until stale (`bw list items` is slow); mutations always
  // reload.
  property double itemsLoadedAt: 0
  property double orgsLoadedAt: 0
  property double foldersLoadedAt: 0
  readonly property int itemsFreshMs: 60000
  // Organizations and folders outlive an item refresh many times over.
  readonly property int metaFreshMs: 600000
  property var filteredItems: []
  property var organizations: []
  property string selectedOrg: "all" // "all" | "personal" | orgId
  property var folders: []
  property string selectedFolder: "all" // "all" | "none" | folderId
  // The open filter group: "" | "folders" | "organizations" | "types".
  property string openFilterGroup: ""
  property int filterOptionIndex: 0

  readonly property int filterRowHeight: Style.space(30)
  readonly property int filterVisibleRows: 5
  readonly property var currentFilterOptions: openFilterGroup === "" ? [] : filterOptions(openFilterGroup)
  readonly property int currentFilterVisibleRows: openFilterGroup === "types" ? currentFilterOptions.length : filterVisibleRows
  // Added to the panel's height cap so the drawer opens downward.
  readonly property int filterDrawerHeight: openFilterGroup === ""
    ? 0
    : Style.space(30) + Math.min(currentFilterVisibleRows, currentFilterOptions.length) * filterRowHeight + Style.space(8)
  property string formFolderId: ""
  property string newFolderName: ""
  // The expanded item-form picker: folder, organization, "customAdd",
  // "customLabel:<row>" or "customLinked:<row>".
  property string formPicker: ""
  property var formCollections: []
  property var formCollectionIds: []
  property bool formCollectionsLoading: false
  property bool creatingFolder: false
  property string searchQuery: ""
  // The search box's text split into free text and filter tokens
  // (Model.parseSearchQuery()); the panel draws the tokens as chips.
  readonly property var searchParsed: Model.parseSearchQuery(searchQuery, folders, organizations)
  // What the search box offers below it: the starters on an empty box only.
  readonly property var searchSuggestions: Model.searchFilterSuggestions(searchQuery, folders, organizations)
    .filter(function(s) { return !s.starter || root.searchQuery === "" })
  property string selectedCategory: "all"
  property int selectedIndex: 0

  // Selected item detail
  property var detailItem: null
  property string detailPassword: ""

  // Side by side, the highlighted row is previewed beside the list: while
  // `previewing`, `detailItem` is its public view (never a secret) and the
  // screen stays "main", so the list keeps its keys. A preview is not an open
  // item: it grants no re-prompt and teaches no suggestion. The first action
  // that needs one opens it (engagePreview()).
  property bool previewPane: false
  property bool previewing: false
  readonly property var previewRow: previewPane && opened && status === "unlocked" && currentScreen === "main"
    ? getSelectedItem() : null
  onPreviewRowChanged: Qt.callLater(refreshPreview)

  function refreshPreview() {
    var allowed = previewPane && opened && status === "unlocked" && currentScreen === "main"
    var row = allowed ? getSelectedItem() : null
    if (!row) {
      if (previewing) clearPreview()
      return
    }
    // A `bw get item` still running was for an item open before.
    invalidateEpochOperation("detail")
    delete queuedReads["detail"]
    // An SSH key is a public record, and publicItemDetail() has no key.
    var source = row.rawObject && !row.secretsHeld ? Model.itemDetailFromObject(row.rawObject) : row
    var shown = row.typeCode === 5 ? source : Model.publicItemDetail(source)
    var changed = !previewing || !detailItem || String(detailItem.id) !== String(row.id)
    previewing = true
    revealedFields = ({})
    showDeleteConfirm = false
    detailPassword = ""
    if (changed) liveTotp = ""
    detailItem = shown
    // Settled first, as browsing is: no code per row an arrow passes. A
    // re-prompt item's waits for its eye or its copy.
    if (shown.hasTotp && !itemNeedsReprompt(row)) previewTotpTimer.restart()
    else previewTotpTimer.stop()
  }

  function clearPreview() {
    previewing = false
    previewTotpTimer.stop()
    revealedFields = ({})
    detailItem = null
    liveTotp = ""
  }

  // Opens the previewed item as `e` would, without learning from it.
  function engagePreview() {
    if (!previewing || !detailItem) return
    var row = Model.findItemById(items, String(detailItem.id))
    if (row) openDetail(row, true)
  }

  Timer {
    id: previewTotpTimer
    interval: 120
    onTriggered: {
      if (root.previewing && root.detailItem && root.detailItem.hasTotp
          && !root.itemNeedsReprompt(root.detailItem)) root.fetchTotp(root.detailItem.id)
    }
  }

  // Which field of the shown item was just copied ("<id>/<field>"), for the
  // mark beside it. Set only once the copy is under way, so a cancelled
  // re-prompt or a refused read marks nothing.
  property string copiedKey: ""

  function markCopied(itemId, field) {
    if (!itemId || !field) return
    copiedKey = String(itemId) + "/" + field
    copiedTimer.restart()
  }

  function isCopied(field) {
    return !!detailItem && copiedKey === String(detailItem.id) + "/" + field
  }

  Timer {
    id: copiedTimer
    interval: 1500
    onTriggered: root.copiedKey = ""
  }
  // Revealed sensitive fields of the open item: field key (as the helper names
  // them: "password", "notes", "cardNumber", "cardCode", "ssn",
  // "passportNumber", "licenseNumber", "customField:<index>", plus "totp",
  // which has no value here) -> its value. Each eye is separate. A value is
  // fetched when its eye is clicked and dropped when it is hidden, the item is
  // closed or another opened, the screen is left or the vault locks.
  property var revealedFields: ({})

  function isFieldRevealed(key) { return revealedFields[key] !== undefined }

  // What a revealed field shows; `listed` (the masked placeholder) otherwise.
  function shownSecret(key, listed) {
    var value = revealedFields[key]
    return value !== undefined && value !== "" ? value : listed
  }

  // `value` undefined hides the field.
  function setFieldRevealed(key, value) {
    var next = {}
    for (var k in revealedFields) next[k] = revealedFields[k]
    if (value !== undefined) next[key] = String(value)
    else delete next[key]
    revealedFields = next
  }

  // Revealing a field of a re-prompt item asks for the master password
  // first; hiding one never does.
  function toggleFieldReveal(key) {
    var item = detailItem
    if (!item) return
    if (isFieldRevealed(key)) {
      setFieldRevealed(key, undefined)
      // A re-prompt item's code is fetched when it is revealed only.
      if (key === "totp" && itemNeedsReprompt(item)) liveTotp = ""
      return
    }
    withReprompt(item, function() { root.revealField(item, key) })
  }

  function revealField(item, key) {
    if (key === "totp") {
      // The code is computed in the helper; there is no value to fetch.
      setFieldRevealed("totp", "")
      fetchTotp(String(item.id))
      return
    }
    readDetailSecret(item, key, function(value) { root.setFieldRevealed(key, value) })
  }

  // Whether the detail shows (and keeps refreshing) its TOTP code: always,
  // except that a re-prompt item's code waits for its eye.
  function totpWanted(item) {
    return !!item && (!itemNeedsReprompt(item) || isFieldRevealed("totp"))
  }

  // The list row of an item whose secrets the helper holds, else null.
  function helperRow(id) {
    if (!vaultHelperActive) return null
    var row = Model.findItemById(items, String(id))
    return row && row.secretsHeld ? row : null
  }

  // The open item's one secret `key`: from the helper when it holds the item,
  // else from the detail, which then holds the value already.
  // `callback(value)` runs only if that item's detail is still open.
  function readDetailSecret(item, key, callback) {
    var id = String(item.id)
    if (!helperRow(id)) {
      var local = Model.detailSecretValue(detailItem, key)
      if (local !== null) callback(local)
      return
    }
    var epoch = vaultEpoch
    vaultQuery("field", { id: id, field: key }, function(ok, value) {
      if (epoch !== root.vaultEpoch || (root.currentScreen !== "detail" && root.currentScreen !== "history")
          || !root.detailItem || String(root.detailItem.id) !== id || !root.repromptSatisfied(root.detailItem)) return
      if (!ok) {
        root.errorMessage = "Could not read this value"
        return
      }
      callback(String(value))
    })
  }

  // Password history: a sub-screen of the open login's detail. The dates are
  // public; each old password is revealed or copied by its own key
  // ("passwordHistory:<index>") through the same paths as the password.
  readonly property int detailHistoryCount: detailItem && detailIsLoginLike && Array.isArray(detailItem.passwordHistory)
    ? detailItem.passwordHistory.length : 0

  function openHistory() {
    if (currentScreen !== "detail" || detailHistoryCount === 0) return
    currentScreen = "history"
  }

  function closeHistory() {
    if (currentScreen === "history") currentScreen = "detail"
  }

  // The detail screen's copy of one secret: the helper hands it to wl-copy
  // and it does not come here. Re-prompt items ask first.
  function copyDetailField(key, label) {
    var item = detailItem
    if (!item) return
    withReprompt(item, function() { root.copyDetailFieldNow(item, key, label) })
  }

  function copyDetailFieldNow(item, key, label) {
    noteRecentItem(item)
    var id = String(item.id)
    if (helperRow(id)) {
      var epoch = vaultEpoch
      vaultQuery("copyField", { id: id, field: key, clearSec: Math.max(0, Math.floor(Number(clearClipboardSec) || 0)) },
        function(ok) {
          if (epoch !== root.vaultEpoch) return
          if (ok) {
            root.resetAutoLockTimer()
            root.noteSensitiveCopy(label)
            root.markCopied(id, key)
            root.flashNotification(label + " copied!")
          } else {
            root.errorMessage = "Could not read this value"
          }
        })
      return
    }
    // A preview holds no value; without the helper the row's own item does.
    var source = detailItem
    if (previewing) {
      var row = Model.findItemById(items, id)
      source = row && row.rawObject ? Model.itemDetailFromObject(row.rawObject) : null
    }
    var value = Model.detailSecretValue(source, key)
    if (value) {
      copyToClipboard(value, label)
      markCopied(id, key)
    }
  }

  // -------------------------------------------------------------------------
  // Large type
  // -------------------------------------------------------------------------
  //
  // One secret spelled out character by character (LargeTypeOverlay.qml), to
  // copy by hand to a phone, a console or a BIOS prompt. Only the value asked
  // for is fetched, after any re-prompt, and closeLargeType() is the single
  // place it is dropped: Escape, a click outside, the timeout, a screen
  // change, an SSH or pinentry prompt, a screen lock, lock, logout and account
  // switch. Closing the panel does not: the overlay stands on its own.
  property bool largeTypeActive: false
  property string largeTypeTitle: ""
  property string largeTypeLabel: ""
  property string largeTypeText: ""
  // While the value is being fetched, when to give up on it; once shown, when
  // it is dismissed.
  property double largeTypeExpiresAt: 0
  property int largeTypeSecondsLeft: 0
  property string largeTypeItemId: ""
  property string largeTypeFieldKey: ""
  property int largeTypeSeq: 0
  // Whether the item asked for the master password when this was read (and
  // so was asked): recheckLargeType().
  property bool largeTypeReprompt: false
  property double largeTypeTotpStep: 0
  readonly property int largeTypeTimeoutSec: 60

  // An SSH request's card must not be covered by it, nor cover it.
  readonly property bool largeTypeBlocked: sshPrompt !== null || sshUnlockRequest !== null
  onLargeTypeBlockedChanged: if (largeTypeBlocked) closeLargeType()

  // `fieldKey` is a key as the helper names them (detailSecretValue()), or
  // "totp" for the live code.
  function openLargeType(item, fieldKey, label) {
    closeLargeType()
    if (!item || !item.id || !fieldKey || status !== "unlocked") return
    withReprompt(item, function() { root.loadLargeType(item, String(fieldKey), String(label || "")) })
  }

  // Ctrl+L: the password of a login or the number of a card, of the open item
  // or the highlighted row.
  function showPrimaryLargeType() {
    var item = currentScreen === "detail" ? detailItem : (currentScreen === "main" ? getSelectedItem() : null)
    var primary = Model.largeTypePrimary(item)
    if (primary) openLargeType(item, primary.key, primary.label)
  }

  // Past the re-prompt only (openLargeType()).
  function loadLargeType(item, key, label) {
    var id = String(item.id)
    largeTypeSeq += 1
    largeTypeItemId = id
    largeTypeFieldKey = key
    largeTypeReprompt = itemNeedsReprompt(Model.findItemById(items, id) || item) || repromptConfirmedFor(id)
    largeTypeTitle = String(item.name || "")
    largeTypeLabel = label
    largeTypeExpiresAt = Date.now() + 10000
    resetAutoLockTimer()

    if (key === "totp") {
      // applyTotpCode() delivers it, however it is computed.
      largeTypeTotpStep = Math.floor(Date.now() / 30000)
      fetchTotp(id)
      return
    }
    if (helperRow(id)) {
      var seq = largeTypeSeq
      var epoch = vaultEpoch
      vaultQuery("field", { id: id, field: key }, function(ok, value) {
        if (seq !== root.largeTypeSeq || epoch !== root.vaultEpoch) return
        root.showLargeType(ok ? String(value) : "")
      })
      return
    }
    // No helper: the open detail or the list's own item holds the value.
    var row = Model.findItemById(items, id) || item
    var source = detailItem && String(detailItem.id) === id && !detailItem.secretsWithheld ? detailItem
      : (row.rawObject ? Model.itemDetailFromObject(row.rawObject) : null)
    var local = source ? Model.detailSecretValue(source, key) : null
    if (local === null && key === "password") local = row.password
    showLargeType(local || "")
  }

  // Against the list just accepted: an item gone, or one that asks for the
  // master password now and did not when this was read, takes it down.
  function recheckLargeType() {
    if (largeTypeItemId === "") return
    var row = Model.findItemById(items, largeTypeItemId)
    if (!row || (!largeTypeReprompt && itemNeedsReprompt(row))) closeLargeType()
  }

  function showLargeType(value) {
    recheckLargeType()
    if (largeTypeItemId === "") return
    if (largeTypeBlocked) {
      closeLargeType()
      return
    }
    if (!value) {
      closeLargeType()
      errorMessage = "Could not read this value"
      return
    }
    largeTypeText = value
    largeTypeExpiresAt = Date.now() + largeTypeTimeoutSec * 1000
    largeTypeSecondsLeft = largeTypeTimeoutSec
    largeTypeActive = true
  }

  function onLargeTypeTick() {
    var now = Date.now()
    if (now >= largeTypeExpiresAt) {
      closeLargeType()
      return
    }
    if (!largeTypeActive) return
    largeTypeSecondsLeft = Math.ceil((largeTypeExpiresAt - now) / 1000)
    // A shown code is replaced when it rolls over; the deadline stands.
    var step = Math.floor(now / 30000)
    if (largeTypeFieldKey === "totp" && step !== largeTypeTotpStep) {
      largeTypeTotpStep = step
      fetchTotp(largeTypeItemId)
    }
  }

  function copyLargeType() {
    if (!largeTypeActive) return
    copyToClipboard(largeTypeText, largeTypeFieldKey === "totp" ? "TOTP code" : largeTypeLabel)
  }

  function closeLargeType() {
    largeTypeSeq += 1
    largeTypeActive = false
    largeTypeText = ""
    largeTypeTitle = ""
    largeTypeLabel = ""
    largeTypeItemId = ""
    largeTypeFieldKey = ""
    largeTypeReprompt = false
    largeTypeExpiresAt = 0
    largeTypeSecondsLeft = 0
  }

  Timer {
    id: largeTypeTimer
    interval: 500
    repeat: true
    running: root.status === "unlocked" && root.largeTypeItemId !== ""
    onTriggered: root.onLargeTypeTick()
  }

  // -------------------------------------------------------------------------
  // Master password re-prompt
  // -------------------------------------------------------------------------
  //
  // An item with `reprompt` 1 asks for the master password before anything
  // secret of it is revealed, copied or edited, as Bitwarden's own clients
  // do (withReprompt()). The password is checked against the stored copy
  // when quick unlock has one, else by `bw` itself (verifyMasterPassword());
  // it travels in the environment, never argv, and is not kept. A success
  // lasts only while that item's detail stays open: closing it, opening
  // another item, closing the panel or locking asks again.
  //
  // With the vault helper the shell holds no item's secrets until a value is
  // revealed or the item is edited: the detail is drawn from the list row
  // (Model.publicItemDetail()), reveals and copies go through the helper, and
  // editing asks for the whole item (withRevealedDetail()). Ending the
  // confirmation drops what was fetched.
  property bool repromptPending: false
  property string repromptItemId: ""
  property string repromptItemName: ""
  property string repromptError: ""
  property bool repromptBusy: false
  property var repromptCallback: null
  property int repromptEpoch: -1
  // The item whose open detail passed the re-prompt.
  property string repromptVerifiedId: ""
  // Set only while a just-confirmed action runs, so the gated functions it
  // calls do not ask again.
  property string repromptActionId: ""

  function itemNeedsReprompt(item) {
    return !!item && Number(item.reprompt) === 1
  }

  // The row the list has now for this id decides, whatever was handed in: a
  // row still drawn from before a refresh, or a detail opened before it, may
  // say otherwise. An item in no list (one being created) goes by its own.
  function repromptSatisfied(item) {
    var row = item ? Model.findItemById(items, item.id) : null
    if (!itemNeedsReprompt(row || item)) return true
    var id = String(item.id || "")
    if (id === "") return false
    if (id === repromptActionId) return true
    return id === repromptVerifiedId && !previewing && detailItem !== null && String(detailItem.id) === id
  }

  // Whether what is running now was let through by a confirmed re-prompt for
  // this id: the action a prompt just accepted, or one on the open detail
  // that passed it (the two cases repromptSatisfied() accepts). The row may
  // have stopped asking while the prompt was up; the answer was given all
  // the same, and what the action arms remembers that.
  function repromptConfirmedFor(itemId) {
    var id = String(itemId || "")
    if (id === "") return false
    if (id === repromptActionId) return true
    return id === repromptVerifiedId && !previewing && detailItem !== null && String(detailItem.id) === id
  }

  function withReprompt(item, callback) {
    if (!item || typeof callback !== "function") return
    if (repromptSatisfied(item)) {
      callback()
      return
    }
    if (status !== "unlocked") return
    // A newer request replaces one still waiting.
    repromptCallback = callback
    repromptItemId = String(item.id || "")
    repromptItemName = String(item.name || "this item")
    repromptError = ""
    repromptBusy = false
    repromptEpoch = vaultEpoch
    repromptPending = true
  }

  // `after(outcome)`, when given, is told "stale", "wrong", "unchecked" (too
  // large to send) or "ok" once the password has been judged (before an
  // accepted one's action runs).
  function submitReprompt(password, after) {
    if (!repromptPending || repromptBusy) return
    var pw = String(password === undefined || password === null ? "" : password)
    if (!pw) {
      repromptError = "Enter your master password."
      return
    }
    repromptBusy = true
    repromptError = ""
    var id = repromptItemId
    var epoch = repromptEpoch
    verifyMasterPassword(pw, function(ok, refused) {
      // Cancelled, replaced or locked meanwhile: nothing to run.
      if (!root.repromptPending || root.repromptItemId !== id || root.repromptEpoch !== epoch
          || root.vaultEpoch !== epoch || root.status !== "unlocked") {
        if (root.repromptItemId === id) root.repromptBusy = false
        if (after) after("stale")
        return
      }
      root.repromptBusy = false
      if (!ok) {
        root.repromptError = refused ? root.vaultRunRefusedMessage : "That is not your master password."
        if (after) after(refused ? "unchecked" : "wrong")
        return
      }
      if (after) after("ok")
      var callback = root.repromptCallback
      root.repromptCallback = null
      root.repromptPending = false
      root.repromptError = ""
      if (!root.previewing && root.detailItem && String(root.detailItem.id) === id) root.repromptVerifiedId = id
      root.repromptActionId = id
      try {
        if (callback) callback()
      } finally {
        root.repromptActionId = ""
      }
    })
    pw = ""
  }

  function cancelReprompt() {
    repromptPending = false
    repromptCallback = null
    repromptItemId = ""
    repromptItemName = ""
    repromptError = ""
    repromptBusy = false
  }

  // Forgets a confirmed re-prompt and any prompt still waiting.
  function clearRepromptGrant() {
    repromptVerifiedId = ""
    if (repromptPending) cancelReprompt()
    withholdDetailSecrets()
  }

  // Drops every revealed value. An item the helper keeps goes back to its
  // public view, with no password, notes or other secret that an edit loaded,
  // and a re-prompt item's code is dropped too. A detail built from the list's
  // own raw item (no helper) is otherwise left as it is.
  function withholdDetailSecrets() {
    revealedFields = ({})
    if (!detailItem || !vaultHelperActive) return
    if (itemNeedsReprompt(detailItem)) liveTotp = ""
    if (detailItem.secretsWithheld || detailItem.typeCode === 5) return
    var listed = Model.findItemById(items, String(detailItem.id))
    if (listed && !listed.secretsHeld) return
    detailItem = Model.publicItemDetail(detailItem)
    detailPassword = ""
  }

  // withReprompt(), then the whole item in `detailItem`, then `callback`: the
  // edit form's. For an item whose detail is already whole (no helper) it is
  // withReprompt() alone. An answer for an item no longer open, a grant that
  // ended, or a vault that locked meanwhile runs nothing.
  function withRevealedDetail(item, callback) {
    if (!item || typeof callback !== "function") return
    withReprompt(item, function() { root.loadFullDetail(item, callback) })
  }

  function loadFullDetail(item, callback) {
    var id = String(item.id || "")
    if (!detailItem || String(detailItem.id) !== id) return
    if (!detailItem.secretsWithheld) {
      callback()
      return
    }
    if (!vaultHelperActive) {
      errorMessage = "Could not load item details"
      return
    }
    var epoch = vaultEpoch
    vaultQuery("item", { id: id }, function(ok, full) {
      if (epoch !== root.vaultEpoch || root.currentScreen !== "detail"
          || !root.detailItem || String(root.detailItem.id) !== id || !root.repromptSatisfied(root.detailItem)) return
      if (root.detailItem.secretsWithheld) {
        var parsed = ok ? Model.parseItemDetail(String(full)) : null
        if (!parsed) {
          root.errorMessage = "Could not load item details"
          return
        }
        root.detailItem = parsed
        root.detailPassword = parsed.password
      }
      callback()
    })
  }

  // Whether `password` is the master password: `done(ok)`. The stored copy
  // answers first when quick unlock has one that is current (a stale one
  // holds an old password); anything but a match there, including a
  // mismatch (the password may have changed elsewhere), is decided by `bw`,
  // which mints and adopts a new session (verifyWithBw()). `done(false,
  // true)`: too large to send, so not checked at all.
  function verifyMasterPassword(password, done) {
    var pw = String(password || "")
    if (!pw) { done(false); return }
    if (!(quickUnlockAvailable && accountId && envelopeSummary && !envelopeSummary.stale)) {
      verifyWithBw(pw, function(ok, refused) { done(ok, refused) })
      return
    }
    var env = {}
    env[Model.keyringSecretEnvVar()] = pw
    queueEnvelopeJob({
      command: Model.unlockEnvelopeCheckCommand(envelopeTool(), envelopeAccount()),
      env: env, verify: true,
      onRefused: function() { done(false) },
      onDone: function(code) {
        if (code === 0) { done(true); return }
        if (envelopeProc.refused) { done(false, true); return }
        root.verifyWithBw(pw, function(ok, refused) { done(ok, refused) })
      }
    })
  }

  // The field `v` reveals: card number or password. None for identities.
  readonly property string primaryRevealKey:
    detailIsCard ? "cardNumber" : (detailIsLoginLike ? "password" : "")

  // Which detail blocks the open item shows.
  readonly property int detailTypeCode: detailItem ? Number(detailItem.typeCode || 1) : 1
  readonly property bool detailIsLoginLike: detailTypeCode === 1 || detailTypeCode === 2
  readonly property bool detailIsCard: detailTypeCode === 3
  readonly property bool detailIsIdentity: detailTypeCode === 4

  readonly property var detailCard: detailItem ? (detailItem.card || null) : null
  readonly property var detailIdentity: detailItem ? (detailItem.identity || null) : null

  // "MM / YY", or whichever half is set.
  readonly property string detailCardExpiry: {
    if (!detailCard) return ""
    var m = String(detailCard.expMonth || "").trim()
    var y = String(detailCard.expYear || "").trim()
    if (m && y) return m + " / " + y
    return m || y
  }

  readonly property string detailIdentityName: detailIdentity ? Model.identityFullName(detailIdentity) : ""

  // Postal lines in envelope order, empty parts skipped.
  readonly property string detailIdentityAddress: {
    if (!detailIdentity) return ""
    var id = detailIdentity
    return Model.nonEmptyParts([id.address1, id.address2, id.address3,
      Model.nonEmptyParts([id.city, id.state, id.postalCode]).join(" "), id.country]).join("\n")
  }
  property string liveTotp: ""
  property int totpSecRemaining: 30
  property string totpRequestItemId: ""
  property string totpQueuedItemId: ""
  property int totpQueuedEpoch: -1
  property bool totpRestartPending: false
  property string totpCopyItemId: ""
  property string passwordCopyItemId: ""
  // The notification for the `bw get password` copy in flight.
  property string passwordCopyNotice: ""
  // Auto-type (see "Auto-type" in BitwardenModel.js): the entry armed from
  // the panel, by id and vault generation only, for one type within
  // Model.autoTypeArmMs(). A lock, logout or account switch drops it
  // (dropVaultSecrets()).
  property string autoTypeItemId: ""
  property int autoTypeArmEpoch: -1
  // Whether that item asked for the master password when it was armed (and
  // so was asked): recheckArmedAutoType().
  property bool autoTypeArmReprompt: false
  // When the arm lapses (autoTypeArmTimer), for the countdown only.
  property double autoTypeArmDeadlineMs: 0
  // From a type's start until wtype has finished, or the helper has not
  // answered in time; `autoTypeSeq` tells a late answer it was given up on.
  property bool autoTypeBusy: false
  property int autoTypeSeq: 0
  // The login a type in flight is for, by id and vault generation: the arm is
  // used up as the type starts, and a successful one then copies its TOTP code
  // (finishAutoType()). Dropped with the type (stopAutoType()).
  property string autoTypeTypedItemId: ""
  property int autoTypeTypedEpoch: -1
  // Without the helper: the text, from starting wtype until its stdin has it.
  property string autoTypePendingText: ""
  // Attachment downloads run one at a time from a queue. `attachmentSaved`
  // maps attachment id to saved path (for Open / Show in folder); cleared when
  // another item opens.
  property var attachmentQueue: []
  property string attachmentBusyId: ""
  // The in-flight attachment's file name, passed in the environment.
  property string attachmentBusyName: ""
  property var attachmentSaved: ({})

  // Enter copies the password, then a second Enter copies the TOTP.
  property var totpFollowupItem: null
  property string totpFollowupCode: ""
  property bool totpFollowupActive: false

  // The save in flight, with the list and form before it, so a failure can
  // restore both.
  property var pendingSave: null
  // The delete in flight, with the removed row for restoring on refusal.
  property var pendingDelete: null
  // The message a save or delete last put in errorMessage, which may name
  // its item: a lock takes it down if it is still the one showing.
  property string itemChangeError: ""

  // A refused save's form, kept so it can be reopened rather than retyped.
  property var failedSave: null

  // Item form
  property bool formIsEditing: false
  property string formItemId: ""
  property int formTypeCode: 1 // 1 login, 2 note, 3 card, 4 identity
  property string formName: ""
  property string formUsername: ""
  property string formPassword: ""
  property string formTotp: ""
  property string formUri: ""
  property string formNotes: ""
  property bool formFavorite: false
  property string formOrgId: ""
  property bool formPasswordRevealed: false
  property var formCustomFields: []
  property int formNewCustomFieldType: 0
  property string formNewCustomFieldName: ""
  property string formCustomFieldLabelDraft: ""
  property bool showDeleteConfirm: false
  onShowDeleteConfirmChanged: if (showDeleteConfirm) cancelShareViaSend()

  // Share via Send. `pendingShare` is the question on screen ({ id, name,
  // options }), which holds no secret; `shareToken` moves on every cancel so a
  // read still running is dropped. `shareDraftActive`: the Send form holds a
  // shared item's secret and is cleared when it is left.
  property var pendingShare: null
  property int shareToken: 0
  property bool shareDraftActive: false

  // Card and identity fields, flat like the rest of the form; formTypeFields()
  // gathers them for the payload builders.
  property string formCardholderName: ""
  property string formCardBrand: ""
  property string formCardNumber: ""
  property string formCardExpMonth: ""
  property string formCardExpYear: ""
  property string formCardCode: ""

  property string formIdTitle: ""
  property string formIdFirstName: ""
  property string formIdMiddleName: ""
  property string formIdLastName: ""
  property string formIdUsername: ""
  property string formIdCompany: ""
  property string formIdEmail: ""
  property string formIdPhone: ""
  property string formIdSsn: ""
  property string formIdPassport: ""
  property string formIdLicense: ""
  property string formIdAddress1: ""
  property string formIdAddress2: ""
  property string formIdAddress3: ""
  property string formIdCity: ""
  property string formIdState: ""
  property string formIdPostalCode: ""
  property string formIdCountry: ""

  // When the auto-lock window started (wall clock, so suspend counts).
  property double autoLockArmedAt: 0

  // The vault generation: advances on lock, logout and unlock. Readers record
  // it so answers for a vault no longer open are dropped (vaultReadIsStale()).
  property int vaultEpoch: 0
  property var readEpochs: ({})
  // Reads waiting for their process: { name: { epoch, launch } }
  // (startVaultRead()). Holds no vault data.
  property var queuedReads: ({})
  // Saves, deletes and syncs that have finished, and the count when the list
  // read in flight started: a list read that started before one of them
  // finished is a snapshot from before it (listSnapshotOutdated()).
  property int vaultChanges: 0
  property int listReadChanges: 0
  // Such a snapshot arrived while a save or delete was still running: the
  // list is read again when that finishes (settleOwedListRead()).
  property bool listRereadOwed: false
  // The helper refused the commit of a list it had staged and the list is
  // being read again: a second refusal is a failed read, not a third read.
  // Over when a list is shown, and when a read is asked for by anything else
  // (loadItems()).
  property bool listCommitRetried: false
  // The list read whose commit the helper has been asked for
  // (listProc.committing), until it answers: vault rows without their
  // secrets, cleared with them by dropVaultState().
  property string listCommitText: ""
  // A new item's detail, covered by an SSH approval when its save answered:
  // { from: provisional id, to: saved id }, taken up when the detail is back
  // (resumeCreatedItem()).
  property var createdItemHandoff: null

  // Processes whose collectors still need emptying after a lock; see
  // scrubSecretBuffers().
  property var scrubPending: []

  // Status & indicators
  property bool isLoading: false
  property bool isUnlocking: false
  property bool isSyncing: false
  property bool metadataLoadPending: false
  property bool metadataForceRefresh: false
  property bool statusRefreshAfterItems: false
  property bool statusCheckAuthoritative: true
  // This session already tried to repair an unsynced vault (onStatusFinished()).
  property bool initialSyncAttempted: false
  property bool syncReloadPending: false
  property double lastSyncAttemptAt: 0
  property bool backgroundSync: false
  property bool autoSyncReloadPending: false
  // When the open vault last synced with the server (ms epoch), 0 if not
  // known. The label ticks only while the panel is there to show it.
  property double lastSyncAt: 0
  property double lastSyncNow: 0
  readonly property string lastSyncLabel: Model.formatLastSync(lastSyncAt, lastSyncNow)
  readonly property string autoSyncError: "Automatic sync failed. The local vault may be out of date."
  readonly property string syncStatusText: Model.syncStatusText(isSyncing && !backgroundSync,
    errorMessage === autoSyncError, lastSyncLabel)
  property string errorMessage: ""
  // The message a failed or blocked list read put in errorMessage, so the
  // next list that is accepted can take down that message and no other.
  property string listReadError: ""
  // Why a lock happened without the user asking. Outlives the SSH popup's
  // cleanup, which would otherwise wipe it when a request from before the
  // lock is cancelled afterwards.
  readonly property string vaultHelperLostMessage: "The vault helper stopped, so the vault was locked. Unlock again."
  property string flashMessage: ""
  property bool cursorActive: false

  // Fingerprint unlock state.
  property bool fingerprintAvailable: false   // PAM stack + reader + enrolled finger
  property bool fingerprintStored: false      // a fingerprint way into the envelope, or the legacy entry
  property bool fingerprintScanning: false
  property bool fingerprintAuthorized: false // a live PAM success may consume one envelope open
  property string fingerprintMessage: ""
  // Why the last attempt failed; kept apart from fingerprintMessage (progress)
  // so it is still shown on the PIN or password screen.
  property string fingerprintError: ""
  // FIDO2 unlock lives in FidoUnlock.qml; these forward what the lock screen
  // and settings read.
  readonly property bool fidoReady: fidoUnlocker.ready
  readonly property bool fidoAvailable: fidoUnlocker.available
  readonly property bool fidoStored: fidoUnlocker.stored
  readonly property bool fidoScanning: fidoUnlocker.scanning
  // Between a verified touch and the unlock it starts.
  readonly property bool fidoAuthorized: fidoUnlocker.authorized
  readonly property string fidoMessage: fidoUnlocker.message
  // Edited by the setup screen; owned by FidoUnlock.qml.
  property alias fidoSetupMaster: fidoUnlocker.setupMaster
  // The setup form's error; fidoError is a failed touch.
  property alias fidoSetupError: fidoUnlocker.error
  property alias fidoBusy: fidoUnlocker.busy
  readonly property string fidoError: fidoUnlocker.failure
  property string pendingUnlockPassword: ""   // held only until the unlock lands
  // Auth processes start early and wait on a private FIFO; these tell that
  // waiting apart from an attempt whose password was delivered.
  property bool unlockSubmitted: false
  property bool loginSubmitted: false
  property bool loginSubmitAfterPrewarmStop: false
  property bool loginPrepareAfterPrewarmStop: false
  property string loginPrewarmSignature: ""
  property string authPasswordWriteTarget: ""
  property string authPasswordWriteValue: ""
  // Item JSON for create/edit, passed in the environment.
  property string itemPayloadJson: ""
  property bool fpSetupActive: false
  property string fpSetupMaster: ""
  property string fpError: ""
  property bool fpBusy: false
  // What drove the in-flight unlock, so a stale stored secret is discarded
  // rather than retried: "" | "fingerprint" | "fido" | "pin".
  property string pendingUnlockFrom: ""

  // Send state
  property var sends: []
  property bool sendsLoading: false
  property string sendMode: "list"      // "list" | "create"
  property string sendPayloadJson: ""
  property bool sendBusy: false
  property string sendError: ""
  property string sendFormName: ""
  property string sendFormText: ""
  property bool sendFormHidden: false
  property int sendFormDays: 7
  property int sendFormMaxAccess: 0
  property string sendFormPassword: ""
  property int sendIndex: 0
  onSendModeChanged: if (sendMode !== "create") discardShareDraft()

  // Generator state (the browser extension's options). The options are kept
  // in shell.json (`generatorOptions`), restored on the first visit and saved
  // a moment after each change, so stepping the length writes once.
  property var genOpts: Model.generatorDefaults()
  property bool genOptsRestored: false
  // The options last written (or read), as JSON.
  property string genOptsSaved: ""
  property bool genOptsWritePending: false
  // Failed saves retried since the last change; one is allowed.
  property int genOptsRetries: 0
  property string genValue: ""
  property bool genBusy: false
  property bool genRegeneratePending: false
  property string genRequestSignature: ""
  // `bw serve`: ready once it answers; failed means the CLI is used instead,
  // because the server could not start or something else already answers on
  // its socket (whose answers must not be trusted).
  property bool generateServeReady: false
  property bool generateServeStarting: false
  property bool generateServeFailed: false
  // We are stopping it, so its exit is not a bind failure.
  property bool generateServeStopping: false
  property bool generateCliStopping: false
  property bool generateServeRequestStopping: false
  property bool generateServeRequestPending: false
  property var generateServeRequestPendingOptions: null
  property var generateServeRequestPendingCallback: null
  // Where Back/Esc go. Opened from the item form, the generator fills its
  // password field and returns there.
  property string generatorReturnScreen: "main"
  readonly property bool generatorFeedsForm: generatorReturnScreen === "edit"

  // PIN unlock state
  property bool pinConfigured: false        // a PIN way into the envelope, or the legacy blob
  property string pinEntry: ""              // locked-screen input
  property int pinAttempts: 0
  readonly property int pinMaxAttempts: 5
  // The PIN setup form's error.
  property string pinError: ""
  // Why a PIN unlock failed, shown on whatever screen the user moves to.
  property string pinUnlockError: ""
  property string pinSetupPin: ""
  property string pinSetupConfirm: ""
  property string pinSetupMaster: ""
  property bool pinBusy: false
  property bool pinUnlockSubmitted: false
  readonly property bool pinReady: pinUnlock && pinConfigured
  // Valid but weak: turns the setup field red (pinWeakWarning()).
  readonly property bool pinSetupWeak: Model.isPinWeak(pinSetupPin)
  readonly property string userName: Quickshell.env("USER") || Quickshell.env("LOGNAME") || ""
  // A closed lid puts the fingerprint reader out of reach (LidState.qml).
  readonly property bool lidClosed: lidState.closed
  // Cancel a scan when the lid closes; nothing else watches fingerprintReady.
  onLidClosedChanged: if (lidClosed && fingerprintScanning) cancelFingerprintUnlock()
  // Enrolled, stored and reachable. Everything that offers fingerprint unlock
  // reads this.
  readonly property bool fingerprintReady: fingerprintUnlock && fingerprintAvailable && fingerprintStored && !lidClosed

  // Contextual suggestions state
  property var activeWindowData: null
  property var detectedContext: null
  property var suggestedItems: []
  property bool suggestionsDismissed: false
  property var associations: Model.emptyAssociations()
  property var learnedIds: ({})
  property string pendingAssociationsJson: ""
  property bool associationsWritePending: false
  property bool associationsClearPending: false
  property int associationsEpoch: 0
  property int associationsReadEpoch: -1
  property bool sessionStorePending: false
  // Which account's session the running store writes, and the accounts
  // whose session clears wait behind a running one: a switch can land
  // between a request and its run.
  property string sessionStoreSlot: ""
  property var sessionClearSlots: []
  property bool pinClearPending: false
  property bool masterClearPending: false
  property bool allCredentialsClearPending: false
  property bool logoutPending: false
  property bool logoutCliDone: false
  property bool logoutCredentialsDone: false
  property int logoutExitCode: 0
  property int logoutCredentialsExitCode: 0
  readonly property bool logoutCleanupFailed: logoutPending && logoutCredentialsDone
    && logoutCredentialsExitCode !== 0

  // Start with the first view. Until then the vault is inert: no `bw`, SSH
  // agent or IPC target.
  onLiveChanged: {
    if (!root.live || root.started) return
    root.started = true
    // Dependencies first; the status probe follows in onDependenciesChecked,
    // so a fresh install opens on setup rather than a doomed login form.
    root.checkDependencies()
    // Which account is active; learned suggestions and the status probe wait
    // for it.
    root.loadAccountRegistry()
    // Also called explicitly: a binding already true at creation never fires
    // its change handler.
    root.syncSshAgentSupervision()
    // Only changes after this are user transitions.
    root.sshAgentSettingsReady = true
    if (root.sshAgentEnabled) root.inspectSshAgentHelper()
    if (root.secretInjectionEnabled) {
      root.inspectSecretRun()
      root.inspectShellPlugins()
    }
    root.inspectVaultHelper()
    root.probePinentry()
    root.inspectUnlockKey()
    root.inspectQuickUnlockPrereqs()
    root.inspectUwsmFragment()
    // Only with the setting on: off, it runs nothing and makes no directory.
    root.probeBwCompileCache()
  }

  readonly property var categories: [
    { id: "all", label: "All", icon: "󰞀" },
    { id: "login", label: "Logins", icon: "󰌋" },
    { id: "secureNote", label: "Notes", icon: "󰈙" },
    { id: "card", label: "Cards", icon: "󰿯" },
    { id: "identity", label: "Identities", icon: "" },
    { id: "sshKey", label: "SSH Keys", icon: "󰣀" },
    { id: "favorite", label: "Favorites", icon: "󰓒" }
  ]

  // No SSH type filter until the probe confirms an SSH-capable CLI.
  readonly property bool sshUiAvailable: Model.sshUiAvailable(dependencies, depsChecked)
  readonly property var visibleCategories: sshUiAvailable
    ? categories
    : categories.filter(function(category) { return category.id !== "sshKey" })

  // -------------------------------------------------------------------------
  // SSH companion supervision
  // -------------------------------------------------------------------------
  //
  // Decisions live in Model.sshAgentReduce(); this side owns the Process, clock
  // and timers. applySshAgentEvent() is the only place the state is replaced.
  // Nothing here is on the path of ordinary vault operations: a failing helper
  // only closes the signing gate.

  // From this file's URL, so the helper runs by absolute path, not from PATH.
  readonly property string sshAgentPluginDir: Model.pluginDirFromUrl(String(Qt.resolvedUrl(".")))
  readonly property string sshAgentRuntimeDir: Quickshell.env("XDG_RUNTIME_DIR") || ""
  // Inspected when enabled and whenever the plugin dir changes (an update can
  // replace the binary under a running shell).
  property var sshAgentHelper: Model.uninspectedHelper()

  readonly property bool sshAgentSupervisable: sshAgentEnabled
    && sshAgentPluginDir !== "" && sshAgentRuntimeDir !== ""
    // A helper that fails inspection disables this feature and nothing else:
    // no supervisor, so no socket, no FIFO, and no agent branch in the vault
    // read. The rest of the plugin never sees it.
    && Model.helperReady(sshAgentHelper)

  function inspectSshAgentHelper() {
    if (sshAgentHelperProc.running) return
    sshAgentHelperProc.command = Model.sshAgentHelperInspectCommand(root.sshAgentPluginDir)
    sshAgentHelperProc.running = true
  }

  function onSshAgentHelperInspected(raw) {
    root.sshAgentHelper = Model.parseSshAgentHelperInspection(raw)
  }

  // The quick-unlock tool, inspected at every start: the envelope is written
  // after each password login, before anyone opens settings. Failing disables
  // only PIN, fingerprint and FIDO2 unlock.
  property var unlockKeyHelper: Model.uninspectedHelper()
  readonly property bool unlockKeyReady: Model.helperReady(unlockKeyHelper)

  function inspectUnlockKey() {
    if (unlockKeyProc.running || sshAgentPluginDir === "") return
    unlockKeyProc.command = Model.unlockKeyInspectCommand(root.sshAgentPluginDir)
    unlockKeyProc.running = true
  }

  function onUnlockKeyInspected(raw) {
    root.unlockKeyHelper = Model.parseUnlockKeyInspection(raw)
    root.envelopeReadinessChanged()
  }

  // -------------------------------------------------------------------------
  // The vault helper
  // -------------------------------------------------------------------------
  //
  // Holds the session key and the decrypted items outside this process, so
  // a shell crash cannot put them in a core dump (docs/vault-helper.md). Every
  // `bw` run is a VaultProcess: while the helper is up it runs there with the
  // session added by the helper. Without one, runs wait and the vault stays
  // locked; they run here, with the panel saying crash protection is off, only
  // when `allowVaultWithoutHelper` is set (useVaultFallback()). Runs started
  // before that is decided wait for it.
  property var vaultHelper: Model.uninspectedHelper()
  // Set as the shell unloads: a helper exit then is expected.
  property bool shuttingDown: false
  // "pending" | "starting" | "active" | "fallback" | "stopped"
  property string vaultHelperState: "pending"
  readonly property bool vaultHelperActive: vaultHelperState === "active"
  // The helper in use sets a list read aside until the panel commits it
  // (docs/vault-helper.md). One from before that takes each read at once.
  // True only for the process started straight from an inspection that said
  // so: one restarted after it stopped may be another executable, and is
  // asked the old way until the helper is checked again.
  property bool vaultHelperStaging: false
  // Likewise whether it answers Watchtower's requests (audit, breachPrefixes,
  // breachMatch): a helper from before them refuses them without naming the
  // request, so the panel would wait for good.
  property bool vaultHelperAudit: false
  property string vaultHelperWarning: ""
  property int vaultRunSeq: 0
  property var vaultRuns: ({})
  property var vaultWaiting: []
  property int vaultQuerySeq: 0
  property var vaultQueries: ({})
  // Restarts after an unexpected exit; past the limit, the helper is left
  // stopped and the vault locked (stopVaultHelper()). The count clears once
  // the helper has stayed up for vaultHelperSettledMs, so exits spread over a
  // long session do not add up.
  property int vaultHelperRestarts: 0
  readonly property int vaultHelperMaxRestarts: 3
  readonly property int vaultHelperSettledMs: 60000
  readonly property int vaultHelperReadyMs: 10000
  property bool vaultHelperReadyTimedOut: false
  property bool vaultHelperRetryPending: false
  // Which run of the helper this is: request ids mean something only to the
  // run that gave them (secretUnlockRequest).
  property int vaultHelperInstance: 0
  // What `session` holds while the helper has the key (not a secret).
  readonly property string heldSessionMarker: Model.vaultHeldSession()
  // Held values by name while falling back (the helper holds them otherwise).
  property var vaultLocalSecrets: ({})
  // Only in shell.json, never in the settings screen, and only `true` counts.
  readonly property bool allowVaultWithoutHelper: setting("allowVaultWithoutHelper", false) === true

  function inspectVaultHelper() {
    if (vaultHelperInspectProc.running) return
    // The directory comes from this file's own URL and does not change, so
    // waiting for it would leave every queued run waiting for good.
    if (sshAgentPluginDir === "") {
      useVaultFallback("the plugin's directory is not known, so the vault helper cannot be found.")
      return
    }
    vaultHelperInspectProc.command = Model.vaultHelperInspectCommand(root.sshAgentPluginDir)
    vaultHelperInspectProc.running = true
  }

  function onVaultHelperInspected(raw) {
    vaultHelper = Model.parseVaultHelperInspection(raw)
    vaultHelperStaging = vaultHelper.staging === true
    vaultHelperAudit = vaultHelper.audit === true
    if (Model.helperReady(vaultHelper)) startVaultHelper()
    else useVaultFallback(vaultHelper.message)
  }

  function startVaultHelper() {
    var path = Model.vaultHelperPath(sshAgentPluginDir, vaultHelper.source, vaultHelper.arch)
    if (!path) {
      useVaultFallback("")
      return
    }
    vaultHelperState = "starting"
    vaultHelperReadyTimer.restart()
    vaultHelperProc.command = [path]
    vaultHelperProc.running = true
  }

  // A helper that cannot be used when the shell starts. The vault is held in
  // the shell only when `allowVaultWithoutHelper` says so (a platform with no
  // helper build, a checkout without one). Otherwise it stays locked, runs
  // wait, and the banner offers to check again: the check is a child of the
  // shell that any program running as you can kill, and a check that failed
  // must not move the vault into a shell that can dump core.
  function useVaultFallback(reason) {
    if (!allowVaultWithoutHelper) {
      vaultHelperState = "stopped"
      vaultHelperWarning = Model.vaultHelperUnavailableWarning(reason)
      console.warn("qs-bitwarden: " + vaultHelperWarning)
      return
    }
    vaultHelperState = "fallback"
    vaultHelperWarning = Model.vaultHelperWarning(reason)
    console.warn("qs-bitwarden: " + vaultHelperWarning)
    flushVaultWaiting()
  }

  // A helper that keeps stopping (or is being killed) is not replaced by
  // holding the vault in the shell, even with `allowVaultWithoutHelper`: the
  // vault stays locked, runs wait, and the banner offers to try again.
  function stopVaultHelper() {
    vaultHelperState = "stopped"
    vaultHelperWarning = "The vault helper keeps stopping, so the vault stays locked. Click here to try again."
    console.warn("qs-bitwarden: the vault helper kept stopping; the vault stays locked")
  }

  // Checked again from the start, so a helper rebuilt or repaired meanwhile
  // is found; runs keep waiting until that is decided.
  function retryVaultHelper() {
    if (vaultHelperState !== "stopped") return
    // Process termination is asynchronous. Its old exit must not be read
    // as a failure of the new attempt, or restart the helper twice.
    if (vaultHelperReadyTimedOut && vaultHelperProc.processId > 0) {
      vaultHelperRetryPending = true
      return
    }
    vaultHelperReadyTimedOut = false
    vaultHelperRetryPending = false
    vaultHelperRestarts = 0
    vaultHelperWarning = ""
    vaultHelperState = "pending"
    inspectVaultHelper()
  }

  Timer {
    id: vaultHelperReadyTimer
    interval: root.vaultHelperReadyMs
    onTriggered: root.onVaultHelperReadyTimeout()
  }

  function onVaultHelperReadyTimeout() {
    if (vaultHelperState !== "starting") return
    vaultHelperReadyTimedOut = vaultHelperProc.running
    vaultHelperState = "stopped"
    vaultHelperWarning = "The vault helper did not answer hello in time, so the vault stays locked. Click here to try again."
    vaultHelperProc.running = false
  }

  Timer {
    id: vaultHelperSettleTimer
    interval: root.vaultHelperSettledMs
    onTriggered: if (root.vaultHelperState === "active") root.vaultHelperRestarts = 0
  }

  function onVaultHelperStarted() {
    vaultHelperProc.write(Model.vaultHelperLine("hello", {}))
  }

  function onVaultHelperLine(line) {
    var message = Model.parseVaultHelperLine(line)
    if (!message) return
    if (message.type === "ready") {
      if (vaultHelperState !== "starting" || vaultHelperReadyTimedOut) return
      vaultHelperInstance += 1
      vaultHelperReadyTimer.stop()
      vaultHelperState = "active"
      vaultHelperWarning = ""
      vaultHelperSettleTimer.restart()
      flushVaultWaiting()
    } else if (message.type === "exit") {
      var proc = vaultRuns[message.id]
      if (!proc) return
      var runs = Object.assign({}, vaultRuns)
      delete runs[message.id]
      vaultRuns = runs
      proc.staged = Math.floor(Number(message.staged)) || 0
      proc.finish(Number(message.code), message.out, message.err, message.session === true, message.held === true)
    } else if (message.type === "result") {
      var done = vaultQueries[message.q]
      if (!done) return
      var queries = Object.assign({}, vaultQueries)
      delete queries[message.q]
      vaultQueries = queries
      done(message.ok === true, message.value)
    } else if (message.type.indexOf("secret") === 0) {
      onSecretEvent(message)
    } else if (message.type === "error") {
      console.warn("qs-bitwarden: the vault helper refused a request (" + message.reason + ")")
    }
  }

  // The helper went away: its runs fail, and the session key went with it,
  // so an unlocked vault is locked here too. Restarted, within a limit.
  function onVaultHelperExited(exitCode) {
    vaultHelperStaging = false
    vaultHelperAudit = false
    vaultHelperReadyTimer.stop()
    vaultHelperSettleTimer.stop()
    if (vaultHelperReadyTimedOut) {
      vaultHelperReadyTimedOut = false
      if (vaultHelperRetryPending && !shuttingDown) Qt.callLater(retryVaultHelper)
      return
    }
    var wasActive = vaultHelperState === "active" || vaultHelperState === "starting"
    var unexpected = wasActive && !shuttingDown
    // Until it is back (or given up on), new runs wait rather than being
    // written to a process that is gone.
    if (unexpected) {
      vaultHelperState = "starting"
      console.warn("qs-bitwarden: the vault helper exited (" + exitCode + ")")
    }
    // Locked before the runs fail, so their failures answer for a vault that
    // is already gone: a `bw status` among them would otherwise read as
    // signed out.
    if (unexpected && session === heldSessionMarker) {
      // The key went with the helper, so `bw lock` has nothing to run with.
      // The rest is an ordinary lock: the SSH agent's keys and grants came
      // from this vault and would otherwise keep signing behind it.
      session = ""
      if (status === "unlocked") {
        lockVault()
        errorMessage = vaultHelperLostMessage
      } else {
        applySshAgentLifecycle("lock")
        dropVaultState()
      }
    }
    var runs = vaultRuns
    vaultRuns = ({})
    for (var id in runs) runs[id].finish(1, "", "the vault helper stopped", false, false)
    var queries = vaultQueries
    vaultQueries = ({})
    for (var q in queries) queries[q](false, null)
    if (!unexpected) return
    if (vaultHelperRestarts < vaultHelperMaxRestarts) {
      vaultHelperRestarts += 1
      Qt.callLater(startVaultHelper)
    } else {
      stopVaultHelper()
    }
  }

  function flushVaultWaiting() {
    var waiting = vaultWaiting
    vaultWaiting = []
    for (var i = 0; i < waiting.length; i++) {
      if (waiting[i].running) vaultStart(waiting[i])
    }
  }

  // Called by VaultProcess.start().
  function vaultStart(proc) {
    if (vaultHelperState === "pending" || vaultHelperState === "starting"
        || vaultHelperState === "stopped"
        || (vaultHelperState === "active" && !vaultHelperProc.running)) {
      if (vaultWaiting.indexOf(proc) === -1) vaultWaiting = vaultWaiting.concat([proc])
      return
    }
    var inject = Object.assign({}, proc.inject || {})
    if (proc.session && inject[Model.sessionEnvVar()] === undefined) inject[Model.sessionEnvVar()] = "session"
    // Held passwords travel by name (Model.heldSecretRef()).
    var environment = {}
    for (var key in proc.environment) {
      var held = Model.heldSecretName(proc.environment[key])
      if (held) inject[key] = "secret:" + held
      else environment[key] = proc.environment[key]
    }
    bwEnvAtStart(environment)
    if (!vaultHelperActive) {
      // What was typed into pinentry would come back to the shell: not run.
      if (proc.capture.indexOf("pinentry:") === 0) {
        Qt.callLater(function() { proc.finish(Model.pinentryExitCodes().missing, "", "no vault helper", false, false) })
        return
      }
      proc.runLocally(vaultLocalEnv(environment, inject))
      return
    }
    vaultRunSeq += 1
    var id = vaultRunSeq
    // Decided here, as the request is written, for the helper it goes to.
    var capture = proc.capture === "vault" && vaultHelperStaging ? "vaultStage" : proc.capture
    var line = Model.vaultExecLine(id, proc.command, environment, inject, capture, proc.stdinText)
    // The helper would drop it unanswered, and whatever waits for this
    // process would wait for good: it fails here instead.
    if (Model.vaultHelperLineTooLong(line)) {
      refuseVaultStart(proc)
      return
    }
    var runs = Object.assign({}, vaultRuns)
    runs[id] = proc
    vaultRuns = runs
    proc.runId = id
    vaultHelperProc.write(line)
    proc.started()
  }

  // Ends a run that was never sent, once its start has returned, unless it
  // was started again meanwhile; marked `refused`, so nothing it was given
  // counts as checked (a wrong PIN or password). Made apart from vaultStart()
  // so the wait holds none of that run's environment.
  readonly property string vaultRunRefusedMessage: "Too large for the vault helper."

  function refuseVaultStart(proc) {
    var seq = proc.startSeq
    Qt.callLater(function() {
      if (proc.startSeq !== seq) return
      proc.refused = true
      proc.finish(1, "", root.vaultRunRefusedMessage, false, false)
    })
  }

  // The environment a fallback run gets: held values resolved here.
  function vaultLocalEnv(environment, inject) {
    var env = Object.assign({}, environment || {})
    for (var name in inject) {
      var source = String(inject[name])
      var value = source === "session" ? session
        : (source.indexOf("secret:") === 0 ? vaultLocalSecrets[source.slice(7)] : "")
      if (value) env[name] = String(value)
    }
    return env
  }

  // A fresh name for a held password: references never change meaning.
  property int heldSecretSeq: 0

  function newHeldName() {
    heldSecretSeq += 1
    return "pw" + heldSecretSeq
  }

  // What a `secret:<name>` run produced: a reference to the held output.
  function heldOutput(proc, text) {
    if (proc.capture.indexOf("secret:") !== 0) return String(text || "")
    return proc.outputHeld ? Model.heldSecretRef(proc.capture.slice(7)) : ""
  }

  // A fallback run's `secret:<name>` output, kept here instead.
  function holdLocalSecret(name, value) {
    var held = Object.assign({}, vaultLocalSecrets)
    held[name] = String(value || "")
    vaultLocalSecrets = held
  }

  function forgetVaultSecret(name) {
    if (vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("forgetSecret", { name: name }))
    var held = Object.assign({}, vaultLocalSecrets)
    delete held[name]
    vaultLocalSecrets = held
  }

  // A password or PIN passed around by reference (Model.heldSecretRef(), from
  // a quick unlock or typed into pinentry): drop the held copy. Anything that
  // is not a reference is left alone.
  function forgetHeldPassword(value) {
    var name = Model.heldSecretName(value)
    if (name) forgetVaultSecret(name)
  }

  // A callback that forgets the reference `value` names, for a consumer that
  // reports when it is done.
  function forgetHeldAfter(value) {
    var kept = value
    return function() { root.forgetHeldPassword(kept) }
  }

  // The list read the helper staged under `stage` was accepted. The helper
  // takes it as its items, and the list is shown (onListFinished()) once it
  // has answered that it did, and then always: what the helper has taken is
  // what the panel shows. Until it answers the list reader counts as busy
  // (vaultProcBusy()), so a read asked for meanwhile waits and runs after.
  // A save or delete begun or finished meanwhile makes the list just shown
  // one from before it: it is read again, as in onListProcessExited().
  // A commit the helper refuses (that read is no longer the one staged)
  // shows nothing and the list is read again, once; refused again, it is a
  // failed read.
  function commitStagedList(stage, rawJson) {
    listProc.committing = stage
    // The list itself waits in listCommitText, not in the answer's closure:
    // a lock clears it, and a late answer then has nothing to show. The
    // answer is made in commitAnswered(), a function of its own, because a
    // closure made here would keep this call's `rawJson` alive with it.
    listCommitText = rawJson
    vaultQuery("commitVault", { stage: stage }, commitAnswered(stage, vaultEpoch, vaultChanges))
  }

  function commitAnswered(stage, epoch, changes) {
    return function(ok) {
      // First, whatever the answer and whatever has happened since (the
      // vault closed, another session handed over, the helper gone): the
      // reader is free again, and a read that waited for this answer runs,
      // unless a later run or commit of the reader's is now what it waits
      // for. A read queued for a vault since closed is only dropped.
      var held = ""
      if (listProc.committing === stage) {
        listProc.committing = 0
        held = root.listCommitText
        root.listCommitText = ""
      }
      var current = epoch === root.vaultEpoch
      var spinner = root.isLoading
      if (ok && current && held !== "") root.onListFinished(held)
      held = ""
      if (!root.vaultProcBusy(listProc) && root.supersededVaultRead("items")) {
        root.isLoading = spinner
        return
      }
      if (!current) return
      if (!ok) {
        var again = !root.listCommitRetried
        if (again) root.loadItems(false)
        else root.listReadFailed("", false)
        root.listCommitRetried = again
        return
      }
      if (root.itemChangeRunning()) root.listRereadOwed = true
      else if (changes !== root.vaultChanges) root.loadItems(false)
    }
  }

  // The list read staged under `stage` will not be shown: the helper drops
  // it and keeps answering from the last list both sides accepted.
  function discardStagedList(stage) {
    if (stage && vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("discardVault", { stage: stage }))
  }

  // An item the vault no longer has (deleted or trashed).
  function forgetVaultItem(id) {
    if (vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("forgetItem", { id: id }))
  }

  // Called by VaultProcess when its caller stops it.
  function vaultKill(proc) {
    if (proc.runId > 0) {
      // A helper that is gone took the run with it.
      if (vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("kill", { id: proc.runId }))
    } else if (proc.runId === -1) {
      proc.killLocal()
    } else {
      vaultWaiting = vaultWaiting.filter(function(p) { return p !== proc })
    }
  }

  // One question for the helper; `done(ok, value)`. Not asked (done(false))
  // when the helper is not up.
  function vaultQuery(type, fields, done) {
    if (!vaultHelperActive) {
      done(false, null)
      return
    }
    vaultQuerySeq += 1
    var q = vaultQuerySeq
    var queries = Object.assign({}, vaultQueries)
    queries[q] = done
    vaultQueries = queries
    var request = Object.assign({ q: q }, fields || {})
    vaultHelperProc.write(Model.vaultHelperLine(type, request))
  }

  // Lock, logout, account switch: the helper drops the key, every item and
  // every held secret but the queued locks' copies of the key.
  function forgetVault() {
    var keep = lockSecretNames()
    var held = {}
    for (var i = 0; i < keep.length; i++) {
      if (vaultLocalSecrets[keep[i]] !== undefined) held[keep[i]] = vaultLocalSecrets[keep[i]]
    }
    vaultLocalSecrets = held
    if (vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("forget", { keep: keep }))
  }

  // A copy of the current session key under `name`, for a run queued now.
  function holdSession(name) {
    if (vaultHelperActive) vaultHelperProc.write(Model.vaultHelperLine("holdSession", { name: name }))
    else if (session) holdLocalSecret(name, session)
  }

  // { name: "session" }: a VaultProcess `inject` putting the session in `name`.
  function injectSession(name) {
    var inject = {}
    inject[name] = "session"
    return inject
  }



  // -------------------------------------------------------------------------
  // Secret injection
  // -------------------------------------------------------------------------
  //
  // qs-bitwarden-run asks the vault helper's secret socket for bw:// values
  // (docs/secret-injection.md). The helper holds the values and the socket;
  // this side says when the socket is open (the setting on, signed in, the
  // helper running) and whether the vault is ready, shows each request on a
  // card (SecretApprovalPopup.qml) and sends back the decision. No value
  // passes through here: the card names items and fields.
  //
  // On a locked vault the helper holds a request and asks for an unlock
  // (secretUnlockRequest); the same request, by the same id, becomes the card
  // once the vault is ready (docs/secret-injection.md).
  readonly property bool secretSocketWanted: secretInjectionEnabled && vaultHelperActive
    && (status === "unlocked" || status === "locked")
  // The vault epoch whose first list the helper has taken (onListFinished()):
  // until then a held request would look its items up in an empty store, so
  // the helper is told "locked".
  property int secretListEpoch: -1
  readonly property bool secretVaultReady: status === "unlocked" && secretListEpoch === vaultEpoch
  // What this helper process was last asked: "" nothing yet, "0" closed, or
  // "1:<window>:<locked|unlocked>" open with that approval window.
  property string secretSocketSent: ""
  // The helper's last secretSocket event.
  property var secretSocket: ({ enabled: false, path: "", error: "" })
  property var secretPrompt: null         // the request on the card (Model.secretPromptView)
  property var secretPromptQueue: []      // secretRequest events waiting behind it
  // The card's picks among items that share a name, { "<reference index>":
  // "<item id>" }: made only by the person at the card, never preselected,
  // and dropped with the request.
  property var secretPromptPicks: ({})
  readonly property bool secretPicksComplete: Model.secretPicksComplete(secretPrompt, secretPromptPicks)
  readonly property int secretPendingCount: (secretPrompt !== null ? 1 : 0) + secretPromptQueue.length
  // The request waiting for an unlock (Model.secretUnlockView), stamped with
  // the helper run that raised it: a helper numbers its requests itself, so
  // an answer goes only to that run. How many wait on it is kept apart, so a
  // count update does not re-arm the unlock step mid-typing.
  property var secretUnlockRequest: null
  property int secretUnlockHeld: 0
  property double secretUnlockStartedMs: 0
  property int secretUnlockRemainingSec: 0
  // The unlock step is on screen (SecretUnlockScreen.qml), from the request
  // until its card replaces it: an auth surface even with the panel closed.
  readonly property bool secretUnlockPopupOpen: secretUnlockRequest !== null && secretPrompt === null
  // Headless sessions (secretInjectionHeadlessUnlock): a PIN or password a
  // terminal sent through the helper, which holds it as a secret `name`;
  // the panel judges it with the unlock and check paths it already has and
  // answers by `auth` (finishSecretTerminalRun()). One at a time:
  // { auth, request, method, name, ref, instance, epoch, unlockRef, startedMs }.
  // `unlockRef` is the password the unlock runs with (the terminal's own, or
  // the envelope's output for a PIN): the unlock's outcome is attributed by
  // it, never by a flag.
  property var secretTerminalRun: null
  // PIN unlock ready through the envelope: what a terminal is offered.
  readonly property bool secretTerminalPin: pinReady && quickUnlockAvailable && accountId !== ""
    && Boolean(envelopeSummary && envelopeSummary.pin)
  // The vault epoch a terminal unlocked (-1: none). While it is the current
  // one, the unlock came from a terminal: a locked screen does not lock it
  // again (onScreenLockState()), and requests the desktop cannot answer are
  // approved once (autoApproveSecretRequest()). Any lock or other unlock
  // moves the epoch on, which ends both.
  property int secretTerminalUnlockEpoch: -1
  property double secretPromptStartedMs: 0
  property int secretPromptRemainingSec: 0
  // As announced, and re-derived each tick so countdowns move.
  property var secretGrantsAnnounced: []
  property double secretGrantTick: 0
  readonly property var secretGrants: Model.secretGrantsAt(secretGrantsAnnounced, secretGrantTick)
  readonly property var secretSocketStatus: Model.secretSocketStatus(secretInjectionEnabled, secretSocket,
    status === "unlocked" || status === "locked", vaultHelperActive)
  // The command to run, for the settings screen to name; inspected once the
  // setting is on.
  property var secretRunHelper: Model.uninspectedHelper()
  readonly property string secretRunPath: Model.helperReady(secretRunHelper)
    ? Model.secretRunPath(sshAgentPluginDir, secretRunHelper.source, secretRunHelper.arch) : ""

  onSecretSocketWantedChanged: {
    if (!secretSocketWanted) {
      dismissSecretPrompts()
      secretGrantsAnnounced = []
    } else if (!screenLockStateProc.running) {
      // A request on a locked vault needs a fresh reading; do not wait a tick.
      screenLockStateProc.running = true
    }
    syncSecretSocket()
  }
  // The vault locked or another one took over: no card can be answered, and
  // the grants went with the helper's items.
  // Ready, the helper is told "unlocked" and wakes every request the unlock
  // step stood for: each comes back as its own card (or is refused), so the
  // step is over even if the one it named has gone meanwhile.
  onSecretVaultReadyChanged: {
    if (!secretVaultReady) {
      secretPromptQueue = []
      secretPrompt = null
      secretGrantsAnnounced = []
    }
    syncSecretSocket()
    if (secretVaultReady) endSecretUnlock()
  }
  // The end of an unlock request: the next one may ask pinentry on its own
  // again, as for the SSH agent's (onSshUnlockRequestChanged).
  onSecretUnlockRequestChanged: {
    if (secretUnlockRequest !== null || pinentryActive) return
    pinentryAutoAsked = false
    resetPinentryChoice()
  }
  onSecretInjectionApprovalWindowSecChanged: syncSecretSocket()
  onSecretInjectionHeadlessUnlockChanged: syncSecretSocket()
  // A PIN set up or removed (the fifth wrong one) changes what a terminal
  // is offered.
  onSecretTerminalPinChanged: syncSecretSocket()
  // A helper gone or not yet ready has no socket and no requests; a ready one
  // is told what the panel wants.
  onVaultHelperActiveChanged: {
    if (!vaultHelperActive) resetSecretInjection()
    else syncSecretSocket()
  }
  // The helper took a new list as its items (onListFinished()), so a grant
  // made on the one before answers no more (vault/src/secret_socket.rs): it
  // goes from the settings screen too.
  onItemsLoadedAtChanged: if (secretGrantsAnnounced.length > 0) revokeSecretGrants()
  // Turning it on links the command onto PATH and writes the tool wrappers;
  // turning it off removes both (never a user's link or file). As with the
  // SSH agent's routing file, only on a transition after startup.
  onSecretInjectionEnabledChanged: {
    if (secretInjectionEnabled) {
      inspectSecretRun()
      if (!sshAgentSettingsReady) return
      secretLinkAutoPending = true
      inspectSecretRunLink()
      shellPluginSyncPending = true
      inspectShellPlugins()
    } else if (sshAgentSettingsReady) {
      secretLinkAutoPending = false
      shellPluginSyncPending = false
      removeSecretRunLink()
      writeShellPlugins(false)
    }
  }

  // The ~/.local/bin link to the command (Model.secretRunLink*).
  property var secretRunLink: Model.uninspectedSecretRunLink()
  property bool secretLinkBusy: false
  property string secretLinkFlash: ""
  // Set by turning the feature on; install once the link's state is known.
  property bool secretLinkAutoPending: false
  // An inspection asked for while one ran, whose answer is then out of date.
  property bool secretLinkRecheck: false

  function inspectSecretRunLink() {
    if (secretRunPath === "") return
    if (secretLinkInspectProc.running) {
      secretLinkRecheck = true
      return
    }
    secretLinkInspectProc.command = Model.secretRunLinkInspectCommand(sshAgentPluginDir, secretRunPath)
    secretLinkInspectProc.running = true
  }

  function onSecretRunLinkInspected(raw) {
    if (secretLinkRecheck) {
      secretLinkRecheck = false
      Qt.callLater(inspectSecretRunLink)
      return
    }
    secretRunLink = Model.parseSecretRunLinkInspection(raw)
    if (!secretLinkAutoPending || !secretInjectionEnabled || secretLinkBusy || secretRunLink.state === "unknown") return
    secretLinkAutoPending = false
    // Never over a conflict: installable is missing or stale only.
    if (secretRunLink.installable) installSecretRunLink()
  }

  function runSecretLinkAction(command) {
    secretLinkBusy = true
    secretLinkFlash = ""
    secretLinkActionProc.command = command
    secretLinkActionProc.running = true
  }

  function installSecretRunLink() {
    if (secretLinkBusy || !secretInjectionEnabled || secretRunPath === "") return
    runSecretLinkAction(Model.secretRunLinkInstallCommand(sshAgentPluginDir, secretRunPath))
  }

  function removeSecretRunLink() {
    if (secretLinkBusy || sshAgentPluginDir === "") return
    runSecretLinkAction(Model.secretRunLinkRemoveCommand(sshAgentPluginDir))
  }

  function onSecretLinkActionFinished(exitCode, stdout) {
    var result = Model.parseSecretRunLinkResult(exitCode, stdout)
    secretLinkBusy = false
    // Nothing to say when turning it off found no link.
    secretLinkFlash = !secretInjectionEnabled && result.code === "ABSENT" ? "" : result.message
    // Turned off while it was being installed: removing then was refused.
    if (!secretInjectionEnabled && result.code === "INSTALLED") {
      removeSecretRunLink()
      return
    }
    inspectSecretRunLink()
  }

  function inspectSecretRun() {
    if (secretRunProc.running || sshAgentPluginDir === "") return
    secretRunProc.command = Model.secretRunInspectCommand(root.sshAgentPluginDir)
    secretRunProc.running = true
  }

  function onSecretRunInspected(raw) {
    root.secretRunHelper = Model.parseSecretRunInspection(raw)
    root.inspectSecretRunLink()
  }

  // --- CLI tool integrations ------------------------------------------------
  // shell-plugins.json and the wrapper files made from it
  // (Model.shellPlugin*). Names and references only, never a value.
  property var shellPlugins: Model.uninspectedShellPlugins()
  property string shellPluginFlash: ""
  property bool shellPluginBusy: false
  // Rewrite the wrappers once the saved bindings are read.
  property bool shellPluginSyncPending: false
  // Another write is wanted after the running one.
  property bool shellPluginRewrite: false
  property bool shellPluginUnsaved: false
  // The "Add CLI tool" picker in Settings.
  property bool shellPluginAdding: false
  property string shellPluginTool: ""
  property string shellPluginItemId: ""
  property string shellPluginQuery: ""
  property string shellPluginField: ""
  property string shellPluginCommand: ""
  property string shellPluginVar: ""
  // The item whose "Use in CLI" section is open, and the field chosen there.
  property string secretSnippetsItemId: ""
  property string secretSnippetsField: ""

  function inspectShellPlugins() {
    // A write in progress holds newer bindings than the file.
    if (shellPluginBusy || shellPluginInspectProc.running) return
    shellPluginInspectProc.running = true
  }

  function onShellPluginsInspected(raw) {
    if (shellPluginBusy) return
    shellPlugins = Model.parseShellPluginsInspection(raw)
    if (!shellPluginSyncPending || !secretInjectionEnabled || !shellPlugins.usable) return
    shellPluginSyncPending = false
    writeShellPlugins(false)
  }

  // Regenerates the files from the bindings; with the feature off, removes
  // the wrappers and keeps the saved bindings.
  function writeShellPlugins(save) {
    if (save) shellPluginUnsaved = true
    if (shellPluginBusy) {
      shellPluginRewrite = true
      return
    }
    shellPluginBusy = true
    shellPluginWriteProc.environment = Model.shellPluginsEnvironment(shellPlugins.bindings,
      secretInjectionEnabled, shellPluginUnsaved)
    shellPluginUnsaved = false
    shellPluginWriteProc.command = Model.shellPluginsWriteCommand()
    shellPluginWriteProc.running = true
  }

  function onShellPluginsWritten(exitCode, stdout) {
    var result = Model.parseShellPluginsWrite(exitCode, stdout)
    shellPluginBusy = false
    if (!result.ok) shellPluginFlash = result.message
    if (shellPluginRewrite) {
      shellPluginRewrite = false
      writeShellPlugins(false)
      return
    }
    inspectShellPlugins()
  }

  function setShellPluginBindings(bindings) {
    shellPlugins = Object.assign({}, shellPlugins, { bindings: bindings })
    writeShellPlugins(true)
  }

  // True once bound; otherwise shellPluginFlash says why not.
  function bindShellPlugin(toolId, itemId, command, varName, field) {
    if (!secretInjectionEnabled || !shellPlugins.usable) return false
    var item = detailItem && String(detailItem.id) === String(itemId) ? detailItem
      : Model.findItemById(items, String(itemId))
    var made = Model.shellPluginBinding(toolId, item, { command: command, varName: varName }, field)
    shellPluginFlash = made.message
    if (!made.ok) return false
    setShellPluginBindings(Model.shellPluginAdd(shellPlugins.bindings, made.binding))
    shellPluginFlash = made.binding.command + " is wrapped. Open a new shell to use it."
    return true
  }

  function unbindShellPlugin(command) {
    if (!shellPlugins.usable) return
    shellPluginFlash = ""
    setShellPluginBindings(Model.shellPluginRemove(shellPlugins.bindings, command))
  }

  function openShellPluginPicker(open) {
    shellPluginAdding = open
    shellPluginTool = ""
    shellPluginItemId = ""
    shellPluginQuery = ""
    shellPluginField = ""
    shellPluginCommand = ""
    shellPluginVar = ""
    shellPluginFlash = ""
  }

  function addShellPluginFromPicker() {
    if (bindShellPlugin(shellPluginTool, shellPluginItemId, shellPluginCommand, shellPluginVar, shellPluginField)) {
      var said = shellPluginFlash
      openShellPluginPicker(false)
      shellPluginFlash = said
    }
  }

  function connectShell(file, connect) {
    if (shellRcProc.running) return
    var command = Model.shellRcCommand(file, connect)
    if (command.length === 0) return
    shellPluginFlash = ""
    // The file the line sources, before the line.
    if (connect && secretInjectionEnabled && shellPlugins.usable) writeShellPlugins(false)
    shellRcProc.command = command
    shellRcProc.running = true
  }

  // The file the line sources goes with it.
  function copyShellSourceLine() {
    if (secretInjectionEnabled && shellPlugins.usable) writeShellPlugins(false)
    copySetupSnippet(Model.shellPluginSourceLine(), "Source line")
  }

  function onShellRcFinished(exitCode, stdout) {
    shellPluginFlash = Model.parseShellRcResult(exitCode, stdout).message
    inspectShellPlugins()
  }

  function toggleSecretSnippets(itemId) {
    secretSnippetsItemId = secretSnippetsItemId === String(itemId) ? "" : String(itemId)
    secretSnippetsField = ""
    shellPluginFlash = ""
    if (secretSnippetsItemId !== "") inspectShellPlugins()
  }

  // What the helper is told, as a key: "0", or
  // "1:<window>:<locked|unlocked>" and ":t" or ":tp" while a terminal may
  // unlock (with the PIN).
  function secretSocketKey(vault) {
    if (!secretSocketWanted) return "0"
    return "1:" + secretInjectionApprovalWindowSec + ":" + vault
      + (secretInjectionHeadlessUnlock ? (secretTerminalPin ? ":tp" : ":t") : "")
  }

  // Tells the helper what the panel wants, once per change.
  function syncSecretSocket() {
    if (!vaultHelperActive) return
    var vault = secretVaultReady ? "unlocked" : "locked"
    var want = secretSocketKey(vault)
    if (want === secretSocketSent || (want === "0" && secretSocketSent === "")) return
    secretSocketSent = want
    vaultHelperProc.write(Model.secretSocketLine(secretSocketWanted, secretInjectionApprovalWindowSec, vault,
      secretInjectionHeadlessUnlock ? { pin: secretTerminalPin } : null))
  }

  // A new or departed helper process has no socket and no requests.
  function resetSecretInjection() {
    secretSocketSent = ""
    secretSocket = { enabled: false, path: "", error: "" }
    secretGrantsAnnounced = []
    dismissSecretPrompts()
    if (secretTerminalRun !== null) finishSecretTerminalRun(secretTerminalRun, "failed")
  }

  function onSecretEvent(message) {
    if (message.type === "secretSocket") {
      secretSocket = {
        enabled: message.enabled === true,
        path: typeof message.path === "string" ? message.path : "",
        error: typeof message.error === "string" ? message.error : ""
      }
      if (message.enabled === true) {
        // The helper locked with the vault (a forget): its cards are gone
        // and it keeps the socket open, now locked. A request held for an
        // unlock survives a forget on a vault already locked (the helper
        // closes it otherwise), so the unlock step stays.
        if (message.reason === "forget") {
          secretPromptQueue = []
          secretPrompt = null
          secretSocketSent = secretSocketKey("locked")
          Qt.callLater(syncSecretSocket)
        }
        return
      }
      dismissSecretPrompts()
      // Closed by the helper itself ("disabled", "exit"); an error is not
      // retried until the wish changes.
      if (typeof message.reason === "string") secretSocketSent = "0"
    } else if (message.type === "secretUnlockRequest") {
      if (!Model.isRequestId(message.id)) return
      if (!secretSocketWanted) {
        vaultHelperProc.write(Model.secretDecisionLine(message.id, "deny"))
        return
      }
      if (!secretScreenAllowsPrompt()) {
        refuseSecretOnLockedScreen(message.id)
        return
      }
      // A later request joining the unlock already asked for: only the count.
      if (secretUnlockRequest !== null && secretUnlockRequest.id === message.id
          && secretUnlockRequest.instance === vaultHelperInstance) {
        secretUnlockHeld = Model.secretHeldCount(message.held)
        return
      }
      showSecretUnlock(message)
    } else if (message.type === "secretRequest") {
      if (!Model.isRequestId(message.id)) return
      // Not over the lock screen: refused, as the SSH agent's are. Nor over
      // a vault that is not ready (locked since the helper raised it).
      if (!secretVaultReady || !secretScreenAllowsPrompt()) {
        if (secretUnlockRequest !== null && secretUnlockRequest.id === message.id) endSecretUnlock()
        if (!secretVaultReady) vaultHelperProc.write(Model.secretDecisionLine(message.id, "deny"))
        else if (secretUnlockedFromTerminal()) autoApproveSecretRequest(message)
        else refuseSecretOnLockedScreen(message.id)
        return
      }
      if (secretPrompt === null) showSecretPrompt(message)
      else secretPromptQueue = Model.secretEnqueue(secretPromptQueue, message)
      // The request an unlock was asked for is now the card (shown first, so
      // the popup stays up from one to the other).
      if (secretUnlockRequest !== null && secretUnlockRequest.id === message.id) endSecretUnlock()
    } else if (message.type === "secretRequestClosed") {
      if (secretUnlockRequest !== null && secretUnlockRequest.id === message.id) endSecretUnlock()
      if (secretPrompt !== null && secretPrompt.id === message.id) advanceSecretPrompt()
      else secretPromptQueue = Model.secretRemove(secretPromptQueue, message.id)
    } else if (message.type === "secretGrants") {
      secretGrantTick = Date.now()
      secretGrantsAnnounced = Model.secretGrantViews(message.grants, secretGrantTick)
    } else if (message.type === "secretTerminalAuth") {
      onSecretTerminalAuth(message)
    } else if (message.type === "secretTerminalApproved") {
      if (!Model.isRequestId(message.id)) return
      // Nothing was shown at the desktop: say so afterwards.
      Quickshell.execDetached(Model.secretTerminalApprovedNoticeCommand(message))
    }
  }

  // The vault is open because a terminal unlocked it, and that setting is
  // on: "unlock is enough" while the desktop cannot answer.
  function secretUnlockedFromTerminal() {
    return secretInjectionHeadlessUnlock && status === "unlocked" && secretTerminalUnlockEpoch === vaultEpoch
  }

  // Approved once, never a grant, and said at the desktop afterwards. A
  // name several items share needs a pick nobody is here to make: the
  // helper refuses it, saying to use the id, so nothing is said as given.
  // An item that re-prompts for the master password is never approved
  // unseen: that request waits for a terminal's approval, or is refused.
  function autoApproveSecretRequest(message) {
    var view = Model.secretPromptView(message)
    if (view.reprompt || view.items.some(function(entry) { return entry.reprompt })) {
      refuseSecretOnLockedScreen(message.id)
      return
    }
    vaultHelperProc.write(Model.secretDecisionLine(message.id, "allowOnce"))
    if (view.ambiguousCount === 0) {
      Quickshell.execDetached(Model.secretAutoApprovedNoticeCommand(message))
    }
  }

  // A request the desktop cannot answer, the screen being locked: kept for
  // a terminal while that is allowed, refused otherwise.
  function refuseSecretOnLockedScreen(id) {
    vaultHelperProc.write(secretInjectionHeadlessUnlock ? Model.secretUnavailableLine(id)
      : Model.secretDecisionLine(id, "deny"))
  }

  // -- Unlocking and approving from a terminal --------------------------------

  // The run whose unlock is using `password`, if any.
  function secretTerminalUnlockRun(password) {
    var run = secretTerminalRun
    return run !== null && run.unlockRef !== "" && run.unlockRef === String(password || "") ? run : null
  }

  function onSecretTerminalAuth(message) {
    if (!Model.isRequestId(message.auth)) return
    var name = typeof message.name === "string" ? message.name : ""
    var run = {
      auth: message.auth,
      request: Model.isRequestId(message.request) ? message.request : null,
      method: message.method === "pin" ? "pin" : "password",
      name: name, ref: name ? Model.heldSecretRef(name) : "",
      instance: vaultHelperInstance, epoch: vaultEpoch, unlockRef: "", startedMs: Date.now()
    }
    // One at a time; the helper sends no second while one is out.
    if (!name || secretTerminalRun !== null || !secretInjectionHeadlessUnlock || !secretSocketWanted
        || (run.method === "pin" && !secretTerminalPin)) {
      finishSecretTerminalRun(run, "failed")
      return
    }
    if (status === "unlocked") {
      secretTerminalRun = run
      if (run.method === "pin") verifyTerminalPin(run)
      else verifyMasterPassword(run.ref, function(ok, refused) {
        if (root.secretTerminalRun !== run) return
        if (root.status !== "unlocked" || root.vaultEpoch !== run.epoch) ok = false
        root.finishSecretTerminalRun(run, ok ? "ok" : (refused ? "failed" : "wrong"))
      })
      return
    }
    // An unlock from a terminal is an ordinary unlock, locked screen or not.
    if (status !== "locked" || isUnlocking || pinBusy || unlockJobInFlight() || pinentryActive) {
      finishSecretTerminalRun(run, "failed")
      return
    }
    if (run.method === "password") run.unlockRef = run.ref
    secretTerminalRun = run
    if (run.method === "pin") {
      submitPinUnlock(run.ref)
      if (!pinUnlockSubmitted) finishSecretTerminalRun(secretTerminalRun !== null ? secretTerminalRun : run, "failed")
      return
    }
    // The quick-unlock branch of onUnlockSuccess(): a password from a
    // terminal is never stored as the accepted one.
    pendingUnlockFrom = "terminal"
    unlockVaultWithPassword(run.ref)
  }

  // The PIN on an unlocked vault: opened through the envelope and the
  // password it yields forgotten unseen. A wrong one counts toward the
  // shared limit, as at the desktop.
  function verifyTerminalPin(run) {
    var env = {}
    env[Model.pinEnvVar()] = run.ref
    queueEnvelopeJob({
      command: Model.unlockEnvelopeOpenCommand(envelopeTool(), envelopeAccount(), { kind: "pin" }),
      env: env, secretOutput: true, holdOutput: true, verify: true, alwaysDone: true,
      onRefused: function() { root.finishSecretTerminalRun(run, "failed") },
      onDone: function(code, out) {
        root.forgetHeldPassword(out)
        if (root.secretTerminalRun !== run) return
        if (code === 0 && out && root.status === "unlocked" && root.vaultEpoch === run.epoch) {
          root.pinAttempts = 0
          root.finishSecretTerminalRun(run, "ok")
        } else if (code === 3) {
          // Counted before countWrongPin(), which resets it at the limit.
          var attempts = root.pinAttempts + 1
          root.countWrongPin()
          root.finishSecretTerminalRun(run, "wrong", attempts, root.pinMaxAttempts)
        } else {
          root.finishSecretTerminalRun(run, "failed")
        }
      }
    })
  }

  // Answers the terminal, once, to the helper run that asked.
  function finishSecretTerminalRun(run, outcome, attempts, max) {
    if (!run || run.finished) return
    run.finished = true
    if (secretTerminalRun === run) secretTerminalRun = null
    if (run.name) forgetVaultSecret(run.name)
    if (vaultHelperActive && run.instance === vaultHelperInstance) {
      vaultHelperProc.write(Model.secretTerminalResultLine(run.auth, outcome, attempts, max))
    }
  }

  // The helper waits a minute for the answer: a run still out near then is
  // given up, and its unlock with it, so the vault cannot open after the
  // terminal was told it failed.
  function expireSecretTerminalRun() {
    var run = secretTerminalRun
    if (run === null) return
    var unlocking = run.unlockRef !== "" || (run.method === "pin" && status === "locked")
    finishSecretTerminalRun(run, "failed")
    if (unlocking && status === "locked") {
      clearSshPopupUnlockState()
      isUnlocking = false
    }
  }

  // A stale or missing screen-lock reading counts as locked.
  function secretScreenAllowsPrompt() {
    var fresh = screenLockReadingFresh()
    return Model.sshAgentShouldPrompt(fresh ? { screenLocked: root.screenIsLocked } : null)
  }

  function showSecretUnlock(message) {
    var view = Model.secretUnlockView(message)
    view.instance = vaultHelperInstance
    secretUnlockHeld = Model.secretHeldCount(message.held)
    secretUnlockStartedMs = Date.now()
    secretUnlockRemainingSec = Math.ceil(view.deadlineMs / 1000)
    secretUnlockRequest = view
  }

  // The unlock step comes down: its card took over, the helper ended the
  // request, it expired or was dismissed. An unlock it left half done (a
  // prewarm, a scan, a typed PIN) goes with it, as for the SSH card's
  // (clearSshPopupUnlockState()), unless the SSH card is using the same.
  function endSecretUnlock() {
    if (secretUnlockRequest === null) return
    // A terminal's unlock in flight is its own (finishSecretTerminalRun()).
    var popupWasUsed = secretUnlockPopupOpen && status !== "unlocked" && !sshApprovalPopupOpen
      && secretTerminalRun === null
    secretUnlockRequest = null
    secretUnlockHeld = 0
    if (popupWasUsed) clearSshPopupUnlockState()
  }

  // "Not now", Escape or a click outside the unlock step: the helper refuses
  // every request waiting on this unlock. Only to the run that raised it.
  function denySecretUnlock() {
    var request = secretUnlockRequest
    if (request === null) return
    if (vaultHelperActive && request.instance === vaultHelperInstance) {
      vaultHelperProc.write(Model.secretDecisionLine(request.id, "deny"))
    }
    endSecretUnlock()
  }

  function showSecretPrompt(message) {
    var view = Model.secretPromptRows(Model.secretPromptView(message), items, folders, organizations)
    secretPromptPicks = ({})
    secretPromptStartedMs = Date.now()
    secretPromptRemainingSec = Math.ceil(view.deadlineMs / 1000)
    secretPrompt = view
  }

  function advanceSecretPrompt() {
    var next = secretPromptQueue.length > 0 ? secretPromptQueue[0] : null
    secretPromptQueue = secretPromptQueue.slice(1)
    if (next) showSecretPrompt(next)
    else {
      secretPrompt = null
      secretPromptPicks = ({})
    }
  }

  function dismissSecretPrompts() {
    endSecretUnlock()
    secretPromptQueue = []
    secretPrompt = null
    secretPromptPicks = ({})
  }

  // The card's choice of `itemId` for the item at `index`, one of those the
  // helper offered for a name several items share.
  function pickSecretCandidate(index, itemId) {
    var entry = secretPrompt !== null ? secretPrompt.items[index] : null
    if (!entry || !entry.ambiguous || entry.candidates.indexOf(itemId) === -1) return
    var picks = Object.assign({}, secretPromptPicks)
    picks[String(index)] = itemId
    secretPromptPicks = picks
  }

  // `decision`: "deny", "allowOnce" or "allowWindow" (only when offered). An
  // approval waits for a pick for every name several items share.
  function answerSecretRequest(decision) {
    if (secretPrompt === null) return
    if (decision === "allowWindow" && !secretPrompt.grantOffered) return
    if (decision !== "deny" && !Model.secretPicksComplete(secretPrompt, secretPromptPicks)) return
    var line = Model.secretDecisionLine(secretPrompt.id, decision, decision === "deny" ? null : secretPromptPicks)
    if (line !== "" && vaultHelperActive) vaultHelperProc.write(line)
    advanceSecretPrompt()
  }

  // The popup's Escape and outside click: the card, or the unlock before it.
  function denySecretRequest() {
    if (secretPrompt === null) denySecretUnlock()
    else answerSecretRequest("deny")
  }

  function approveSecretRequest(forWindow) { answerSecretRequest(forWindow === true ? "allowWindow" : "allowOnce") }

  // One grant by id, or every grant.
  function revokeSecretGrant(grantId) {
    if (vaultHelperActive) vaultHelperProc.write(Model.secretRevokeLine(grantId))
  }

  function revokeSecretGrants() { revokeSecretGrant(-1) }

  // -------------------------------------------------------------------------
  // The quick-unlock envelope
  // -------------------------------------------------------------------------
  //
  // One keyring item holds the master password, written when `bw` first
  // accepts a typed password; each quick-unlock method adds a way into it. Jobs
  // run one at a time, since concurrent writers would lose updates.

  // Besides the tool: argon2 and systemd-creds --user.
  property var quickUnlockPrereqs: ({ argon2: false, creds: false, ready: false, message: "", checked: false })
  readonly property bool quickUnlockAvailable: unlockKeyReady && quickUnlockPrereqs.ready
  readonly property string quickUnlockUnavailableReason: !unlockKeyReady
    ? String(unlockKeyHelper.message || "")
    : String(quickUnlockPrereqs.message || "")

  // Which account an envelope belongs to, from `bw status`.
  property string accountId: ""
  property string accountServer: ""

  // The secret-free summary, or null if none (`envelopeChecked`: read yet).
  property var envelopeSummary: null
  property bool envelopeChecked: false

  property var envelopeJobs: []
  property var envelopeJob: null
  // The keyring repair runs once per start; see repairKeyring().
  property bool keyringRepairQueued: false

  // A quick-unlock password `bw` refused (changed elsewhere). Kept until the
  // next typed unlock re-seals the envelope with it, keeping every method.
  property string rotationOldPassword: ""
  // The legacy plaintext fingerprint entry, migrated at the first chance.
  property bool legacyFingerprintStored: false
  property bool legacyMigrationAttempted: false
  property bool fingerprintFromEnvelope: false
  // The legacy PIN blob, migrated at the next PIN unlock (when both PIN and
  // password are in hand).
  property bool legacyPinStored: false
  property bool pinFromEnvelope: false
  // Set by FidoUnlock when the password came from the envelope's FIDO wrap.
  property bool fidoFromEnvelope: false
  // The PIN that decrypted a legacy blob, held until that unlock settles.
  property string pendingPinForMigration: ""

  function inspectQuickUnlockPrereqs() {
    if (!quickUnlockPrereqProc.running) quickUnlockPrereqProc.running = true
  }

  function onQuickUnlockPrereqs(raw) {
    var parsed = Model.parseQuickUnlockPrereqs(raw)
    parsed.checked = true
    root.quickUnlockPrereqs = parsed
    root.envelopeReadinessChanged()
  }

  function envelopeTool() {
    return Model.unlockKeyPath(sshAgentPluginDir, unlockKeyHelper.source, unlockKeyHelper.arch)
  }

  function envelopeAccount() {
    return { id: accountId, server: accountServer, slot: activeSlot }
  }

  function envelopeReadinessChanged() {
    // Which account's envelope is only known once the registry is read.
    if (!quickUnlockAvailable || !accountsLoaded) return
    if (!envelopeChecked) refreshEnvelope()
    maybeMigrateLegacyFingerprint()
    runPendingPurges()
  }

  // -------------------------------------------------------------------------
  // Quick-unlock methods turned off
  // -------------------------------------------------------------------------
  //
  // The settings are shared by every account, but each account's envelope
  // holds its own ways in. Turning one off removes it from every account
  // (purgeQuickUnlockMethod()), and every envelope read removes a way in whose
  // setting is off (reconcileDisabledMethods()), which catches a setting
  // turned off in shell.json while the shell was not running.

  // Methods to purge once the unlock tool is ready.
  property var pendingPurges: []

  function accountSlotsForPurge() {
    var slots = [activeSlot, Model.defaultAccountSlot()]
    for (var i = 0; i < accountRegistry.accounts.length; i++) slots.push(accountRegistry.accounts[i].slot)
    return slots
  }

  // `method`: "pin" | "fingerprint" | "fido".
  function purgeQuickUnlockMethod(method) {
    if (!quickUnlockAvailable || !accountsLoaded) {
      if (pendingPurges.indexOf(method) === -1) pendingPurges = pendingPurges.concat([method])
      return
    }
    var slots = accountSlotsForPurge()
    queueQuickUnlockPurge(slots, method, slots.join(",") + ":" + method)
  }

  function runPendingPurges() {
    if (!quickUnlockAvailable || !accountsLoaded || pendingPurges.length === 0) return
    var methods = pendingPurges.slice()
    pendingPurges = []
    for (var i = 0; i < methods.length; i++) purgeQuickUnlockMethod(methods[i])
  }

  // When each method was last enabled here. Its setting reaches shell.json
  // and comes back through the shell a moment after the way in is written,
  // and the envelope read in between must not take that for "turned off".
  property var quickUnlockEnabledAt: ({})
  readonly property int quickUnlockEnableGraceMs: 60000
  // Only successful removals are reconciled. Failed keyring operations get
  // at most three attempts per session and remain visible to the user.
  property var reconciledMethods: ({})
  property var quickUnlockPurgeAttempts: ({})
  property var quickUnlockPurgePending: ({})
  property var quickUnlockPurgeFailures: ({})
  property var quickUnlockMethodGeneration: ({})
  property var quickUnlockAccountGeneration: ({})
  readonly property int quickUnlockPurgeMaxAttempts: 3

  function queueQuickUnlockPurge(slots, method, key) {
    if (reconciledMethods[key] || quickUnlockPurgePending[key]
        || Number(quickUnlockPurgeAttempts[key] || 0) >= quickUnlockPurgeMaxAttempts) return
    quickUnlockPurgeAttempts = Object.assign({}, quickUnlockPurgeAttempts)
    quickUnlockPurgeAttempts[key] = Number(quickUnlockPurgeAttempts[key] || 0) + 1
    quickUnlockPurgePending = Object.assign({}, quickUnlockPurgePending)
    var accountSlot = activeSlot
    var methodGeneration = Number(quickUnlockMethodGeneration[method] || 0)
    var accountGeneration = Number(quickUnlockAccountGeneration[accountSlot] || 0)
    var job = {
      command: Model.quickUnlockPurgeCommand(envelopeTool(), slots, method),
      writes: true,
      // Settle cleanup separately from auth results, subject to its generations.
      alwaysDone: true,
      isCurrent: function() {
        return methodGeneration === Number(root.quickUnlockMethodGeneration[method] || 0)
          && accountGeneration === Number(root.quickUnlockAccountGeneration[accountSlot] || 0)
      },
      onCancelled: function() {
        if (root.quickUnlockPurgePending[key] !== job) return
        root.quickUnlockPurgePending = Object.assign({}, root.quickUnlockPurgePending)
        delete root.quickUnlockPurgePending[key]
        // Cancellation accepts no result. Restore this job's budget so a
        // returning account can retry even after the final allowed attempt.
        root.quickUnlockPurgeAttempts = Object.assign({}, root.quickUnlockPurgeAttempts)
        root.quickUnlockPurgeAttempts[key] = Math.max(0, Number(root.quickUnlockPurgeAttempts[key] || 0) - 1)
      },
      onDone: function(code) {
        if (!job.isCurrent() || root.quickUnlockPurgePending[key] !== job) return
        root.quickUnlockPurgePending = Object.assign({}, root.quickUnlockPurgePending)
        delete root.quickUnlockPurgePending[key]
        root.quickUnlockPurgeFailures = Object.assign({}, root.quickUnlockPurgeFailures)
        if (code === 0) {
          root.reconciledMethods = Object.assign({}, root.reconciledMethods)
          root.reconciledMethods[key] = true
          delete root.quickUnlockPurgeFailures[key]
          if (Object.keys(root.quickUnlockPurgeFailures).length === 0
              && root.errorMessage.indexOf("Could not remove disabled quick unlock") === 0) root.errorMessage = ""
        } else {
          root.quickUnlockPurgeFailures[key] = true
          root.errorMessage = "Could not remove disabled quick unlock from the OS keyring. A stored way in may remain. Check the keyring service and restart to retry cleanup."
          console.warn("qs-bitwarden envelope: removing " + method + " unlock failed (" + code + ")")
          if (!root.logoutPending) Qt.callLater(function() {
            if (!root.logoutPending && job.isCurrent()) root.queueQuickUnlockPurge(slots, method, key)
          })
        }
        if (!root.logoutPending) root.refreshEnvelope()
      }
    }
    quickUnlockPurgePending[key] = job
    queueEnvelopeJob(job)
  }

  function noteQuickUnlockEnabled(method) {
    quickUnlockMethodGeneration = Object.assign({}, quickUnlockMethodGeneration)
    quickUnlockMethodGeneration[method] = Number(quickUnlockMethodGeneration[method] || 0) + 1
    // Settings are shared: reenabling invalidates this method's old purges
    // for every account, including retries already in the writer queue.
    var pending = Object.assign({}, quickUnlockPurgePending)
    var failures = Object.assign({}, quickUnlockPurgeFailures)
    for (var p in pending) if (p.slice(-(method.length + 1)) === ":" + method) delete pending[p]
    for (var f in failures) if (f.slice(-(method.length + 1)) === ":" + method) delete failures[f]
    quickUnlockPurgePending = pending
    quickUnlockPurgeFailures = failures
    if (Object.keys(failures).length === 0
        && errorMessage.indexOf("Could not remove disabled quick unlock") === 0) errorMessage = ""
    pendingPurges = pendingPurges.filter(function(m) { return m !== method })
    var next = {}
    for (var k in quickUnlockEnabledAt) next[k] = quickUnlockEnabledAt[k]
    next[method] = Date.now()
    quickUnlockEnabledAt = next
    // A later disable must remove the newly added way in, even if this
    // method was successfully purged earlier in the same session.
    var reconciled = Object.assign({}, reconciledMethods)
    var attempts = Object.assign({}, quickUnlockPurgeAttempts)
    for (var key in reconciled) if (key.slice(-(method.length + 1)) === ":" + method) delete reconciled[key]
    for (var k in attempts) if (k.slice(-(method.length + 1)) === ":" + method) delete attempts[k]
    reconciledMethods = reconciled
    quickUnlockPurgeAttempts = attempts
  }

  // Off in shell.json itself: an absent key (settings not pushed yet) is
  // never read as off.
  function quickUnlockSettingOff(name) {
    return !!settings && settings[name] === false
  }

  // A method whose setting is off loses its way in even when the envelope has
  // none: the purge also clears the legacy keyring entry, which an account
  // with no envelope yet (or one turned off before it migrated) still has. The
  // purge succeeds when there is nothing to remove.
  function reconcileDisabledMethods() {
    if (!quickUnlockAvailable || !accountId) return
    var checks = [
      { method: "pin", setting: "pinUnlock" },
      { method: "fingerprint", setting: "fingerprintUnlock" },
      { method: "fido", setting: "fidoUnlock" }
    ]
    for (var i = 0; i < checks.length; i++) {
      var c = checks[i]
      if (!quickUnlockSettingOff(c.setting)) continue
      if (Date.now() - Number(quickUnlockEnabledAt[c.method] || 0) < quickUnlockEnableGraceMs) continue
      var key = activeSlot + ":" + c.method
      if (reconciledMethods[key]) continue
      queueQuickUnlockPurge([activeSlot], c.method, key)
    }
  }

  // Queue one envelope process: { command, env, secretOutput, writes,
  // onDone(exitCode, stdout) }. `env` holds secrets and is dropped on start.
  function queueEnvelopeJob(job) {
    // Answers for an account no longer active are dropped (onEnvelopeJobExited()).
    job.slot = activeSlot
    job.epoch = vaultEpoch
    // The tool reads the account from the environment, not argv.
    job.accountEnv = Model.envelopeAccountEnv(envelopeAccount())
    var jobs = envelopeJobs.slice()
    jobs.push(job)
    envelopeJobs = jobs
    pumpEnvelopeJobs()
  }

  function pumpEnvelopeJobs() {
    if (envelopeProc.running || envelopeJob !== null || envelopeJobs.length === 0) return
    var jobs = envelopeJobs.slice()
    var job = jobs.shift()
    envelopeJobs = jobs
    if (job.isCurrent && !job.isCurrent()) {
      if (job.onCancelled) job.onCancelled()
      pumpEnvelopeJobs()
      return
    }
    if (job.unlock && (job.cancelled || job.slot !== activeSlot || job.epoch !== vaultEpoch || logoutPending)) {
      for (var key in job.env) forgetHeldPassword(job.env[key])
      job.env = null
      if (job.unlock && job.onDropped) job.onDropped(job.cancelled === true)
      pumpEnvelopeJobs()
      return
    }
    envelopeJob = job
    envelopeProc.command = job.command
    // Most jobs are the unlock tool's and need no session; `bw` jobs ask.
    envelopeProc.session = job.session === true
    // A job whose output is the master password keeps it in the helper;
    // onDone gets a reference to it (Model.heldSecretRef()).
    if (job.holdOutput) job.heldName = newHeldName()
    envelopeProc.capture = job.holdOutput ? "secret:" + job.heldName : (job.capture || "plain")
    envelopeProc.inject = job.inject || ({})
    envelopeProc.environment = Object.assign({}, job.accountEnv || {}, job.env || {})
    job.env = null
    envelopeProc.running = true
  }

  function onEnvelopeJobExited(exitCode) {
    if (finishScrubRun(envelopeProc)) {
      pumpEnvelopeJobs()
      return
    }
    var job = envelopeJob
    var out = String(envelopeStdout.text || "")
    if (job && job.holdOutput) out = envelopeProc.outputHeld ? Model.heldSecretRef(job.heldName) : ""
    envelopeJob = null
    envelopeProc.environment = {}
    // The output was the master password: scrub the collector.
    if (job && job.secretOutput) clearProcessCollectorSoon(envelopeProc)
    var accepting = job && !logoutPending && job.slot === activeSlot && !job.cancelled
      && (!job.unlock || job.epoch === vaultEpoch)
    if (job && job.onDone && (accepting || job.alwaysDone)) job.onDone(exitCode, out)
    else {
      if (job && job.holdOutput) forgetHeldPassword(out)
      // An answer nobody takes up must not leave its submit marked busy.
      if (job && job.unlock && job.onDropped) job.onDropped(job.cancelled === true)
    }
    if (job && job.unlock) recheckStatusAfterUnlock()
    out = ""
    if (logoutPending && allCredentialsClearPending) Qt.callLater(requestAllCredentialClear)
    Qt.callLater(pumpEnvelopeJobs)
  }

  // Cancels only authentication opens; setup, re-seal and purge writes keep
  // their place in the single-writer queue. With `withVerify`, which only
  // the vault being dropped asks for (dropVaultState()), master password
  // checks too (`verify`: the typed password is in their environment, and
  // what they would allow is in the vault being closed). An unlock given up
  // while the vault is open (an SSH popup answered, the panel closed)
  // leaves them to finish.
  function cancelEnvelopeUnlockJobs(withVerify) {
    envelopeJobs = envelopeJobs.filter(function(job) {
      if (!job.unlock && !(withVerify && job.verify)) return true
      for (var key in job.env) root.forgetHeldPassword(job.env[key])
      job.env = null
      if (job.verify) root.refuseVerifyJob(job)
      return false
    })
    if (envelopeJob && (envelopeJob.unlock || (withVerify && envelopeJob.verify))) {
      envelopeJob.cancelled = true
      if (envelopeJob.verify) refuseVerifyJob(envelopeJob)
      envelopeProc.running = false
      envelopeProc.environment = {}
      // A run waiting for a helper has no id and will never send an exit.
      if (envelopeProc.runId === 0) {
        vaultKill(envelopeProc)
        envelopeJob = null
        envelopeProc.environment = {}
        Qt.callLater(pumpEnvelopeJobs)
      }
    }
    // A queued or exiting legacy PIN run still owns its capture.
    if (!pinUnlockProc.running && pinUnlockProc.runId === 0) pinBusy = false
    // A status held back for a queued job, or one that never started, has no
    // exit to trigger the recheck. A running job's exit still does it.
    if (!(envelopeJob && envelopeJob.unlock)) recheckStatusAfterUnlock()
  }

  // A cancelled password check answers its caller "no", once: after the lock
  // that cancelled it has gone through, so the caller finds the vault closed
  // and does not take the answer for a wrong password. Its exit, if it was
  // running, is then nobody's (onEnvelopeJobExited()).
  function refuseVerifyJob(job) {
    var refused = job.onRefused
    job.onRefused = null
    // What would have taken the answer holds the typed password with it.
    job.onDone = null
    if (refused) Qt.callLater(refused)
  }

  // Leaving an account or logging out invalidates its cleanup callbacks.
  // Nothing queued may run after a logout's keyring clear.
  function dropEnvelopeState() {
    var discarded = envelopeJobs
    envelopeJobs = []
    for (var i = 0; i < discarded.length; i++) {
      var job = discarded[i]
      for (var key in job.env) forgetHeldPassword(job.env[key])
      job.env = null
      if (job.onCancelled) job.onCancelled()
    }
    // An in-flight writer still finishes before another write can start;
    // its old completion must not reconcile or retry in the new account.
    if (envelopeJob && envelopeJob.onCancelled) envelopeJob.onCancelled()
    quickUnlockAccountGeneration = Object.assign({}, quickUnlockAccountGeneration)
    quickUnlockAccountGeneration[activeSlot] = Number(quickUnlockAccountGeneration[activeSlot] || 0) + 1
    // The next login may be another account.
    accountId = ""
    accountServer = ""
    envelopeSummary = null
    envelopeChecked = false
    rotationOldPassword = ""
    legacyFingerprintStored = false
    legacyMigrationAttempted = false
    fingerprintFromEnvelope = false
    legacyPinStored = false
    pinFromEnvelope = false
    pendingPinForMigration = ""
    fidoFromEnvelope = false
  }

  // First in the envelope queue at every start, so the first start after an
  // update repairs what an earlier build stored across several lines, before
  // anything reads or writes an envelope. The command is keyringRepairCommand().
  function repairKeyring() {
    if (keyringRepairQueued) return
    keyringRepairQueued = true
    var slots = (accountRegistry.accounts || []).map(function(a) { return a.slot })
    queueEnvelopeJob({
      command: Model.keyringRepairCommand(sshAgentPluginDir, slots),
      onDone: function(exitCode, out) { root.onKeyringRepaired(exitCode, out) }
    })
  }

  function onKeyringRepaired(exitCode, out) {
    var r = Model.parseKeyringRepair(out)
    if (r.rejoined > 0) {
      console.log("qs-bitwarden keyring: stored " + r.rejoined + " quick-unlock envelope(s) again on one line")
    }
    for (var i = 0; i < r.rejoinFailed.length; i++) {
      console.warn("qs-bitwarden keyring: " + r.rejoinFailed[i] + " is stored across several lines and did not"
        + " decrypt joined; turn quick unlock off and on again for that account")
    }
    if (r.file === "repaired") {
      console.log("qs-bitwarden keyring: repaired the default keyring file; the original is kept beside it")
      Quickshell.execDetached(Model.repairedKeyringNoticeCommand())
    } else if (r.file === "failed") {
      console.warn("qs-bitwarden keyring: the default keyring file needs repair and it failed (exit " + exitCode
        + "); run scripts/repair-keyring.sh in the plugin's directory")
    }
  }

  function refreshEnvelope() {
    if (!quickUnlockAvailable) return
    queueEnvelopeJob({
      command: Model.unlockEnvelopeInspectCommand(envelopeTool(), activeSlot),
      onDone: function(code, out) {
        if (code === 0) {
          try { root.envelopeSummary = JSON.parse(out) } catch (e) { root.envelopeSummary = null }
        } else if (code === Model.envelopeExitCodes().absent) {
          root.envelopeSummary = null
        }
        root.envelopeChecked = true
        // No envelope yet is read too: a legacy entry may be all there is.
        if ((code === 0 && root.envelopeSummary) || code === Model.envelopeExitCodes().absent) {
          root.reconcileDisabledMethods()
        }
        root.recomputeFingerprintStored()
        root.recomputePinConfigured()
        // A switched-to account's methods are known only now.
        if (root.armAfterEnvelope) {
          root.armAfterEnvelope = false
          if (root.sshAuthSurfaceActive && root.status === "locked" && !root.isUnlocking
              && !root.fingerprintScanning && !root.fidoScanning) root.armPresenceUnlock()
        }
      }
    })
  }

  function recomputePinConfigured() {
    pinConfigured = Boolean(envelopeSummary && envelopeSummary.pin) || legacyPinStored
  }

  function recomputeFingerprintStored() {
    fingerprintStored = Boolean(envelopeSummary && envelopeSummary.fingerprint) || legacyFingerprintStored
  }

  // Runs `then()` once the account is known (asking `bw status` if needed),
  // else `otherwise()`.
  function withEnvelopeAccount(then, otherwise) {
    if (accountId) { then(); return }
    queueEnvelopeJob({
      command: Model.statusCommand(),
      env: bwEnv(), session: true,
      onDone: function(code, out) {
        var st = code === 0 ? Model.parseStatus(out) : null
        if (st && st.userId) {
          root.accountId = st.userId
          root.accountServer = st.serverUrl
          root.noteActiveAccount(st)
          then()
        } else if (otherwise) {
          otherwise()
        }
      }
    })
  }

  // The only writer of the stored password: called when `bw` just accepted a
  // typed password (login, unlock, or an enable form's check), never with one
  // a quick-unlock method produced. `done(ok)` is optional.
  function storeAcceptedMasterPassword(password, done) {
    var pw = String(password || "")
    var oldPassword = ""
    // The old password of a refused quick unlock is held by reference; its
    // last use is the re-seal below, so it goes with the end of this call.
    var finish = function(ok) {
      root.forgetHeldPassword(oldPassword)
      if (done) done(ok)
    }
    if (!pw || !quickUnlockAvailable) { finish(false); return }
    oldPassword = rotationOldPassword
    rotationOldPassword = ""
    withEnvelopeAccount(function() {
      var E = Model.envelopeExitCodes()
      var tool = root.envelopeTool()
      var account = root.envelopeAccount()
      var env = {}
      env[Model.keyringSecretEnvVar()] = pw
      root.queueEnvelopeJob({
        command: Model.unlockEnvelopeOpenCommand(tool, account, { kind: "master" }),
        env: env, secretOutput: true, holdOutput: true,
        onDone: function(code, out) {
          // Only whether it opens matters; the copy it printed is not kept.
          if (Model.heldSecretName(out)) root.forgetVaultSecret(Model.heldSecretName(out))
          if (code === 0) { finish(true); return }
          if (code === E.absent || code === 6 || code === E.unseal) {
            root.writeEnvelope(Model.unlockEnvelopeCreateCommand(tool, account), env, finish)
            return
          }
          if (code === 3) {
            // `bw` accepts it but the envelope does not: changed elsewhere.
            // Re-seal through whatever still opens it, keeping every method.
            var rotate = {}
            rotate[Model.envelopeNewSecretEnvVar()] = pw
            if (oldPassword) {
              rotate[Model.keyringSecretEnvVar()] = oldPassword
              root.writeEnvelope(Model.unlockEnvelopeUpdateCommand(tool, account,
                { kind: "rotate", auth: { kind: "master" } }), rotate, finish)
            } else if (root.envelopeSummary && root.envelopeSummary.fingerprint) {
              root.writeEnvelope(Model.unlockEnvelopeUpdateCommand(tool, account,
                { kind: "rotate", auth: { kind: "fingerprint" } }), rotate, finish)
            } else if (!root.envelopeHasMethods()) {
              // No methods to keep: this password becomes the envelope.
              root.writeEnvelope(Model.unlockEnvelopeCreateCommand(tool, account), env, finish)
            } else {
              // Nothing reaches the data key yet; the next quick unlock will
              // produce the old password and come back here.
              root.writeEnvelope(Model.unlockEnvelopeUpdateCommand(tool, account, { kind: "mark-stale" }),
                {}, finish)
            }
            return
          }
          console.log("qs-bitwarden envelope: check failed with " + code)
          finish(false)
        }
      })
    }, function() { finish(false) })
  }

  // Whether any method has a way in. Unknown (no summary yet) counts as yes:
  // never drop methods on a guess.
  function envelopeHasMethods() {
    if (!envelopeSummary) return envelopeChecked ? false : true
    return Boolean(envelopeSummary.pin || envelopeSummary.fingerprint
      || (Array.isArray(envelopeSummary.fido) && envelopeSummary.fido.length > 0))
  }

  function writeEnvelope(command, env, done, quiet) {
    queueEnvelopeJob({
      command: command, env: env, writes: true,
      onDone: function(code) {
        if (code !== 0 && (!quiet || quiet.indexOf(code) === -1)) {
          console.log("qs-bitwarden envelope: write failed with " + code)
        }
        root.refreshEnvelope()
        if (done) done(code === 0, code)
      }
    })
  }

  // An enable form's password is checked against the stored one, never stored
  // anew; `op` (the add) is authorized by it opening the master wrap. With no
  // envelope, `bw` checks it, it is stored as an accepted password, then the
  // method is added.
  function addQuickUnlockMethod(password, op, extraEnv, done) {
    addQuickUnlockMethodWith(password, function(tool, account) {
      return Model.unlockEnvelopeUpdateCommand(tool, account, op)
    }, extraEnv, done)
  }

  // The same, for a method whose command is more than an update (FIDO2
  // touches the key first). `done(ok, why, exitCode)`.
  function addQuickUnlockMethodWith(password, makeCommand, extraEnv, done) {
    var pw = String(password || "")
    if (!quickUnlockAvailable) { done(false, "unavailable", 0); return }
    withEnvelopeAccount(function() {
      var env = {}
      env[Model.keyringSecretEnvVar()] = pw
      if (extraEnv) for (var k in extraEnv) env[k] = extraEnv[k]
      var command = makeCommand(root.envelopeTool(), root.envelopeAccount())
      root.queueEnvelopeJob({
        command: command, env: env, writes: true,
        onDone: function(code) {
          var E = Model.envelopeExitCodes()
          if (code === 0) { root.refreshEnvelope(); done(true, "", 0); return }
          if (code === 3) {
            // A stale envelope opens with nobody's current password.
            done(false, root.envelopeSummary && root.envelopeSummary.stale ? "stale" : "wrong-password", code)
            return
          }
          if (code !== E.absent && code !== 6 && code !== E.unseal) { done(false, "failed", code); return }
          root.verifyWithBw(pw, function(ok, refused) {
            if (!ok) { done(false, refused ? "failed" : "wrong-password", refused ? 0 : 3); return }
            root.storeAcceptedMasterPassword(pw, function(stored) {
              if (!stored) { done(false, "failed", 0); return }
              var again = {}
              again[Model.keyringSecretEnvVar()] = pw
              if (extraEnv) for (var k2 in extraEnv) again[k2] = extraEnv[k2]
              root.writeEnvelope(command, again, function(added, addCode) {
                done(added, added ? "" : "failed", added ? 0 : addCode)
              })
            })
          })
        }
      })
    }, function() { done(false, "failed", 0) })
  }

  // No envelope: `bw` checks the password. The session key it mints replaces
  // the current one and is adopted like an unlock's.
  function verifyWithBw(password, done) {
    // Closed already: `bw` is not given the password, and the answer would
    // be refused below anyway.
    if (status !== "unlocked" || logoutPending) { done(false); return }
    var env = {}
    env[Model.keyringSecretEnvVar()] = String(password || "")
    beginEpochOperation("bwVerify")
    queueEnvelopeJob({
      command: Model.bwVerifyPasswordCommand(),
      env: bwSecretEnv(env), secretOutput: true, capture: "session", verify: true,
      onRefused: function() { done(false) },
      onDone: function(code, out) {
        var s = code === 0 ? Model.extractSessionToken(out) : ""
        // Locked or logged out meanwhile: adopting the new session would
        // unlock behind the panel's back.
        if (root.epochOperationIsStale("bwVerify") || root.logoutPending || root.status !== "unlocked") {
          s = ""
          done(false)
          // The helper kept the key this run minted; nothing may hold it now.
          if (root.status !== "unlocked") root.forgetVault()
          return
        }
        if (!s) { done(false, envelopeProc.refused); return }
        root.session = s
        root.storeCurrentSession()
        done(true)
      }
    })
  }

  function quickUnlockErrorText(why, fallback) {
    if (why === "wrong-password") return "That is not your master password."
    if (why === "stale") {
      return "Your master password was changed and the stored copy has not caught up yet. "
        + "Unlock once with a PIN, fingerprint or key you already have set up, then with your new password."
    }
    return fallback
  }

  // Not gated on envelopeSummary: a wrap from this same flow may not be in it
  // yet.
  function removeQuickUnlockMethod(op) {
    if (!quickUnlockAvailable || !accountId) return
    // No envelope, or no such method in it, is the state removal wanted.
    writeEnvelope(Model.unlockEnvelopeUpdateCommand(envelopeTool(), envelopeAccount(), op), {}, null,
      [Model.envelopeExitCodes().absent, 7])
  }

  // Migrates the legacy PIN blob at the PIN unlock that decrypted it; the blob
  // is deleted only once the new PIN wrap yields the same password.
  // `password` may be held by reference, and `pin` may be a PIN typed into
  // pinentry, held too; their last use is this migration, so both are
  // forgotten when it ends, whichever way.
  function migrateLegacyPin(password, pin) {
    if (!quickUnlockAvailable) {
      forgetHeldPassword(password)
      forgetHeldPassword(pin)
      return
    }
    withEnvelopeAccount(function() {
      var env = {}
      env[Model.keyringSecretEnvVar()] = password
      env[Model.pinEnvVar()] = pin
      var codes = Model.legacyMigrationExitCodes()
      root.queueEnvelopeJob({
        command: Model.legacyPinMigrationCommand(root.envelopeTool(), root.envelopeAccount()),
        env: env, writes: true,
        onDone: function(code) {
          root.forgetHeldPassword(password)
          root.forgetHeldPassword(pin)
          if (code === 0 || code === codes.none) root.legacyPinStored = false
          else console.log("qs-bitwarden envelope: PIN migration left the legacy blob (" + code + ")")
          root.refreshEnvelope()
        }
      })
    }, function() {
      root.forgetHeldPassword(password)
      root.forgetHeldPassword(pin)
    })
  }

  // Migrates the legacy fingerprint entry, once per session.
  function maybeMigrateLegacyFingerprint() {
    if (legacyMigrationAttempted || !legacyFingerprintStored || !quickUnlockAvailable || !accountId) return
    legacyMigrationAttempted = true
    var codes = Model.legacyMigrationExitCodes()
    queueEnvelopeJob({
      command: Model.legacyFingerprintMigrationCommand(envelopeTool(), envelopeAccount()),
      writes: true,
      onDone: function(code) {
        if (code === 0 || code === codes.none) root.legacyFingerprintStored = false
        if (code !== 0 && code !== codes.none) {
          console.log("qs-bitwarden envelope: fingerprint migration left the legacy entry (" + code + ")")
        }
        root.refreshEnvelope()
      }
    })
  }

  // -------------------------------------------------------------------------
  // Accounts
  // -------------------------------------------------------------------------
  //
  // Each signed-in account keeps its own bw data directory and keyring
  // entries (see "Accounts" in BitwardenModel.js), so switching never signs
  // one out or drops its quick-unlock methods. One account is active, and
  // only it can be unlocked: switching locks the one being left.

  property var accountRegistry: Model.emptyAccountRegistry()
  property bool accountsLoaded: false
  property string activeSlot: Model.defaultAccountSlot()
  readonly property var accountRows: Model.accountRows(accountRegistry, activeSlot)
  readonly property int accountCount: accountRegistry.accounts.length
  readonly property bool accountsFull: accountCount >= Model.maxAccounts()
  // The active slot's bw data directory; "" for bw's own.
  readonly property string accountAppDataDir: Model.accountAppDataDir(activeSlot,
    Quickshell.env("XDG_DATA_HOME") || "", Quickshell.env("HOME") || "")
  // An "Add account" sign-in not finished yet, and the account Cancel returns to.
  property bool addingAccount: false
  property string slotBeforeAdd: ""
  property string screenBeforeAccounts: "main"
  // Arm the lock screen's presence method once the new account's envelope
  // has been read (refreshEnvelope()).
  property bool armAfterEnvelope: false
  // A status probe stopped by a switch; its stale answer restarts the probe.
  property bool statusRefreshPending: false
  property bool statusCheckQueued: false
  // A `bw status` result was set aside because a quick unlock was running.
  property bool statusRecheckAfterUnlock: false
  property string pendingAccountsJson: ""
  property bool accountsWritePending: false
  // Slots to sign out of and delete, one process at a time.
  property var slotRemovalQueue: []

  // Never leave a non-default slot's `bw` in bw's own directory: without a
  // home to put it in, point it where nothing can be created.
  function accountAppDataEnv() {
    var env = {}
    if (activeSlot === Model.defaultAccountSlot()) return env
    env[Model.appDataEnvVar()] = accountAppDataDir || "/dev/null/qs-bitwarden-cli-no-home"
    return env
  }

  function accountsEnv() {
    var env = {}
    env[Model.accountsEnvVar()] = String(pendingAccountsJson || "")
    return env
  }

  function loadAccountRegistry() {
    if (!accountsReadProc.running) accountsReadProc.running = true
  }

  function onAccountRegistryLoaded(raw) {
    var registry = Model.parseAccountRegistry(raw)
    var slot = registry.active
    // A registry naming a slot it no longer lists: its most recent account.
    if (slot !== Model.defaultAccountSlot() && !Model.registryHasAccount(registry, slot)) {
      slot = Model.registryNextAccount(registry, "") || Model.defaultAccountSlot()
    }
    registry.active = slot
    accountRegistry = registry
    activeSlot = slot
    accountsLoaded = true
    repairKeyring()
    loadAssociations()
    refreshAccountCredentials()
    // The status probe waited for this (refreshStatus()).
    if (depsChecked && !setupGated && !statusProbeStarted) refreshStatus()
  }

  function saveAccountRegistry() {
    pendingAccountsJson = Model.serializeAccountRegistry(accountRegistry)
    if (accountsWriteProc.running) {
      accountsWritePending = true
      return
    }
    accountsWritePending = false
    accountsWriteProc.running = true
  }

  function onAccountRegistryWritten(exitCode) {
    if (exitCode !== 0) console.warn("qs-bitwarden-cli: could not save the account list (exit " + exitCode + ")")
    if (accountsWritePending) {
      accountsWritePending = false
      accountsWriteProc.running = true
      return
    }
    pendingAccountsJson = ""
  }

  // What `bw status` says the active slot holds.
  function noteActiveAccount(st) {
    if (!accountsLoaded || logoutPending || !st || !st.userId) return
    var known = Model.registryAccount(accountRegistry, activeSlot)
    if (known && known.userId === st.userId && known.server === st.serverUrl
        && (known.email === st.userEmail || !st.userEmail) && accountRegistry.active === activeSlot) {
      addingAccount = false
      return
    }
    var noted = Model.registryNoteAccount(accountRegistry, activeSlot,
      { userId: st.userId, email: st.userEmail, server: st.serverUrl }, Date.now())
    if (noted.full) {
      console.warn("qs-bitwarden-cli: account list full; this sign-in is not remembered")
      return
    }
    accountRegistry = noted.registry
    addingAccount = false
    slotBeforeAdd = ""
    saveAccountRegistry()
    for (var i = 0; i < noted.retired.length; i++) retireAccountSlot(noted.retired[i], true)
    if (noted.retired.length > 0) {
      flashNotification("This account was already added; its older sign-in was replaced")
    }
  }

  // Signs a slot out and deletes it. `clearKeyring` also removes its keyring
  // entries and learned suggestions (a logout has already cleared them).
  function retireAccountSlot(slot, clearKeyring) {
    if (!Model.isAccountSlot(slot) || slot === activeSlot) return
    slotRemovalQueue = slotRemovalQueue.concat([{ slot: slot, clearKeyring: clearKeyring === true }])
    pumpSlotRemovals()
  }

  function pumpSlotRemovals() {
    if (slotRemovalProc.running || slotRemovalQueue.length === 0) return
    var queue = slotRemovalQueue.slice()
    var next = queue.shift()
    slotRemovalQueue = queue
    slotRemovalProc.command = next.clearKeyring
      ? Model.accountSlotRetireCommand(next.slot)
      : Model.accountSlotRemoveCommand(next.slot)
    slotRemovalProc.running = true
  }

  // Everything held for the account being left, as a lock drops the vault
  // plus what a lock keeps: its email, envelope summary and method flags.
  // Nothing in the keyring or on disk is touched.
  function leaveActiveAccount() {
    closeFilterGroup()
    cancelAuthPrewarm()
    abandonAuthSecrets()
    abandonPinSetup()
    abandonFingerprintSetup()
    fidoUnlocker.abandonSetup()
    stopGeneratorServe()
    // The companion drops this account's keys and public projection.
    applySshAgentLifecycle("account-change")
    clearClipboard()
    requestBwLock()
    requestSessionCredentialClear()
    // The status chain may still be answering for the account being left.
    // Checked before the lock's scrub borrows the same processes.
    if (sessionHandoffProc.running || keyringLookupProc.running || statusProc.running) {
      statusRefreshPending = true
      if (keyringLookupProc.running) keyringLookupProc.running = false
      if (statusProc.running) statusProc.running = false
    }
    dropVaultState()
    dropEnvelopeState()
    terminalLoginStartedAt = 0
    cancelFingerprintUnlock()
    fidoUnlocker.reset()
    legacyPinStored = false
    pinConfigured = false
    fingerprintStored = false
    pinEntry = ""
    pinAttempts = 0
    pinError = ""
    pinUnlockError = ""
    fingerprintMessage = ""
    fingerprintError = ""
    errorMessage = ""
    userEmail = ""
    loginEmail = ""
    associationsEpoch += 1
    // A write still owed is the old account's; the running one finishes into
    // its own file.
    associationsWritePending = false
    associations = Model.emptyAssociations()
    clearContextMatch()
    syncLoginFieldsToState()
  }

  // The per-account checks a start runs, for the account now active.
  function refreshAccountCredentials() {
    if (!accountsLoaded) return
    // Turned off while the shell was not running: a stored session would
    // otherwise sit in the keyring unread and uncleared.
    if (!rememberSession) requestSessionCredentialClear()
    if (pinUnlock) refreshPinConfigured()
    if (fingerprintAvailable && fingerprintUnlock) refreshLegacyFingerprint()
    envelopeReadinessChanged()
    if (fidoUnlock) fidoUnlocker.refresh()
  }

  function enterAccount(slot) {
    activeSlot = slot
    if (Model.registryHasAccount(accountRegistry, slot)) {
      accountRegistry = Model.registrySetActive(accountRegistry, slot, Date.now())
      saveAccountRegistry()
    }
    armAfterEnvelope = true
    loadAssociations()
    refreshAccountCredentials()
  }

  function canChangeAccount() {
    return accountsLoaded && !logoutPending && !isUnlocking && !loginSubmitted
  }

  function switchAccount(slot) {
    if (!canChangeAccount() || !Model.registryHasAccount(accountRegistry, slot)) return
    if (slot === activeSlot && !addingAccount) {
      closeAccounts()
      return
    }
    var abandoned = abandonedAddSlot()
    leaveActiveAccount()
    addingAccount = false
    slotBeforeAdd = ""
    enterAccount(slot)
    if (abandoned) retireAccountSlot(abandoned, true)
    status = "checking"
    currentScreen = "locked"
    refreshStatus()
    focusAppropriateField()
  }

  // An add given up before its sign-in finished leaves nothing behind. bw's
  // own directory is never cleaned up this way: nothing of ours is in it.
  function abandonedAddSlot() {
    if (!addingAccount || activeSlot === Model.defaultAccountSlot()) return ""
    return Model.registryHasAccount(accountRegistry, activeSlot) ? "" : activeSlot
  }

  // Signs another account in beside the ones already here.
  function beginAddAccount() {
    if (!canChangeAccount()) return
    if (accountsFull) {
      errorMessage = "The panel keeps up to " + Model.maxAccounts() + " accounts. Log out of one to add another."
      return
    }
    var slot = Model.slotForNewAccount(accountRegistry)
    if (!slot) return
    var before = addingAccount ? slotBeforeAdd : activeSlot
    var abandoned = abandonedAddSlot()
    if (abandoned === slot) abandoned = ""
    leaveActiveAccount()
    addingAccount = true
    slotBeforeAdd = Model.registryHasAccount(accountRegistry, before) ? before : ""
    enterAccount(slot)
    if (abandoned) retireAccountSlot(abandoned, true)
    if (slot === Model.defaultAccountSlot()) {
      // bw's own directory may already hold a sign-in the list lost.
      status = "checking"
      currentScreen = "locked"
      refreshStatus()
    } else {
      status = "unauthenticated"
      currentScreen = "login"
    }
    focusAppropriateField()
  }

  function cancelAddAccount() {
    if (!addingAccount || !slotBeforeAdd) return
    switchAccount(slotBeforeAdd)
  }

  // The account list, from any screen. Its rows are the accounts, then "Add
  // account"; the cursor starts on the active one.
  property int accountIndex: 0

  function openAccounts() {
    closeFilterGroup()
    if (currentScreen !== "accounts") screenBeforeAccounts = currentScreen
    accountIndex = 0
    for (var i = 0; i < accountRows.length; i++) if (accountRows[i].active) accountIndex = i
    currentScreen = "accounts"
    Qt.callLater(function() { presenter.focusField("keyCatcher") })
  }

  function moveAccountCursor(delta) {
    var n = accountRows.length + 1
    accountIndex = Math.max(0, Math.min(n - 1, accountIndex + delta))
  }

  function activateAccountRow() {
    if (accountIndex < accountRows.length) switchAccount(accountRows[accountIndex].slot)
    else beginAddAccount()
  }

  function closeAccounts() {
    if (currentScreen !== "accounts") return
    var back = screenBeforeAccounts
    if (back === "accounts" || back === "") back = "main"
    if (status !== "unlocked") back = status === "unauthenticated" ? "login" : "locked"
    currentScreen = back
    // A list accepted meanwhile did not see the detail this returns to.
    reconcileOpenDetail()
  }

  // After a logout: the next most recent account, or a clean sign-in. The
  // logged-out slot's directory is deleted once it is no longer active.
  function moveOffRemovedAccount(removed) {
    accountRegistry = Model.registryRemoveAccount(accountRegistry, removed)
    var next = Model.registryNextAccount(accountRegistry, removed)
    loginEmail = ""
    syncLoginFieldsToState()
    if (next) {
      enterAccount(next)
    } else {
      var fresh = Model.slotForNewAccount(accountRegistry)
      accountRegistry = Model.registrySetActive(accountRegistry, fresh)
      saveAccountRegistry()
      activeSlot = fresh
      loadAssociations()
    }
    if (removed !== Model.defaultAccountSlot()) retireAccountSlot(removed, false)
    if (!next) return false
    status = "checking"
    currentScreen = "locked"
    refreshStatus()
    return true
  }

  property var sshAgentState: Model.sshAgentInitialState()
  // Mirrors of sshAgentState, since bindings (the timers) cannot follow a
  // plain JS object.
  property string sshAgentPhase: "disabled"
  property bool sshAgentGateOpen: false
  property string sshAgentVersion: ""
  property string sshAgentErrorCode: ""

  function applySshAgentEvent(event) {
    var step = Model.sshAgentReduce(root.sshAgentState, event)
    root.sshAgentState = step.state
    root.sshAgentPhase = step.state.phase
    root.sshAgentGateOpen = step.state.gateOpen
    root.sshAgentVersion = step.state.agentVersion
    root.sshAgentErrorCode = step.state.errorCode

    // State is committed first: stopping the Process can re-enter with the
    // exit before this returns, and must see the new phase.
    var action = step.action
    // Cancel before scheduling, so a stop never leaves a restart armed.
    if (action.cancelRestart) sshAgentRestartTimer.stop()
    if (action.stop) stopSshAgentHelper()
    if (action.writeHello && sshAgentProc.running) sshAgentProc.write(Model.sshAgentHelloLine())
    if (action.restartInMs >= 0) {
      sshAgentRestartTimer.interval = action.restartInMs
      sshAgentRestartTimer.restart()
    }
    if (action.start) startSshAgentHelper()
    if (action.message) root.onSshAgentMessage(action.message)
  }

  // An exit before `ready` may be a lost runtime lock (another shell), not a
  // crash; the helper exits 1 either way. The lock is probed before
  // reporting, and a held lock parks the supervisor without counting toward
  // CRASH_LOOP.
  property int sshAgentPendingExitCode: 0

  function onSshAgentHelperExited(exitCode) {
    var command = Model.sshAgentLockProbeCommand(root.sshAgentRuntimeDir)
    if ((root.sshAgentPhase !== "starting" && root.sshAgentPhase !== "handshaking")
        || !command || sshAgentLockProbeProc.running) {
      root.applySshAgentEvent({ kind: "exited", exitCode: exitCode, nowMs: Date.now() })
      return
    }
    root.sshAgentPendingExitCode = exitCode
    sshAgentLockProbeProc.command = command
    sshAgentLockProbeProc.running = true
  }

  Process {
    id: sshAgentLockProbeProc
    onExited: function(exitCode) {
      root.applySshAgentEvent({ kind: "exited", exitCode: root.sshAgentPendingExitCode,
        lockHeld: Model.sshAgentLockHeld(exitCode), nowMs: Date.now() })
    }
  }

  function startSshAgentHelper() {
    sshAgentTerminateTimer.stop()
    // Reopen stdin (the control channel) closed by a previous stop.
    sshAgentProc.stdinEnabled = true
    sshAgentProc.running = true
  }

  // Ask the helper to stop by closing its control channel, so it drops keys
  // and removes its socket and FIFO; SIGTERM only if it does not exit.
  // A helper killed with the shell objects (plugin disabled or removed)
  // leaves its socket, FIFO and lock behind; remove them once it is gone.
  Component.onDestruction: {
    root.lockSessionOnUnload()
    root.releaseVaultHelper()
    if (root.sshAgentPhase === "disabled" && !sshAgentProc.running) return
    var cleanup = Model.sshAgentRuntimeCleanupCommand(root.sshAgentRuntimeDir)
    if (cleanup) Quickshell.execDetached(cleanup)
  }

  // With the session not remembered, nothing will reopen it, so an unload
  // while unlocked (a shell restart, the plugin removed) must not leave it
  // valid in bw's data: lock it. Detached, since this shell is going away.
  // With it remembered, keeping it is the point of the setting.
  // The shell is unloading: the helper's exit is expected, and it stops (its
  // runs killed, its memory wiped) rather than waiting for its stdin to close.
  function releaseVaultHelper() {
    shuttingDown = true
    if (vaultHelperProc.running) vaultHelperProc.write(Model.vaultHelperLine("shutdown", {}))
  }

  function lockSessionOnUnload() {
    if (!session || rememberSession) return
    if (vaultHelperActive) {
      // The helper holds the key: it starts the lock, detached, before it goes.
      var inject = {}
      inject[Model.sessionEnvVar()] = "session"
      vaultHelperProc.write(Model.vaultHelperLine("exec", { id: 0, argv: Model.lockCommand(),
        env: Model.vaultEnv(bwEnv()), inject: inject, detach: true }))
      return
    }
    var env = bwEnv()
    env[Model.sessionEnvVar()] = String(session)
    Quickshell.execDetached({ command: Model.lockCommand(), environment: env })
  }

  function stopSshAgentHelper() {
    if (!sshAgentProc.running) {
      sshAgentTerminateTimer.stop()
      return
    }
    if (sshAgentProc.stdinEnabled) {
      sshAgentProc.write(Model.sshAgentShutdownLine())
      sshAgentProc.stdinEnabled = false
    }
    sshAgentTerminateTimer.restart()
  }

  // -------------------------------------------------------------------------
  // Signing authorization
  // -------------------------------------------------------------------------
  //
  // One prompt at a time, never over a locked screen, claiming nothing the
  // companion did not check.

  // What is on screen. A live signing request outranks navigation, so flows
  // that reset currentScreen cannot hide a prompt a client is waiting on.
  readonly property string activeScreen: sshPrompt !== null && !sshAgentApprovalPopup ? "sshApproval" : currentScreen

  property var sshPrompt: null            // the approval_required being shown
  property var sshPromptQueue: []         // FIFO queue of approval_required messages waiting to be shown
  property var sshUnlockRequest: null     // the unlock_required being shown
  property var sshUnlockRaw: null         // its original message, to promote from
  property var sshUnlockQueue: []         // FIFO queue of unlock_required messages waiting
  readonly property int sshPendingCount: Model.sshAgentPendingCount(sshPrompt, sshPromptQueue)
  readonly property int sshUnlockPendingCount: Model.sshAgentPendingCount(sshUnlockRequest, sshUnlockQueue)
  readonly property int sshTotalPendingCount: sshPendingCount + sshUnlockPendingCount
  readonly property bool sshApprovalPopupOpen: sshAgentApprovalPopup
    && (sshPrompt !== null || sshUnlockRequest !== null)
  // Completion handlers treat the SSH popup as an auth surface even with the
  // panel closed.
  readonly property bool sshAuthSurfaceActive: opened || sshApprovalPopupOpen || pinentryActive || secretUnlockPopupOpen
    || secretTerminalRun !== null
  // The last announced grants, and a view re-derived each tick so countdowns
  // move and lapsed grants disappear.
  property var sshGrantsAnnounced: []
  property double sshGrantTick: 0
  readonly property var sshGrants: Model.sshAgentGrantsAt(sshGrantsAnnounced, sshGrantTick)
  property var sshCooldown: Model.sshAgentCooldownInitial()
  // The current cooldown was announced; reset when it lapses.
  property bool sshCooldownAnnounced: false
  readonly property var sshCooldownStatus: Model.sshAgentCooldownStatus(sshCooldown, sshCooldownTick)
  // One-second tick for the countdown (Date.now() does not re-evaluate).
  property double sshCooldownTick: 0
  property double sshPromptStartedMs: 0
  property int sshPromptRemainingSec: 0
  property string screenBeforeSshApproval: "main"
  // The request opened the panel, so answering closes it again.
  property bool sshPromptOpenedPanel: false

  function sshAgentWrite(line) {
    if (line === "") return
    if (sshAgentProc.running && sshAgentProc.stdinEnabled) sshAgentProc.write(line)
  }

  // Which run of the helper this is, and which one raised the cards and
  // queued prompts now held. A helper numbers its requests itself, so a
  // number means something only to the run that gave it: an answer goes to
  // the helper only for a card that run raised (sshAgentDecide()), and when
  // a helper stops or another is ready, every card is taken down before
  // anything else is done with it (withdrawSshCards()).
  property int sshAgentInstance: 0
  property int sshCardsInstance: -1

  // An Approve, Deny or unlock_cancelled, for a card of the running helper.
  function sshAgentDecide(line) {
    if (root.sshCardsInstance !== root.sshAgentInstance) return
    sshAgentWrite(line)
  }

  function withdrawSshCards() {
    root.sshAgentInstance += 1
    if (root.sshPrompt !== null || root.sshUnlockRequest !== null
        || root.sshPromptQueue.length > 0 || root.sshUnlockQueue.length > 0) dismissSshApproval()
  }

  // The agent's lock ack (`locked`): every request raised before it was
  // refused (approvals with no word of their own, ones held for an unlock
  // each with a request_cancelled, which a card shown over it can hide, or
  // after an unlock card was promoted), so every card comes down. Only that:
  // nothing here ends an unlock under way, clears a message or closes the
  // panel, as answering or dismissing a card does (dismissSshApproval()).
  // One raised after the lock is announced after the ack.
  function dropRefusedSshApprovals() {
    if (root.sshPrompt === null && root.sshPromptQueue.length === 0
        && root.sshUnlockRequest === null && root.sshUnlockQueue.length === 0) return
    stopSshNotifyFallback()
    root.sshPromptRaw = null
    root.sshPrompt = null
    root.sshPromptQueue = []
    root.sshPromotedOldId = null
    root.sshPromotedRaw = null
    root.sshPromotedAmbiguous = false
    root.sshUnlockRequest = null
    root.sshUnlockRaw = null
    root.sshUnlockQueue = []
    // The panel a card opened stays open, as nobody's.
    root.sshPromptOpenedPanel = false
    if (root.currentScreen === "sshApproval") {
      root.currentScreen = root.screenBeforeSshApproval === "sshApproval"
        ? "main" : root.screenBeforeSshApproval
    }
  }

  // Announce a cooldown that may have just started: it is the only
  // explanation for suddenly failing SSH commands.
  function noteSshCooldown() {
    root.sshCooldownTick = Date.now()
    var status = Model.sshAgentCooldownStatus(root.sshCooldown, Date.now())
    if (status.active && !root.sshCooldownAnnounced) {
      root.sshCooldownAnnounced = true
      flashNotification("SSH signing paused: too many unanswered prompts")
    } else if (!status.active) {
      root.sshCooldownAnnounced = false
    }
  }

  // The only way to end a cooldown early; the requester cannot, since no
  // prompts are shown during it.
  function resumeSshSigning() {
    root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "resumed", Date.now())
    noteSshCooldown()
  }

  // Whether screenIsLocked can be trusted: a reading from the last few polls.
  // Without one (the poll is not running) the screen counts as locked, for
  // SSH prompts and auto-type alike.
  function screenLockReadingFresh() {
    return root.screenLockCheckedAt > 0
      && (Date.now() - root.screenLockCheckedAt) < (Model.screenLockPollMs() * 4)
  }

  function sshAgentMayPrompt() {
    var fresh = screenLockReadingFresh()
    if (!Model.sshAgentShouldPrompt(fresh ? { screenLocked: root.screenIsLocked } : null)) return false
    return !Model.sshAgentCooldownActive(root.sshCooldown, Date.now())
  }

  // Starts a request's countdown; true when the popup (not the panel) shows it.
  function startSshPromptClock() {
    root.sshPromptStartedMs = Date.now()
    root.sshPromptRemainingSec = Math.ceil(Model.sshAgentRequestDeadlineMs() / 1000)
    if (!root.sshAgentApprovalPopup) return false
    root.sshPromptOpenedPanel = false
    return true
  }

  function showSshApproval(message) {
    root.sshPrompt = Model.sshAgentPromptView(message, root.sshAgentApprovalWindowSec)
    root.sshPromptRaw = message
    armSshNotifyFallback()
    if (startSshPromptClock()) return
    if (root.currentScreen !== "sshApproval") root.screenBeforeSshApproval = root.currentScreen
    // Recorded before opening, because open() is what makes it true.
    if (!root.sshUnlockRaw) root.sshPromptOpenedPanel = !root.opened
    // Open first: opening sends an unlocked panel to the list, which would
    // undo claiming the screen.
    if (!root.opened) root.open()
    root.currentScreen = "sshApproval"
  }

  // The preference hot-reloads; move a pending request to the new surface.
  onSshAgentApprovalPopupChanged: {
    if (!(root.sshPrompt || root.sshUnlockRequest)) return
    if (root.sshAgentApprovalPopup) {
      var requestOpenedPanel = root.sshPromptOpenedPanel
      root.sshPromptOpenedPanel = false
      if (requestOpenedPanel && root.opened) root.close()
      return
    }

    root.sshPromptOpenedPanel = !root.opened
    if (!root.opened) root.open()
    if (root.sshPrompt) root.currentScreen = "sshApproval"
  }

  function dismissSshApproval() {
    stopSshNotifyFallback()
    root.sshPromptRaw = null
    var openedForThis = root.sshPromptOpenedPanel
    var popupWasUsed = root.sshApprovalPopupOpen
    root.sshPrompt = null
    root.sshPromptQueue = []
    root.sshPromotedOldId = null
    root.sshPromotedRaw = null
    root.sshPromotedAmbiguous = false
    root.sshUnlockRequest = null
    root.sshUnlockRaw = null
    root.sshUnlockQueue = []
    root.sshPromptOpenedPanel = false
    if (root.currentScreen === "sshApproval") {
      root.currentScreen = root.screenBeforeSshApproval === "sshApproval"
        ? "main" : root.screenBeforeSshApproval
    }
    if (popupWasUsed && root.secretTerminalRun === null) clearSshPopupUnlockState()
    // Close the panel if the request opened it; otherwise leave it as it was.
    if (openedForThis && root.opened) root.close()
  }

  function advanceSshPrompt() {
    var res = Model.sshAgentDequeuePrompt(root.sshPromptQueue)
    root.sshPromptQueue = res.remaining
    if (res.next) {
      showSshApproval(res.next)
      return
    }
    dismissSshApproval()
  }

  function advanceSshUnlock() {
    var res = Model.sshAgentDequeuePrompt(root.sshUnlockQueue)
    root.sshUnlockQueue = res.remaining
    if (res.next) {
      root.sshUnlockRaw = res.next
      root.sshUnlockRequest = Model.sshAgentPromptView(res.next, 0)
      root.sshPromptStartedMs = Date.now()
      root.sshPromptRemainingSec = Math.ceil(Model.sshAgentRequestDeadlineMs() / 1000)
      return
    }
    dismissSshApproval()
  }

  // Leave no password, PIN, PAM conversation or prewarmed CLI behind a
  // dismissed or expired popup.
  function clearSshPopupUnlockState() {
    root.pinUnlockSubmitted = false
    cancelEnvelopeUnlockJobs()
    cancelFingerprintUnlock()
    cancelFidoUnlock()
    cancelAuthPrewarm()
    cancelPinentry()
    if (pinUnlockProc.running) pinUnlockProc.running = false
    // running goes false at cancellation; finish releases runId at the exit.
    if (pinUnlockProc.runId === 0) root.pinBusy = false
    root.releaseHeldPin()
    root.masterPassword = ""
    root.pinentryMasterName = ""
    root.forgetHeldPassword(root.pendingUnlockPassword)
    root.pendingUnlockPassword = ""
    root.pendingUnlockFrom = ""
    root.pinEntry = ""
    root.pinError = ""
    root.pinUnlockError = ""
    root.fingerprintMessage = ""
    root.fingerprintError = ""
    // Not the reason the vault was locked under the popup.
    if (root.errorMessage !== root.vaultHelperLostMessage) root.errorMessage = ""
    syncLoginFieldsToState()
  }

  function approveSshRequest(grantSeconds) {
    if (!sshPrompt) return
    // Approving is a person acting, and the signature it allows is the use the
    // vault is kept open for. An identity listing (`ssh-add -l`) is neither,
    // and is not counted anywhere: see onSshAgentMessage().
    resetAutoLockTimer()
    sshAgentDecide(Model.sshAgentApproveLine(sshPrompt.requestId, grantSeconds))
    root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "approved", Date.now())
    noteSshCooldown()
    advanceSshPrompt()
  }

  function denySshRequest() {
    // The approval first: with one up it is the card on screen (the panel's
    // and the popup's alike), and a request waiting for an unlock behind it
    // is not what was refused.
    if (sshPrompt) {
      sshAgentDecide(Model.sshAgentDenyLine(sshPrompt.requestId))
      root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
      noteSshCooldown()
      advanceSshPrompt()
      return
    }
    if (sshUnlockRequest) {
      sshAgentDecide(Model.sshAgentUnlockCancelledLine(sshUnlockRequest.requestId))
      root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
      noteSshCooldown()
      advanceSshUnlock()
      return
    }
    dismissSshApproval()
  }

  function denyAllSshRequests() {
    if (sshPrompt) {
      sshAgentDecide(Model.sshAgentDenyLine(sshPrompt.requestId))
    }
    for (var i = 0; i < root.sshPromptQueue.length; i++) {
      if (root.sshPromptQueue[i] && root.sshPromptQueue[i].requestId) {
        sshAgentDecide(Model.sshAgentDenyLine(root.sshPromptQueue[i].requestId))
      }
    }
    if (sshUnlockRequest) {
      sshAgentDecide(Model.sshAgentUnlockCancelledLine(sshUnlockRequest.requestId))
    }
    for (var j = 0; j < root.sshUnlockQueue.length; j++) {
      if (root.sshUnlockQueue[j] && root.sshUnlockQueue[j].requestId) {
        sshAgentDecide(Model.sshAgentUnlockCancelledLine(root.sshUnlockQueue[j].requestId))
      }
    }
    root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
    noteSshCooldown()
    dismissSshApproval()
  }

  // The companion expires the request; this just stops showing it.
  function expireSshRequest() {
    if (!sshPrompt && !sshUnlockRequest) return
    root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "timeout", Date.now())
    noteSshCooldown()
    dismissSshApproval()
  }

  // Git SSH signing needs key files: write the companion's validated public
  // keys (sshExportIdentities() refuses anything else).
  function exportSshPublicKeys() {
    var payload = Model.sshExportPayload(root.sshPendingPublicKeys)
    root.sshProjectedKeys = Model.sshProjectedKeys(root.sshPendingPublicKeys)
    root.sshPendingPublicKeys = []
    if (sshExportProc.running) return
    sshExportProc.running = true
    sshExportProc.write(payload)
    sshExportProc.stdinEnabled = false
  }

  // Removed on logout, account change and disable; kept on lock, like the
  // public identities themselves.
  function clearSshPublicKeys() {
    root.sshProjectedKeys = ({})
    root.sshPendingPublicKeys = []
    root.sshPendingPublicEpoch = -1
    if (sshExportClearProc.running) return
    sshExportClearProc.running = true
  }

  function onSshExportFinished(exitCode, stdout) {
    var result = Model.parseSshExportResult(exitCode, stdout)
    root.sshExportError = result.ok ? "" : result.message
  }

  property string sshExportError: ""

  // Item id -> the projected public key file the last export named for it.
  property var sshProjectedKeys: ({})

  function sshProjectedKeyPath(itemId) {
    var entry = sshProjectedKeys[String(itemId || "")]
    if (!entry || sshExportError !== "") return ""
    return Model.sshProjectedKeyPath(Quickshell.env("XDG_DATA_HOME") || "",
      Quickshell.env("HOME") || "", entry.fileName)
  }

  function sshGrantsForItem(item) {
    if (!sshAgentEnabled || !item) return []
    var entry = sshProjectedKeys[String(item.id || "")]
    return Model.sshGrantsForKey(sshGrants, [item.fingerprint, entry ? entry.fingerprint : ""])
  }

  // Setup text, not a secret: copied as the keybinding line is.
  function copySetupSnippet(text, label) {
    if (!text) return
    resetAutoLockTimer()
    var env = {}
    env[Model.clipboardEnvVar()] = String(text)
    Quickshell.execDetached({ command: Model.clipboardCopyPlainCommand(), environment: env })
    forgetSensitiveCopy()
    flashNotification(label + " copied!")
  }

  function revokeSshGrant(grantId) {
    sshAgentWrite(Model.sshAgentRevokeGrantLine(grantId))
  }

  function revokeAllSshGrants() {
    sshAgentWrite(Model.sshAgentRevokeGrantsLine())
  }

  // The approval_required message behind sshPrompt (the view drops fields
  // the terminal listing needs).
  property var sshPromptRaw: null

  // --- Desktop-notification fallback ---------------------------------------
  // "Unavailable" means the card was shown and nobody answered within a few
  // seconds: the panel may be on a screen nobody is looking at, covered, or
  // not drawn at all. (A shell that is not running has no agent either: the
  // helper is its child and exits with it, so there is nothing to ask.)
  // Only signing prompts get one; an unlock needs a secret typed, which a
  // notification must never collect. The notification can deny and nothing
  // else: its actions can be pressed by any program running as the user
  // (through the notification daemon), so approving stays on the card.
  // A double, as every request id here is a plain number: an `int` holds
  // nothing past 2^31, and an id it wrapped would match no card.
  property double sshNotifyRequestId: -1

  function armSshNotifyFallback() {
    stopSshNotifyFallback()
    if (!root.sshAgentNotifyFallback || !root.sshPrompt) return
    sshNotifyTimer.interval = Model.sshAgentNotifyDelayMs()
    sshNotifyTimer.restart()
  }

  function stopSshNotifyFallback() {
    sshNotifyTimer.stop()
    // Cleared first, so the kill's exit decides nothing.
    root.sshNotifyRequestId = -1
    if (sshNotifyProc.running) sshNotifyProc.running = false
  }

  function showSshNotification() {
    if (!root.sshAgentNotifyFallback || !root.sshPrompt || sshNotifyProc.running) return
    var elapsedSec = (Date.now() - root.sshPromptStartedMs) / 1000
    var remaining = Math.ceil(Model.sshAgentRequestDeadlineMs() / 1000 - elapsedSec)
    var command = Model.sshAgentNotifyCommand(root.sshPrompt, remaining)
    if (command.length === 0) return
    root.sshNotifyRequestId = root.sshPrompt.requestId
    sshNotifyProc.command = command
    sshNotifyProc.running = true
  }

  function onSshNotifyExited(exitCode, stdout) {
    var id = root.sshNotifyRequestId
    root.sshNotifyRequestId = -1
    // Answered elsewhere, or a different request is up now.
    if (id < 0 || !root.sshPrompt || root.sshPrompt.requestId !== id) return
    // Only the Deny action decides. Dismissed, expired or suppressed, the
    // request stays on the card and nothing is counted toward the cooldown.
    if (Model.sshAgentNotifyDecision(exitCode, stdout) === "deny") denyCurrentSshPrompt()
  }

  Timer {
    id: sshNotifyTimer
    repeat: false
    onTriggered: root.showSshNotification()
  }

  Process {
    id: sshNotifyProc
    stdout: StdioCollector { id: sshNotifyStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onSshNotifyExited(exitCode, sshNotifyStdout.text) }
  }

  // --- Terminal replies ------------------------------------------------------
  function denyCurrentSshPrompt() {
    if (!sshPrompt) return
    sshAgentDecide(Model.sshAgentDenyLine(sshPrompt.requestId))
    root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
    noteSshCooldown()
    advanceSshPrompt()
  }

  function sshPendingJson() {
    return JSON.stringify({
      terminalApproval: root.sshAgentTerminalApproval,
      requests: Model.sshAgentPendingRequests(root.sshPromptRaw, root.sshPromptQueue,
        root.sshUnlockRaw, root.sshUnlockQueue)
    })
  }

  // The same answers as the card: allow is once, never a grant; deny is always
  // possible. Allowing from a terminal is its own opt-in.
  function replySshRequest(idText, decision) {
    var text = String(idText || "").trim()
    var id = /^[0-9]{1,15}$/.test(text) ? Number(text) : -1
    var allow = decision === "allow"
    // 0 is no request: the helper numbers from 1, and writes 0 for "none".
    if (id < 1 || (!allow && decision !== "deny")) return "invalid"
    if (allow && !root.sshAgentTerminalApproval) return "disabled"
    id = sshCurrentRequestId(id)
    if (root.sshPrompt && root.sshPrompt.requestId === id) {
      if (allow) approveSshRequest(0)
      else denyCurrentSshPrompt()
      return allow ? "allowed" : "denied"
    }
    var queued = Model.sshAgentRemovePrompt(root.sshPromptQueue, id)
    if (queued.length !== root.sshPromptQueue.length) {
      root.sshPromptQueue = queued
      if (allow) {
        resetAutoLockTimer()
        sshAgentDecide(Model.sshAgentApproveLine(id, 0))
        root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "approved", Date.now())
      } else {
        sshAgentDecide(Model.sshAgentDenyLine(id))
        root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
      }
      noteSshCooldown()
      return allow ? "allowed" : "denied"
    }
    // An unlock prompt may be denied, never allowed.
    if (allow) {
      var pending = Model.sshAgentPendingRequests(null, [], root.sshUnlockRaw, root.sshUnlockQueue)
      for (var i = 0; i < pending.length; i++) if (pending[i].id === id) return "unlock-only"
      return "unknown"
    }
    if (root.sshUnlockRequest && root.sshUnlockRequest.requestId === id) {
      sshAgentDecide(Model.sshAgentUnlockCancelledLine(id))
      root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "denied", Date.now())
      noteSshCooldown()
      advanceSshUnlock()
      return "denied"
    }
    var unlockLeft = Model.sshAgentRemovePrompt(root.sshUnlockQueue, id)
    if (unlockLeft.length !== root.sshUnlockQueue.length) {
      root.sshUnlockQueue = unlockLeft
      sshAgentDecide(Model.sshAgentUnlockCancelledLine(id))
      return "denied"
    }
    return "unknown"
  }

  // The number a request answers to now, given one a terminal read for it
  // (sshPendingJson()) before it was renumbered: the number its unlock
  // prompt had is still its own once the card or a queued prompt carries
  // the new one.
  function sshCurrentRequestId(id) {
    // Never 0 or less: that is the helper's "was never held", not a number.
    if (!(id > 0)) return id
    var raw = root.sshPromptRaw
    if (root.sshPrompt && (root.sshPrompt.promotedFrom === id || (raw && raw.promotedFrom === id))) {
      return root.sshPrompt.requestId
    }
    for (var i = 0; i < root.sshPromptQueue.length; i++) {
      var queued = root.sshPromptQueue[i]
      if (queued && queued.promotedFrom === id) return queued.requestId
    }
    return id
  }

  // A request held for an unlock comes back, once the keys are loaded, as an
  // approval_required under a new id. The helper says which request it is
  // (`promotedFrom`: the id the unlock prompt had), and answers to that id
  // until then, so the card the promotion put up is the request's own by its
  // number. The three properties here are for a helper from before that,
  // which names nothing: adoptSshPrompt() goes by what the request looks like.
  property var sshPromotedOldId: null
  // The unlock_required message the shown prompt was promoted from. An unlock
  // releases every held request in no fixed order, so the first approval_required
  // to arrive is adopted only if it is this same request.
  property var sshPromotedRaw: null
  // Another request held with it looked the same (same key, process and
  // operation), or more were held than were kept: the approval that arrives
  // first and looks like the card's may be the other one's (a helper from
  // before the release order was fixed).
  property bool sshPromotedAmbiguous: false

  function adoptSshPrompt(message) {
    // Only the card the promotion put up: once that one was answered and
    // another request is shown, an adoption would hand this request's id to
    // the other's card.
    var named = typeof message.promotedFrom === "number"
    var same = named
      ? message.promotedFrom > 0 && root.sshPrompt && root.sshPrompt.requestId === message.promotedFrom
      : root.sshPromotedOldId !== null && root.sshPrompt
        && root.sshPrompt.requestId === root.sshPromotedOldId
        && Model.sshAgentSameRequest(root.sshPromotedRaw, message)
    if (same) {
      // A notification already up was shown for this request under its old
      // id: its Deny stays this request's, and no other's. Where this may be
      // another request that looks the same (the helper did not name it),
      // the notification is nobody's: its Deny does nothing, and the card is
      // answered on the card.
      if (root.sshNotifyRequestId === root.sshPrompt.requestId) {
        root.sshNotifyRequestId = !named && root.sshPromotedAmbiguous ? -1 : message.requestId
      }
      root.sshPrompt.promotedFrom = root.sshPrompt.requestId
      root.sshPrompt.requestId = message.requestId
      root.sshPromptRaw = message
      root.sshPromotedOldId = null
      root.sshPromotedRaw = null
      root.sshPromotedAmbiguous = false
      return true
    }
    return false
  }

  function onSshAgentMessage(message) {
    // What is raised or refused from here on is the running helper's.
    if (message.type === "approval_required" || message.type === "unlock_required") {
      root.sshCardsInstance = root.sshAgentInstance
    }
    if (message.type === "approval_required") {
      // Refuse now rather than let the client wait out the deadline.
      if (!sshAgentMayPrompt()) {
        sshAgentDecide(Model.sshAgentDenyLine(message.requestId))
        return
      }
      if (adoptSshPrompt(message)) return
      if (root.sshPrompt !== null) {
        root.sshPromptQueue = Model.sshAgentEnqueuePrompt(root.sshPromptQueue, message, 4)
        return
      }
      showSshApproval(message)
      return
    }
    // An "unlock_required" with reason "list-identities" is `ssh-add -l` against
    // an empty cache. Like every message here it is not user activity: nothing
    // in this function refreshes the auto-lock deadline. Only a person acting
    // does (approveSshRequest(), unlocking).
    if (message.type === "unlock_required") {
      if (!sshAgentMayPrompt()) {
        sshAgentDecide(Model.sshAgentUnlockCancelledLine(message.requestId))
        return
      }
      if (root.sshUnlockRequest !== null) {
        root.sshUnlockQueue = Model.sshAgentEnqueuePrompt(root.sshUnlockQueue, message, 4)
        return
      }
      root.sshUnlockRaw = message
      root.sshUnlockRequest = Model.sshAgentPromptView(message, 0)
      if (startSshPromptClock()) return
      root.sshPromptOpenedPanel = !root.opened
      if (!root.opened) root.open()
      return
    }
    if (message.type === "request_cancelled") {
      // The request was cancelled by the client, timed out, released on
      // unlock, or answered ("granted"): by a grant the user just approved,
      // or by this panel under the id its unlock prompt had while its
      // approval_required was still on the way here.
      var live = root.sshPrompt || root.sshUnlockRequest
      if (live && live.requestId === message.requestId) {
        if (message.reason === "granted") {
          // Answered, not ignored: no cooldown.
        } else if (message.reason === "released") {
          // A released sign request comes back as an approval, so the popup
          // stays for it; a released identity listing is already answered, so
          // the prompt closes.
          var listingAnswered = root.sshUnlockRequest !== null
            && root.sshUnlockRaw !== null
            && root.sshUnlockRaw.reason === "list-identities"
          if (!listingAnswered) return
        } else {
          root.sshCooldown = Model.sshAgentCooldownAfter(root.sshCooldown, "timeout", Date.now())
          noteSshCooldown()
        }
        if (root.sshPrompt && root.sshPromptQueue.length > 0) advanceSshPrompt()
        else if (root.sshUnlockRequest && root.sshUnlockQueue.length > 0) advanceSshUnlock()
        else dismissSshApproval()
        return
      }
      if (root.sshPromptQueue.length > 0) {
        root.sshPromptQueue = Model.sshAgentRemovePrompt(root.sshPromptQueue, message.requestId)
      }
      if (root.sshUnlockQueue.length > 0) {
        root.sshUnlockQueue = Model.sshAgentRemovePrompt(root.sshUnlockQueue, message.requestId)
      }
      return
    }
    if (message.type === "grants_changed") {
      root.sshGrantsAnnounced = Model.sshAgentGrantViews(message.grants, Date.now())
      root.sshGrantTick = Date.now()
      root.scheduleLiveExpiry()
      return
    }
    if (message.type === "public_key") {
      // A new epoch starts a new set rather than adding to the last one.
      if (root.sshPendingPublicEpoch !== message.epoch) {
        root.sshPendingPublicEpoch = message.epoch
        root.sshPendingPublicKeys = []
      }
      root.sshPendingPublicKeys = root.sshPendingPublicKeys.concat([message])
      return
    }
    if (message.type === "keys_loaded") {
      root.sshAgentKeyCount = Math.max(0, Math.floor(Number(message.keyCount)) || 0)
      root.sshAgentLoadFailStreak = 0
      // Every public_key for this epoch arrived before this message.
      if (root.sshPendingPublicEpoch === message.epoch) exportSshPublicKeys()
      return
    }
    if (message.type === "load_failed") {
      // The helper dropped its private keys but keeps serving (unlike
      // `locked`, the vault_locked ack). Ignore failures of older loads.
      if (message.epoch !== root.sshAgentEpoch) return
      root.sshAgentLoadFailStreak += 1
      root.sshAgentLoadedForVaultEpoch = -1
      if (root.sshAgentLoadFailStreak === 1) maybeStartupLoad()
      return
    }
    if (message.type === "locked") {
      // The lock ack: signing denied, grants and private keys dropped.
      sshAgentLockAckTimer.stop()
      dropRefusedSshApprovals()
      root.sshGrantsAnnounced = []
      return
    }
    if (message.type === "state_changed") {
      root.sshAgentKeyCount = Math.max(0, Math.floor(Number(message.keyCount)) || 0)
      return
    }
    // An unknown *type* is a protocol failure and never reaches this.
  }

  // -------------------------------------------------------------------------
  // Key loading (the agent branch of the shared vault read)
  // -------------------------------------------------------------------------
  //
  // The companion requires a strictly increasing epoch per load, so this only
  // goes up; a restarted companion starts from 0, below any value sent.
  property int sshAgentEpoch: 0
  property string sshAgentLoadId: ""
  property bool sshAgentLoadActive: false
  // The running read carries the agent branch / was already retried without
  // it (so the agent can never cost the user the item list).
  property bool listAgentBranchActive: false
  property bool listRetriedWithoutAgent: false
  // The running item read started before `bw status` confirmed the session
  // (onKeyringLookupFinished()); its failure means nothing yet.
  property bool listReadEarly: false

  // The nonce is primed ahead of time so the item list never waits on it; a
  // load without one runs without the branch and primes one for next time.
  property string sshAgentNextLoadId: ""
  // Keys the companion reported serving (a count only); tells whether a locked
  // companion still has a public cache.
  property int sshAgentKeyCount: 0
  // Public identities reported for the loading epoch, one message per key
  // (all at once would exceed the line limit).
  property var sshPendingPublicKeys: []
  property int sshPendingPublicEpoch: -1
  // The vault epoch a key load was started for, so a startup load runs once.
  property int sshAgentLoadedForVaultEpoch: -1
  // Auto-retries of a failed FIFO load (one), so a bad payload cannot loop.
  property int sshAgentLoadFailStreak: 0

  function primeSshAgentLoadId() {
    if (loadIdProc.running || sshAgentNextLoadId !== "") return
    loadIdProc.running = true
  }

  function onSshAgentLoadIdRead(raw) {
    var candidate = String(raw || "").trim()
    root.sshAgentNextLoadId = Model.isValidLoadId(candidate) ? candidate : ""
    // A load that was owed while no nonce was ready waited for this one.
    if (root.sshAgentNextLoadId !== "") maybeStartupLoad()
  }

  // Close the load window on success, failure or a cancelling lock. The
  // companion publishes nothing until then and discards on failure, so every
  // window must be closed.
  function endSshAgentLoad(ok) {
    if (!sshAgentLoadActive) return
    sshAgentLoadActive = false
    sshAgentLoadId = ""
    if (sshAgentProc.running && sshAgentProc.stdinEnabled) {
      sshAgentProc.write(Model.sshAgentLoadEndLine(sshAgentEpoch, ok))
    }
    primeSshAgentLoadId()
  }

  // Abandon the loadId and stop the read; its process group takes bw, tee and
  // jq with it.
  function cancelSshAgentLoad() {
    if (listProc.running) listProc.running = false
    endSshAgentLoad(false)
    listAgentBranchActive = false
    listRetriedWithoutAgent = false
  }

  // The vault as the companion's state table sees it.
  function sshAgentVaultContext() {
    return {
      enabled: root.sshAgentEnabled,
      helperReady: root.sshAgentGateOpen,
      loggedIn: root.status !== "unauthenticated",
      unlocked: root.status === "unlocked",
      loading: root.sshAgentLoadActive,
      hasPublicCache: root.sshAgentKeyCount > 0,
      epoch: root.sshAgentEpoch
    }
  }

  // Every vault transition reaches the companion here: deny first, cancel work
  // in flight, then lock. Never waits on the helper.
  function applySshAgentLifecycle(event) {
    var action = Model.sshAgentLifecycleTransition(event, sshAgentVaultContext())

    if (action.cancelLoad) cancelSshAgentLoad()
    for (var i = 0; i < action.controlLines.length; i++) {
      if (sshAgentProc.running && sshAgentProc.stdinEnabled) sshAgentProc.write(action.controlLines[i])
    }
    if (action.advanceEpoch) sshAgentEpoch += 1
    if (action.clearPublic) {
      root.sshAgentKeyCount = 0
      clearSshPublicKeys()
    }
    // The ack is not a precondition: a companion that cannot confirm the lock
    // within the timeout is killed.
    if (action.awaitLockAck) sshAgentLockAckTimer.restart()
    if (action.stopHelper) stopSshAgentHelper()
    if (action.startLoad && !listProc.running) loadItems(false)
  }

  function syncSshAgentSupervision() {
    applySshAgentEvent({ kind: "enabled", value: root.sshAgentSupervisable, nowMs: Date.now() })
  }

  onSshAgentSupervisableChanged: syncSshAgentSupervision()

  function sendSshAgentOptions() {
    sshAgentWrite(Model.sshAgentOptionsLine(root.sshAgentUnlockOnDemand))
  }

  onSshAgentUnlockOnDemandChanged: sendSshAgentOptions()

  onSshAgentGateOpenChanged: {
    // First: nothing of the helper that was is answered or shown again.
    withdrawSshCards()
    if (sshAgentGateOpen) sendSshAgentOptions()
    if (!sshAgentGateOpen) {
      // Its grants went with it, and it will not say so.
      root.sshGrantsAnnounced = []
      endSshAgentLoad(false)
      // Its keys went with the process.
      root.sshAgentKeyCount = 0
      return
    }
    // A new helper is empty even if the vault epoch did not move; allow a load.
    root.sshAgentLoadedForVaultEpoch = -1
    root.sshAgentLoadFailStreak = 0
    primeSshAgentLoadId()
    // A remembered session may already be unlocked. Deferred a beat so the
    // just-primed nonce is ready.
    sshAgentStartupLoadTimer.restart()
  }

  Timer {
    id: sshAgentStartupLoadTimer
    interval: 250
    repeat: false
    onTriggered: root.maybeStartupLoad()
  }

  // A startup load needs a serving helper and an unlocked vault, which can
  // arrive in either order; both edges call this and the epoch keeps it to one.
  function maybeStartupLoad() {
    if (!sshAgentGateOpen || root.status !== "unlocked") return
    // The first item read usually starts before the handshake; onListFinished()
    // calls back when it lands.
    if (sshAgentLoadActive || listProc.running) return
    if (sshAgentLoadedForVaultEpoch === root.vaultEpoch) return
    // A load fails every signing request waiting for approval: after them.
    if (sshPendingCount > 0) return
    // No nonce yet: onSshAgentLoadIdRead() calls back when it is ready.
    if (!Model.isValidLoadId(sshAgentNextLoadId)) {
      primeSshAgentLoadId()
      return
    }
    // Marked before the attempt, so a failure cannot relaunch itself.
    sshAgentLoadedForVaultEpoch = root.vaultEpoch
    applySshAgentLifecycle("startup")
  }

  onStatusChanged: {
    // First: an opening's reads wait for its own check (uncached till then).
    if (status === "unlocked") probeBwCompileCache()
    promoteUnlockToApproval()
    maybeStartupLoad()
    if (status !== "unlocked") closeLargeType()
    syncQuickAccess()
  }
  onPinentryActiveChanged: syncQuickAccess()
  onSshPendingCountChanged: if (sshPendingCount === 0) maybeStartupLoad()

  // Unlocked but keys still loading: ask for approval now. The companion
  // applies it once the keys land, re-checking the key is present.
  function promoteUnlockToApproval() {
    if (root.status !== "unlocked" || !root.sshUnlockRaw || root.sshPrompt) return
    // A listing is answered by the load itself; nothing to approve.
    if (root.sshUnlockRaw.reason === "list-identities") return
    // No card may show (as after a terminal unlock under a locked screen,
    // or in a cooldown): the requests that waited for the unlock are
    // refused, not promoted.
    if (!sshAgentMayPrompt()) {
      sshAgentDecide(Model.sshAgentUnlockCancelledLine(root.sshUnlockRaw.requestId))
      for (var i = 0; i < root.sshUnlockQueue.length; i++) {
        if (root.sshUnlockQueue[i] && root.sshUnlockQueue[i].requestId) {
          sshAgentDecide(Model.sshAgentUnlockCancelledLine(root.sshUnlockQueue[i].requestId))
        }
      }
      dismissSshApproval()
      return
    }
    var raw = root.sshUnlockRaw
    root.sshPromotedOldId = raw.requestId
    root.sshPromotedRaw = raw
    root.sshPromotedAmbiguous = root.sshUnlockQueue.length >= 4
      || root.sshUnlockQueue.some(function(other) { return Model.sshAgentSameRequest(raw, other) })
    root.sshUnlockRequest = null
    root.sshUnlockRaw = null
    root.sshUnlockQueue = []
    showSshApproval(raw)
  }

  // Kills a helper that does not confirm the lock in time.
  Timer {
    id: sshAgentLockAckTimer
    interval: Model.sshAgentLockAckTimeoutMs()
    repeat: false
    onTriggered: if (sshAgentProc.running) sshAgentProc.running = false
  }

  // Disabled / enabled / error, derived from the supervisor.
  readonly property var sshAgentSetup: Model.sshAgentSetupState({
    enabled: sshAgentEnabled,
    supervisable: sshAgentSupervisable,
    phase: sshAgentPhase,
    errorCode: sshAgentErrorCode,
    exportError: sshExportError
  })

  // -------------------------------------------------------------------------
  // Client routing (advisory)
  // -------------------------------------------------------------------------
  //
  // Whether clients will find the companion's socket. Only the graphical
  // session's SSH_AUTH_SOCK is visible here, so this is phrased as a hint with
  // a command to check in the user's own terminal.
  readonly property string sshAuthSock: Quickshell.env("SSH_AUTH_SOCK") || ""
  readonly property var sshRouting: Model.sshAuthSockDiagnostic(sshAuthSock, sshAgentRuntimeDir)

  property var uwsmFragment: ({ state: "unknown", removable: false, message: "" })
  readonly property var sshRoutingNotice: Model.sshAgentRoutingNotice(uwsmFragment, sshRouting)
  property bool uwsmBusy: false
  property string uwsmFlash: ""
  // Set when the session points at another agent; replacing it needs a
  // confirmation.
  property bool uwsmConfirmPending: false

  function inspectUwsmFragment() {
    if (uwsmInspectProc.running) return
    uwsmInspectProc.running = true
  }

  function beginUwsmSetup() {
    if (uwsmBusy) return
    if (sshRouting.state === "elsewhere" && !uwsmConfirmPending) {
      uwsmConfirmPending = true
      return
    }
    uwsmConfirmPending = false
    uwsmBusy = true
    uwsmFlash = ""
    uwsmWriteProc.running = true
  }

  // Removing all stored data is confirmed first; it cannot be undone.
  property bool pluginDataConfirmPending: false
  property bool pluginDataBusy: false
  property string pluginDataFlash: ""

  function beginPluginDataRemoval() {
    if (pluginDataBusy) return
    if (!pluginDataConfirmPending) {
      pluginDataConfirmPending = true
      return
    }
    pluginDataConfirmPending = false
    pluginDataBusy = true
    pluginDataFlash = ""
    pluginDataRemoveProc.running = true
  }

  function cancelPluginDataRemoval() {
    pluginDataConfirmPending = false
  }

  function onPluginDataRemoved(exitCode, stdout) {
    var result = Model.parsePluginDataRemoval(exitCode, stdout)
    root.pluginDataBusy = false
    root.pluginDataFlash = result.message
    if (!result.ok) return
    // The stored master password went with it.
    root.fingerprintStored = false
    // So did the other accounts' sign-ins and the list of them; bw's own
    // (default) sign-in is the one left.
    var wasElsewhere = root.activeSlot !== Model.defaultAccountSlot()
    if (wasElsewhere) root.leaveActiveAccount()
    root.accountRegistry = Model.emptyAccountRegistry()
    root.addingAccount = false
    root.slotBeforeAdd = ""
    if (wasElsewhere) {
      root.enterAccount(Model.defaultAccountSlot())
      root.status = "checking"
      root.currentScreen = "locked"
      root.refreshStatus()
    }
  }

  function cancelUwsmSetup() {
    uwsmConfirmPending = false
  }

  // Safe unconditionally: only our exact file is removed, never a symlink.
  function removeUwsmFragment() {
    if (uwsmBusy) return
    uwsmConfirmPending = false
    uwsmBusy = true
    uwsmFlash = ""
    uwsmRemoveProc.running = true
  }

  function onUwsmActionFinished(exitCode, stdout) {
    var result = Model.parseUwsmActionResult(exitCode, stdout)
    root.uwsmBusy = false
    root.uwsmFlash = result.message
    root.inspectUwsmFragment()
  }

  // Disabling the agent removes our routing file (never a user's). Only on a
  // real transition after startup, not the binding's initial evaluation.
  property bool sshAgentSettingsReady: false

  onSshAgentEnabledChanged: {
    if (sshAgentEnabled) inspectSshAgentHelper()
    inspectUwsmFragment()
    if (!sshAgentSettingsReady) return
    if (!sshAgentEnabled) {
      // The supervisor does not know about the public key files.
      applySshAgentLifecycle("disable")
      removeUwsmFragment()
      return
    }
    // Re-enabling restores the file, or the next login would silently lose
    // routing. Waits for the inspection's answer.
    uwsmRestorePending = true
  }

  // Set only by re-enabling; restores what disabling removed, never more.
  property bool uwsmRestorePending: false

  function applyUwsmRestore() {
    if (!uwsmRestorePending) return
    uwsmRestorePending = false
    if (!sshAgentEnabled || uwsmBusy) return
    // Only "absent": never touch a foreign file or symlink, and replacing
    // another agent is the user's call at the button.
    if (uwsmFragment.state !== "absent" || sshRouting.state === "elsewhere") return
    beginUwsmSetup()
  }

  // -------------------------------------------------------------------------
  // Open and close
  // -------------------------------------------------------------------------

  function open(view) {
    closeLargeType()
    // One surface holds the keyboard: the panel replaces Quick Access.
    closeQuickAccess()
    // The user asking for the panel while pinentry is up: the panel wins.
    cancelPinentry()
    pinentryReturning = false
    errorMessage = ""
    flashMessage = ""
    revealedFields = ({})
    cursorActive = true
    showDeleteConfirm = false
    clearShareState()
    totpFollowupActive = false
    isUnlocking = false
    suggestionsDismissed = false
    fingerprintMessage = ""
    fingerprintError = ""

    // show() flips `opened`, which runs onPanelOpened; call it directly only
    // if the panel was already open (else the startup work runs twice).
    var wasOpen = opened
    var target = view || presenter
    target.showPopout()
    if (wasOpen) onPanelOpened()
  }

  function close() {
    errorMessage = ""
    revealedFields = ({})
    showDeleteConfirm = false
    clearShareState()
    totpFollowupActive = false
    isUnlocking = false
    cancelAuthPrewarm()
    if (pendingSecondFactorLogin()) suspendPendingLogin()
    else abandonAuthSecrets()
    // Closing a setup form cancels it; a write already running is discarded.
    abandonPinSetup()
    abandonFingerprintSetup()
    cancelFingerprintUnlock()
    // Released, not cancelled: the key's request stays adoptable.
    releaseFidoUnlock()
    cancelAttachmentDownloads()
    stopGeneratorServe()
    // A search is for this visit: the next open starts on the full list and
    // the suggestions, not on a query typed minutes ago.
    clearSearch()
    eachView(function(view) { view.hidePopout() })
  }

  function toggle(view) {
    if (opened) close()
    else open(view)
  }

  // -------------------------------------------------------------------------
  // Quick Access (the centered launcher, QuickAccessOverlay.qml)
  // -------------------------------------------------------------------------
  //
  // A search box over the whole vault, drawn by the presenting view on the
  // focused monitor. It shares the panel's search, list and detail state, so
  // the two never show at once: opening either closes the other. It opens
  // only on an unlocked vault; asked for while locked or signed out, the
  // panel's own unlock runs and Quick Access opens once the vault is
  // unlocked. The detail beside the list is the panel's (openDetail()), with
  // every secret behind its reveal or copy as there.
  property bool quickAccessOpen: false
  // Asked for while locked: open once the panel's unlock succeeds.
  property bool quickAccessUnlockPending: false
  // Item ids acted on this unlocked session (copied, opened, armed), newest
  // first. Memory only, and dropped with the vault (dropVaultState()).
  property var recentIds: []

  function noteRecentItem(item) {
    if (!item || !item.id || status !== "unlocked") return
    recentIds = Model.rememberRecentId(recentIds, String(item.id), Model.recentItemLimit())
  }

  // The IPC's quickAccess: "opened", "closed", or "unlocking" when the panel
  // was opened on its unlock (or sign-in) first.
  function toggleQuickAccess() {
    if (quickAccessOpen) {
      closeQuickAccess()
      return "closed"
    }
    if (status !== "unlocked") {
      quickAccessUnlockPending = true
      if (!opened) open()
      return "unlocking"
    }
    openQuickAccess()
    return "opened"
  }

  function openQuickAccess() {
    if (status !== "unlocked" || quickAccessOpen) return
    closeLargeType()
    // A panel that pinentry hid is not shown back over Quick Access.
    pinentryWasOpen = false
    pinentryView = null
    if (opened) close()
    // Opened from the panel's settings: the preview must not return to them.
    if (currentScreen === "settings") currentScreen = "main"
    openFilterGroup = ""
    errorMessage = ""
    flashMessage = ""
    revealedFields = ({})
    showDeleteConfirm = false
    clearShareState()
    suggestionsDismissed = false
    searchQuery = ""
    selectedIndex = 0
    quickAccessOpen = true
    resetAutoLockTimer()
    detectActiveWindowContext()
    ensureItemsFresh()
    rebuildFilter()
    quickAccessPreviewTimer.restart()
  }

  function closeQuickAccess() {
    if (!quickAccessOpen) return
    quickAccessOpen = false
    if (repromptPending) cancelReprompt()
    // The preview was the panel's detail; nothing of it is kept.
    revealedFields = ({})
    clearRepromptGrant()
    detailItem = null
    detailPassword = ""
    liveTotp = ""
    clearSearch()
    rebuildFilter()
  }

  // However it closes (here, or dropVaultState() on a lock), the preview
  // stops and its detail screen is left.
  onQuickAccessOpenChanged: {
    if (quickAccessOpen) return
    quickAccessPreviewTimer.stop()
    if (currentScreen === "detail" || currentScreen === "history") currentScreen = "main"
  }

  // A vault that is no longer unlocked closes it; one unlocked for it (and
  // no longer behind pinentry) opens it.
  function syncQuickAccess() {
    if (status !== "unlocked") {
      closeQuickAccess()
      return
    }
    if (quickAccessUnlockPending && !pinentryActive) Qt.callLater(resumeQuickAccessAfterUnlock)
  }

  function resumeQuickAccessAfterUnlock() {
    if (!quickAccessUnlockPending || status !== "unlocked" || pinentryActive) return
    quickAccessUnlockPending = false
    openQuickAccess()
  }

  // The detail beside the list follows the cursor once it settles. Not while
  // a re-prompt waits: a screen change would cancel it.
  function previewQuickAccessSelection() {
    if (!quickAccessOpen || status !== "unlocked" || repromptPending) return
    var item = getSelectedItem()
    if (item && detailItem && String(detailItem.id) === String(item.id)) return
    if (!item || (item.typeCode === 5 && !item.rawObject)) {
      // Nothing to load: the row itself is all the preview shows.
      revealedFields = ({})
      clearRepromptGrant()
      detailItem = null
      detailPassword = ""
      liveTotp = ""
      return
    }
    openDetail(item, true)
  }

  function quickAccessMove(delta) {
    if (filteredItems.length === 0) return
    selectedIndex = Math.max(0, Math.min(filteredItems.length - 1, selectedIndex + delta))
  }

  // The selected row, whatever the preview has loaded so far.
  function quickAccessItem() {
    return quickAccessOpen ? getSelectedItem() : null
  }

  // Enter: a login's password, then its TOTP follow-up, as Enter in the
  // panel does, and Quick Access closes once copied (after any re-prompt).
  // Anything without a password opens in the panel.
  function quickAccessEnter() {
    quickAccessPreviewTimer.stop()
    var item = quickAccessItem()
    if (!item) return
    var copyable = Model.isLoginItem(item)
      && (item.hasPassword !== undefined ? item.hasPassword : Boolean(item.password))
    if (!copyable) {
      quickAccessOpenInPanel(item)
      return
    }
    if (totpFollowupActive && totpFollowupItem && totpFollowupItem.id === item.id) {
      noteRecentItem(item)
      copyTotpCodeNow(item)
      totpFollowupActive = false
      closeQuickAccess()
      return
    }
    withReprompt(item, function() {
      root.copyPasswordNow(item)
      root.armTotpFollowup(item)
      root.closeQuickAccess()
    })
  }

  // Ctrl+C with auto-type on: copy and arm, as in the panel. The arm closes
  // Quick Access (onAutoTypeItemIdChanged), since auto-type refuses while it
  // has the keyboard.
  function quickAccessArm() {
    quickAccessPreviewTimer.stop()
    var item = quickAccessItem()
    return Boolean(item) && copyPasswordAndArm(item)
  }

  onAutoTypeItemIdChanged: if (autoTypeItemId !== "" && quickAccessOpen) closeQuickAccess()

  // Alt+letter: p copies the password, u the username, m the TOTP code, w
  // opens the website. Closes after, as closeOnCopy says, unless a re-prompt
  // is now asking.
  function quickAccessShortcut(lower) {
    var item = quickAccessItem()
    if (!item) return false
    switch (lower) {
      case "p": case "y": copyPassword(item); break
      case "u": case "c": copyUsername(item); break
      case "m": if (!item.hasTotp) return true; copyTotpCode(item); break
      case "w": openItemUrl(item); break
      case "e": quickAccessOpenInPanel(item); return true
      default: return false
    }
    if (closeOnCopy && !repromptPending) closeQuickAccess()
    return true
  }

  // Ctrl+K in Quick Access: the list's actions for the selected row
  // (Model.itemActions()), run on its id.
  function quickAccessActions() {
    var item = quickAccessItem()
    if (!item) return []
    var actions = Model.itemActions(item, { screen: "main", revealed: false })
    return secretInjectionEnabled ? actions.concat(Model.secretReferenceActions(item, items, true)) : actions
  }

  function runQuickAccessAction(actionId, itemId) {
    var item = Model.findItemById(filteredItems, String(itemId)) || Model.findItemById(items, String(itemId))
    if (!item || !quickAccessOpen) return
    // References hold no value: copied as setup text, with no re-prompt.
    var secret = secretInjectionEnabled ? /^secret(Ref|Env):(.+)$/.exec(String(actionId)) : null
    if (secret) {
      var env = secret[1] === "Env"
      var text = env ? Model.secretEnvLine(item, secret[2], items) : Model.secretReferenceUri(item, secret[2], items)
      if (!text) return
      copySetupSnippet(text, env ? ".env line" : "bw:// reference")
      if (closeOnCopy) closeQuickAccess()
      return
    }
    switch (actionId) {
      case "copyPassword": quickAccessEnter(); return
      case "copyUsername": copyUsername(item); break
      case "copyTotp": if (item.hasTotp) copyTotpCode(item); break
      case "openWebsite": openItemUrl(item); break
      case "openDetail": quickAccessOpenInPanel(item); return
      default: return
    }
    if (closeOnCopy && !repromptPending) closeQuickAccess()
  }

  // The full panel on this item, for what Quick Access does not show.
  function quickAccessOpenInPanel(item) {
    if (!item) return
    var id = String(item.id)
    closeQuickAccess()
    open()
    Qt.callLater(function() {
      if (!root.opened || root.status !== "unlocked") return
      var row = Model.findItemById(root.items, id)
      if (row) root.openDetail(row)
    })
  }

  // However the panel came up (open(), a bar click, a popout switch), Quick
  // Access gives way: one surface holds the keyboard.
  Connections {
    target: root
    function onOpenedChanged() { if (root.opened) root.closeQuickAccess() }
  }

  onSelectedIndexChanged: if (quickAccessOpen) quickAccessPreviewTimer.restart()
  onFilteredItemsChanged: if (quickAccessOpen) quickAccessPreviewTimer.restart()

  Timer {
    id: quickAccessPreviewTimer
    interval: 120
    repeat: false
    onTriggered: root.previewQuickAccessSelection()
  }

  function detectActiveWindowContext() {
    if (!suggestOnOpen) return
    activeWindowProc.command = Model.activeWindowCommand()
    activeWindowProc.running = true
  }

  // A read requested while the process is busy (another account's read, or
  // a lock's scrub) is asked again by busyRetryTimer.
  property bool associationsReloadPending: false

  function loadAssociations() {
    if (associationsReadProc.running) {
      associationsReloadPending = true
      return
    }
    associationsReloadPending = false
    associationsReadEpoch = associationsEpoch
    associationsReadProc.command = Model.associationsReadCommand(activeSlot)
    associationsReadProc.running = true
  }

  function onAssociationsLoaded(raw) {
    if (associationsReadEpoch !== associationsEpoch) return
    associations = Model.parseAssociations(raw)
    if (activeWindowData) handleActiveWindowDetected(activeWindowData)
  }

  function saveAssociations(next) {
    associations = next
    pendingAssociationsJson = Model.serializeAssociations(next)
    if (associationsWriteProc.running) {
      associationsWritePending = true
      return
    }
    associationsWritePending = false
    startAssociationsWrite()
  }

  // The store goes to the writer on stdin, closed after writing so it sees
  // EOF: an environment variable is capped at 128 KiB, which a store can
  // outgrow (see associationsWriteCommand() in BitwardenModel.js).
  function startAssociationsWrite() {
    if (associationsWriteProc.running) {
      associationsWritePending = true
      return
    }
    associationsWriteProc.stdinEnabled = true
    associationsWriteProc.running = true
    associationsWriteProc.write(pendingAssociationsJson)
    associationsWriteProc.stdinEnabled = false
  }

  // Learn silently from any pick made while a window context is active: the
  // site's domain or the app, never the title's words (only "Suggest here"
  // records those; see Model.associationEntryCounts()).
  function learnFromPick(item) {
    noteRecentItem(item)
    if (!suggestOnOpen || !item || !item.id || !detectedContext || !Model.isLoginItem(item)) return
    if (Model.isAssociated(associations, detectedContext, item.id)) return
    saveAssociations(Model.recordAssociation(associations, detectedContext, item.id, new Date().toISOString()))
  }

  // Explicit pin/unpin from the detail view.
  function toggleAssociation(item) {
    if (!item || !item.id || !detectedContext || !Model.isLoginItem(item)) return
    if (Model.isAssociated(associations, detectedContext, item.id)) {
      saveAssociations(Model.forgetAssociation(associations, detectedContext, item.id))
      flashNotification("No longer suggested for " + detectedContext.displayName)
    } else {
      // Pinned: the one way a title's words are learned (Model.recordAssociation()).
      saveAssociations(Model.recordAssociation(associations, detectedContext, item.id, new Date().toISOString(), true))
      flashNotification("Always suggested for " + detectedContext.displayName)
    }
    if (activeWindowData) handleActiveWindowDetected(activeWindowData)
  }

  // What the suggestions on show were matched from
  // (Model.contextMatchKey()): the window, and a count that moves whenever
  // the list or the learned picks are replaced. "" when they are not a
  // match's answer. Opening the panel asks twice, once with the window it
  // already knew and once when the compositor has named the focused one;
  // matching is a function of those three alone, so a question already
  // answered is not worked out again.
  property string contextMatchKey: ""
  property int contextInputsGen: 0
  onItemsChanged: contextInputsGen += 1
  onAssociationsChanged: contextInputsGen += 1

  function clearContextMatch() {
    contextMatchKey = ""
    suggestedItems = []
    detectedContext = null
    learnedIds = ({})
  }

  // The compositor's answer was empty or could not be read: the window is
  // not known, so nothing is suggested for it, the last one's rows leave
  // the list, and a later refresh has no old window to match again.
  function windowDetectionFailed() {
    activeWindowData = null
    clearContextMatch()
    rebuildFilter()
  }

  function handleActiveWindowDetected(data) {
    activeWindowData = data
    if (!suggestOnOpen) {
      clearContextMatch()
      rebuildFilter()
      return
    }
    if (items.length === 0) {
      // Nothing to suggest from: what an earlier list suggested goes too.
      clearContextMatch()
      rebuildFilter()
      return
    }
    var key = Model.contextMatchKey(contextInputsGen, data)
    if (key === "" || key !== contextMatchKey) {
      var res = Model.findContextualMatches(items, data, associations)
      detectedContext = res.context
      suggestedItems = res.matches
      learnedIds = res.learnedIds || ({})
      contextMatchKey = key
    }
    rebuildFilter()
  }

  // Focus the right field when a screen appears, but never move focus off a
  // field on the same screen: a logout's confirming `bw status` arriving
  // mid-typing once moved the cursor from the password to the email field.
  function focusAppropriateField() {
    if (sshApprovalPopupOpen) return
    if (secretUnlockPopupOpen) return
    Qt.callLater(function() {
      // Setup and the account list have no field.
      if (currentScreen === "setup" || currentScreen === "accounts") return
      if (status === "unlocked" && currentScreen === "main") {
        if (!presenter.fieldHasFocus("search")) presenter.focusField("search")
      } else if (status === "locked" || status === "checking") {
        if (presenter.unlockFieldHasFocus()) return
        if (pinReady) presenter.focusField("pin")
        else presenter.focusField("pass")
      } else if (status === "unauthenticated") {
        if (presenter.loginFieldHasFocus()) return
        // A resumed login focuses the waiting challenge field.
        if (showDeviceCodeField) presenter.focusField("deviceCode")
        else if (show2faField) presenter.focusField("code2fa")
        else if (!show2faMethodPicker) presenter.focusField("email")
      }
    })
  }

  // The panel hidden so pinentry can take the keyboard is not a close.
  onOpenedChanged: {
    if (opened) {
      panelShown()
    } else if (!pinentryActive) {
      pinentryAutoAsked = false
      clearRepromptGrant()
      resetPinentryChoice()
      cancelFingerprintUnlock()
      // Not a cancel; see releaseSurface() in FidoUnlock.qml.
      fidoUnlocker.releaseSurface()
      // A terminal's unlock does not need the panel open.
      if (secretTerminalRun === null) cancelAuthPrewarm()
      if (pendingSecondFactorLogin()) suspendPendingLogin()
      else abandonAuthSecrets()
      clearShareState()
      // A closed panel must not keep a field focused, or the next open would
      // count as "already typing here" and skip the field the screen opens on.
      presenter.focusField("keyCatcher")
      // Closed without unlocking: Quick Access is no longer wanted after it.
      quickAccessUnlockPending = false
    }
  }

  // The panel showing: a fresh open, or the way back from pinentry.
  //
  // It can also open underneath a pinentry that is already asking: showing
  // the popout makes the unlock form visible inside show(), before `opened`
  // reads true here, and the form asks pinentry on its own (UnlockForm.qml,
  // armOfferedMethod()), so beginPinentry() saw a closed panel and hid nothing
  // (#132). Such an open is still the user's: its startup work runs now, and
  // hideForPinentry() hides it until pinentry answers, then shows it again.
  // Deferred, so the hide neither runs inside the notification that is
  // showing the popout nor reads a `presenter` not yet re-evaluated.
  function panelShown() {
    if (!resumeFromPinentry()) onPanelOpened()
    if (pinentryActive) Qt.callLater(hideForPinentry)
  }

  function onPanelOpened() {
    // A pending login that outlived its window is gone, not resumed.
    if (secondFactorStartedAt > 0
        && !Model.secondFactorWindowOpen(secondFactorStartedAt, Date.now())) {
      abandonAuthSecrets()
    }
    focusAppropriateField()
    detectActiveWindowContext()
    refreshFingerprintAvailability()

    // A signing request, which a client is blocked on, outranks the list.
    if (sshPrompt) {
      currentScreen = "sshApproval"
      return
    }
    if (status === "unlocked") {
      currentScreen = "main"
      ensureItemsFresh()
    } else if (status === "locked") {
      // A terminal login leaves the panel locked, so check for a handoff.
      refreshStatus()
      prepareUnlock()
      armPresenceUnlock()
    } else {
      refreshStatus()
    }
  }

  // -------------------------------------------------------------------------
  // Status and keyring
  // -------------------------------------------------------------------------

  function refreshStatus() {
    // A delayed probe or wake-up refresh must not erase why the vault locked
    // or that its last automatic synchronization failed. Nor a failed list
    // read's message: if this check fails too it is the only word on why
    // (onStatusFinished()), and otherwise the next list or drop takes it.
    if (errorMessage !== vaultHelperLostMessage && errorMessage !== autoSyncError
        && !(listReadError !== "" && errorMessage === listReadError)) errorMessage = ""
    if (logoutPending) return
    // Wait for the dependency probe, which owns the first status transition.
    if (!depsChecked) {
      checkDependencies()
      return
    }
    // Never walk past setup into a login form with no CLI behind it.
    if (setupGated) {
      currentScreen = "setup"
      return
    }
    // Which account to ask about; onAccountRegistryLoaded() calls back.
    if (!accountsLoaded) {
      loadAccountRegistry()
      return
    }
    // Recorded here so a panel opened before the dependency probe reports does
    // not start a second slow `bw status`.
    statusProbeStarted = true
    // A terminal login may have left a session: check first (it leaves the
    // panel locked). Only read within the window after we launched one;
    // otherwise the file is just removed.
    if (sessionHandoffProc.running) {
      // One started for an earlier vault, or a lock's scrub of it, restarts
      // this when it exits.
      if (epochOperationIsStale("sessionHandoff") || Model.isScrubCommand(sessionHandoffProc.command)) {
        statusRefreshPending = true
      }
      return
    }
    var expecting = Model.handoffWindowOpen(terminalLoginStartedAt, Date.now())
    if (!expecting) terminalLoginStartedAt = 0
    beginEpochOperation("sessionHandoff")
    sessionHandoffProc.command = Model.sessionHandoffReadCommand(expecting)
    sessionHandoffProc.running = true
  }

  // A probe stopped by an account switch answered for the old account; ask
  // again for the new one.
  function restartStaleStatusProbe() {
    if (!statusRefreshPending) return
    statusRefreshPending = false
    statusCheckQueued = false
    Qt.callLater(refreshStatus)
  }

  // A lock scrubs the status chain's processes (scrubSecretBuffers()); a
  // probe that found one busy waits for this.
  function onStatusProbeProcessFreed() {
    if (statusRefreshPending) {
      restartStaleStatusProbe()
    } else if (statusCheckQueued) {
      statusCheckQueued = false
      Qt.callLater(runStatusCheck)
    }
  }

  function onSessionHandoff(raw) {
    if (epochOperationIsStale("sessionHandoff")) {
      restartStaleStatusProbe()
      return
    }
    var handed = Model.extractSessionToken(String(raw || "").trim())
    if (handed) {
      cancelAuthPrewarm()
      abandonAuthSecrets()
      // Consumed: close the window.
      terminalLoginStartedAt = 0
      session = handed
      vaultEpoch += 1
      storeCurrentSession()

      // Unlocked now: drop any lock reason (refreshStatus() keeps the
      // helper-loss one) so it doesn't hide the flash below.
      errorMessage = ""
      // bw just minted this key: trust it and load now; `bw status` runs
      // alongside, only for the account email.
      status = "unlocked"
      currentScreen = "main"
      itemsLoadedAt = 0
      statusRefreshAfterItems = true
      beginInitialVaultLoad(true, false)
      resetAutoLockTimer()
      focusAppropriateField()
      flashNotification("Signed in from the terminal")
      return
    }

    if (status === "locked" && !session) return

    if (session) {
      runStatusCheck()
    } else if (rememberSession && status !== "locked") {
      if (keyringLookupProc.running) {
        statusRefreshPending = true
        return
      }
      beginEpochOperation("keyringLookup")
      keyringLookupProc.command = Model.keyringLookupCommand(activeSlot)
      keyringLookupProc.running = true
    } else {
      runStatusCheck()
    }
  }

  function onKeyringLookupFinished(rawToken) {
    if (epochOperationIsStale("keyringLookup")) {
      restartStaleStatusProbe()
      return
    }
    var token = String(rawToken || "").trim()
    if (token) {
      // Adopted unconfirmed: `bw status` may yet reject it, and a bump now
      // would drop a quick unlock already running. Only a session it replaces
      // has reads to invalidate.
      if (session && session !== token) vaultEpoch += 1
      session = token
    }
    runStatusCheck()
    // A remembered session is usually still good, so read the list alongside
    // `bw status` rather than after it: two bw starts overlap instead of
    // queueing (~3 s each). Nothing shows, and the SSH agent does not load,
    // until the status confirms; a locked answer drops the read's epoch.
    if (token) beginInitialVaultLoad(false, false)
  }

  function runStatusCheck(authoritative) {
    if (statusProc.running) {
      // A probe for another account (or a locked vault), or a lock's scrub,
      // is still exiting: run once it has.
      if (epochOperationIsStale("status") || Model.isScrubCommand(statusProc.command)) statusCheckQueued = true
      return
    }
    statusCheckAuthoritative = authoritative !== false
    beginEpochOperation("status")
    statusProc.command = Model.statusCommand()
    statusProc.running = true
  }

  // An authentication the user has actually submitted, still running.
  function authAttemptInFlight() {
    return loginSubmitted || unlockSubmitted || unlockJobInFlight()
  }

  // A quick unlock (PIN or fingerprint) between the user's answer and the
  // password it yields: the envelope open runs while `unlockSubmitted` is
  // still false, and a status result landing then must not cancel it.
  function unlockJobInFlight() {
    return pinUnlockSubmitted || envelopeUnlockJobPending()
  }

  // With `method`, only that method's jobs count: a dropped job's cleanup is
  // about its own state, which another method's pending job does not hold.
  function envelopeUnlockJobPending(method) {
    if (envelopeJob && envelopeJob.unlock && !envelopeJob.cancelled
        && (!method || envelopeJob.method === method)) return true
    for (var i = 0; i < envelopeJobs.length; i++) {
      if (envelopeJobs[i].unlock && !envelopeJobs[i].cancelled
          && (!method || envelopeJobs[i].method === method)) return true
    }
    return false
  }

  // A status held back by an unlock job is asked for again once the job is
  // over (unless a typed unlock has taken its place), so a vault unlocked or
  // closed elsewhere meanwhile is still noticed.
  function recheckStatusAfterUnlock() {
    if (!statusRecheckAfterUnlock || authAttemptInFlight()) return
    statusRecheckAfterUnlock = false
    Qt.callLater(runStatusCheck)
  }

  function onStatusFinished(rawJson) {
    if (epochOperationIsStale("status")) {
      restartStaleStatusProbe()
      return
    }
    // A slow `bw status` landing mid-login reports "unauthenticated" as of when
    // it started; acting on it would cancel the submitted login. The attempt
    // will set the state itself.
    if (authAttemptInFlight()) {
      if (unlockJobInFlight() && !loginSubmitted && !unlockSubmitted) statusRecheckAfterUnlock = true
      return
    }
    isLoading = false
    var authoritative = statusCheckAuthoritative
    statusCheckAuthoritative = true
    var st = Model.parseStatus(rawJson)
    if (st && st.userId) {
      accountId = st.userId
      accountServer = st.serverUrl
      noteActiveAccount(st)
      Qt.callLater(maybeMigrateLegacyFingerprint)
    }
    if (!authoritative) {
      if (st && st.userEmail) {
        userEmail = st.userEmail
        if (!loginEmail) loginEmail = st.userEmail
      }
      // The check after an unlock is often the first to carry the sync time.
      if (st && st.unlocked && status === "unlocked") {
        var seenAt = Model.lastSyncMs(st.lastSync)
        if (seenAt > lastSyncAt) {
          // The clock first, so the label never reads a stale one.
          lastSyncNow = Date.now()
          lastSyncAt = seenAt
        }
      }
      return
    }
    if (!st) {
      cancelAuthPrewarm()
      followVaultClosedInSshAgent("unauthenticated")
      // The check itself failed, and says nothing. A list read that failed
      // just before is then the only word on why the vault closed: its
      // message stays up over the sign-in screen (still the list's, so the
      // next list that is accepted, or the next drop, takes it down).
      var listError = listReadError !== "" && errorMessage === listReadError ? listReadError : ""
      if (vaultStatePresent()) {
        if (session) requestSessionCredentialClear()
        dropVaultState()
      }
      if (listError !== "" && errorMessage === "") {
        errorMessage = listError
        listReadError = listError
      }
      status = "unauthenticated"
      currentScreen = "login"
      focusAppropriateField()
      return
    }

    userEmail = st.userEmail
    if (st.userEmail && !loginEmail) {
      loginEmail = st.userEmail
    }

    if (st.unlocked) {
      cancelAuthPrewarm()
      // Unlocked elsewhere: stop waiting on a finger or key touch.
      cancelFingerprintUnlock()
      cancelFidoUnlock()
      abandonAuthSecrets()
      status = "unlocked"
      currentScreen = "main"
      var syncedAt = Model.lastSyncMs(st.lastSync)
      if (syncedAt > lastSyncAt) {
        lastSyncNow = Date.now()
        lastSyncAt = syncedAt
      }
      ensureItemsFresh()
      // Held back while an early list read ran on an unconfirmed session. With
      // no rows yet, it waits for the list (deferredMetadataTimer).
      if (items.length > 0) loadPendingMetadata()
      resetAutoLockTimer()
      focusAppropriateField()
      // No lastSync means an empty local vault: `bw login` swallows a failed
      // sync and still prints a session. Repair it once and reload.
      if (!st.lastSync && session && !initialSyncAttempted && !isSyncing) {
        initialSyncAttempted = true
        syncVault()
      }
    } else if (st.locked) {
      followVaultClosedInSshAgent("locked")
      if (vaultStatePresent()) {
        if (session) requestSessionCredentialClear()
        dropVaultState()
      }
      status = "locked"
      currentScreen = "locked"
      focusAppropriateField()
      if (sshAuthSurfaceActive) prepareUnlock()
      if (sshAuthSurfaceActive) armPresenceUnlock()
    } else {
      cancelAuthPrewarm()
      followVaultClosedInSshAgent("unauthenticated")
      if (vaultStatePresent()) {
        if (session) requestSessionCredentialClear()
        dropVaultState()
      }
      status = "unauthenticated"
      currentScreen = "login"
      focusAppropriateField()
    }
  }

  // `bw status` found the vault closed under the panel (a `bw lock` or
  // `bw logout` elsewhere, or a status check that failed): the SSH agent
  // follows, as on the panel's own lock and logout, before the state goes.
  function followVaultClosedInSshAgent(next) {
    if (next === "locked" && status === "unlocked") applySshAgentLifecycle("lock")
    else if (next === "unauthenticated" && (status === "unlocked" || status === "locked")) applySshAgentLifecycle("logout")
  }

  // -------------------------------------------------------------------------
  // Login and authentication
  // -------------------------------------------------------------------------

  function emailLoginSignature() {
    return String(loginEmail || "").trim() + "\n"
      + resolvedLoginServerUrl() + "\n"
      + (String(login2faCode || "").trim() ? "2fa" : "plain") + "\n"
      + String(login2faMethod)
  }

  function resolvedLoginServerUrl() {
    return Model.loginServerUrlFor(loginServerRegion, loginServerUrl)
  }

  function selectLoginServerRegion(region) {
    if (loginServerRegion === region) return
    loginServerRegion = region
    errorMessage = ""
    resetEmailLoginSecondFactor()
    invalidateEmailLoginPrewarm()
  }

  function invalidateEmailLoginPrewarm() {
    if (loginSubmitted) return
    if (loginSubmitAfterPrewarmStop) isLoading = false
    loginSubmitAfterPrewarmStop = false
    loginPrepareAfterPrewarmStop = false
    loginPrewarmSignature = ""
    if (loginProc.running) loginProc.running = false
  }

  function resetEmailLoginSecondFactor() {
    show2faField = false
    login2faCode = ""
    loginDeviceVerification = false
    show2faMethodPicker = false
    login2faMethodConfirmed = false
    showDeviceCodeField = false
    loginDeviceCode = ""
    // Back to the remembered method.
    login2faMethod = rememberedTwoFactorMethod
    syncLoginFieldsToState()
  }

  // The user's answer to bw's method question. Sent first without a code, so
  // bw mails one (Email), proceeds (Authenticator, YubiKey), or refuses; a
  // wrong pick costs nothing typed.
  function chooseTwoFactorMethod(method) {
    if (!Model.isTwoFactorMethod(method)) return
    errorMessage = ""
    login2faMethod = method
    login2faMethodConfirmed = true
    show2faMethodPicker = false
    show2faField = false
    login2faCode = ""
    submitLogin()
  }

  // Answers bw's new-device prompt (no flag can): the code goes in the env,
  // the password down the FIFO, and bw runs with prompts on for this call.
  function submitDeviceVerification() {
    if (loginSubmitted) return
    var code = String(loginDeviceCode || "").trim()
    if (!code) {
      errorMessage = "Enter the code Bitwarden emailed you."
      Qt.callLater(function() { presenter.focusField("deviceCode") })
      return
    }
    if (!String(loginPassword || "")) {
      errorMessage = "Your master password is needed again for this step."
      resetEmailLoginSecondFactor()
      Qt.callLater(function() { presenter.focusField("loginPass") })
      return
    }
    errorMessage = ""
    isLoading = true
    // A prewarmed ordinary login cannot answer this; restart when it exits.
    if (loginProc.running) {
      deviceVerificationPending = true
      loginSubmitAfterPrewarmStop = false
      loginPrepareAfterPrewarmStop = false
      loginProc.running = false
      return
    }
    startDeviceVerificationLogin()
  }

  function startDeviceVerificationLogin() {
    deviceVerificationPending = false
    loginPrewarmSignature = ""
    loginAttemptHadCode = false
    loginAttemptMethod = login2faMethod
    // Before starting: the env binding and exit handler read it.
    deviceVerificationAttempt = true
    loginProc.command = Model.deviceVerificationLoginCommand(
      String(loginEmail || "").trim(), resolvedLoginServerUrl(), login2faMethod)
    loginProc.running = true
    loginSubmitted = true
    writeAuthPassword("login", loginPassword)
  }

  // A login waiting on an emailed challenge survives a close, within its
  // window and while the password is still held.
  function pendingSecondFactorLogin() {
    if (status !== "unauthenticated" || loginMethod !== "email") return false
    if (!show2faField && !showDeviceCodeField && !show2faMethodPicker) return false
    if (!String(loginPassword || "")) return false
    return Model.secondFactorWindowOpen(secondFactorStartedAt, Date.now())
  }

  // Re-point every view's login fields at the state (see syncLoginFields()).
  function syncLoginFieldsToState() {
    eachView(function(view) { view.syncSensitiveFields() })
  }

  // Closing on a challenge keeps the stage and password but drops the
  // half-typed code.
  function suspendPendingLogin() {
    login2faCode = ""
    loginDeviceCode = ""
    loginSubmitted = false
    isLoading = false
    syncLoginFieldsToState()
  }

  // What a stopped login owes its stopper. `mayScrub` is false when the run
  // that ended was itself a scrub.
  function resumeDeferredLogin(mayScrub) {
    if (deviceVerificationPending) {
      deviceVerificationPending = false
      Qt.callLater(startDeviceVerificationLogin)
    } else if (loginSubmitAfterPrewarmStop) {
      loginSubmitAfterPrewarmStop = false
      Qt.callLater(submitLogin)
    } else if (loginPrepareAfterPrewarmStop) {
      loginPrepareAfterPrewarmStop = false
      Qt.callLater(prepareEmailLogin)
    } else if (mayScrub) {
      clearProcessCollectorSoon(loginProc)
    }
  }

  function markSecondFactorStage() {
    secondFactorStartedAt = Date.now()
  }

  function reopenTwoFactorMethodPicker() {
    errorMessage = ""
    show2faField = false
    login2faCode = ""
    show2faMethodPicker = true
    markSecondFactorStage()
  }

  function emailLoginButtonText() {
    if (logoutCleanupFailed) return "Retry Logout Cleanup"
    if (logoutPending) return "Finishing logout..."
    if (isLoading) return show2faField ? "Verifying..." : "Logging in..."
    return show2faField ? "Verify & Unlock" : "Log In & Unlock"
  }

  function prepareEmailLogin() {
    if (logoutPending || !opened || status !== "unauthenticated" || loginMethod !== "email" || isLoading) return
    var email = String(loginEmail || "").trim()
    var serverUrl = resolvedLoginServerUrl()
    if (!email || Model.validateServerUrl(serverUrl)) return
    // `bw config server` changes bw's global state: only on explicit submit,
    // never on field focus.
    if (serverUrl) return

    var signature = emailLoginSignature()
    if (loginProc.running) {
      if (loginPrewarmSignature === signature) return
      loginPrepareAfterPrewarmStop = true
      loginProc.running = false
      return
    }

    loginPrepareAfterPrewarmStop = false
    loginPrewarmSignature = signature
    loginSubmitted = false
    deviceVerificationAttempt = false
    loginAttemptHadCode = String(login2faCode || "").trim().length > 0
    loginAttemptMethod = login2faMethod
    loginProc.command = Model.emailLoginPrewarmCommand(
      email, loginAttemptHadCode, serverUrl, login2faMethod)
    loginProc.running = true
  }

  function prepareUnlock() {
    if (!sshAuthSurfaceActive || status !== "locked" || unlockProc.running) return
    unlockSubmitted = false
    unlockProc.command = Model.unlockPrewarmCommand()
    unlockProc.running = true
  }

  function cancelAuthPrewarm() {
    authPasswordWriteTarget = ""
    authPasswordWriteValue = ""
    unlockSubmitted = false
    loginSubmitted = false
    loginSubmitAfterPrewarmStop = false
    loginPrepareAfterPrewarmStop = false
    loginPrewarmSignature = ""
    if (authPasswordWriterProc.running) authPasswordWriterProc.running = false
    if (unlockProc.running) unlockProc.running = false
    if (loginProc.running) loginProc.running = false
  }

  // Login credentials and challenge state, back to the first stage.
  function clearLoginAttempt() {
    loginPassword = ""
    loginClientId = ""
    loginClientSecret = ""
    login2faCode = ""
    show2faField = false
    loginDeviceVerification = false
    loginAttemptHadCode = false
    show2faMethodPicker = false
    login2faMethodConfirmed = false
    login2faMethod = rememberedTwoFactorMethod
    loginAttemptMethod = -1
    showDeviceCodeField = false
    loginDeviceCode = ""
    deviceVerificationAttempt = false
    deviceVerificationPending = false
    secondFactorStartedAt = 0
    loginPasswordRetryUsed = false
  }

  function abandonAuthSecrets() {
    // A terminal's unlock in flight is not the panel's to give up; it ends
    // with its answer (finishSecretTerminalRun()).
    var terminalUnlock = secretTerminalRun !== null
    if (!terminalUnlock) cancelEnvelopeUnlockJobs()
    masterPassword = ""
    // Also dropped when the panel closes; see dropVaultSecrets().
    rotationOldPassword = ""
    clearLoginAttempt()
    pinentryMasterName = ""
    if (!terminalUnlock) {
      forgetHeldPassword(pendingUnlockPassword)
      pendingUnlockPassword = ""
      releaseHeldPin()
      pendingUnlockFrom = ""
      authPasswordWriteValue = ""
      pinUnlockSubmitted = false
    }
    pinEntry = ""
    fingerprintAuthorized = false
    syncLoginFieldsToState()
  }

  function writeAuthPassword(channel, password) {
    authPasswordWriteTarget = channel
    authPasswordWriteValue = String(password === undefined || password === null ? "" : password)
    authPasswordWriterProc.command = Model.authPasswordWriteCommand(channel)
    authPasswordWriterProc.running = true
  }

  function onAuthPasswordWriterExited(exitCode) {
    var target = authPasswordWriteTarget
    authPasswordWriteTarget = ""
    authPasswordWriteValue = ""
    if (exitCode === 0) {
      loginPasswordRetryUsed = false
      return
    }
    if (!target) return

    if (target === "unlock") {
      var terminalRun = secretTerminalUnlockRun(pendingUnlockPassword)
      unlockSubmitted = false
      isUnlocking = false
      pinentryMasterName = ""
      forgetHeldPassword(pendingUnlockPassword)
      pendingUnlockPassword = ""
      if (unlockProc.running) unlockProc.running = false
      if (terminalRun) finishSecretTerminalRun(terminalRun, "failed")
      if (pendingUnlockFrom === "terminal") pendingUnlockFrom = ""
      errorMessage = "Could not deliver the password to Bitwarden. Please try again."
      Qt.callLater(prepareUnlock)
    } else if (target === "login") {
      loginSubmitted = false
      isLoading = false
      if (loginProc.running) loginProc.running = false
      // The writer gives up if bw has not opened the FIFO in time, which a cold
      // start can outrun. Retry once, like unlock does.
      if (!loginPasswordRetryUsed) {
        loginPasswordRetryUsed = true
        var retryDevice = deviceVerificationAttempt
        deviceVerificationAttempt = false
        Qt.callLater(retryDevice ? submitDeviceVerification : submitLogin)
        return
      }
      errorMessage = "Could not deliver the password to Bitwarden. Please try again."
    }
  }

  function submitLogin() {
    if (loginSubmitted) return
    errorMessage = ""
    if (logoutPending) {
      errorMessage = "Finishing logout. Please wait a moment."
      return
    }

    // Validated first: both branches send the master password here.
    var serverUrl = resolvedLoginServerUrl()
    var serverProblem = Model.validateServerUrl(serverUrl)
    if (serverProblem) {
      errorMessage = serverProblem
      return
    }

    if (loginMethod === "email") {
      var email = String(loginEmail || "").trim()
      var pass = String(loginPassword === undefined || loginPassword === null ? "" : loginPassword)
      if (!email) {
        errorMessage = "Email address is required"
        return
      }
      if (!pass) {
        errorMessage = "Master password is required"
        return
      }
      if (show2faMethodPicker) {
        errorMessage = "Choose a two-step method to continue."
        return
      }
      if (show2faField && !String(login2faCode || "").trim()) {
        errorMessage = "Two-step verification code is required"
        Qt.callLater(function() { presenter.focusField("code2fa") })
        return
      }

      isLoading = true
      deviceVerificationAttempt = false
      var signature = emailLoginSignature()
      if (loginProc.running && loginPrewarmSignature !== signature) {
        loginPrepareAfterPrewarmStop = false
        loginSubmitAfterPrewarmStop = true
        loginProc.running = false
        return
      }
      if (!loginProc.running) {
        loginPrewarmSignature = signature
        loginAttemptHadCode = login2faCode.trim().length > 0
        loginAttemptMethod = login2faMethod
        loginProc.command = Model.emailLoginPrewarmCommand(
          email, loginAttemptHadCode, serverUrl, login2faMethod)
        loginProc.running = true
      }
      loginSubmitted = true
      writeAuthPassword("login", pass)
    } else {
      var id = String(loginClientId || "").trim()
      var secret = String(loginClientSecret || "").trim()
      var pass2 = String(loginPassword === undefined || loginPassword === null ? "" : loginPassword)

      if (!id) {
        errorMessage = "API Client ID is required"
        return
      }
      if (!secret) {
        errorMessage = "API Client Secret is required"
        return
      }
      if (!pass2) {
        errorMessage = "Master password is required to unlock vault"
        return
      }

      isLoading = true
      if (loginProc.running) {
        loginPrepareAfterPrewarmStop = false
        loginSubmitAfterPrewarmStop = true
        loginProc.running = false
        return
      }
      // Client ID, client secret and password all travel in the environment.
      loginSubmitted = true
      loginPrewarmSignature = ""
      loginAttemptHadCode = false
      loginAttemptMethod = -1
      loginProc.command = Model.apiKeyLoginCommand(serverUrl)
      loginProc.running = true
    }
  }

  // Logs which branch each login exit took (`quickshell log -f | grep qs-bitwarden`).
  function logLogin(branch, out, err, exitCode) {
    console.log("qs-bitwarden login " + Model.loginDiagnostic(out, err, exitCode, branch))
  }

  function onLoginOutput(stdoutText, stderrText, exitCode) {
    isLoading = false
    loginPrewarmSignature = ""
    var out = String(stdoutText || "").trim()
    var err = String(stderrText || "").trim()
    var wasDeviceAttempt = deviceVerificationAttempt
    deviceVerificationAttempt = false

    // An interactive login's output is a prompt session; the detectors below
    // must not read it.
    if (wasDeviceAttempt && !(exitCode === 0 && out.length > 10)) {
      var detail = Model.sanitizeInteractiveStderr(err, loginDeviceCode)
      loginDeviceCode = ""
      loginDeviceVerification = true
      // A timeout (124) or inquirer out of input: bw wanted something only a
      // terminal can give.
      if (exitCode === 124 || Model.loginPromptRanOutOfInput(out, err)) {
        showDeviceCodeField = false
        logLogin("device-unanswerable", out, err, exitCode)
        errorMessage = "This login asked for something the panel could not answer. "
          + "Finish it in a terminal instead."
        return
      }
      logLogin("device-code-rejected", out, err, exitCode)
      showDeviceCodeField = true
      markSecondFactorStage()
      errorMessage = detail
        ? "Device verification failed: " + detail
        : "That verification code was not accepted. Use the newest email and try again."
      Qt.callLater(function() { presenter.focusField("deviceCode") })
      return
    }

    // This bw never loaded bw-login-code.js, so it refused the code's
    // placeholder before contacting the server. Passing the code as --code
    // would show it to every local user, so the terminal login takes it.
    if (loginAttemptHadCode && Model.loginCodeChannelMissing(out, err)) {
      // bw never opened the FIFO. Disarm the writer first, or its failure
      // retries the login and replaces this message.
      authPasswordWriteTarget = ""
      authPasswordWriteValue = ""
      if (authPasswordWriterProc.running) authPasswordWriterProc.running = false
      login2faCode = ""
      syncLoginFieldsToState()
      logLogin("code-channel-missing", out, err, exitCode)
      errorMessage = "This Bitwarden CLI cannot take the two-step code privately "
        + "(a standalone bw ignores the panel's preload). Use the terminal login."
      return
    }

    // Before the second-factor check, which matches the same sentence: a code
    // was sent and still "required" means new-device verification, which only
    // the terminal login can answer.
    if (Model.loginNeedsDeviceVerification(out, err, loginAttemptHadCode)) {
      resetEmailLoginSecondFactor()
      loginDeviceVerification = true
      showDeviceCodeField = true
      markSecondFactorStage()
      errorMessage = "Bitwarden needs to verify this device. Enter the code it emailed you."
      logLogin("device-verification", out, err, exitCode)
      Qt.callLater(function() { presenter.focusField("deviceCode") })
      return
    }

    // The account's two-step methods are all ones the CLI cannot do.
    if (Model.loginHasNoUsableProvider(out, err)) {
      resetEmailLoginSecondFactor()
      logLogin("no-usable-provider", out, err, exitCode)
      errorMessage = "This account's two-step method is one the Bitwarden CLI cannot use, "
        + "such as a passkey or Duo. Log in with an API key instead."
      return
    }

    // bw asks which two-step method to use; ask the user rather than guess.
    if (Model.loginNeedsMethodChoice(out, err)) {
      // A remembered (unconfirmed) method is the likeliest culprit: drop it
      // and retry untargeted. Only ever set -> unset, so no loop.
      if (Model.isTwoFactorMethod(loginAttemptMethod) && !login2faMethodConfirmed) {
        forgetTwoFactorMethod()
        login2faMethod = -1
        loginAttemptMethod = -1
        logLogin("method-stale-retry", out, err, exitCode)
        Qt.callLater(submitLogin)
        return
      }
      var rejectedMethod = login2faMethodConfirmed
        ? Model.twoFactorMethodLabel(loginAttemptMethod) : ""
      show2faField = false
      login2faCode = ""
      login2faMethod = -1
      login2faMethodConfirmed = false
      show2faMethodPicker = true
      markSecondFactorStage()
      errorMessage = rejectedMethod
        ? "Bitwarden does not have " + rejectedMethod + " set up for this account. "
          + "Choose another method."
        : "This account has more than one two-step method. Choose the one you use."
        logLogin("method-choice", out, err, exitCode)
      return
    }

    if (Model.loginNeedsSecondFactor(out, err)) {
      // Never send a code without its --method: without one bw sends a bare
      // password grant, and for Email the server issues a new code that
      // invalidates the typed one (seen with bw 2026.2.0). So ask for the
      // method once per account before collecting a code.
      if (!Model.isTwoFactorMethod(login2faMethod)) {
        show2faField = false
        login2faCode = ""
        show2faMethodPicker = true
        markSecondFactorStage()
        syncLoginFieldsToState()
        errorMessage = "Two-step verification is required. Choose the method this account uses."
        logLogin("second-factor-needs-method", out, err, exitCode)
        return
      }
      var secondFactorWasVisible = show2faField
      show2faMethodPicker = false
      show2faField = true
      markSecondFactorStage()
      logLogin("second-factor", out, err, exitCode)
      errorMessage = secondFactorWasVisible
        ? "That two-step verification code was not accepted. Please try again."
        : "Two-step verification is required. Enter your code to continue."
      Qt.callLater(function() { presenter.focusField("code2fa") })
      return
    }

    if (exitCode === 0 && out.length > 10) {
      rememberTwoFactorMethod(login2faMethod)
      // Typed and accepted by `bw`: the stored password for a fresh login
      // (storeAcceptedMasterPassword()).
      pendingUnlockPassword = String(loginPassword || "")
      pendingUnlockFrom = ""
      loginPassword = ""
      login2faCode = ""
      logLogin("success", out, err, exitCode)
      onUnlockSuccess(out)
      return
    }

    if (err) {
      logLogin("bw-error", out, err, exitCode)
      errorMessage = Model.sanitizeInteractiveStderr(err, "") || "Login failed. Please check your credentials."
    } else if (exitCode !== 0) {
      logLogin("failed-no-stderr", out, err, exitCode)
      errorMessage = "Login failed. Please check your credentials."
    } else {
      // A clean exit with no output: say so rather than fail silently later.
      logLogin("clean-exit-no-session", out, err, exitCode)
      errorMessage = "Bitwarden reported no error but returned no session. "
        + "Please try again, or use the terminal login."
    }
  }

  function launchTerminalLogin() {
    if (logoutPending) {
      errorMessage = "Finishing logout. Please wait a moment."
      return
    }
    // The panel knows login vs unlock, sparing the terminal a `bw status`.
    var mode = (status === "locked") ? "unlock" : "login"
    var serverUrl = mode === "login" ? resolvedLoginServerUrl() : ""
    var serverProblem = Model.validateServerUrl(serverUrl)
    if (serverProblem) {
      errorMessage = serverProblem
      return
    }
    close()
    // Opens the window in which a handed-over session key is accepted. See
    // refreshStatus().
    terminalLoginStartedAt = Date.now()
    Quickshell.execDetached({ command: Model.terminalLoginCommand(mode, serverUrl, activeSlot),
      environment: Model.withoutCompileCache({}) })
  }

  // Signs the active account out and forgets it; other accounts keep their
  // sign-ins and quick-unlock methods.
  function logoutAccount() {
    if (logoutPending) return
    addingAccount = false
    slotBeforeAdd = ""
    logoutPending = true
    logoutCliDone = false
    logoutCredentialsDone = false
    logoutExitCode = 0
    logoutCredentialsExitCode = 0
    terminalLoginStartedAt = 0
    lockVault()
    // Logout also drops the public projection, so a new account inherits none.
    applySshAgentLifecycle("logout")
    forgetStoredCredentials()
    pendingUnlockPassword = ""
    logoutProc.command = Model.logoutCommand()
    logoutProc.running = true
    status = "unauthenticated"
    currentScreen = "login"
    userEmail = ""
  }

  function onLogoutCliFinished(exitCode) {
    if (!logoutPending) return
    logoutExitCode = exitCode
    logoutCliDone = true
    finishLogoutIfReady()
  }

  function onLogoutCredentialsFinished(exitCode) {
    if (!logoutPending) return
    logoutCredentialsExitCode = exitCode
    logoutCredentialsDone = true
    finishLogoutIfReady()
  }

  function finishLogoutIfReady() {
    if (!logoutPending || !logoutCliDone || !logoutCredentialsDone) return
    if (logoutCredentialsExitCode !== 0) {
      errorMessage = "Could not clear stored credentials. Retry logout cleanup before signing in."
      return
    }
    logoutPending = false
    status = "unauthenticated"
    currentScreen = "login"
    var email = String(Model.registryAccount(accountRegistry, activeSlot)
      ? Model.registryAccount(accountRegistry, activeSlot).email : "")
    var movedOn = moveOffRemovedAccount(activeSlot)
    if (logoutExitCode === 0) flashNotification(movedOn && email ? "Logged out of " + email : "Logged out")
    else errorMessage = "Bitwarden logout did not complete cleanly. Please try again."
    focusAppropriateField()
  }

  function retryLogoutCleanup() {
    if (!logoutCleanupFailed) return
    errorMessage = ""
    logoutCredentialsDone = false
    logoutCredentialsExitCode = 0
    requestAllCredentialClear()
  }

  // Turning it off removes the one already stored; only a lock did before.
  onRememberSessionChanged: {
    if (!started || !accountsLoaded || rememberSession) return
    sessionStorePending = false
    requestSessionCredentialClear()
  }

  function storeCurrentSession() {
    if (logoutPending) {
      sessionStorePending = false
      return
    }
    if (!rememberSession || !session) {
      sessionStorePending = false
      return
    }
    if (keyringStoreProc.running || keyringClearProc.running) {
      sessionStorePending = true
      return
    }
    sessionStorePending = false
    beginEpochOperation("sessionStore")
    sessionStoreSlot = activeSlot
    keyringStoreProc.command = Model.keyringStoreCommand(activeSlot)
    keyringStoreProc.running = true
  }

  function onSessionStored(exitCode) {
    if (epochOperationIsStale("sessionStore") || status !== "unlocked" || !session) {
      sessionStorePending = rememberSession && status === "unlocked" && !!session
      // The account it was written for, which may no longer be active.
      requestSessionCredentialClear(sessionStoreSlot)
      return
    }
    sessionStorePending = false
    if (exitCode !== 0) {
      console.warn("qs-bitwarden-cli: could not store session in keyring (exit " + exitCode + ")")
    }
  }

  // Runs the next clear or store that waited behind the keyring processes.
  function pumpSessionKeyring() {
    if (keyringClearProc.running || keyringStoreProc.running) return
    if (sessionClearSlots.length > 0) {
      var waiting = sessionClearSlots.slice()
      var next = waiting.shift()
      sessionClearSlots = waiting
      requestSessionCredentialClear(next)
      return
    }
    if (sessionStorePending) storeCurrentSession()
  }

  // `slot` defaults to the active account's. `attempt` is internal (the
  // retry in onSessionClearExited()).
  function requestSessionCredentialClear(slot, attempt) {
    var target = Model.isAccountSlot(slot) ? slot : activeSlot
    if (keyringClearProc.running) {
      if (sessionClearSlots.indexOf(target) === -1) sessionClearSlots = sessionClearSlots.concat([target])
      return
    }
    sessionClearRun = { slot: target, attempt: attempt || 1 }
    keyringClearProc.command = Model.keyringClearCommand(target)
    keyringClearProc.running = true
  }

  // The clear exits non-zero only if the entry is still there (see
  // keyringClearCommand() in BitwardenModel.js). It used to be ignored,
  // leaving a live session key behind a lock without a word: retry once,
  // then say so.
  property var sessionClearRun: null

  function onSessionClearExited(exitCode) {
    var run = sessionClearRun
    if (run && exitCode !== 0 && run.attempt < 2) {
      Qt.callLater(function() { root.requestSessionCredentialClear(run.slot, run.attempt + 1) })
      return
    }
    sessionClearRun = null
    if (run && exitCode !== 0) {
      console.warn("qs-bitwarden-cli: the remembered session is still in the keyring after two clears (exit "
        + exitCode + ")")
      errorMessage = "Could not remove the remembered session from the OS keyring. "
        + "Lock again to retry; after a reboot it is refused either way."
    }
    maybeAckSleep()
  }

  function requestPinCredentialClear() {
    if (keyringClearPinProc.running) {
      pinClearPending = true
      return
    }
    pinClearPending = false
    keyringClearPinProc.running = true
  }

  function requestMasterCredentialClear() {
    if (keyringClearMasterProc.running) {
      masterClearPending = true
      return
    }
    masterClearPending = false
    keyringClearMasterProc.running = true
  }

  function credentialStoresRunning() {
    return keyringStoreProc.running || envelopeProc.running
  }

  function requestAllCredentialClear() {
    if (keyringClearAllProc.running) {
      allCredentialsClearPending = true
      return
    }
    // A store still running could recreate the credential after this clear;
    // logout waits for every writer, then sweeps. A writer's exit handler
    // asks again, but the Process can still read as running then, so a
    // timer keeps asking until it does not.
    if (credentialStoresRunning()) {
      allCredentialsClearPending = true
      credentialClearRetry.restart()
      return
    }
    allCredentialsClearPending = false
    keyringClearAllProc.running = true
  }

  // Logout clears every keyring entry the plugin writes, unconditionally:
  // flags like fingerprintStored reflect settings, not the keyring (see
  // keyringClearAllCommand()).
  function forgetStoredCredentials() {
    dropEnvelopeState()
    requestAllCredentialClear()
    // Learned suggestions are this account's data too (a plain file).
    associationsEpoch += 1
    pendingAssociationsJson = ""
    associationsWritePending = false
    if (associationsWriteProc.running) {
      associationsClearPending = true
      associationsWriteProc.running = false
    } else {
      associationsClearPending = false
      associationsClearProc.running = true
    }
    associations = Model.emptyAssociations()
    clearContextMatch()
    activeWindowData = null
    cancelFingerprintUnlock()
    fingerprintStored = false
    fingerprintMessage = ""
    fingerprintError = ""
    fidoUnlocker.reset()
    pinConfigured = false
    pinEntry = ""
    pinAttempts = 0
    pinError = ""
    pinUnlockError = ""
    if (pinUnlock && !otherAccountsExist()) writeSetting("pinUnlock", false, "bool")
  }

  // The quick-unlock settings are shared by every account; each account's own
  // envelope says which it has. Only a sole account turns a setting off.
  function otherAccountsExist() {
    for (var i = 0; i < accountRegistry.accounts.length; i++) {
      if (accountRegistry.accounts[i].slot !== activeSlot) return true
    }
    return false
  }

  // Process environments
  // -------------------------------------------------------------------------

  // Secrets reach processes in the environment or on stdin, never argv.

  // BW_SESSION rather than --session keeps the token out of argv. Every `bw`
  // runs in the active account's data directory (accountAppDataEnv()).
  // Read once: the shell's own NODE_OPTIONS plus the early-exit preload.
  readonly property string bwNodeOptions: Model.bwNodeOptions(sshAgentPluginDir, Quickshell.env("NODE_OPTIONS"))

  // Node's compile cache for `bw`, with the `bwCompileCache` setting on: the
  // directory the last check printed once it had passed it
  // (Model.bwCompileCacheCommand()). "" with the setting off, while a check
  // is running and after one that failed, and `bw` then starts with no cache.
  readonly property string bwCompileCacheHome: Model.bwCompileCacheHome(
    Quickshell.env("XDG_CACHE_HOME") || "", Quickshell.env("HOME") || "")
  property string bwCompileCacheDir: ""
  // "off", "pending", "accepted" or "refused": what the last check came to.
  property string bwCompileCacheState: "off"
  // Moves with every question put to the check, so an answer to an earlier
  // one (the setting since turned off, or asked again) is not taken.
  property int bwCompileCacheProbeSeq: 0

  // The directory is checked when the shell starts with the setting on, when
  // the setting is turned on, and every time the vault becomes unlocked
  // (onStatusChanged), whichever way it was opened. A new check withdraws
  // the last one's directory until it has answered, so the first reads of an
  // opening run without the cache. Nothing is remembered from one check to
  // the next but the directory itself, and between checks the directory is
  // not looked at again (see docs/development.md). A `bw` that is given the
  // master password, or a login's credentials, never gets the cache
  // (bwSecretEnv()).
  onBwCompileCacheChanged: probeBwCompileCache()

  function probeBwCompileCache() {
    bwCompileCacheDir = ""
    bwCompileCacheProbeSeq += 1
    if (!started || !bwCompileCache || bwCompileCacheHome === "") {
      bwCompileCacheState = bwCompileCache && started ? "refused" : "off"
      return
    }
    bwCompileCacheState = "pending"
    startBwCompileCacheProbe()
  }

  // Also run later, from the exit of a check that answered an earlier
  // question: so it starts nothing (and so makes no directory) unless the
  // setting is on and a question is still open, and what it starts answers
  // the newest one.
  function startBwCompileCacheProbe() {
    if (!bwCompileCache || bwCompileCacheState !== "pending" || bwCompileCacheProc.running) return
    bwCompileCacheProc.probeSeq = bwCompileCacheProbeSeq
    bwCompileCacheProc.running = true
  }

  function onBwCompileCacheProbed(seq, exitCode, output) {
    if (seq !== bwCompileCacheProbeSeq) {
      Qt.callLater(startBwCompileCacheProbe)
      return
    }
    if (!bwCompileCache || bwCompileCacheState !== "pending") return
    bwCompileCacheDir = Model.bwCompileCacheAccepted(exitCode, output)
    bwCompileCacheState = bwCompileCacheDir !== "" ? "accepted" : "refused"
    if (bwCompileCacheDir === "") {
      console.warn("qs-bitwarden-cli: the compile cache directory did not pass its check (exit " + exitCode + "); bw runs without it")
    }
  }

  // NODE_COMPILE_CACHE for a `bw`: the accepted directory, or null, which
  // removes one the shell inherited (Process and the vault helper both unset
  // a null). The setting is read here too: off wins whatever was accepted.
  function bwCompileCacheEnvValue() {
    return bwCompileCache && bwCompileCacheDir !== "" ? bwCompileCacheDir : null
  }

  // Called for every VaultProcess as it is handed to the vault helper
  // (vaultStart()) and again as it starts here instead
  // (VaultProcess.launchLocal()): an environment may have been built some
  // time before (a queued lock or envelope job, a run that waited for the
  // helper), so a directory it names is replaced, in place, by what holds
  // now. One with the variable removed keeps it removed.
  function bwEnvAtStart(env) {
    var name = Model.bwCompileCacheEnvVar()
    if (env && env[name] !== undefined && env[name] !== null) env[name] = bwCompileCacheEnvValue()
    return env
  }

  // For a `bw` that is given the master password or a login's credentials
  // (unlock and the process waiting for it, every login, the password
  // check): never the cache, whatever was accepted.
  function bwSecretEnv(extra) {
    return Model.withoutCompileCache(bwEnv(extra))
  }

  // No session here: a VaultProcess adds it (vaultStart()).
  function bwEnv(extra) {
    var env = accountAppDataEnv()
    if (bwNodeOptions) env.NODE_OPTIONS = bwNodeOptions
    env[Model.bwCompileCacheEnvVar()] = bwCompileCacheEnvValue()
    if (extra) for (var k in extra) env[k] = extra[k]
    return env
  }

  // Credentials in the environment, never argv: BW_PASSWORD (read from the
  // FIFO by password flows), BW_CLIENTID and BW_CLIENTSECRET for API login.
  // Read as a binding by loginProc and unlockProc.
  function authEnv(password, clientId, clientSecret, code) {
    var env = bwSecretEnv()
    env[Model.noInteractionEnvVar()] = "true"
    if (password) env[Model.passwordEnvVar()] = String(password)
    if (clientId) env[Model.clientIdEnvVar()] = String(clientId)
    if (clientSecret) env[Model.clientSecretEnvVar()] = String(clientSecret)
    // Read by bw-login-code.js, never expanded into argv; see TWOFACTOR_CODE_ENV.
    if (code) env[Model.twoFactorCodeEnvVar()] = String(code)
    return env
  }

  function loginProcessEnv() {
    if (loginMethod === "apikey") {
      // A live Process binding: only carry the API fields once a login starts.
      if (!loginSubmitted) return authEnv("", "", "", "")
      return authEnv(loginPassword,
                     String(loginClientId || "").trim(),
                     String(loginClientSecret || "").trim(),
                     String(login2faCode || "").trim())
    }
    // The one login allowed to prompt: BW_NOINTERACTION omitted (so not
    // authEnv()), and the code set for the command's printf.
    if (deviceVerificationAttempt) {
      var deviceEnv = bwSecretEnv()
      deviceEnv[Model.deviceCodeEnvVar()] = String(loginDeviceCode || "").trim()
      return deviceEnv
    }
    // The password arrives via the FIFO writer, not this long-lived process.
    return authEnv("", "", "", String(login2faCode || "").trim())
  }

  function itemEnv() {
    var e = {}
    e[Model.itemEnvVar()] = String(itemPayloadJson || "")
    // A rotation's new password, by reference: the helper fills it in.
    if (rotationSaveRef) e[Model.rotationPasswordEnvVar()] = rotationSaveRef
    return bwEnv(e)
  }

  function folderEnv() {
    var e = {}
    e[Model.folderEnvVar()] = Model.folderPayload(newFolderName)
    return bwEnv(e)
  }

  function sendEnv(json) {
    var e = {}
    e[Model.sendEnvVar()] = String(json || "")
    return bwEnv(e)
  }

  function pinEnv(pin) {
    var env = {}
    env[Model.pinEnvVar()] = String(pin || "")
    return env
  }

  // -------------------------------------------------------------------------
  // Bitwarden Send
  // -------------------------------------------------------------------------

  function openSends() {
    closeFilterGroup()
    sendMode = "list"
    sendError = ""
    sendIndex = 0
    currentScreen = "sends"
    loadSends()
  }

  function loadSends() {
    if (!session) return
    sendsLoading = true
    startVaultRead("sends", listSendsProc, function() {
      listSendsProc.command = Model.listSendsCommand()
      listSendsProc.running = true
    })
  }

  function onSendsLoaded(raw) {
    sendsLoading = false
    if (vaultReadIsStale("sends")) return
    sends = Model.parseSends(raw)
    if (sendIndex >= sends.length) sendIndex = Math.max(0, sends.length - 1)
  }

  // Asks before anything is read. `mode` (a Model.shareSendOptions() id)
  // narrows the question to that one choice. Only for the open item.
  function prepareShareViaSend(item, mode) {
    cancelShareViaSend()
    if (status !== "unlocked" || currentScreen !== "detail" || !item || !detailItem
        || String(detailItem.id) !== String(item.id)) return
    var options = Model.shareSendOptions(detailItem).filter(function(o) { return !mode || o.id === mode })
    if (options.length === 0) return
    showDeleteConfirm = false
    pendingShare = { id: String(detailItem.id), name: String(detailItem.name || ""), options: options }
  }

  function cancelShareViaSend() {
    shareToken += 1
    pendingShare = null
  }

  // The confirmation: the re-prompt if the item asks for it, then the reads.
  function confirmShareViaSend(mode) {
    var share = pendingShare
    if (!share) return
    var option = share.options.filter(function(o) { return o.id === mode })[0]
    if (!option) return
    var item = detailItem
    if (!item || String(item.id) !== share.id) { cancelShareViaSend(); return }
    if (sendBusy || vaultProcBusy(createSendProc)) {
      errorMessage = "Still creating the last Send -- one moment"
      return
    }
    cancelShareViaSend()
    var token = shareToken
    withReprompt(item, function() { root.readShareSecrets(share.id, option, token) })
  }

  function shareStillWanted(id, token, epoch) {
    return token === shareToken && epoch === vaultEpoch && status === "unlocked" && currentScreen === "detail"
      && detailItem !== null && String(detailItem.id) === id && repromptSatisfied(detailItem)
  }

  // Exactly the chosen option's secrets, from the helper when it holds the
  // item, else from the detail. Any one missing makes no draft.
  function readShareSecrets(id, option, token) {
    var epoch = vaultEpoch
    if (!shareStillWanted(id, token, epoch)) return
    var secrets = ({})
    var held = helperRow(id) !== null
    var failed = function() { root.errorMessage = "Could not read this value" }
    var next = function(i) {
      if (i >= option.keys.length) {
        root.openShareDraft(Model.buildItemSendDraft(root.detailItem, secrets, option.id))
        return
      }
      var key = option.keys[i]
      var take = function(value) {
        if (!value) { failed(); return }
        secrets[key] = String(value)
        next(i + 1)
      }
      if (!held) {
        take(root.detailItem.secretsWithheld ? null : Model.detailSecretValue(root.detailItem, key))
        return
      }
      root.vaultQuery("field", { id: id, field: key }, function(ok, value) {
        if (root.shareStillWanted(id, token, epoch)) take(ok ? value : null)
      })
    }
    next(0)
  }

  // The Send form, filled in for review. Nothing is sent until Create.
  function openShareDraft(draft) {
    if (!draft) {
      errorMessage = "Nothing to share from this item"
      return
    }
    openSends()
    beginCreateSend()
    var defaults = Model.shareSendDefaults()
    shareDraftActive = true
    sendFormName = draft.name
    sendFormText = draft.text
    sendFormHidden = defaults.hidden
    sendFormDays = defaults.days
    sendFormMaxAccess = defaults.maxAccess
  }

  function discardShareDraft() {
    if (!shareDraftActive) return
    shareDraftActive = false
    sendFormName = ""
    sendFormText = ""
    sendFormPassword = ""
    sendError = ""
    sendMode = "list"
  }

  function clearShareState() {
    cancelShareViaSend()
    discardShareDraft()
  }

  function beginCreateSend() {
    sendFormName = ""
    sendFormText = ""
    sendFormHidden = false
    sendFormDays = 7
    sendFormMaxAccess = 0
    sendFormPassword = ""
    sendError = ""
    sendMode = "create"
    Qt.callLater(function() { presenter.focusField("sendName") })
  }

  function submitCreateSend() {
    if (!String(sendFormText || "").trim()) {
      sendError = "Nothing to send -- enter some text"
      return
    }
    // One from before a lock may still hold the process; its exit would
    // answer for this one (as for a save, saveItemForm()).
    if (vaultProcBusy(createSendProc)) {
      sendError = "Still creating the last Send -- one moment"
      return
    }
    sendError = ""
    sendBusy = true
    sendPayloadJson = JSON.stringify(Model.buildSendPayload(
      sendFormName, sendFormText, sendFormHidden,
      sendFormDays, sendFormMaxAccess, sendFormPassword, ""))
    beginVaultRead("sendCreate")
    createSendProc.command = Model.createSendCommand()
    createSendProc.running = true
  }

  function onSendCreated(exitCode, stdoutText, stderrText) {
    sendBusy = false
    sendPayloadJson = ""
    if (vaultReadIsStale("sendCreate")) return
    if (exitCode !== 0) {
      sendError = String(stderrText || "").trim() || "Could not create the Send"
      return
    }
    // Copy the new Send's link straight away.
    var created = null
    try { created = JSON.parse(stdoutText) } catch (e) { created = null }
    var url = created && created.accessUrl ? String(created.accessUrl) : String(stdoutText || "").trim()
    if (url) {
      copyToClipboard(url, "Send link")
    } else {
      flashNotification("Send created")
    }
    sendFormText = ""
    sendFormPassword = ""
    sendMode = "list"
    loadSends()
  }

  function copySendLink(send) {
    if (!send || !send.accessUrl) return
    copyToClipboard(send.accessUrl, "Send link")
  }

  function deleteSend(send) {
    if (!send || !send.id) return
    if (vaultProcBusy(deleteSendProc)) {
      sendError = "Still deleting the last Send -- one moment"
      return
    }
    sendError = ""
    sendBusy = true
    beginVaultRead("sendDelete")
    deleteSendProc.command = Model.deleteSendCommand(send.id)
    deleteSendProc.running = true
  }

  function onSendDeleted(exitCode) {
    sendBusy = false
    if (vaultReadIsStale("sendDelete")) return
    if (exitCode !== 0) {
      sendError = "Could not delete the Send"
      return
    }
    flashNotification("Send deleted")
    loadSends()
  }

  function moveSendCursor(delta) {
    if (sends.length === 0) return
    sendIndex = Math.max(0, Math.min(sends.length - 1, sendIndex + delta))
  }

  // -------------------------------------------------------------------------
  // Generator
  // -------------------------------------------------------------------------

  // From the header on any screen, or from the item form's Generate button
  // (which wants the value back).
  function openGenerator() {
    closeFilterGroup()
    generatorReturnScreen = (currentScreen === "edit" || currentScreen === "watchtower") ? currentScreen : "main"
    screenBeforeSettings = "main"
    currentScreen = "generator"
    restoreGeneratorOptions()
    // The form wants a fresh value; a standalone visit keeps the last one.
    // A rotation starts with none (startRotation()).
    if (generatorFeedsForm || !genValue) regenerate()
  }

  function closeGenerator() {
    var toForm = generatorFeedsForm
    if (genOptsSaveTimer.running) {
      genOptsSaveTimer.stop()
      saveGeneratorOptions()
    }
    currentScreen = generatorReturnScreen
    generatorReturnScreen = "main"
    // Land back on the field the trip was about, filled in or not.
    if (toForm) Qt.callLater(function() { presenter.focusField("formPass") })
  }

  // Put the value in the caller's field and return to it.
  function useGeneratedPassword() {
    if (!generatorFeedsForm || genBusy || !genValue) return
    formPassword = genValue
    // Shown, since it goes into a form still being filled in.
    formPasswordRevealed = true
    closeGenerator()
    flashNotification("Generated password filled in")
  }

  // `bw serve` (~2 ms per request) is started on first use; `bw generate`
  // (~2.9 s) is the fallback.
  function generatorOptionsSignature() {
    return JSON.stringify(Model.normalizeGeneratorOptions(genOpts))
  }

  function regenerate() {
    if (generateCliStopping) {
      genBusy = true
      genRegeneratePending = true
      return
    }
    if (genBusy) {
      genRegeneratePending = true
      return
    }
    genBusy = true
    genRegeneratePending = false
    genRequestSignature = generatorOptionsSignature()
    beginVaultRead("generator")
    if (generateServeReady) {
      requestGeneratedValue()
      return
    }
    startGeneratorServe()
    // A starting server will drive the request itself.
    if (!generateServeStarting) regenerateViaCli()
  }

  function regenerateViaCli() {
    genBusy = true
    genRegeneratePending = false
    genRequestSignature = generatorOptionsSignature()
    generateProc.command = Model.generateCommand(genOpts)
    generateProc.running = true
  }

  // No session in its environment, so it holds a locked vault. The account's
  // own data directory stays: bw refuses to serve while logged out (checked
  // with bw 2026.2.0), so an empty private one cannot be used; the private
  // socket (Model.generateServeCommand()) is what keeps other users out.
  function generatorServeEnv() {
    var env = accountAppDataEnv()
    env[Model.sessionEnvVar()] = null
    env[Model.noInteractionEnvVar()] = "true"
    env[Model.bwCompileCacheEnvVar()] = bwCompileCacheEnvValue()
    return env
  }

  // A 200 does not prove the answer is ours, so the socket must be silent
  // before our server takes it; otherwise the CLI is used. The socket lives in
  // the private runtime directory, so only this user could be answering there.
  function startGeneratorServe() {
    if (generateServeReady || generateServeStarting || generateServeFailed) return
    generateServeStarting = true
    probeGeneratorPort()
  }

  // Generator requests go through a capped curl child, not XMLHttpRequest
  // (which buffers unbounded responses in the shell). `done(exitCode, stdout,
  // stderr)`.
  property var generateServeRequestCallback: null

  function generatorRequest(opts, done) {
    if (generateServeRequestStopping || generateServeRequestProc.running) {
      generateServeRequestPending = true
      generateServeRequestPendingOptions = opts
      generateServeRequestPendingCallback = done
      return
    }
    generateServeRequestCallback = done
    generateServeRequestProc.command = Model.generateServeRequestCommand(opts)
    generateServeRequestProc.running = true
  }

  function resumePendingGeneratorRequest() {
    if (!generateServeRequestPending) return false
    var pendingOptions = generateServeRequestPendingOptions
    var pendingCallback = generateServeRequestPendingCallback
    generateServeRequestPending = false
    generateServeRequestPendingOptions = null
    generateServeRequestPendingCallback = null
    Qt.callLater(function() {
      if (root.opened && root.currentScreen === "generator")
        root.generatorRequest(pendingOptions, pendingCallback)
    })
    return true
  }

  function probeGeneratorPort() {
    generatorRequest(null, function(exitCode, stdout, stderr) {
      if (Model.generatorProbeIsForeign(exitCode, stdout)) {
        root.generateServeStarting = false
        root.generateServeFailed = true
        if (root.genBusy) root.regenerateViaCli()
        return
      }
      // Screen closed mid-probe: do not start a server nobody is looking at.
      if (root.currentScreen !== "generator") {
        root.generateServeStarting = false
        return
      }
      generateServeProc.running = true
      generateServePoll.attempts = 0
      generateServePoll.restart()
    })
  }

  function stopGeneratorServe() {
    var cancelCliGeneration = genBusy && generateProc.running
    generateServePoll.stop()
    generateServeStarting = false
    generateServeReady = false
    // A deliberate shutdown: the next visit may start one again.
    generateServeFailed = false
    genBusy = false
    genRegeneratePending = false
    genRequestSignature = ""
    generateServeRequestPending = false
    generateServeRequestPendingOptions = null
    generateServeRequestPendingCallback = null
    if (generateServeRequestProc.running
        && !Model.isScrubCommand(generateServeRequestProc.command)) {
      generateServeRequestCallback = null
      generateServeRequestStopping = true
      generateServeRequestProc.running = false
    }
    if (cancelCliGeneration) {
      generateCliStopping = true
      generateProc.running = false
    }
    if (generateServeProc.running) {
      generateServeStopping = true
      generateServeProc.running = false
    }
  }

  // Poll until the server answers (binding takes a couple of seconds).
  function pollGeneratorServe() {
    if (generateServeRequestProc.running) return
    generatorRequest(root.genOpts, function(exitCode, stdout, stderr) {
      if (exitCode !== 0) return
      var value = Model.parseServeGenerated(stdout)
      if (!value) return
      root.generateServeStarting = false
      root.generateServeReady = true
      generateServePoll.stop()
      root.onGenerated(value, 0)
    })
  }

  function requestGeneratedValue() {
    generatorRequest(root.genOpts, function(exitCode, stdout, stderr) {
      var value = exitCode === 0 ? Model.parseServeGenerated(stdout) : ""
      if (value) {
        root.onGenerated(value, 0)
        return
      }
      // Gone or misbehaving: fall back and stop trusting it.
      root.generateServeReady = false
      root.regenerateViaCli()
    })
  }

  function onGenerated(text, exitCode) {
    if (vaultReadIsStale("generator")) {
      genBusy = false
      genRegeneratePending = false
      return
    }
    if (genRegeneratePending || genRequestSignature !== generatorOptionsSignature()) {
      genBusy = false
      genRegeneratePending = false
      regenerate()
      return
    }
    genBusy = false
    var v = String(text || "").trim()
    if (exitCode !== 0 || !v) {
      errorMessage = "Could not generate with these options"
      return
    }
    genValue = v
  }

  // Every control changes options here: normalise and regenerate.
  function setGenOpt(key, value) {
    restoreGeneratorOptions()
    var next = {}
    for (var k in genOpts) next[k] = genOpts[k]
    next[key] = value
    genOpts = Model.normalizeGeneratorOptions(next)
    genOptsRetries = 0
    genOptsSaveTimer.restart()
    regenerate()
  }

  // Once per service: after that the options in memory are the newer ones.
  function restoreGeneratorOptions() {
    if (genOptsRestored) return
    genOptsRestored = true
    genOpts = Model.restoreGeneratorOptions(setting("generatorOptions", null))
    genOptsSaved = JSON.stringify(Model.generatorOptionsToStore(genOpts))
  }

  // The options only, never a generated value; no "Saved" flash.
  function saveGeneratorOptions() {
    var stored = Model.generatorOptionsToStore(genOpts)
    if (JSON.stringify(stored) === genOptsSaved) return
    if (genOptsWriteProc.running) {
      genOptsWritePending = true
      return
    }
    genOptsSaved = JSON.stringify(stored)
    genOptsWriteProc.command = Model.settingWriteCommand("generatorOptions", stored, "json")
    genOptsWriteProc.running = true
  }

  function copyGenerated() {
    if (genBusy || !genValue) return
    // During a rotation the website may take this copy too: it is the
    // accept, copied and saved as Copy, Save & Open Site's is.
    if (rotationActive && !generatorFeedsForm) {
      acceptRotationPassword(false)
      return
    }
    copyToClipboard(genValue, genOpts.type === "passphrase" ? "Passphrase" : "Password")
  }

  // -------------------------------------------------------------------------
  // Watchtower: vault health, the breach check, guided rotation
  // -------------------------------------------------------------------------
  //
  // The audit runs in the vault helper (its `audit` request), which answers
  // with item ids and findings only; a vault held in the shell is audited by
  // Model.auditItems(). Nothing here holds a password or a hash of one: the
  // report, the breach marks and the rotation session are ids, names and
  // counts. All of it goes with a lock, logout or account switch
  // (dropVaultSecrets()).

  // The parsed report (Model.parseAuditReport()), null until one is run.
  property var watchtowerReport: null
  property bool watchtowerBusy: false
  property string watchtowerError: ""
  // The tab: an id of Model.watchtowerFilters().
  property string watchtowerFilter: "all"
  // { itemId: times seen } from the breach check.
  property var watchtowerBreached: ({})
  readonly property var watchtowerRows: watchtowerReport
    ? Model.watchtowerRows(watchtowerReport, items, watchtowerBreached, watchtowerFilter) : []
  readonly property var watchtowerCounts: watchtowerReport
    ? Model.watchtowerCounts(watchtowerReport, items, watchtowerBreached) : ({})

  function openWatchtower() {
    if (status !== "unlocked") return
    closeFilterGroup()
    currentScreen = "watchtower"
    runAudit()
  }

  function setWatchtowerFilter(id) {
    watchtowerFilter = String(id || "all")
  }

  // Held items' rawObject: the whole item, password included, only while the
  // vault is held in the shell (no helper).
  function shellHeldItems() {
    var out = []
    for (var i = 0; i < items.length; i++) {
      if (items[i] && items[i].rawObject) out.push(items[i].rawObject)
    }
    return out
  }

  // A helper that does not say it audits answers an `audit` with an error
  // that names no request, so it is not asked.
  readonly property string watchtowerHelperTooOld:
    "This vault helper cannot run the health check. Update or rebuild the plugin's helper, then restart the shell."

  function runAudit() {
    if (status !== "unlocked") return
    watchtowerError = ""
    if (vaultHelperActive) {
      if (!vaultHelperAudit) {
        watchtowerReport = null
        watchtowerError = watchtowerHelperTooOld
        return
      }
      var epoch = vaultEpoch
      watchtowerBusy = true
      vaultQuery("audit", {}, function(ok, value) {
        if (epoch !== root.vaultEpoch) return
        root.watchtowerBusy = false
        var report = ok ? Model.parseAuditReport(value) : null
        if (report) root.watchtowerReport = report
        else root.watchtowerError = "The vault health check failed. Try again."
      })
      return
    }
    watchtowerReport = Model.parseAuditReport(Model.auditItems(shellHeldItems(), Model.auditToday(Date.now())))
  }

  // --- the breach check (Have I Been Pwned, k-anonymity) ---------------------
  //
  // Started only by the user, from the Watchtower screen. Only the first five
  // hex digits of each password's SHA-1 leave the machine, with padding asked
  // for; the full hashes are compared in the helper (breachMatch).

  property bool breachBusy: false
  // Whether a check has finished since the vault opened (the Breached tab).
  property bool breachRan: false
  property int breachChecked: 0
  property int breachTotal: 0
  property int breachFailed: 0
  property string breachError: ""
  // Prefixes still to fetch, and the batch being fetched: five hex digits
  // each, nothing that ties one to an item.
  property var breachPending: []
  property var breachAsked: []
  // Moves on every start and cancel; an answer for an older run is dropped.
  property int breachRunSeq: 0
  // The next batch waits for the last fetch's process to stop
  // (onBreachProcStopped()): set running while it still runs, it would not
  // start again.
  property bool breachStartOwed: false

  function startBreachCheck() {
    // A cancelled fetch still ending would answer for the new one.
    if (status !== "unlocked" || breachBusy || breachProc.running) return
    breachRunSeq += 1
    var run = breachRunSeq
    var epoch = vaultEpoch
    breachError = ""
    breachChecked = 0
    breachTotal = 0
    breachFailed = 0
    watchtowerBreached = ({})
    if (vaultHelperActive) {
      if (!vaultHelperAudit) {
        breachError = watchtowerHelperTooOld
        return
      }
      breachBusy = true
      vaultQuery("breachPrefixes", {}, function(ok, value) {
        if (run !== root.breachRunSeq || epoch !== root.vaultEpoch) return
        if (!ok || !Array.isArray(value)) {
          root.breachBusy = false
          root.breachError = "The breach check could not start. Try again."
          return
        }
        root.fetchBreachRanges(value.filter(Model.isBreachPrefix))
      })
      return
    }
    breachBusy = true
    fetchBreachRanges(Model.breachPrefixesOf(shellHeldItems()))
  }

  function fetchBreachRanges(prefixes) {
    breachPending = prefixes
    breachTotal = prefixes.length
    nextBreachBatch()
  }

  function nextBreachBatch() {
    if (!breachBusy) return
    if (breachPending.length === 0) {
      breachBusy = false
      breachRan = true
      var found = Object.keys(watchtowerBreached).length
      flashNotification(breachFailed > 0
        ? "Breach check incomplete: " + breachFailed + " of " + breachTotal + " lookups failed"
        : found > 0 ? found + (found === 1 ? " password was" : " passwords were") + " found in known breaches"
        : "No password was found in known breaches")
      return
    }
    var batch = breachPending.slice(0, Model.breachBatchSize())
    breachPending = breachPending.slice(batch.length)
    breachAsked = batch
    launchBreachBatch()
  }

  function launchBreachBatch() {
    if (!breachBusy || breachAsked.length === 0) return
    if (breachProc.running) {
      breachStartOwed = true
      return
    }
    breachStartOwed = false
    var env = {}
    env[Model.breachPrefixesEnvVar()] = breachAsked.join(" ")
    breachProc.environment = env
    breachProc.running = true
  }

  function onBreachProcStopped() {
    if (breachStartOwed) launchBreachBatch()
  }

  function onBreachFetched(text) {
    var asked = breachAsked
    breachAsked = []
    if (!breachBusy || asked.length === 0) return
    var run = breachRunSeq
    var epoch = vaultEpoch
    var parsed = Model.parseBreachRanges(text, asked)
    breachFailed += parsed.failed.length
    var fetched = Object.keys(parsed.ranges).length
    var settle = function(ok, value) {
      if (run !== root.breachRunSeq || epoch !== root.vaultEpoch || !root.breachBusy) return
      var checked = ok && value && Array.isArray(value.checked) ? value.checked.length : 0
      root.breachChecked += checked
      root.breachFailed += fetched - checked
      if (ok && value && Array.isArray(value.breached)) {
        var marks = Object.assign({}, root.watchtowerBreached)
        value.breached.forEach(function(hit) {
          if (hit && typeof hit.id === "string") marks[hit.id] = Math.max(Number(marks[hit.id]) || 0, Number(hit.count) || 0)
        })
        root.watchtowerBreached = marks
      }
      root.nextBreachBatch()
    }
    if (fetched === 0) settle(true, { checked: [], breached: [] })
    else if (vaultHelperActive) vaultQuery("breachMatch", { ranges: parsed.ranges }, settle)
    else settle(true, Model.breachMatchItems(shellHeldItems(), parsed.ranges))
  }

  function cancelBreachCheck() {
    breachRunSeq += 1
    breachStartOwed = false
    breachBusy = false
    breachPending = []
    breachAsked = []
    if (breachProc.running) breachProc.running = false
  }

  // --- guided rotation --------------------------------------------------------
  //
  // Rotate opens the generator for one login. Accepting a value (Enter, the
  // generator's Copy, or "Copy, Save & Open Site", which also opens the login's
  // website) asks any re-prompt once, then copies it (cleared after
  // clearClipboardSec), hands it to the helper as a held secret and, once
  // held, saves it: the item's edit, the password reaching `bw edit` from the
  // held secret (the model's rotationSaveCommand()). The generator's copy is
  // dropped once held. The vault then has the new password before the
  // website does; `bw edit` keeps the old one in the item's password history
  // (h on the login). A save that fails keeps the password held (and in the
  // clipboard until it clears) for Retry save or Discard. A lock drops a held
  // password with every other held secret.

  property string rotationItemId: ""
  property string rotationItemName: ""
  // The held secret's name once staged, "" before.
  property string rotationSecretName: ""
  // A staging run in flight, by the name it holds under.
  property string rotationStagingName: ""
  // The staging an accept started, by name: saved as soon as it is held,
  // and the website opened then if `rotationOpenSite`.
  property string rotationAutoSaveName: ""
  property bool rotationOpenSite: false
  // The accept opened the website, so the panel is likely behind it: the
  // save's outcome is a desktop notice too.
  property bool rotationSiteOpened: false
  property bool rotationSaving: false
  // Model.heldSecretRef() of the staged password, for itemEnv() during a
  // rotation's save only.
  property string rotationSaveRef: ""
  // The last rotation saved, for the confirmation banner: an id, a name and
  // the website to open, no password.
  property var rotationSaved: null
  readonly property bool rotationActive: rotationItemId !== ""
  readonly property bool rotationStaged: rotationSecretName !== ""

  function startRotation(item) {
    if (!item || Number(item.typeCode) !== 1 || status !== "unlocked") return
    if (rotationSaving) {
      errorMessage = "Still saving " + rotationItemName + " -- one moment"
      return
    }
    // A password already copied may be the website's now: never dropped
    // for another row's Rotate.
    if (rotationItemId !== String(item.id) && (rotationStaged || rotationStagingName !== "")) {
      errorMessage = "The new password for " + rotationItemName + " is not saved: Retry save or Discard first"
      return
    }
    if (rotationItemId !== String(item.id)) discardRotation()
    rotationSaved = null
    rotationItemId = String(item.id)
    rotationItemName = String(item.name || "Untitled")
    genValue = ""
    openGenerator()
  }

  // Enter, the generator's Copy and "Copy, Save & Open Site" (`openSite`) during a
  // rotation: one re-prompt, then copy, hold and save. A held password not
  // yet saved (a failed save) is retried or discarded first, never replaced.
  function acceptRotationPassword(openSite) {
    if (!rotationActive || genBusy || !genValue || rotationSaving || rotationStageProc.running) return
    if (rotationStaged) {
      errorMessage = "The new password for " + rotationItemName + " is not saved: Retry save or Discard first"
      return
    }
    var item = Model.findItemById(items, rotationItemId)
    if (!item) {
      errorMessage = rotationItemName + " is no longer in the vault"
      return
    }
    var id = String(item.id)
    withReprompt(item, function() { root.acceptRotationNow(id, openSite) })
  }

  // Once any re-prompt has passed: whatever the generator shows now.
  function acceptRotationNow(id, openSite) {
    if (rotationItemId !== id || status !== "unlocked" || rotationStaged) return
    // One staging at a time: its exit reads the name from the capture.
    if (genBusy || !genValue || rotationSaving || rotationStageProc.running) return
    copyToClipboard(genValue, "Password", "New password copied -- saving it to the vault")
    stageRotationPassword(genValue)
    rotationAutoSaveName = rotationStagingName
    rotationOpenSite = openSite === true
  }

  function stageRotationPassword(value) {
    var name = newHeldName()
    rotationStagingName = name
    rotationStageProc.capture = "secret:" + name
    rotationStageProc.stdinText = String(value)
    rotationStageProc.running = true
  }

  function onRotationStaged(exitCode) {
    rotationStageProc.stdinText = ""
    var name = rotationStageProc.capture.indexOf("secret:") === 0 ? rotationStageProc.capture.slice(7) : ""
    if (!name) return
    var save = name === rotationAutoSaveName
    var openSite = save && rotationOpenSite
    rotationAutoSaveName = ""
    rotationOpenSite = false
    // Discarded, replaced or locked meanwhile: whatever it held goes.
    if (name !== rotationStagingName || !rotationActive) {
      forgetVaultSecret(name)
      return
    }
    rotationStagingName = ""
    if (exitCode !== 0 || !rotationStageProc.outputHeld) {
      forgetVaultSecret(name)
      // The generator still shows it, and no website was opened.
      rotationNotSaved("Could not hold the new password for " + rotationItemName
        + ", so it was not saved. Accept it again.")
      return
    }
    if (rotationSecretName !== "") forgetVaultSecret(rotationSecretName)
    rotationSecretName = name
    // Held now: the generator's copy is not needed.
    genValue = ""
    // Only once held, so a password that cannot be saved never reaches it.
    if (openSite) {
      var url = Model.rotationSiteUrl(Model.findItemById(items, rotationItemId))
      if (url) {
        openUrl(url)
        rotationSiteOpened = true
      }
      if (currentScreen === "generator") closeGenerator()
    }
    // The accept that staged it passed any re-prompt.
    if (save) saveRotationNow(rotationItemId)
  }

  // Retry save, after a save that did not go through.
  function saveRotation() {
    if (!rotationActive || rotationSaving || !rotationStaged) return
    var item = Model.findItemById(items, rotationItemId)
    if (!item) {
      errorMessage = rotationItemName + " is no longer in the vault"
      return
    }
    var id = String(item.id)
    withReprompt(item, function() { root.saveRotationNow(id) })
  }

  // The item's edit, through the save every edit takes (onSaveItemFinished()).
  // The command reads the item and sets the password itself: no payload is
  // built here, so the item is never held in the panel for this. Refused
  // here, the password stays held for Retry save.
  function saveRotationNow(id) {
    if (rotationItemId !== id || !rotationStaged || rotationSaving || status !== "unlocked") return
    if (pendingSave) {
      rotationNotSaved("Still saving " + pendingSave.name + ": the new password for " + rotationItemName
        + " is not saved yet. Retry save in a moment.")
      itemChangeError = errorMessage
      return
    }
    if (vaultProcBusy(editItemProc) || vaultProcBusy(createItemProc)) {
      rotationNotSaved("Still saving: the new password for " + rotationItemName + " is not saved yet. Retry save in a moment.")
      return
    }
    errorMessage = ""
    beginVaultRead("itemSave")
    var previous = Model.findItemById(items, id)
    pendingSave = { id: id, isCreate: false, name: rotationItemName, previous: previous, form: null, rotation: true }
    itemPayloadJson = ""
    rotationSaving = true
    rotationSaveRef = Model.heldSecretRef(rotationSecretName)
    editItemProc.command = Model.rotationSaveCommand(id)
    editItemProc.running = true
    if (previous) {
      var row = Object.assign({}, previous)
      row.pending = true
      items = Model.replaceItemById(items, id, row)
      itemsLoadedAt = Date.now()
      refreshDerivedFromItems()
    }
  }

  // A rotation's save ended (from onSaveItemFinished()); `reason` is what
  // `bw` said of a failure. Saved, the rotation ends: a later generator Copy
  // is a plain copy again, and another password for this login is another
  // Rotate (the history keeps each one replaced).
  function finishRotationSave(save, ok, reason) {
    rotationSaving = false
    rotationSaveRef = ""
    if (!ok) {
      rotationNotSaved("Could not save the new password for " + save.name
        + (reason ? " (" + String(reason).trim() + ")" : "")
        + ". It is still in the clipboard and held: Retry save, or Discard.")
      return
    }
    var item = Model.findItemById(items, save.id)
    rotationSaved = { id: save.id, name: save.name, url: Model.rotationSiteUrl(item) }
    if (!opened || rotationSiteOpened)
      notifyRotation("Saved to vault -- the old password for " + save.name + " is kept in its history")
    if (rotationItemId === save.id) {
      endRotation()
      if (currentScreen === "generator" && !generatorFeedsForm) closeGenerator()
    }
    if (watchtowerBreached[save.id] !== undefined) {
      var marks = Object.assign({}, watchtowerBreached)
      delete marks[save.id]
      watchtowerBreached = marks
    }
  }

  // A rotation's password that is not saved: shown, and a desktop notice
  // too, since the website may have the focus. Names only, no password.
  function rotationNotSaved(message) {
    errorMessage = message
    notifyRotation(message)
  }

  // The outcome of a save when the panel may be out of sight (closed, or
  // behind the website Copy, Save & Open Site opened).
  function notifyRotation(text) {
    Quickshell.execDetached(["omarchy-notification-send", "-g", "󰌾", "--app-name", "Bitwarden", "-t", "6000", "Password rotation", text])
  }

  function endRotation() {
    if (rotationSecretName !== "") forgetVaultSecret(rotationSecretName)
    if (rotationStagingName !== "") forgetVaultSecret(rotationStagingName)
    // A staging still running ends unheld (onRotationStaged() forgets it).
    rotationStageProc.stdinText = ""
    if (rotationStageProc.running) rotationStageProc.running = false
    rotationItemId = ""
    rotationItemName = ""
    rotationSecretName = ""
    rotationStagingName = ""
    rotationAutoSaveName = ""
    rotationOpenSite = false
    rotationSiteOpened = false
  }

  function discardRotation() {
    if (rotationSaving || !rotationActive) return
    endRotation()
  }

  function dismissRotationSaved() {
    rotationSaved = null
  }

  // -------------------------------------------------------------------------
  // PIN unlock
  // -------------------------------------------------------------------------

  // The legacy checks record which account they ask about; an answer for an
  // account no longer active is dropped and asked again.
  property string pinCheckSlot: ""
  property string masterCheckSlot: ""
  // A check asked for while its process was busy; busyRetryTimer asks again.
  property bool pinRecheck: false
  property bool masterRecheck: false

  function refreshPinConfigured() {
    if (keyringHasPinProc.running) {
      pinRecheck = true
      return
    }
    pinRecheck = false
    pinCheckSlot = activeSlot
    keyringHasPinProc.running = true
  }

  function onPinConfiguredChecked(raw) {
    if (pinCheckSlot !== activeSlot) {
      if (pinUnlock) pinRecheck = true
      return
    }
    legacyPinStored = String(raw || "").trim() === "yes"
    recomputePinConfigured()
  }

  function refreshLegacyFingerprint() {
    if (keyringHasMasterProc.running) {
      masterRecheck = true
      return
    }
    masterRecheck = false
    masterCheckSlot = activeSlot
    keyringHasMasterProc.running = true
  }

  function beginPinSetup() {
    pinSetupPin = ""
    pinSetupConfirm = ""
    pinSetupMaster = ""
    pinError = ""
    pinUnlockError = ""
    screenBeforeSettings = "main"
    currentScreen = "pin"
    Qt.callLater(function() { presenter.focusField("pinSetupPin") })
  }

  function abandonPinSetup() {
    // A wrap still being written is removed when it lands (submitPinSetup()).
    if (pinBusy) invalidateEpochOperation("pinAdd")
    pinBusy = false
    pinSetupPin = ""
    pinSetupConfirm = ""
    pinSetupMaster = ""
  }

  // The typed master password must open the envelope; a PIN wrap (Argon2id of
  // the PIN) is added. Nothing typed is stored.
  function submitPinSetup() {
    if (pinBusy) return
    var err = Model.validatePin(pinSetupPin, pinSetupConfirm)
    if (err) { pinError = err; return }
    if (!quickUnlockAvailable) { pinError = quickUnlockUnavailableReason; return }
    if (!pinSetupMaster) { pinError = "Confirm your master password to set a PIN"; return }

    pinError = ""
    pinUnlockError = ""
    pinBusy = true
    var typed = pinSetupMaster
    var pin = {}
    pin[Model.pinEnvVar()] = pinSetupPin
    pinSetupMaster = ""
    beginEpochOperation("pinAdd")
    addQuickUnlockMethod(typed, { kind: "add-pin" }, pin, function(ok, why) {
      typed = ""
      pin = null
      root.pinBusy = false
      // Stale by the time it landed: remove the unwanted wrap.
      if (root.epochOperationIsStale("pinAdd") || root.currentScreen !== "pin") {
        if (ok) root.removeQuickUnlockMethod({ kind: "remove", method: "pin" })
        return
      }
      if (!ok) {
        root.pinError = root.quickUnlockErrorText(why, "Could not save the PIN. Is the OS keyring available?")
        return
      }
      root.noteQuickUnlockEnabled("pin")
      // The older PIN blob, if any, is superseded.
      root.legacyPinStored = false
      root.requestPinCredentialClear()
      root.pinSetupPin = ""
      root.pinSetupConfirm = ""
      root.pinAttempts = 0
      root.recomputePinConfigured()
      root.writeSetting("pinUnlock", true, "bool")
      root.flashNotification("PIN unlock enabled")
      root.currentScreen = "settings"
    })
  }

  // `heldPin`, when given, is a PIN typed into pinentry and held by the
  // helper (a reference, Model.heldSecretRef()); it is used instead of the
  // panel's field, and forgotten once its consumer has finished.
  function submitPinUnlock(heldPin) {
    var held = Model.heldSecretName(heldPin) ? String(heldPin) : ""
    if (!sshAuthSurfaceActive || !pinReady || isUnlocking || pinBusy) return
    // As for the password: the PIN's result is discarded unless locked.
    if (status !== "locked") {
      pinUnlockError = "Still checking the vault. Try again in a moment."
      return
    }
    // The unlock floor, not the setup one: a PIN set before the floor was
    // raised still has to work.
    if (!held && String(pinEntry || "").length < Model.pinUnlockMinLength()) {
      pinUnlockError = "PIN must be at least " + Model.pinUnlockMinLength() + " digits"
      return
    }
    pinUnlockError = ""
    pinBusy = true
    pinUnlockSubmitted = true
    heldPinName = Model.heldSecretName(held)
    if (quickUnlockAvailable && accountId && envelopeSummary && envelopeSummary.pin) {
      var env = {}
      env[Model.pinEnvVar()] = held || String(pinEntry || "")
      queueEnvelopeJob({
        command: Model.unlockEnvelopeOpenCommand(envelopeTool(), envelopeAccount(), { kind: "pin" }),
        env: env, secretOutput: true, holdOutput: true, unlock: true, method: "pin",
        onDone: function(code, out) { root.onEnvelopePinResult(code, out) },
        onDropped: function(cancelled) { root.onPinJobDropped(cancelled) }
      })
      return
    }
    pinUnlockProc.command = Model.pinUnlockCommand(activeSlot)
    pinUnlockProc.capture = "secret:" + newHeldName()
    pinUnlockProc.running = true
  }

  // The PIN's open was discarded without an answer (the vault's state moved
  // on under it). A deliberate cancel has already cleaned up; anything else
  // must not leave the submit marked busy, which would ignore the next PIN.
  function onPinJobDropped(cancelled) {
    // A terminal's PIN never reached the envelope.
    var run = secretTerminalRun
    if (run !== null && run.method === "pin" && run.unlockRef === "") finishSecretTerminalRun(run, "failed")
    if (cancelled || envelopeUnlockJobPending("pin")) return
    releaseHeldPin()
    if (!pinUnlockSubmitted && !pinBusy) return
    pinUnlockSubmitted = false
    pinBusy = false
    if (status === "locked") pinUnlockError = "PIN unlock was interrupted. Enter your PIN again."
    recheckStatusAfterUnlock()
  }

  // The envelope's answer to a PIN; exit 3 is a wrong PIN.
  function onEnvelopePinResult(code, out) {
    var accepting = pinUnlockSubmitted && sshAuthSurfaceActive && status === "locked"
    pinUnlockSubmitted = false
    pinBusy = false
    // A terminal's PIN, by the name the helper holds it under.
    var run = secretTerminalRun !== null && heldPinName !== "" && heldPinName === secretTerminalRun.name
      ? secretTerminalRun : null
    // The PIN has done its work, right or wrong.
    var viaPinentry = releaseHeldPin()
    if (!accepting) {
      forgetHeldPassword(out)
      if (run) finishSecretTerminalRun(run, "failed")
      return
    }
    if (code === 0 && out) {
      pinAttempts = 0
      pinFromEnvelope = true
      pendingUnlockFrom = "pin"
      if (run) run.unlockRef = String(out)
      unlockVaultWithPassword(out)
      return
    }
    // Counted before countWrongPin(), which resets it at the limit.
    var attempts = pinAttempts + 1
    if (code === 3) {
      countWrongPin()
      if (run) finishSecretTerminalRun(run, "wrong", attempts, pinMaxAttempts)
      else if (viaPinentry) retryPinentryPin()
      return
    }
    if (run) finishSecretTerminalRun(run, "failed")
    pinEntry = ""
    if (envelopeProc.refused) {
      pinUnlockError = vaultRunRefusedMessage
      return
    }
    pinUnlockError = "Could not read the stored password. Unlock with your master password."
    refreshEnvelope()
  }

  function countWrongPin() {
    pinAttempts += 1
    pinEntry = ""
    if (pinAttempts >= pinMaxAttempts) {
      // Stop taking guesses and remove the PIN's way in (a UI limit; Argon2
      // is the real cost).
      clearPin()
      pinUnlockError = "Too many incorrect PINs. PIN unlock has been removed -- use your master password."
    } else {
      pinUnlockError = "Incorrect PIN (" + pinAttempts + " of " + pinMaxAttempts + ")"
    }
  }

  function onPinUnlockResult(exitCode, password) {
    var accepting = pinUnlockSubmitted && sshAuthSurfaceActive && status === "locked"
    pinUnlockSubmitted = false
    pinBusy = false
    var heldPin = heldPinName
    if (!accepting) {
      releaseHeldPin()
      forgetHeldPassword(password)
      clearProcessCollectorSoon(pinUnlockProc)
      recheckStatusAfterUnlock()
      return
    }
    var pw = String(password || "")

    if (pinUnlockProc.refused) {
      releaseHeldPin()
      pinEntry = ""
      pinUnlockError = vaultRunRefusedMessage
      recheckStatusAfterUnlock()
      return
    }
    if (exitCode !== 0 || !pw) {
      var viaPinentry = releaseHeldPin()
      countWrongPin()
      // A status held back while this job ran is asked for again now; a
      // pinentry retry that follows holds the next one back the same way.
      recheckStatusAfterUnlock()
      if (viaPinentry) retryPinentryPin()
      return
    }

    // A legacy blob: keep the PIN until this unlock settles, to migrate it.
    // A PIN held by the helper stays held until then (migrateLegacyPin()
    // or onUnlockOutput() forget it).
    pinAttempts = 0
    pendingPinForMigration = heldPin ? Model.heldSecretRef(heldPin) : String(pinEntry || "")
    heldPinName = ""
    pendingUnlockFrom = "pin"
    unlockVaultWithPassword(pw)
  }

  function clearPin() {
    requestPinCredentialClear()
    legacyPinStored = false
    if (envelopeSummary && envelopeSummary.pin) {
      removeQuickUnlockMethod({ kind: "remove", method: "pin" })
    }
    pinConfigured = false
    pinEntry = ""
    pinAttempts = 0
    if (pinUnlock && !otherAccountsExist()) writeSetting("pinUnlock", false, "bool")
  }

  function disablePinUnlock() {
    clearPin()
    pinError = ""
    pinUnlockError = ""
    flashNotification("PIN unlock removed")
  }

  onPinUnlockChanged: {
    if (pinUnlock) {
      refreshPinConfigured()
      return
    }
    if (!started || !accountsLoaded) {
      // Before start the first envelope read reconciles it.
      if (pinConfigured) clearPin()
      return
    }
    // Off: every account's PIN goes, not only this one's.
    legacyPinStored = false
    pinConfigured = false
    pinEntry = ""
    pinAttempts = 0
    purgeQuickUnlockMethod("pin")
  }

  // -------------------------------------------------------------------------
  // Setup and settings
  // -------------------------------------------------------------------------

  // The opt-in features whose tools the setup screen lists.
  function dependencyFeatures() {
    return { autoType: autoTypeEnabled }
  }

  function checkDependencies() {
    if (!depsCheckProc.running) depsCheckProc.running = true
    // The setup screen's wtype row says whether a key runs auto-type.
    if (autoTypeEnabled && currentScreen === "setup") inspectAutoTypeKeybind()
  }

  function onDependenciesChecked(raw) {
    depsRaw = String(raw || "")
    var bwId = Model.dependencyBwId(depsRaw)
    var cached = bwVersionKnown && bwId !== "" && bwId === bwVersionId
    dependencies = Model.parseDependencies(depsRaw, cached ? bwVersionValue : null, dependencyFeatures())
    // Off the status probe's path: only SSH support waits for the version.
    if (!cached && Model.dependencyInstalled(dependencies, "bw")) probeBwVersion(bwId)
    depsChecked = true
    // The legacy entries checked here are the active account's.
    if (pinUnlock && accountsLoaded) refreshPinConfigured()

    // Fingerprint availability comes from the same probe, so keep them in step.
    for (var i = 0; i < dependencies.items.length; i++) {
      if (dependencies.items[i].key === "fprintd") fingerprintAvailable = dependencies.items[i].ready
    }
    if (fingerprintAvailable && fingerprintUnlock) {
      if (accountsLoaded) refreshLegacyFingerprint()
    } else {
      fingerprintStored = false
    }

    // A missing required tool is not something to discover mid-task.
    if (Model.missingRequired(dependencies).length > 0) setupWasGated = true

    var next = Model.dependencyProbeOutcome(dependencies, setupDismissed, statusProbeStarted, setupWasGated)
    if (next === "setup") {
      currentScreen = "setup"
    } else if (next === "probe") {
      // Either the first look at the vault this session, or the one that
      // follows an install landing. onStatusFinished puts up whichever screen
      // the answer calls for, so setup gets left behind without being told to.
      setupWasGated = false
      refreshStatus()
    }
  }

  function probeBwVersion(bwId) {
    if (bwVersionProc.running) return
    bwVersionProc.probeId = bwId
    bwVersionProc.running = true
  }

  function onBwVersionProbed(raw, probedId) {
    bwVersionId = probedId
    bwVersionValue = Model.parseBwVersionProbe(raw)
    bwVersionKnown = true
    // bw changed while `bw -v` ran: that answer is for the old binary.
    var latestId = Model.dependencyBwId(depsRaw)
    if (latestId !== probedId) {
      if (Model.dependencyInstalled(dependencies, "bw")) probeBwVersion(latestId)
      return
    }
    dependencies = Model.parseDependencies(depsRaw, bwVersionValue, dependencyFeatures())
  }

  readonly property var missingRequired: Model.missingRequired(dependencies)
  readonly property var installablePackages: Model.missingPackages(dependencies)
  // Whether anything on the setup screen is still waiting on the user. Covers
  // the setup rows too, so a fingerprint enrolment running in its own terminal
  // is watched for the same way an install is.
  readonly property bool setupActionsPending: {
    var rows = Model.applicableDependencies(dependencies)
    for (var i = 0; i < rows.length; i++) {
      if (!rows[i].ready) return true
    }
    return false
  }

  function installMissing() {
    var pkgs = Model.missingPackages(dependencies)
    var cmd = Model.dependencyInstallCommand(dependencies, pkgs,
      pkgs.length === 1 ? "Bitwarden CLI" : "Bitwarden plugin dependencies")
    if (!cmd) return
    Quickshell.execDetached(cmd)
    flashNotification(Model.installNeedsConfirmation(dependencies, pkgs)
      ? "Answer pacman in the installer -- this screen updates itself"
      : "Installing -- this screen updates itself")
  }

  // The Install buttons' tooltips: what they will run.
  function installHint(pkgs) {
    return Model.dependencyInstallHint(dependencies, pkgs)
  }

  function installOne(dep) {
    if (!dep) return
    // Rows Omarchy sets up itself are not a package install.
    if (dep.setup) {
      runFingerprintSetup()
      return
    }
    var cmd = Model.dependencyInstallCommand(dependencies, [dep.pkg], dep.label)
    if (!cmd) return
    Quickshell.execDetached(cmd)
    flashNotification(Model.installNeedsConfirmation(dependencies, [dep.pkg])
      ? "Answer pacman in the installer -- this screen updates itself"
      : "Installing " + dep.pkg + " -- this screen updates itself")
  }

  // Skip setup, releasing the status probe it was holding back.
  function dismissSetup() {
    setupDismissed = true
    currentScreen = status === "unlocked" ? "main"
      : (status === "locked" ? "locked" : "login")
    if (!statusProbeStarted) refreshStatus()
  }

  function runFingerprintSetup() {
    Quickshell.execDetached(Model.fingerprintSetupCommand())
    flashNotification("Fingerprint setup opened -- this screen updates itself")
  }

  // The button a blocked setting row offers, so its reason is not a dead end.
  function settingSetupLabel(entry) {
    if (!settingDependencyMissing(entry)) return ""
    return Model.settingSetupLabel(dependencies, entry.requires)
  }

  function runSettingSetup(entry) {
    if (settingSetupLabel(entry) === "") return
    installOne(Model.dependencyByKey(dependencies, entry.requires))
  }

  // A setting whose dependency is missing does nothing if changed.
  function settingBlocked(entry) {
    return settingDependencyMissing(entry) || quickUnlockToolMissing(entry)
  }

  function settingDependencyMissing(entry) {
    if (!entry || !entry.requires) return false
    for (var i = 0; i < dependencies.items.length; i++) {
      if (dependencies.items[i].key === entry.requires) return !dependencies.items[i].ready
    }
    return false
  }

  // Quick-unlock options need the tool to switch on, never to switch off.
  // "unknown" (before the first inspection) is not a verdict.
  function quickUnlockToolMissing(entry) {
    if (!entry || !Model.isQuickUnlockSetting(entry.key)) return false
    if (unlockKeyHelper.state === "unknown" || !quickUnlockPrereqs.checked) return false
    if (quickUnlockAvailable) return false
    return !settingValue(entry)
  }

  // A setting whose schema entry has `confirm` (auto-type) asks once more
  // before it is turned on; until then the question is the row's note.
  property string settingConfirmKey: ""

  function toggleBoolSetting(entry) {
    if (!entry || entry.type !== "bool") return
    var on = Boolean(settingValue(entry))
    if (!on && entry.confirm && settingConfirmKey !== entry.key) {
      settingConfirmKey = entry.key
      return
    }
    settingConfirmKey = ""
    writeSetting(entry.key, !on, "bool")
  }

  // The stored password is only as protected as the weakest way in; with
  // fingerprint on (no secret involved) a PIN or key adds nothing, and those
  // rows say so.
  function settingNote(entry) {
    if (entry && entry.confirm && settingConfirmKey === entry.key) return entry.confirm
    if (entry && entry.key === "autoSyncMinutes") {
      return lastSyncLabel !== "" ? "Last synced " + lastSyncLabel : ""
    }
    if (entry && entry.key === "bwCompileCache") {
      return Model.bwCompileCacheNote(bwCompileCache, bwCompileCacheHome, bwCompileCacheState)
    }
    if (entry && entry.key === "autoTypeEnabled" && autoTypeEnabled && depsChecked
        && !Model.dependencyInstalled(dependencies, "wtype")) {
      return "wtype is not installed, so nothing can be typed yet: install it from Dependencies below."
    }
    if (!entry || (entry.key !== "pinUnlock" && entry.key !== "fidoUnlock")) return ""
    if (!settingValue(entry) || !fingerprintUnlock || !fingerprintStored) return ""
    return "Fingerprint unlock is also on, so the stored password is only as protected as "
      + "fingerprint unlock: a program running as you can open it without the "
      + (entry.key === "pinUnlock" ? "PIN." : "key.")
  }

  // Shown instead of the description, so an inert control says why.
  function settingBlockedReason(entry) {
    if (settingDependencyMissing(entry)) return "Needs fingerprint setup -- see Dependencies below."
    if (quickUnlockToolMissing(entry)) {
      return quickUnlockUnavailableReason + " Your master password still unlocks the vault."
    }
    return ""
  }

  // The cursor stops at the ends rather than wrapping.
  function moveSettingsCursor(delta) {
    var i = settingsIndex + delta
    if (i < 0 || i >= settingsEntries.length) return
    settingsIndex = i
    settingConfirmKey = ""
  }

  function moveSettingsCategory(delta) {
    var i = settingsCategoryIndex + delta
    if (i < 0 || i >= settingsCategories.length) return
    settingsCategoryId = settingsCategories[i].id
  }

  function openSettingsPage(id) {
    if (!settingsCategories.some(function(c) { return c.id === id })) return
    settingsCategoryId = id
    settingConfirmKey = ""
    settingsIndex = 0
    settingsPage = id
  }

  // Back one level: a page to the categories, the categories out of Settings.
  function settingsBack() {
    if (settingsPage === "") {
      closeSettings()
      return
    }
    settingConfirmKey = ""
    settingsPage = ""
    restoreScreenFocus()
  }

  // The keyboard on the settings screen. On the categories the arrows pick
  // one and Right, Enter or Space opens it. On a page up and down pick a row;
  // left and right nudge a number, and elsewhere Left goes back. Left never
  // switches a toggle: after Right opened the page it reads as "back", and
  // switching off fingerprint unlock can delete the stored password. Enter
  // and Space flip toggles.
  function settingsMove(dx, dy) {
    if (settingsPage === "") {
      if (dy !== 0) moveSettingsCategory(dy)
      else if (dx > 0) settingsActivate()
      return
    }
    if (dy !== 0) {
      moveSettingsCursor(dy)
      return
    }
    var e = settingsEntries[settingsIndex]
    if (e && e.type === "int") adjustSetting(dx)
    else if (dx < 0) settingsBack()
  }

  function settingsActivate() {
    if (settingsPage === "") {
      var category = settingsCategories[settingsCategoryIndex]
      if (category) openSettingsPage(category.id)
      return
    }
    activateSettingRow()
  }

  function settingsCategoryStatus(id) {
    return Model.settingsCategoryStatus(id, function(key) {
      return settingValue(Model.settingSchemaEntry(key))
    }, updateAvailableVersion)
  }

  // Left/right nudge a number by its step.
  function adjustSetting(direction) {
    var e = settingsEntries[settingsIndex]
    if (!e || e.type !== "int" || settingBlocked(e)) return
    var cur = Number(settingValue(e))
    var step = e.step || 1
    var next = Math.max(e.min || 0, Math.min(e.max || 100, cur + direction * step))
    if (next !== cur) writeSetting(e.key, next, "int")
  }

  function activateSettingRow() {
    var e = settingsEntries[settingsIndex]
    if (!e) return
    // Enter on a blocked row presses its Install or Set up button, if any.
    if (settingBlocked(e)) {
      runSettingSetup(e)
      return
    }

    // These two open a form rather than flipping a value.
    if (e.action === "pin") {
      if (pinConfigured) disablePinUnlock()
      else beginPinSetup()
      return
    }
    if (e.action === "fingerprint") {
      if (fingerprintStored) forgetFingerprintUnlock()
      else beginFingerprintSetup()
      return
    }
    if (e.action === "fido") {
      if (fidoStored) forgetFidoUnlock()
      else beginFidoSetup()
      return
    }
    if (e.type === "bool") toggleBoolSetting(e)
  }

  function openSettings() {
    closeFilterGroup()
    if (currentScreen !== "settings") screenBeforeSettings = currentScreen
    settingsFlash = ""
    settingConfirmKey = ""
    // Always the categories, with the last one opened highlighted.
    settingsPage = ""
    settingsIndex = 0
    uwsmFlash = ""
    uwsmConfirmPending = false
    secretLinkFlash = ""
    openShellPluginPicker(false)
    if (secretInjectionEnabled) {
      inspectSecretRunLink()
      inspectShellPlugins()
    }
    checkDependencies()
    inspectUwsmFragment()
    autoTypeKeybindResult = null
    quickAccessKeybindResult = null
    // One inspection answers for both keys.
    if (autoTypeEnabled) inspectAutoTypeKeybind()
    else inspectQuickAccessKeybind()
    currentScreen = "settings"
    refreshVersionInfo()
  }

  function closeSettings() {
    currentScreen = (screenBeforeSettings === "settings" ? "main" : screenBeforeSettings)
    // A list accepted meanwhile did not see the detail this returns to.
    reconcileOpenDetail()
  }

  // Via `omarchy bar set`; the shell reloads, so setting() sees the change.
  function writeSetting(key, value, type) {
    settingWriteProc.command = Model.settingWriteCommand(key, value, type)
    settingWriteProc.running = true
    settingsFlash = "Saved"
    settingsFlashTimer.restart()
  }

  // For internal notes like the remembered two-step method: no "Saved" flash.
  function writeSettingQuietly(key, value, type) {
    settingWriteProc.command = Model.settingWriteCommand(key, value, type)
    settingWriteProc.running = true
  }

  // Settings opened: say where this copy came from, and ask GitHub for the
  // latest release when it is due (at most daily, never when switched off).
  function refreshVersionInfo() {
    var dir = Model.pluginDirFromUrl(String(Qt.resolvedUrl(".")))
    if (dir !== "" && !pluginVersionProc.running) {
      pluginVersionProc.command = Model.pluginVersionProbeCommand(dir)
      pluginVersionProc.running = true
    }
    // Off: not even the state file is read, and no request follows.
    if (checkForUpdates && !updateCheckStateProc.running && !updateCheckProc.running) {
      updateCheckStateProc.command = Model.updateCheckReadCommand()
      updateCheckStateProc.running = true
    }
  }

  function onUpdateCheckStateRead(raw) {
    updateCheckState = Model.parseUpdateCheckState(raw)
    if (!updateCheckProc.running && Model.updateCheckDue(checkForUpdates, updateCheckState, Date.now())) {
      updateCheckProc.command = Model.updateCheckCommand()
      updateCheckProc.running = true
    }
  }

  function onUpdateCheckFinished(raw) {
    // A failed request prints no release JSON, so it parses to "". The time
    // is stored anyway: offline, the next try waits a day too.
    var latest = Model.parseLatestRelease(raw)
    updateCheckState = Model.updateCheckRecord(updateCheckState, latest, Date.now())
    if (updateCheckWriteProc.running) return
    updateCheckWriteProc.stdinEnabled = true
    updateCheckWriteProc.running = true
    updateCheckWriteProc.write(JSON.stringify(updateCheckState))
    updateCheckWriteProc.stdinEnabled = false
  }

  function runPluginUpdate() {
    if (!pluginUpdateCanLaunch) return
    close()
    Quickshell.execDetached(Model.pluginUpdateLaunchCommand())
  }

  function rememberTwoFactorMethod(method) {
    if (!Model.isTwoFactorMethod(method)) {
      // A login with no two-step method still moves an older email-keyed map
      // to hashed keys (login-time only: a startup write would restart the shell).
      var migrated = Model.migrateTwoFactorStore(twoFactorMethodStore)
      if (migrated) writeSettingQuietly("twoFactorMethods", migrated, "json")
      return
    }
    // An older map keyed by email is rewritten even when nothing changes.
    if (method === rememberedTwoFactorMethod && !Model.twoFactorStoreHasPlainKeys(twoFactorMethodStore)) return
    var next = Model.rememberTwoFactorMethodIn(twoFactorMethodStore, loginEmail, method)
    if (next) writeSettingQuietly("twoFactorMethods", next, "json")
  }

  function forgetTwoFactorMethod() {
    if (rememberedTwoFactorMethod < 0) return
    var next = Model.forgetTwoFactorMethodIn(twoFactorMethodStore, loginEmail)
    if (next) writeSettingQuietly("twoFactorMethods", next, "json")
  }

  // Read through the properties actually in effect (setting() alone would
  // miss manifest defaults).
  function settingValue(entry) {
    if (!entry) return 0
    switch (entry.key) {
      case "autoSyncMinutes": return autoSyncMinutes
      case "autoLockMinutes": return autoLockMinutes
      case "clearClipboardSec": return clearClipboardSec
      case "lockOnScreenLock": return lockOnScreenLock
      case "lockOnSuspend": return lockOnSuspend
      case "autoCopyTotpSec": return autoCopyTotpSec
      case "closeOnCopy": return closeOnCopy
      case "autoTypeEnabled": return autoTypeEnabled
      case "suggestOnOpen": return suggestOnOpen
      case "showWebsiteIcons": return showWebsiteIcons
      case "sideBySide": return sideBySide
      case "checkForUpdates": return checkForUpdates
      case "bwCompileCache": return bwCompileCache
      case "rememberSession": return rememberSession
      case "fingerprintUnlock": return fingerprintUnlock && fingerprintStored
      case "fidoUnlock": return fidoUnlock && fidoStored
      // The toggle reflects a PIN actually being set, not just the flag.
      case "pinUnlock": return pinUnlock && pinConfigured
      case "sshAgentEnabled": return sshAgentEnabled
      case "sshAgentUnlockOnDemand": return sshAgentUnlockOnDemand
      case "sshAgentApprovalPopup": return sshAgentApprovalPopup
      case "sshAgentNotifyFallback": return sshAgentNotifyFallback
      case "sshAgentTerminalApproval": return sshAgentTerminalApproval
      case "sshAgentApprovalWindowSec": return sshAgentApprovalWindowSec
      case "secretInjectionEnabled": return secretInjectionEnabled
      case "secretInjectionHeadlessUnlock": return secretInjectionHeadlessUnlock
      case "secretInjectionApprovalWindowSec": return secretInjectionApprovalWindowSec
    }
    return entry.type === "bool" ? Model.boolSetting(entry.key, setting(entry.key, entry.defaultValue)) : Number(setting(entry.key, 0))
  }

  function refreshFingerprintAvailability() {
    checkDependencies()
    // Probe now so the setup form opens on the right branch.
    fidoUnlocker.refresh()
  }

  function onFingerprintStoredChecked(raw) {
    if (masterCheckSlot !== activeSlot) {
      if (fingerprintUnlock) masterRecheck = true
      return
    }
    legacyFingerprintStored = String(raw || "").trim() === "yes"
    recomputeFingerprintStored()
    maybeMigrateLegacyFingerprint()
    if (sshAuthSurfaceActive && status === "locked") armPresenceUnlock()
  }

  function startFingerprintUnlock() {
    if (!fingerprintReady || status !== "locked" || isUnlocking) return
    if (fingerprintScanning || fingerprintPam.active) return
    // Release, not cancel: a return to the key can adopt its request.
    fidoUnlocker.releaseSurface()
    if (!userName) {
      fingerprintError = "Cannot determine current user for fingerprint verification"
      return
    }

    errorMessage = ""
    fingerprintError = ""
    fingerprintAuthorized = false
    fingerprintScanning = true
    fingerprintMessage = "󰈷  Touch the fingerprint reader..."
    if (!fingerprintPam.start()) {
      fingerprintScanning = false
      fingerprintMessage = ""
      fingerprintError = "Could not start fingerprint verification"
    }
  }

  function cancelFingerprintUnlock() {
    fingerprintScanning = false
    fingerprintAuthorized = false
    if (fingerprintPam.active) fingerprintPam.abort()
  }

  function onFingerprintResult(result) {
    var accepting = fingerprintScanning && sshAuthSurfaceActive && status === "locked"
    fingerprintScanning = false
    if (!accepting) return

    if (result === PamResult.Success) {
      fingerprintAuthorized = true
      // The button under this says "Unlocking..." on its own now.
      fingerprintMessage = "󰈷  Fingerprint verified"
      if (quickUnlockAvailable && accountId && envelopeSummary && envelopeSummary.fingerprint) {
        openEnvelopeForFingerprint()
        return
      }
      if (!keyringLookupMasterProc.running) {
        keyringLookupMasterProc.command = Model.keyringLookupMasterPasswordCommand(activeSlot)
        keyringLookupMasterProc.capture = "secret:" + newHeldName()
        keyringLookupMasterProc.running = true
      }
    } else if (result === PamResult.MaxTries) {
      fingerprintMessage = ""
      fingerprintError = "Too many fingerprint attempts. Use your master password."
    } else {
      fingerprintMessage = ""
      fingerprintError = "Fingerprint not recognised. Try again or use your master password."
    }
  }

  // After PAM success, via the envelope's fingerprint wrap, falling back to
  // the legacy entry until it is migrated.
  function openEnvelopeForFingerprint() {
    queueEnvelopeJob({
      command: Model.unlockEnvelopeOpenCommand(envelopeTool(), envelopeAccount(), { kind: "fingerprint" }),
      secretOutput: true, holdOutput: true, unlock: true, method: "fingerprint",
      onDone: function(code, out) {
        if (code === 0 && out) {
          root.fingerprintFromEnvelope = true
          root.onFingerprintPasswordRetrieved(out)
          return
        }
        var E = Model.envelopeExitCodes()
        if ((code === 7 || code === E.absent) && root.legacyFingerprintStored
            && !keyringLookupMasterProc.running) {
          keyringLookupMasterProc.command = Model.keyringLookupMasterPasswordCommand(root.activeSlot)
          keyringLookupMasterProc.capture = "secret:" + root.newHeldName()
          keyringLookupMasterProc.running = true
          return
        }
        root.fingerprintAuthorized = false
        root.fingerprintMessage = ""
        root.fingerprintError = "Could not read the stored password. Unlock with your master password."
        root.refreshEnvelope()
      },
      // Discarded without an answer: not left "Unlocking..." for nothing.
      onDropped: function(cancelled) {
        if (cancelled || root.envelopeUnlockJobPending("fingerprint")) return
        root.fingerprintAuthorized = false
        root.fingerprintMessage = ""
        if (root.status === "locked") root.fingerprintError = "Fingerprint unlock was interrupted. Try again."
        root.recheckStatusAfterUnlock()
      }
    })
  }

  // Only ever called after PamResult.Success.
  function onFingerprintPasswordRetrieved(raw) {
    if (!fingerprintAuthorized || !sshAuthSurfaceActive || status !== "locked") {
      fingerprintAuthorized = false
      forgetHeldPassword(raw)
      clearProcessCollectorSoon(keyringLookupMasterProc)
      return
    }
    fingerprintAuthorized = false
    // Not trimmed: edge spaces can be part of the password.
    var pw = String(raw || "")
    if (!pw) {
      fingerprintStored = false
      fingerprintMessage = ""
      fingerprintError = "No stored master password. Unlock with your password once to enable this."
      return
    }
    pendingUnlockFrom = "fingerprint"
    unlockVaultWithPassword(pw)
  }

  // Enrolling asks for the master password up front, like PIN setup.
  function beginFingerprintSetup() {
    fpSetupMaster = ""
    fpError = ""
    currentScreen = "fingerprint"
    Qt.callLater(function() { presenter.focusField("fpMaster") })
  }

  function abandonFingerprintSetup() {
    // A wrap still being written is removed when it lands.
    if (fpBusy) invalidateEpochOperation("fingerprintAdd")
    fpSetupActive = false
    fpBusy = false
    fpSetupMaster = ""
  }

  // The typed master password must open the envelope; a fingerprint wrap is
  // added. Nothing typed is stored.
  function submitFingerprintSetup() {
    if (fpBusy) return
    if (!quickUnlockAvailable) {
      fpError = quickUnlockUnavailableReason
      return
    }
    if (!fpSetupMaster) {
      fpError = "Confirm your master password to enable fingerprint unlock"
      return
    }
    fpError = ""
    fpBusy = true
    fpSetupActive = true
    var typed = fpSetupMaster
    fpSetupMaster = ""
    beginEpochOperation("fingerprintAdd")
    addQuickUnlockMethod(typed, { kind: "add-fingerprint" }, null, function(ok, why) {
      typed = ""
      root.fpBusy = false
      // Stale by the time it landed: remove the unwanted wrap.
      if (root.epochOperationIsStale("fingerprintAdd") || !root.fpSetupActive) {
        root.fpSetupActive = false
        if (ok) root.removeQuickUnlockMethod({ kind: "remove", method: "fingerprint" })
        return
      }
      root.fpSetupActive = false
      if (!ok) {
        root.fpError = root.quickUnlockErrorText(why, "Could not enable fingerprint unlock. Is the OS keyring available?")
        return
      }
      root.noteQuickUnlockEnabled("fingerprint")
      // The plaintext entry, if an older version left one, is superseded.
      root.legacyFingerprintStored = false
      root.requestMasterCredentialClear()
      root.recomputeFingerprintStored()
      root.writeSetting("fingerprintUnlock", true, "bool")
      root.flashNotification("Fingerprint unlock enabled")
      root.currentScreen = "settings"
    })
  }

  // The fingerprint wrap holds the envelope's data key in the clear, and the
  // key is never rotated, so the envelope goes with the wrap (see "Removing a
  // method from every account" in BitwardenModel.js): this account's PIN and
  // FIDO2 ways in go too, and writeEnvelope()'s refresh reads their rows off.
  function forgetFingerprintUnlock() {
    requestMasterCredentialClear()
    legacyFingerprintStored = false
    var notice = fingerprintForgottenText()
    if (envelopeSummary && envelopeSummary.fingerprint) {
      removeQuickUnlockMethod({ kind: "delete" })
    }
    fingerprintStored = false
    cancelFingerprintUnlock()
    fingerprintMessage = ""
    fingerprintError = ""
    flashNotification(notice)
  }

  // Names what the deletion took with it, from the account on screen's
  // summary; other accounts' rows read off once each is switched to.
  function fingerprintForgottenText() {
    var s = envelopeSummary
    var others = Boolean(s && s.fingerprint && (s.pin || (Array.isArray(s.fido) && s.fido.length > 0)))
    return others
      ? "Fingerprint unlock forgotten; the stored password was deleted, so set up PIN or security-key unlock again"
      : "Fingerprint unlock forgotten"
  }

  onFingerprintUnlockChanged: {
    if (!fingerprintUnlock) {
      cancelFingerprintUnlock()
      fingerprintMessage = ""
      fingerprintError = ""
      // Unconditional: fingerprintStored also goes false when the reader or
      // fprintd is missing, and a way in may still be stored.
      if (!started || !accountsLoaded) {
        forgetFingerprintUnlock()
        return
      }
      // Every account's envelope that has the wrap, and its legacy copy, not
      // only this one's; the purge's completion refreshes the summary.
      var notice = fingerprintForgottenText()
      legacyFingerprintStored = false
      fingerprintStored = false
      purgeQuickUnlockMethod("fingerprint")
      flashNotification(notice)
    } else {
      refreshFingerprintAvailability()
    }
  }

  // -------------------------------------------------------------------------
  // FIDO2 unlock
  // -------------------------------------------------------------------------
  //
  // FidoUnlock.qml owns the probe, the key request and the setup form; these
  // names parallel the fingerprint's for the lock screen and settings.

  // One presence method at a time: a second would wait for a touch that goes
  // nowhere.
  function startFidoUnlock() {
    cancelFingerprintUnlock()
    fidoUnlocker.startUnlock()
  }
  function cancelFidoUnlock() { fidoUnlocker.cancelUnlock() }
  // Step back from the key without abandoning the request it is holding.
  function releaseFidoUnlock() { fidoUnlocker.releaseSurface() }
  function beginFidoSetup() { fidoUnlocker.beginSetup() }
  function submitFidoSetup() { fidoUnlocker.submitSetup() }
  function runFidoSetup() { fidoUnlocker.runOmarchySetup() }
  function forgetFidoUnlock() { fidoUnlocker.forget("") }

  // Arm the FIDO2 key if one is ready, else the reader; both stay offered.
  function armPresenceUnlock() {
    if (fidoReady) {
      startFidoUnlock()
      return
    }
    // Re-probe: a key plugged in since the last probe arms itself when the
    // answer lands.
    if (fidoUnlock) fidoUnlocker.refresh()
    startFingerprintUnlock()
  }

  // -------------------------------------------------------------------------
  // Typed secrets in pinentry
  // -------------------------------------------------------------------------
  //
  // The master password (unlock, re-prompt) and the PIN are typed into the
  // plugin's own pinentry (pinentry/omarchy-pinentry), a separate process,
  // not into the panel: a string typed into the shell stays in its heap after
  // it is cleared and lands in a shell core dump. The pinentry runs through
  // the vault helper (Model.pinentryCommand()), which holds what was typed
  // under a name; the shell sees only that name (Model.heldSecretRef()).
  // Not available without the helper: while it is
  // starting, restarting or left stopped the panel waits for it rather than
  // offer its own field, which is used only where Model.typedSecretEntry()
  // says (pinentry off, unable to run here or declined, or the vault held in
  // the shell as allowVaultWithoutHelper allows). Email login and the item
  // forms are not covered.
  //
  // Set only by a probe that ran to its end and found the prompt unable to
  // run here (no frontend, or its `--check` failed) (Model.pinentryProbeMissing()):
  // a probe killed or still running leaves pinentry offered, for the same
  // reason as below.
  property bool pinentryMissing: false
  onPinentryMissingChanged: resetPinentryChoice()
  // A run that failed (a prompt that could not start, a helper that predates
  // the capture, or a prompt another program killed) is not
  // remembered: the next attempt opens pinentry again, and the notice offers
  // the panel's field. That field is used only once the user picks it
  // (declinePinentry()), and only until the panel closes or the vault locks
  // or unlocks. Remembering the failure would let any program running as you
  // kill pinentry once and have the master password typed into the shell.
  property bool pinentryDeclined: false
  property string pinentryNotice: ""
  // "pinentry", "wait" (for the vault helper; no field meanwhile) or "field".
  readonly property string typedSecretEntry: Model.typedSecretEntry({ usePinentry: usePinentry,
    missing: pinentryMissing, declined: pinentryDeclined, helperState: vaultHelperState })
  readonly property bool pinentryAvailable: typedSecretEntry === "pinentry"
  // Between the panel hiding for pinentry and pinentry's answer.
  property bool pinentryActive: false
  property var pinentryRun: null
  property var pinentryView: null
  property bool pinentryWasOpen: false
  // The panel showing again after pinentry: a resume, not a fresh open.
  property bool pinentryReturning: false
  // Pinentry was opened for the unlock form on this showing (on its own for a
  // default PIN or password method, or by picking one). Coming back from
  // pinentry, cancelled or not, does not open it again; a real close of the
  // panel, or the end of an SSH unlock request, does.
  property bool pinentryAutoAsked: false

  onSshUnlockRequestChanged: {
    if (sshUnlockRequest !== null || pinentryActive) return
    pinentryAutoAsked = false
    resetPinentryChoice()
  }
  // The helper's names for what was typed, while it is in use.
  property string pinentryMasterName: ""
  property string heldPinName: ""

  onOmarchyPinentryPathChanged: {
    resetPinentryChoice()
    probePinentry()
  }

  onUsePinentryChanged: resetPinentryChoice()

  // Pinentry again for the next secret, with no notice.
  function resetPinentryChoice() {
    pinentryDeclined = false
    pinentryNotice = usePinentry && pinentryMissing ? Model.pinentryMissingNotice() : ""
  }

  // The user picked the panel's field after pinentry failed.
  function declinePinentry() {
    if (pinentryActive) return
    pinentryDeclined = true
    pinentryNotice = "Typed here, it stays in the shell's memory until the shell restarts."
  }

  function probePinentry() {
    if (pinentryProbeProc.running) pinentryProbeProc.running = false
    pinentryProbeProc.command = Model.pinentryProbeCommand(omarchyPinentryPath)
    pinentryProbeProc.running = true
  }

  // Runs pinentry for `purpose` ("unlock", "pin", "reprompt"), with `error`
  // shown above the field on a retry. `done({ state, name })`: state is "ok"
  // (the helper holds the answer as `name`), "cancelled", "empty", "failed" or
  // "unavailable" (not run). The panel is hidden meanwhile so pinentry can
  // take the keyboard, and shown again after `done` returns, unless `done`
  // asked again.
  function requestPinentry(purpose, error, done) {
    if (!pinentryAvailable || pinentryRun !== null || pinentryProc.running || pinentryProc.runId !== 0) {
      done({ state: "unavailable", name: "" })
      return
    }
    var name = newHeldName()
    pinentryRun = { purpose: purpose, name: name, done: done }
    beginPinentry()
    var ask = {
      title: "Bitwarden",
      description: Model.pinentryDescription(purpose, userEmail),
      prompt: Model.pinentryPrompt(purpose),
      error: error,
      // The unlock's own floor, as for the field: a shorter PIN is asked for
      // again, not counted as a wrong attempt.
      minLength: purpose === "pin" ? Model.pinUnlockMinLength() : 0
    }
    pinentryProc.command = Model.pinentryCommand(omarchyPinentryPath, ask)
    // The description names the account: environment, not argv.
    pinentryProc.environment = Model.pinentryEnvironment(ask)
    pinentryProc.capture = "pinentry:" + name
    pinentryProc.running = true
  }

  function onPinentryExited(exitCode, held, stderrText) {
    var run = pinentryRun
    pinentryRun = null
    // Cancelled meanwhile. cancelPinentry() forgot the name, but pinentry may
    // have been answering: the helper then kept the answer after that.
    if (!run) {
      if (held) forgetVaultSecret(String(pinentryProc.capture).slice("pinentry:".length))
      return
    }
    var E = Model.pinentryExitCodes()
    var state = "failed"
    if (exitCode === 0 && held) state = "ok"
    // A cancel prints nothing; a helper that stopped says so on stderr.
    else if (exitCode === E.cancelled && String(stderrText || "").trim() === "") state = "cancelled"
    else if (exitCode === E.empty) state = "empty"
    else if (exitCode === E.short) state = "short"
    if (state !== "ok") forgetVaultSecret(run.name)
    // Not remembered (see pinentryDeclined): the user picks the field.
    pinentryNotice = state === "failed" ? Model.pinentryFailedNotice() : ""
    run.done({ state: state, name: run.name })
    // Unless done() asked again.
    if (pinentryRun === null) endPinentry()
  }

  // Hides the panel, which holds the keyboard, until the answer is in. Not a
  // close: nothing is abandoned (see onOpenedChanged).
  function beginPinentry() {
    if (pinentryActive) return
    closeLargeType()
    pinentryActive = true
    pinentryWasOpen = false
    pinentryView = null
    hideForPinentry()
  }

  // Hides every view's popout while pinentry asks, and remembers the one to
  // show again after. A panel closed now is left alone, and is shown again
  // only if it opens before the answer (panelShown()): one that never opened,
  // as for the SSH approval popup's unlock, stays closed.
  function hideForPinentry() {
    if (!pinentryActive || pinentryWasOpen || !opened) return
    pinentryWasOpen = true
    pinentryView = presenter
    eachView(function(view) { view.hidePopout() })
  }

  function endPinentry() {
    if (!pinentryActive) return
    pinentryActive = false
    var show = pinentryWasOpen && !opened && pinentryView !== null
    pinentryWasOpen = false
    var view = pinentryView
    pinentryView = null
    if (!show) return
    // Detached meanwhile (its monitor unplugged) it may be destroyed: the
    // presenter shows instead, or nothing when no view is left.
    if (views.indexOf(view) === -1) view = views.length > 0 ? presenter : null
    if (!view) return
    pinentryReturning = true
    view.showPopout()
  }

  // The panel showing again after pinentry resumes where it was; that is not
  // a fresh open. Whether this was one.
  function resumeFromPinentry() {
    if (!pinentryReturning) return false
    pinentryReturning = false
    restoreScreenFocus()
    return true
  }

  // Stops a pinentry in progress and forgets what it answered; the vault
  // locked or was left, another method unlocked it, or the panel was asked
  // for. The flow that asked hears "cancelled", once (its run is gone, so the
  // exit that follows answers nobody): the re-prompt waits on it.
  function cancelPinentry() {
    var run = pinentryRun
    pinentryRun = null
    if (pinentryProc.running) pinentryProc.running = false
    if (run) {
      forgetVaultSecret(run.name)
      run.done({ state: "cancelled", name: run.name })
    }
    endPinentry()
  }

  // The unlock screen's action: the master password, typed into pinentry.
  function unlockWithPinentry(error) {
    if (status !== "locked") {
      errorMessage = "Still checking the vault. Try again in a moment."
      return
    }
    if (isUnlocking || pinentryActive) return
    requestPinentry("unlock", error || "", function(r) {
      if (r.state === "ok") {
        pendingUnlockFrom = ""
        pinentryMasterName = r.name
        root.unlockVaultWithPassword(Model.heldSecretRef(r.name))
      } else if (r.state === "empty") {
        root.errorMessage = "Master password required"
      }
    })
  }

  // The same for the PIN; submitPinUnlock() judges it.
  function unlockPinWithPinentry(error) {
    // requestPinentry() refuses a second run; this also asks again from
    // inside an answer (a short PIN), while the panel is still hidden.
    if (!sshAuthSurfaceActive || !pinReady || isUnlocking || pinBusy) return
    if (status !== "locked") {
      pinUnlockError = "Still checking the vault. Try again in a moment."
      return
    }
    requestPinentry("pin", error || "", function(r) {
      if (r.state === "ok") {
        root.submitPinUnlock(Model.heldSecretRef(r.name))
        // Not taken up (the vault stopped being locked meanwhile).
        if (!root.pinUnlockSubmitted) root.forgetVaultSecret(r.name)
      } else if (r.state === "empty") {
        root.pinUnlockError = "Enter your PIN."
      } else if (r.state === "short") {
        root.pinUnlockError = "PIN must be at least " + Model.pinUnlockMinLength() + " digits"
        root.unlockPinWithPinentry(root.pinUnlockError)
      }
    })
  }

  // A wrong PIN typed into pinentry: ask again with the count shown, while
  // PIN unlock is still offered.
  function retryPinentryPin() {
    if (pinReady && status === "locked") Qt.callLater(function() { root.unlockPinWithPinentry(root.pinUnlockError) })
  }

  // The PIN the helper holds for the unlock in flight, forgotten; whether
  // there was one.
  function releaseHeldPin() {
    var name = heldPinName
    heldPinName = ""
    if (!name) return false
    forgetVaultSecret(name)
    return true
  }

  // The re-prompt's confirmation: the master password, typed into pinentry,
  // judged by submitReprompt(). A wrong one asks again.
  function submitRepromptWithPinentry(error) {
    if (!repromptPending || repromptBusy) return
    var id = repromptItemId
    var epoch = repromptEpoch
    repromptBusy = true
    requestPinentry("reprompt", error || "", function(r) {
      var current = root.repromptPending && root.repromptItemId === id && root.repromptEpoch === epoch
      if (current) root.repromptBusy = false
      if (r.state !== "ok") {
        if (current && r.state === "failed") root.repromptError = Model.pinentryFailedNotice()
        else if (current && r.state === "empty") root.repromptError = "Enter your master password."
        return
      }
      if (!current) {
        root.forgetVaultSecret(r.name)
        return
      }
      root.submitReprompt(Model.heldSecretRef(r.name), function(outcome) {
        root.forgetVaultSecret(r.name)
        if (outcome === "wrong") root.submitRepromptWithPinentry("That is not your master password.")
      })
    })
  }

  // -------------------------------------------------------------------------
  // Unlock and lock
  // -------------------------------------------------------------------------

  function unlockVault() {
    // No `bw unlock` is waiting until status says locked (it is "checking"
    // for a few seconds after a start); the typed text is kept.
    if (status !== "locked") {
      errorMessage = "Still checking the vault. Try again in a moment."
      return
    }
    pendingUnlockFrom = ""
    unlockVaultWithPassword(masterPassword)
  }

  function unlockVaultWithPassword(pass) {
    var p = String(pass === undefined || pass === null ? "" : pass)
    if (!p) {
      errorMessage = "Master password required"
      return
    }
    cancelFingerprintUnlock()
    cancelFidoUnlock()
    errorMessage = ""
    isUnlocking = true
    // Held until the result; the FIFO writer reads it as BW_PASSWORD (the
    // prewarmed unlockProc never sees it).
    pendingUnlockPassword = p
    prepareUnlock()
    unlockSubmitted = true
    writeAuthPassword("unlock", p)
  }

  function onUnlockOutput(stdoutText, stderrText, exitCode) {
    isUnlocking = false
    var out = String(stdoutText || "").trim()
    var err = String(stderrText || "").trim()
    var terminalRun = secretTerminalUnlockRun(pendingUnlockPassword)

    // The helper's marker with no key kept behind it: a lock or another
    // forget overtook this run, and the helper let its key go. Nothing is
    // unlocked, and the password was not refused. (Without the helper the
    // output is the key itself, never the marker.)
    var keyDropped = exitCode === 0 && Model.extractSessionToken(out) === Model.vaultHeldSession()
      && !unlockProc.sessionHeld

    if (exitCode === 0 && out && !keyDropped) {
      fingerprintFromEnvelope = false
      onUnlockSuccess(out)
      // This epoch's unlock came from the terminal, under a screen not seen
      // unlocked: one at an unlocked desktop is an ordinary unlock.
      if (terminalRun && status === "unlocked" && !secretScreenAllowsPrompt()) secretTerminalUnlockEpoch = vaultEpoch
      if (terminalRun) finishSecretTerminalRun(terminalRun, status === "unlocked" ? "ok" : "failed")
    } else if (keyDropped || (exitCode === 0 && !err)) {
      if (terminalRun) finishSecretTerminalRun(terminalRun, "failed")
      // `bw` exits 0 with nothing at all when it never got a password (it
      // falls back to a prompt it cannot show): not a wrong one.
      pinentryMasterName = ""
      forgetHeldPassword(pendingUnlockPassword)
      pendingUnlockPassword = ""
      forgetHeldPassword(pendingPinForMigration)
      pendingPinForMigration = ""
      pendingUnlockFrom = ""
      fingerprintFromEnvelope = false
      pinFromEnvelope = false
      fidoFromEnvelope = false
      errorMessage = keyDropped ? "Unlock was interrupted. Try again."
        : "Could not deliver the password to Bitwarden. Please try again."
      Qt.callLater(prepareUnlock)
    } else {
      // A master password typed into pinentry that `bw` refused: forgotten,
      // and asked for again. Any other failure is shown as it is.
      var askAgain = pinentryMasterName !== "" && Model.isWrongMasterPassword(err)
      pinentryMasterName = ""
      if (terminalRun) {
        finishSecretTerminalRun(terminalRun,
          pendingUnlockFrom === "terminal" && Model.isWrongMasterPassword(err) ? "wrong" : "failed")
      }
      // A terminal's password: the answer went there, and the desktop's
      // form is left as it was.
      if (pendingUnlockFrom === "terminal") {
        pendingUnlockFrom = ""
        forgetHeldPassword(pendingUnlockPassword)
        pendingUnlockPassword = ""
        if (Model.isWrongMasterPassword(err)) {
          Qt.callLater(prepareUnlock)
          return
        }
      }
      var fromEnvelope = (pendingUnlockFrom === "fingerprint" && fingerprintFromEnvelope)
        || (pendingUnlockFrom === "pin" && pinFromEnvelope)
        || (pendingUnlockFrom === "fido" && fidoFromEnvelope)
      // A held password stays only where a re-seal needs it
      // (rotationOldPassword, below); otherwise nothing uses it again.
      if (!fromEnvelope) {
        forgetHeldPassword(pendingUnlockPassword)
        pendingUnlockPassword = ""
      }
      forgetHeldPassword(pendingPinForMigration)
      pendingPinForMigration = ""
      if (askAgain && pendingUnlockFrom === "") {
        Qt.callLater(prepareUnlock)
        unlockWithPinentry("That is not your master password.")
        return
      }
      // A stored secret the vault rejects: say which method went stale.
      if (pendingUnlockFrom === "fingerprint" || pendingUnlockFrom === "fido" || pendingUnlockFrom === "pin") {
        if (pendingUnlockFrom === "fingerprint" && fingerprintFromEnvelope) {
          // Changed elsewhere: keep the method and remember the old password so
          // the next typed unlock re-seals the envelope.
          pendingUnlockFrom = ""
          fingerprintFromEnvelope = false
          rotationOldPassword = pendingUnlockPassword
          pendingUnlockPassword = ""
          fingerprintMessage = "Your master password was changed. Unlock with the new one once; fingerprint unlock will follow it."
        } else if (pendingUnlockFrom === "fingerprint") {
          pendingUnlockFrom = ""
          requestMasterCredentialClear()
          fingerprintStored = false
          fingerprintMessage = "Stored password no longer valid. Unlock with your master password to re-enable fingerprint unlock."
        } else if (pendingUnlockFrom === "fido" && fidoFromEnvelope) {
          // Changed elsewhere, as for fingerprint.
          pendingUnlockFrom = ""
          fidoFromEnvelope = false
          rotationOldPassword = pendingUnlockPassword
          pendingUnlockPassword = ""
          fidoUnlocker.failure = "Your master password was changed. Unlock with the new one once; FIDO2 unlock will follow it."
        } else if (pendingUnlockFrom === "fido") {
          pendingUnlockFrom = ""
          fidoUnlocker.forget("Stored password no longer valid. Unlock with your master password to re-enable FIDO2 unlock.", false)
        } else if (pendingUnlockFrom === "pin" && pinFromEnvelope) {
          // Changed elsewhere, as for fingerprint.
          pendingUnlockFrom = ""
          pinFromEnvelope = false
          rotationOldPassword = pendingUnlockPassword
          pendingUnlockPassword = ""
          pinUnlockError = "Your master password was changed. Unlock with the new one once; PIN unlock will follow it."
        } else if (pendingUnlockFrom === "pin") {
          pendingUnlockFrom = ""
          clearPin()
          pinUnlockError = "Your master password changed, so the PIN no longer works. Unlock with your password and set a new PIN."
        }
        errorMessage = ""
        focusAppropriateField()
        Qt.callLater(prepareUnlock)
        return
      }
      if (err.indexOf("not logged in") !== -1) {
        followVaultClosedInSshAgent("unauthenticated")
        status = "unauthenticated"
        currentScreen = "login"
        errorMessage = "You are not logged in. Please log in below."
      } else {
        errorMessage = Model.isWrongMasterPassword(err) ? "That is not your master password."
          : (Model.bwErrorText(err) || "Unlock failed: invalid master password")
        Qt.callLater(prepareUnlock)
      }
    }
  }

  function onUnlockSuccess(rawSession) {
    var s = Model.extractSessionToken(rawSession)
    masterPassword = ""
    clearLoginAttempt()
    initialSyncAttempted = false
    syncLoginFieldsToState()
    isUnlocking = false
    unlockSubmitted = false
    pinentryMasterName = ""
    // Another method unlocked the vault while pinentry was asking.
    cancelPinentry()
    resetPinentryChoice()
    if (!s) {
      forgetHeldPassword(pendingUnlockPassword)
      forgetHeldPassword(pendingPinForMigration)
      errorMessage = "Unlock did not return a session key"
      return
    }

    session = s
    vaultEpoch += 1
    status = "unlocked"
    currentScreen = "main"
    flashNotification("Vault unlocked successfully!")
    // A sign-in the account list does not know yet: `bw status` names it
    // once the list has painted (noteActiveAccount()).
    if (!accountId || !Model.registryHasAccount(accountRegistry, activeSlot)) statusRefreshAfterItems = true

    storeCurrentSession()

    // A typed password `bw` accepted is the only source of the stored one;
    // this also re-seals after a change made elsewhere.
    if (pendingUnlockPassword && pendingUnlockFrom === "") {
      // A password typed into pinentry is held by the helper: forgotten
      // once the stored copy has been dealt with.
      storeAcceptedMasterPassword(pendingUnlockPassword, forgetHeldAfter(pendingUnlockPassword))
    } else {
      forgetHeldPassword(rotationOldPassword)
      rotationOldPassword = ""
    }
    // The unlock is done with a password a quick-unlock method produced: drop
    // it now, unless the legacy PIN migration still has to use it (it forgets
    // it and the PIN when it ends). A typed password (from === "") is used by
    // the re-seal above, which forgets it when it ends.
    if (pendingUnlockFrom === "pin" && !pinFromEnvelope && pendingPinForMigration && pendingUnlockPassword) {
      migrateLegacyPin(pendingUnlockPassword, pendingPinForMigration)
    } else {
      if (pendingUnlockFrom !== "") forgetHeldPassword(pendingUnlockPassword)
      forgetHeldPassword(pendingPinForMigration)
    }
    pendingPinForMigration = ""
    pinFromEnvelope = false
    fidoFromEnvelope = false
    pendingUnlockPassword = ""
    pendingUnlockFrom = ""
    pinEntry = ""
    pinAttempts = 0
    pinError = ""
    pinUnlockError = ""
    fingerprintMessage = ""
    fingerprintError = ""

    beginInitialVaultLoad(true, false)
    resetAutoLockTimer()
    focusAppropriateField()
  }

  function lockVault() {
    closeFilterGroup()
    cancelAuthPrewarm()
    clearClipboard()
    // Before `bw lock`, so the companion denies first; never waited on.
    applySshAgentLifecycle("lock")
    requestBwLock()
    // Unconditional: the setting may have been turned off after a session
    // was stored. Clearing nothing is harmless.
    requestSessionCredentialClear()

    dropVaultState()
    // Signed out (the IPC `lock`, a helper lost meanwhile): there is no vault
    // to lock, and the unlock form would ask for an account that is not
    // there. The cleanup above is all of it.
    if (status === "unauthenticated") return
    status = "locked"
    currentScreen = "locked"
    fingerprintMessage = ""
    fingerprintError = ""
    flashNotification("Vault locked")
    focusAppropriateField()
    // Arm whichever method the lock screen offers.
    if (sshAuthSurfaceActive) armPresenceUnlock()
  }

  // -------------------------------------------------------------------------
  // `bw lock`
  // -------------------------------------------------------------------------
  //
  // Each lock runs with the environment of the moment it was asked for (the
  // session being locked and its account's data directory), one at a time.
  // A failed lock is retried once, then `bw status` (with that session) says
  // whether it is really still unlocked, and if so the user is told. The
  // environment, which holds the session, is dropped as soon as the lock settles.
  property var lockRun: null
  property var lockQueue: []

  // Each lock keeps its own copy of the key (holdSession()): the vault state
  // is dropped right after this, and the lock and its `bw status` check need
  // the key of the account being left.
  property int lockSeq: 0

  function requestBwLock() {
    if (!session) return
    lockSeq += 1
    var name = "lock" + lockSeq
    holdSession(name)
    lockQueue = lockQueue.concat([{ env: bwEnv(), key: name, attempts: 0, checking: false }])
    pumpBwLock()
  }

  function lockSecretNames() {
    var names = lockQueue.map(function(run) { return run.key })
    if (lockRun) names.push(lockRun.key)
    return names
  }

  function pumpBwLock() {
    if (lockRun !== null || lockProc.running || lockQueue.length === 0) return
    var queue = lockQueue.slice()
    lockRun = queue.shift()
    lockQueue = queue
    runBwLockStep()
  }

  function runBwLockStep() {
    var run = lockRun
    if (!run) return
    // A Process can still read as running inside its own exit handler.
    if (lockProc.running) {
      Qt.callLater(runBwLockStep)
      return
    }
    if (!run.checking) run.attempts += 1
    lockProc.environment = run.env
    var inject = {}
    inject[Model.sessionEnvVar()] = "secret:" + run.key
    lockProc.inject = inject
    lockProc.command = run.checking ? Model.statusCommand() : Model.lockCommand()
    lockProc.running = true
  }

  function onBwLockExited(exitCode, stdout) {
    var run = lockRun
    if (!run) return
    if (run.checking) {
      var st = exitCode === 0 ? Model.parseStatus(stdout) : null
      if (st && st.unlocked) {
        console.warn("qs-bitwarden-cli: bw lock failed twice and bw status still reports the vault unlocked")
        errorMessage = "Bitwarden did not lock: its session key still works. Run `bw lock` in a terminal."
      } else if (!st) {
        console.warn("qs-bitwarden-cli: bw lock failed twice and bw status could not confirm the lock")
      }
      finishBwLock()
      return
    }
    if (exitCode === 0) {
      finishBwLock()
      return
    }
    console.warn("qs-bitwarden-cli: bw lock failed (exit " + exitCode + ")"
      + (run.attempts < 2 ? "; retrying" : "; checking bw status"))
    if (run.attempts >= 2) run.checking = true
    Qt.callLater(runBwLockStep)
  }

  function finishBwLock() {
    if (lockRun) forgetVaultSecret(lockRun.key)
    lockRun = null
    lockProc.environment = {}
    // A `bw status` check's answer names the account.
    lockStdout.text = ""
    Qt.callLater(pumpBwLock)
    maybeAckSleep()
  }

  function vaultStatePresent() {
    return !!session || status === "unlocked" || items.length > 0
      || organizations.length > 0 || folders.length > 0 || detailItem !== null
      || sends.length > 0 || itemPayloadJson !== "" || sendPayloadJson !== ""
  }

  // The local purge for every way an open vault becomes unusable, separate
  // from `bw lock` and the keyring so a failed status can fail closed.
  function dropVaultState() {
    if (errorMessage === autoSyncError) errorMessage = ""
    // A list-read failure belongs to the vault being dropped, and so does the
    // note of which message it was.
    if (listReadError !== "" && errorMessage === listReadError) errorMessage = ""
    listReadError = ""
    // A refused or waiting save or delete names its item.
    if (itemChangeError !== "" && errorMessage === itemChangeError) errorMessage = ""
    itemChangeError = ""
    // So can a notice (a link being opened, a file saved).
    flashMessage = ""
    lastSyncAttemptAt = 0
    lastSyncAt = 0
    backgroundSync = false
    autoSyncReloadPending = false
    initialSyncAttempted = false
    pinUnlockSubmitted = false
    cancelEnvelopeUnlockJobs(true)
    // A question for the old vault's password is no longer wanted.
    cancelPinentry()
    resetPinentryChoice()
    cancelFingerprintUnlock()
    cancelFidoUnlock()
    cancelAttachmentDownloads()
    session = ""
    forgetVault()
    vaultEpoch += 1
    sshAgentLoadFailStreak = 0
    readEpochs = ({})
    queuedReads = ({})
    listRereadOwed = false
    // The helper drops what it had staged with the rest (forgetVault()).
    listProc.staged = 0
    listProc.committing = 0
    listCommitText = ""
    listCommitRetried = false
    createdItemHandoff = null
    masterPassword = ""
    itemsLoadedAt = 0
    orgsLoadedAt = 0
    foldersLoadedAt = 0
    items = []
    filteredItems = []
    // What the window suggested came from the list just dropped
    // (clearContextMatch(), spelled out).
    contextMatchKey = ""
    suggestedItems = []
    detectedContext = null
    learnedIds = ({})
    organizations = []
    folders = []
    selectedOrg = "all"
    selectedFolder = "all"
    openFilterGroup = ""
    searchQuery = ""
    // What the helper was asked and answered (invalidateHelperSearch(),
    // spelled out): the text and the ids of the items it matched.
    searchAnsweredQuery = ""
    searchAnsweredIds = null
    searchAskedQuery = ""
    selectedCategory = "all"
    selectedIndex = 0
    // Quick Access shows this vault, and the recents name its items; neither
    // outlives it (never written anywhere).
    quickAccessOpen = false
    recentIds = []
    detailItem = null
    previewing = false
    copiedKey = ""
    reselectId = ""
    revealedFields = ({})
    attachmentSaved = ({})
    // A refused save's form holds what was typed (a password included) and
    // must not be reopenable after a lock, logout or account switch.
    failedSave = null
    // A save or delete still running: its form (passwords, TOTP keys, notes)
    // and the row it would put back. Its exit is refused as stale.
    pendingSave = null
    pendingDelete = null
    resetItemForm()
    totpFollowupActive = false
    isLoading = false
    isUnlocking = false
    isSyncing = false
    metadataLoadPending = false
    metadataForceRefresh = false
    statusRefreshAfterItems = false
    syncReloadPending = false
    sendsLoading = false
    sendBusy = false
    genBusy = false
    pendingUnlockPassword = ""
    sessionStorePending = false
    dropVaultSecrets()
  }

  // A locked vault holds nothing from the vault and nothing that would reopen
  // it: generated values, half-typed forms, payload JSON, setup passwords. The
  // shell lives all session, so anything surviving a lock survives everything.
  function dropVaultSecrets() {
    closeLargeType()
    detailPassword = ""
    clearRepromptGrant()
    liveTotp = ""
    totpRequestItemId = ""
    totpQueuedItemId = ""
    totpQueuedEpoch = -1
    totpRestartPending = false
    totpCopyItemId = ""
    passwordCopyItemId = ""
    passwordCopyNotice = ""
    disarmAutoType()
    stopAutoType()
    totpFollowupItem = null
    totpFollowupCode = ""
    genValue = ""
    // Watchtower: the report, the breach marks and check, the rotation
    // session (its staged password went with forgetVault()).
    watchtowerReport = null
    watchtowerBusy = false
    watchtowerError = ""
    watchtowerFilter = "all"
    watchtowerBreached = ({})
    cancelBreachCheck()
    breachRan = false
    breachChecked = 0
    breachTotal = 0
    breachFailed = 0
    breachError = ""
    rotationItemId = ""
    rotationItemName = ""
    rotationSecretName = ""
    rotationStagingName = ""
    rotationAutoSaveName = ""
    rotationOpenSite = false
    rotationSiteOpened = false
    rotationSaving = false
    rotationSaveRef = ""
    rotationSaved = null
    rotationStageProc.stdinText = ""
    if (rotationStageProc.running) rotationStageProc.running = false
    formPassword = ""
    formTotp = ""
    formCustomFields = []
    formNewCustomFieldName = ""
    formCustomFieldLabelDraft = ""
    itemPayloadJson = ""
    clearShareState()
    sends = []
    sendPayloadJson = ""
    sendFormName = ""
    sendFormText = ""
    sendFormPassword = ""
    sendError = ""
    // A confirmed re-prompt leaves its item's name (cancelReprompt() runs
    // only for one still waiting).
    repromptItemName = ""
    // The old master password a refused quick unlock left for a re-seal
    // (storeAcceptedMasterPassword()). It used to outlive the lock; without
    // it the next re-seal falls back to the fingerprint wrap or marks the
    // envelope stale, losing nothing.
    rotationOldPassword = ""
    clearLoginAttempt()
    syncLoginFieldsToState()
    pinEntry = ""
    // A legacy PIN kept for a migration whose unlock this lock interrupted
    // (one the helper held went with forgetVault()).
    pendingPinForMigration = ""
    pinSetupPin = ""
    pinSetupConfirm = ""
    pinSetupMaster = ""
    fpSetupMaster = ""
    pendingAssociationsJson = ""
    fidoUnlocker.dropSecrets()
    scrubSecretBuffers()
  }

  // The collectors those values came from still hold them; they are scrubbed
  // too (see "Collector scrubbing" in BitwardenModel.js). Built on demand:
  // these ids are declared further down.
  function secretProcesses() {
    return [
      statusProc, sessionHandoffProc, keyringLookupProc, pinUnlockProc, keyringLookupMasterProc,
      loginProc, unlockProc, listProc, listOrgsProc, listFoldersProc, orgCollectionsProc,
      getItemProc, getTotpProc, generateProc, listSendsProc, createSendProc,
      copyPasswordProc, autoTypeReadProc, envelopeProc,
      createItemProc, editItemProc, deleteItemProc, createFolderProc, attachmentProc,
      associationsReadProc, generateServeRequestProc
    ].concat(fidoUnlocker.secretProcesses())
  }

  function scrubSecretBuffers() {
    scrubPending = secretProcesses()
    scrubStep()
    if (scrubPending.length) scrubRetry.restart()
  }

  // Running processes are skipped (their read is still wanted) and retried.
  function scrubStep() {
    var pass = Model.scrubPass(scrubPending)
    for (var i = 0; i < pass.start.length; i++) {
      pass.start[i].command = Model.scrubCommand()
      pass.start[i].running = true
    }
    scrubPending = pass.waiting
  }

  // Must be asked first by every handler: a scrub's empty, zero-exit result
  // would otherwise read as a success.
  function finishScrubRun(proc) {
    if (!Model.isScrubCommand(proc.command)) return false
    scrubPending = Model.finishScrub(scrubPending, proc)
    if (!scrubPending.length) scrubRetry.stop()
    return true
  }

  function clearProcessCollectorSoon(proc) {
    Qt.callLater(function() {
      if (proc.running) return
      // A submit can land between scheduling and running; do not take its
      // process for the scrub.
      if (proc === loginProc
          && (loginSubmitAfterPrewarmStop || loginPrepareAfterPrewarmStop
              || deviceVerificationPending || loginSubmitted)) return
      proc.command = Model.scrubCommand()
      proc.running = true
    })
  }

  // -------------------------------------------------------------------------
  // Vault data
  // -------------------------------------------------------------------------

  // Stamped when a reader starts and checked when its answer arrives: a `bw`
  // in flight at lock time cannot be recalled, only refused (see "Vault
  // generation" in BitwardenModel.js).
  function beginEpochOperation(name) {
    readEpochs[name] = vaultEpoch
  }

  function epochOperationIsStale(name) {
    return Number(readEpochs[name]) !== Number(vaultEpoch)
  }

  function invalidateEpochOperation(name) {
    readEpochs[name] = vaultEpoch - 1
  }

  function beginVaultRead(name) {
    beginEpochOperation(name)
  }

  function vaultReadIsStale(name) {
    return Model.vaultReadIsStale(readEpochs[name], vaultEpoch, !!session)
  }

  // Whether an earlier run still holds `proc`: running (a lock's scrub
  // included), or stopped with its exit still to come. Setting `running`
  // again then starts nothing, and that run's answer is the next to arrive.
  function vaultProcBusy(proc) {
    return proc.running || (proc.runId !== undefined && proc.runId !== 0) || proc.committing > 0
  }

  // Whether `proc` is running reader `name` for the open vault. A request
  // that needs nothing newer than that run will bring is served by it.
  function vaultReadRunning(name, proc) {
    return proc.running && !Model.isScrubCommand(proc.command) && !vaultReadIsStale(name)
  }

  // Starts reader `name` on its shared process: `launch()` sets the command
  // and runs it. The generation is stamped here, when the run starts, so the
  // answer is judged against the vault it was started for. While an earlier
  // run holds the process the read waits in `queuedReads` (the newest one
  // only) and starts when that run exits (supersededVaultRead()); nothing of
  // the process is touched meanwhile.
  function startVaultRead(name, proc, launch) {
    if (vaultProcBusy(proc)) {
      queuedReads[name] = { epoch: vaultEpoch, launch: launch }
      return
    }
    delete queuedReads[name]
    beginVaultRead(name)
    launch()
  }

  // Asked on every exit of a reader's process, a scrub's included. True when
  // a newer read was waiting: the answer that just arrived is not the one
  // wanted and must not be used, and the waiting read starts now if it is
  // still for the open vault.
  function supersededVaultRead(name) {
    var queued = queuedReads[name]
    if (!queued) return false
    delete queuedReads[name]
    if (queued.epoch === vaultEpoch && session) {
      beginVaultRead(name)
      queued.launch()
    }
    return true
  }

  // Items first; organizations and folders wait for deferredMetadataTimer.
  // Every bw locks data.json for each read of its state and sleeps 100 ms or
  // more when another bw holds it, so the three started together made the
  // item list about 0.5 s slower. On a session `bw status` has not confirmed
  // yet, the metadata waits for that as well.
  function beginInitialVaultLoad(showSpinner, forceMetadata) {
    metadataLoadPending = true
    metadataForceRefresh = forceMetadata === true
    loadItems(showSpinner)
  }

  function loadPendingMetadata() {
    if (status !== "unlocked" || !metadataLoadPending) return
    var force = metadataForceRefresh
    metadataLoadPending = false
    metadataForceRefresh = false
    loadOrganizations(force)
    loadFolders(force)
  }

  // Stale-while-revalidate: show what is in memory at once and refresh behind
  // it; the spinner is only for when there is nothing to show.
  function ensureItemsFresh() {
    var haveItems = items.length > 0
    var stale = (Date.now() - itemsLoadedAt) >= itemsFreshMs

    if (haveItems) {
      if (activeWindowData) handleActiveWindowDetected(activeWindowData)
      else rebuildFilter()
      if (!stale) return
    }

    beginInitialVaultLoad(!haveItems, false)
  }

  // `showSpinner` defaults to true; background refreshes pass false.
  function loadItems(showSpinner) {
    if (!session) {
      abandonSyncReload()
      return
    }
    if (showSpinner !== false) isLoading = true
    listCommitRetried = false
    // A read of this vault as it is now is already running (the early read
    // included): it serves this request.
    if (vaultReadRunning("items", listProc) && listReadChanges === vaultChanges) return
    listReadMode = Model.vaultListMode(dependencies)
    if (listReadMode === "blocked") {
      isLoading = false
      // No list read to wait for.
      loadPendingMetadata()
      abandonSyncReload()
      errorMessage = Model.vaultListBlockedMessage(dependencies)
      listReadError = errorMessage
      return
    }
    // Behind a run still going (an account just left, a lock's scrub, a
    // read from before a save, delete or sync), this read waits for it to
    // exit.
    startVaultRead("items", listProc, function() { root.startVaultListRead(false) })
  }

  // The reload a sync ends with (onSyncFinished(), maybeAutoSync()) cannot
  // run: the sync is over, or "syncing" would stand until a lock. A plain
  // load owes no sync and clears nothing.
  function abandonSyncReload() {
    if (!syncReloadPending) return
    isSyncing = false
    syncReloadPending = false
    backgroundSync = false
    autoSyncReloadPending = false
  }

  // The only launcher of the item read, with or without the agent branch.
  // `retrying` (after a failed fan-out) never carries the branch.
  function startVaultListRead(retrying) {
    // Keys go to the agent only from a read of a confirmed session;
    // maybeStartupLoad() loads them once the status has confirmed it.
    listReadEarly = status !== "unlocked"
    var useAgent = !retrying && !listReadEarly && sshAgentGateOpen && Model.isValidLoadId(sshAgentNextLoadId)
    if (useAgent) {
      sshAgentEpoch += 1
      sshAgentLoadId = sshAgentNextLoadId
      sshAgentNextLoadId = ""
      sshAgentLoadActive = true
      sshAgentLoadedForVaultEpoch = root.vaultEpoch
      if (sshAgentProc.stdinEnabled) {
        sshAgentProc.write(Model.sshAgentLoadBeginLine(sshAgentEpoch, sshAgentLoadId))
      }
    }
    listAgentBranchActive = useAgent
    listReadChanges = vaultChanges
    listProc.environment = root.vaultListEnv(useAgent ? sshAgentLoadId : "")
    listProc.command = Model.sanitizedListCommand({ agentBranch: useAgent })
    listProc.running = true
  }

  // The nonce goes to jq in the environment, not argv.
  function vaultListEnv(loadId) {
    var env = root.bwEnv()
    env[Model.loadIdEnvVar()] = loadId !== "" ? loadId : null
    return env
  }

  function onListFinished(rawJson) {
    isLoading = false
    if (vaultReadIsStale("items")) return
    listCommitRetried = false
    if (errorMessage === listReadError) errorMessage = ""
    listReadError = ""
    // One parse for both: parsing the list once per consumer cost several
    // whole-vault parses on the GUI thread per load.
    var vault = Model.readSanitizedVault(rawJson)
    sshCapability = vault.sshCapability
    items = vault.items
    vault = null
    itemsLoadedAt = Date.now()
    // The helper has taken this list (commitStagedList()), so a request held
    // for the unlock can find its items.
    secretListEpoch = vaultEpoch
    refreshDerivedFromItems()
    if (watchtowerReport) runAudit()
    reconcileOpenDetail()
    recheckArmedAutoType()
    recheckTotpFollowup()
    recheckLargeType()
    if (syncReloadPending) {
      syncReloadPending = false
      isSyncing = false
      if (!backgroundSync) flashNotification("Vault synced with Bitwarden")
      backgroundSync = false
    }
    if (metadataLoadPending || statusRefreshAfterItems) deferredMetadataTimer.restart()
    // The first read usually beat the handshake; see whether a load is owed.
    maybeStartupLoad()
  }

  function onListProcessExited(exitCode, rawJson, stderrText) {
    if (finishScrubRun(listProc)) {
      supersededVaultRead("items")
      return
    }
    var hadAgentBranch = listAgentBranchActive
    var wasEarly = listReadEarly
    // What the helper set aside of this read, taken before another starts.
    var staged = listProc.staged
    listProc.staged = 0
    listAgentBranchActive = false
    listReadEarly = false
    endSshAgentLoad(exitCode === 0)
    // An answer that will not be shown (a newer read is waiting, or it is a
    // snapshot from before a save, delete or sync) gave the SSH agent this
    // vault's keys as they were a moment ago. They are kept (ending the load
    // as failed would lock the agent), and a load is owed again: the read
    // that replaces this one starts before the next nonce is in, so it is
    // the list that is shown that is followed by one (maybeStartupLoad()).
    var notShown = !!queuedReads["items"]
      || (exitCode === 0 && !vaultReadIsStale("items") && listSnapshotOutdated())
    if (hadAgentBranch && notShown && !vaultReadIsStale("items")) sshAgentLoadedForVaultEpoch = -1
    // A read asked for since this run started replaces its answer.
    if (queuedReads["items"]) discardStagedList(staged)
    if (supersededVaultRead("items")) {
      listRetriedWithoutAgent = false
      return
    }

    if (exitCode === 0) {
      listRetriedWithoutAgent = false
      // A snapshot from before a save or delete finished would take the saved
      // row away again, or bring the deleted one back: read again instead,
      // and the helper drops what it set aside of this one (a helper from
      // before staging has already taken it). What an accepted list settles
      // (the sync, the spinner) waits for that.
      if (!vaultReadIsStale("items") && listSnapshotOutdated()) {
        discardStagedList(staged)
        if (itemChangeRunning()) listRereadOwed = true
        // While an SSH approval waits, a key load would fail it. An
        // automatic sync's reload is already owed and holds off for that
        // (maybeAutoSync(), on its timer): this read is left to it.
        else if (autoSyncReloadPending && !isLoading
            && (sshTotalPendingCount > 0 || secretPendingCount > 0)) return
        else startVaultRead("items", listProc, function() { root.startVaultListRead(false) })
        return
      }
      // A secret request arrived while an automatic sync's reload was being
      // read: taking the list now would get its approval refused. The reload
      // is owed again (maybeAutoSync()).
      if (staged && backgroundSync && syncReloadPending && !isLoading && secretPendingCount > 0
          && !vaultReadIsStale("items")) {
        discardStagedList(staged)
        isSyncing = false
        syncReloadPending = false
        backgroundSync = false
        autoSyncReloadPending = true
        return
      }
      // What the helper set aside of this read becomes its items first, and
      // the list is shown when it has (commitStagedList()). Nothing set
      // aside: a helper from before staging has taken the read already.
      if (staged && !vaultReadIsStale("items")) {
        commitStagedList(staged, rawJson)
        return
      }
      discardStagedList(staged)
      onListFinished(rawJson)
      return
    }
    discardStagedList(staged)

    // The agent must never cost the item list: retry once without it.
    if (hadAgentBranch && !listRetriedWithoutAgent && !vaultReadIsStale("items")) {
      listRetriedWithoutAgent = true
      beginVaultRead("items")
      startVaultListRead(true)
      return
    }
    listRetriedWithoutAgent = false

    // An early read that failed after the status confirmed the session is
    // asked again, now as an ordinary read that reports its own failure.
    if (wasEarly && status === "unlocked" && !vaultReadIsStale("items")) {
      beginVaultRead("items")
      startVaultListRead(false)
      return
    }

    listReadFailed(stderrText, wasEarly)
  }

  // A list read that failed for good, or whose commit the helper refused
  // twice: what an accepted list would have settled is given up.
  function listReadFailed(stderrText, wasEarly) {
    listCommitRetried = false
    isLoading = false
    isSyncing = false
    syncReloadPending = false
    backgroundSync = false
    // The metadata no longer waits for a list that is not coming.
    loadPendingMetadata()
    metadataLoadPending = false
    metadataForceRefresh = false
    if (statusRefreshAfterItems) {
      statusRefreshAfterItems = false
    }
    // Before the status answers, a failure is most likely a stale session,
    // which the status will report as locked.
    if (!vaultReadIsStale("items") && !wasEarly) {
      errorMessage = Model.vaultListFailureMessage(stderrText, dependencies, listReadMode)
      listReadError = errorMessage
      // The list on screen is not known to be current (this may have been
      // the re-read of a snapshot that was refused): the next time it is
      // wanted it is read again (ensureItemsFresh()).
      itemsLoadedAt = 0
    }
  }

  // Whether the list read that just ended started before a save or delete
  // finished, or one is still running.
  function listSnapshotOutdated() {
    return listReadChanges !== vaultChanges || itemChangeRunning()
  }

  // A save or delete of the open vault still running. One left over from a
  // vault since dropped is not this vault's business: its answer is refused.
  function itemChangeRunning() {
    return (!!pendingSave && !vaultReadIsStale("itemSave")) || (!!pendingDelete && !vaultReadIsStale("itemDelete"))
  }

  // A save or delete has finished: a list read still going is from before
  // it, and the read a snapshot was held back for runs now, after it.
  function settleOwedListRead() {
    vaultChanges += 1
    if (!listRereadOwed || itemChangeRunning()) return
    listRereadOwed = false
    loadItems(false)
  }

  // Rarely change; this panel's own changes pass `force`.
  function loadOrganizations(force) {
    if (!session) return
    if (!force && organizations.length > 0 && (Date.now() - orgsLoadedAt) < metaFreshMs) return
    if (!force && vaultReadRunning("organizations", listOrgsProc)) return
    startVaultRead("organizations", listOrgsProc, function() {
      listOrgsProc.command = Model.listOrganizationsCommand()
      listOrgsProc.running = true
    })
  }

  function onListOrgsFinished(rawJson) {
    if (vaultReadIsStale("organizations")) return
    organizations = Model.parseOrganizations(rawJson)
    orgsLoadedAt = Date.now()
  }

  function loadFolders(force) {
    if (!session) return
    if (!force && folders.length > 0 && (Date.now() - foldersLoadedAt) < metaFreshMs) return
    if (!force && vaultReadRunning("folders", listFoldersProc)) return
    startVaultRead("folders", listFoldersProc, function() {
      listFoldersProc.command = Model.listFoldersCommand()
      listFoldersProc.running = true
    })
  }

  function onListFoldersFinished(rawJson) {
    if (vaultReadIsStale("folders")) return
    folders = Model.parseFolders(rawJson)
    foldersLoadedAt = Date.now()
  }

  function selectFolder(folderId) {
    selectedFolder = folderId
    selectedIndex = 0
    openFilterGroup = ""
    rebuildFilter()
  }

  function toggleFilterGroup(group) {
    if (openFilterGroup === group) {
      openFilterGroup = ""
      return
    }
    openFilterGroup = group
    // Start on the active option, so Enter changes nothing.
    var opts = filterOptions(group)
    filterOptionIndex = 0
    for (var i = 0; i < opts.length; i++) {
      if (opts[i].active) { filterOptionIndex = i; break }
    }
  }

  // Any other action closes the drawer.
  function closeFilterGroup() {
    if (openFilterGroup !== "") openFilterGroup = ""
  }

  function moveFilterCursor(delta) {
    var n = currentFilterOptions.length
    if (n === 0) return
    filterOptionIndex = Math.max(0, Math.min(n - 1, filterOptionIndex + delta))
  }

  function activateFilterOption() {
    var opts = currentFilterOptions
    if (filterOptionIndex < 0 || filterOptionIndex >= opts.length) return
    applyFilterOption(openFilterGroup, opts[filterOptionIndex].id)
  }

  // Labels for the collapsed filter buttons.
  function folderFilterLabel() {
    if (selectedFolder === "all") return "All"
    if (selectedFolder === "none") return "Unfiled"
    return Model.folderName(folders, selectedFolder) || "Folder"
  }

  function organizationFilterLabel() {
    if (selectedOrg === "all") return "All"
    if (selectedOrg === "personal") return "Personal"
    for (var i = 0; i < organizations.length; i++) {
      if (organizations[i].id === selectedOrg) return organizations[i].name
    }
    return "Vault"
  }

  function typeFilterLabel() {
    for (var i = 0; i < categories.length; i++) {
      if (categories[i].id === selectedCategory) return categories[i].label
    }
    return "All"
  }

  // Option rows for the open group, in one shape for all three lists.
  function filterOptions(group) {
    var out = []
    var i
    if (group === "folders") {
      out.push({ id: "all", label: "All Folders", icon: "󰉋", active: selectedFolder === "all" })
      out.push({ id: "none", label: "No Folder", icon: "󰉖", active: selectedFolder === "none" })
      for (i = 0; i < folders.length; i++) {
        out.push({ id: folders[i].id, label: folders[i].name, icon: "󰉋", active: selectedFolder === folders[i].id })
      }
    } else if (group === "organizations") {
      out.push({ id: "all", label: "All Organizations", icon: "󰦑", active: selectedOrg === "all" })
      out.push({ id: "personal", label: "My Vault", icon: "", active: selectedOrg === "personal" })
      for (i = 0; i < organizations.length; i++) {
        out.push({ id: organizations[i].id, label: organizations[i].name, icon: "󰓹", active: selectedOrg === organizations[i].id })
      }
    } else if (group === "types") {
      for (i = 0; i < visibleCategories.length; i++) {
        out.push({ id: visibleCategories[i].id, label: visibleCategories[i].label, icon: visibleCategories[i].icon, active: selectedCategory === visibleCategories[i].id })
      }
    }
    return out
  }

  function applyFilterOption(group, id) {
    if (group === "folders") selectFolder(id)
    else if (group === "organizations") { selectOrganization(id); openFilterGroup = "" }
    else if (group === "types") { selectCategory(id); openFilterGroup = "" }
  }

  function toggleFormPicker(which) {
    formPicker = (formPicker === which) ? "" : which
  }

  // Escape, from the key catcher and the shortcut interceptor alike (the
  // catcher is blocked on screens with a text field). Innermost first: a
  // drawer or picker, then the screen, then the panel.
  function handleEscape() {
    // A signing request first: dismissing it means "no".
    if (currentScreen === "sshApproval" || sshUnlockRequest) {
      denySshRequest()
      return
    }
    // A waiting re-prompt is the innermost thing on screen.
    if (repromptPending) {
      cancelReprompt()
      return
    }
    if (openFilterGroup !== "") {
      closeFilterGroup()
      return
    }
    if (pendingShare) {
      cancelShareViaSend()
      return
    }
    if (currentScreen === "edit" && formPicker !== "") {
      formPicker = ""
      return
    }
    if (currentScreen === "sends") {
      if (sendMode === "create") {
        sendError = ""
        sendMode = "list"
        // The screen does not change, so re-home focus from the hidden field.
        restoreScreenFocus()
      } else {
        currentScreen = "main"
      }
    } else if (currentScreen === "generator") {
      // Back to the item form (or Watchtower) if opened from it.
      closeGenerator()
    } else if (currentScreen === "watchtower") {
      currentScreen = "main"
    } else if (currentScreen === "fingerprint") {
      fpError = ""
      currentScreen = "settings"
    } else if (currentScreen === "fido") {
      fidoUnlocker.error = ""
      currentScreen = "settings"
    } else if (currentScreen === "pin") {
      pinError = ""
      pinUnlockError = ""
      currentScreen = "settings"
    } else if (currentScreen === "settings") {
      settingsBack()
    } else if (currentScreen === "accounts") {
      closeAccounts()
    } else if (currentScreen === "setup") {
      dismissSetup()
    } else if (currentScreen === "edit") {
      // Escape discards the form, like its Cancel button.
      currentScreen = formIsEditing ? "detail" : "main"
    } else if (currentScreen === "history") {
      closeHistory()
    } else if (currentScreen === "detail") {
      currentScreen = "main"
    } else {
      close()
    }
  }

  // Qt keeps focus on hidden items, so a field on the screen just left would
  // keep the keyboard. Re-home focus on every screen change.
  onCurrentScreenChanged: {
    if (currentScreen === "setup" && autoTypeEnabled) inspectAutoTypeKeybind()
    if (previewing && currentScreen !== "main") clearPreview()
    closeLargeType()
    // Only while its screen is up: `bw serve` answers anything that reaches
    // its socket (the account email even when locked, and /unlock), so it
    // does not idle for the whole session.
    if (currentScreen !== "generator") stopGeneratorServe()
    // Leaving a setup form drops its typed master password.
    if (currentScreen !== "pin") abandonPinSetup()
    if (currentScreen !== "fingerprint") abandonFingerprintSetup()
    if (currentScreen !== "fido") fidoUnlocker.abandonSetup()
    // A confirmed re-prompt lasts while its item's detail is open, and the
    // edit form (and a generator trip from it) is part of that.
    // A prompt still waiting was for the screen being left.
    // An SSH approval shown in the panel covers the screen it came over and
    // returns to it, so the item and its form are judged by that screen.
    var screen = currentScreen === "sshApproval" ? screenBeforeSshApproval : currentScreen
    var inItem = screen === "detail" || screen === "history" || screen === "edit"
      || (screen === "generator" && generatorReturnScreen === "edit")
    if (repromptPending) cancelReprompt()
    if (screen !== "detail") cancelShareViaSend()
    if (screen !== "sends") discardShareDraft()
    if (!inItem) {
      clearRepromptGrant()
      liveTotp = ""
    } else if (screen === "detail") {
      // Back from the edit form or the password history: the whole item it
      // loaded goes, and every revealed value with it.
      withholdDetailSecrets()
    }
    // The edit form's copy of the item, a typed or generated password
    // included, goes with the form.
    if (screen !== "edit" && !(screen === "generator" && generatorReturnScreen === "edit")) {
      resetItemForm()
    }
    if (currentScreen === "detail") resumeCreatedItem()
    restoreScreenFocus()
    if (currentScreen !== "detail") secretSnippetsItemId = ""
  }

  function restoreScreenFocus() {
    Qt.callLater(function() {
      if (status !== "unlocked") { focusAppropriateField(); return }
      switch (currentScreen) {
        case "main": presenter.focusField("search"); return
        case "edit": presenter.focusField("formName"); return
        // These open through a function that focuses their own first field.
        case "pin": case "fingerprint": case "fido": return
        case "sends": if (sendMode === "create") return; break
      }
      // Everything else is keyboard-navigated rather than typed into.
      presenter.focusField("keyCatcher")
    })
  }

  function setFormFolder(id) {
    formFolderId = id
    formPicker = ""
  }

  // Collections belong to one organization; changing owner resets them.
  function setFormOrganization(id) {
    formOrgId = id
    formPicker = ""
    formCollectionIds = []
    formCollections = []
    // A read still waiting was for the organization chosen before.
    delete queuedReads["collections"]
    if (id && id !== "personal" && id !== "all") loadOrgCollections(id)
  }

  function loadOrgCollections(orgId) {
    if (!session || !orgId) return
    formCollectionsLoading = true
    // A second organization asked for while the first is being read waits,
    // and the first one's answer is then dropped: it is not this one's.
    startVaultRead("collections", orgCollectionsProc, function() {
      orgCollectionsProc.command = Model.listOrgCollectionsCommand(orgId)
      orgCollectionsProc.running = true
    })
  }

  function onOrgCollectionsLoaded(raw) {
    formCollectionsLoading = false
    if (vaultReadIsStale("collections")) return
    // Only those of the organization the form has now: the answer may be for
    // one chosen before it, or before "personal".
    var org = String(formOrgId || "")
    formCollections = Model.parseCollections(raw).filter(function(c) { return c.organizationId === org })
    // A single collection is not a choice; pre-select it.
    if (formCollections.length === 1 && formCollectionIds.length === 0) {
      formCollectionIds = [formCollections[0].id]
    }
  }

  function toggleFormCollection(id) {
    var next = []
    var found = false
    for (var i = 0; i < formCollectionIds.length; i++) {
      if (formCollectionIds[i] === id) found = true
      else next.push(formCollectionIds[i])
    }
    if (!found) next.push(id)
    formCollectionIds = next
  }

  function isFormCollectionSelected(id) {
    for (var i = 0; i < formCollectionIds.length; i++) {
      if (formCollectionIds[i] === id) return true
    }
    return false
  }

  function formFolderLabel() {
    if (!formFolderId) return "No Folder"
    return Model.folderName(folders, formFolderId) || "No Folder"
  }

  function formOrgLabel() {
    if (!formOrgId || formOrgId === "personal") return "My Vault"
    for (var i = 0; i < organizations.length; i++) {
      if (organizations[i].id === formOrgId) return organizations[i].name
    }
    return "My Vault"
  }

  function submitNewFolder() {
    var name = String(newFolderName || "").trim()
    if (!name) return
    creatingFolder = true
    beginVaultRead("folderCreate")
    createFolderProc.command = Model.createFolderCommand()
    createFolderProc.running = true
  }

  function onFolderCreated(exitCode, stdoutText) {
    creatingFolder = false
    if (vaultReadIsStale("folderCreate")) return
    if (exitCode !== 0) {
      errorMessage = "Could not create folder"
      return
    }
    var created = null
    try { created = JSON.parse(stdoutText) } catch (e) { created = null }
    newFolderName = ""
    // Created from the item form, so file the item in it.
    if (created && created.id) formFolderId = String(created.id)
    flashNotification("Folder created")
    loadFolders(true)
  }

  // Whether an automatic sync, or the list reload one still owes, may start.
  // An open panel must be on the list. A closed one counts whatever screen it
  // was left on, since opening an unlocked panel always returns to the list,
  // except while pinentry hides it: that hands it back to the same screen.
  function autoSyncIdle() {
    return live && session !== "" && status === "unlocked"
      && (opened ? currentScreen === "main" : !pinentryActive)
      && !isLoading && !isUnlocking && !logoutPending && !authAttemptInFlight()
      && !metadataLoadPending && !creatingFolder && !repromptBusy && !sendBusy
      && !listProc.running && !listOrgsProc.running && !listFoldersProc.running
      && !createItemProc.running && !editItemProc.running && !deleteItemProc.running
      && !createFolderProc.running
      // Quick Access is in use over a closed panel: a reload would move its
      // rows under the user.
      && !quickAccessOpen
      // A health check, breach check or rotation save is working from the
      // list as it is.
      && !watchtowerBusy && !breachBusy && !rotationSaving
      // The helper refuses a secret request approved after it took a new list.
      && secretPendingCount === 0
      // The reload a sync ends with needs a list read that can run.
      && Model.vaultListMode(dependencies) !== "blocked"
      // A list read hands the SSH agent its keys again, and the agent fails
      // every signing request still waiting for approval when a load begins.
      && sshTotalPendingCount === 0
      // After a resume the auto-lock watchdog may not have polled yet; a
      // vault past its deadline, or locking for a suspend, is about to lock.
      && !suspendLockPending && !Model.autoLockExpired(autoLockArmedAt, autoLockMinutes, Date.now())
  }

  function maybeAutoSync() {
    if (!autoSyncIdle() || isSyncing || syncProc.running) return
    // A sync that finished while the user was editing left its reload for
    // now. Complete it even if the setting was disabled meanwhile.
    if (autoSyncReloadPending) {
      autoSyncReloadPending = false
      backgroundSync = true
      isSyncing = true
      syncReloadPending = true
      beginInitialVaultLoad(false, true)
      return
    }
    if (autoSyncMinutes <= 0) return
    var now = Date.now()
    // Wall-clock time catches up after suspend; a backward clock adjustment
    // makes one attempt due rather than postponing retries indefinitely.
    if (lastSyncAttemptAt > 0 && now >= lastSyncAttemptAt
        && now - lastSyncAttemptAt < autoSyncMinutes * 60 * 1000) return
    syncVault(true)
  }

  function syncVault(background) {
    if (!session) return
    // Asked for while an automatic sync runs: that one becomes this request,
    // reported like any sync the user asked for.
    if (background !== true && backgroundSync && isSyncing) {
      backgroundSync = false
      closeFilterGroup()
      return
    }
    if (isSyncing || syncProc.running) return
    backgroundSync = background === true
    lastSyncAttemptAt = Date.now()
    if (!backgroundSync) closeFilterGroup()
    isSyncing = true
    beginVaultRead("sync")
    syncProc.command = Model.syncCommand()
    syncProc.running = true
  }

  function onSyncFinished(exitCode) {
    if (vaultReadIsStale("sync")) return
    if (exitCode === 0) {
      if (errorMessage === autoSyncError) errorMessage = ""
      lastSyncNow = Date.now()
      lastSyncAt = lastSyncNow
      itemsLoadedAt = 0
      // A list read still going started before this sync finished.
      vaultChanges += 1
      if (backgroundSync) {
        isSyncing = false
        autoSyncReloadPending = true
        maybeAutoSync()
      } else {
        // This reload covers one an earlier sync still owed; a sync that
        // fails leaves that one owed.
        autoSyncReloadPending = false
        syncReloadPending = true
        beginInitialVaultLoad(true, true)
      }
    } else {
      isSyncing = false
      syncReloadPending = false
      // A list read that failed keeps its message: the list on screen is
      // not known to be current, and that outlasts a sync that failed too.
      if (!backgroundSync) {
        if (listReadError !== "" && errorMessage === listReadError) flashNotification("Sync failed")
        else errorMessage = "Sync failed"
      }
      else if (!errorMessage || errorMessage === autoSyncError) errorMessage = autoSyncError
      backgroundSync = false
    }
  }

  // `browsing`: walked to with the arrows beside the list (browseDetail()),
  // not picked, so nothing is learned from it.
  function openDetail(item, browsing) {
    closeFilterGroup()
    if (!item || !item.id) return
    // A `bw get item` still running, or waiting, was for the item open before.
    invalidateEpochOperation("detail")
    delete queuedReads["detail"]
    // Another item's confirmation does not carry over.
    if (String(item.id) !== repromptVerifiedId) clearRepromptGrant()
    if (!browsing) learnFromPick(item)
    previewing = false
    isLoading = true
    errorMessage = ""
    revealedFields = ({})
    showDeleteConfirm = false
    cancelShareViaSend()
    detailItem = null
    detailPassword = ""
    liveTotp = ""
    // Another item's downloads say nothing about this one's.
    attachmentQueue = []
    attachmentSaved = ({})
    currentScreen = "detail"

    // Render from the list's raw object; `bw get item` only as a fallback.
    var detail = item.rawObject ? Model.itemDetailFromObject(item.rawObject) : null
    if (detail) {
      isLoading = false
      detailItem = detail
      detailPassword = detail.password
    } else {
      if (item.typeCode === 5) {
        isLoading = false
        errorMessage = "SSH keys are read-only public records"
        currentScreen = "main"
        return
      }
      if (item.secretsHeld && vaultHelperActive) {
        // Nothing secret: the row's own fields. Each secret is asked of the
        // helper when it is revealed or copied.
        isLoading = false
        detailItem = Model.publicItemDetail(item)
      } else {
        var readId = item.id
        var readType = item.typeCode
        startVaultRead("detail", getItemProc, function() {
          getItemProc.command = Model.getItemCommand(readId, readType)
          getItemProc.running = true
        })
      }
    }

    // The TOTP is time-based, so it is fetched alongside. The helper computes
    // it; the key does not come here. A re-prompt item's code is fetched when
    // it is revealed or copied.
    if (item.hasTotp && !itemNeedsReprompt(item)) {
      fetchTotp(item.id)
    }
  }

  // The open item against the list just accepted. The detail is a copy made
  // when it was opened, and the helper already answers from the new vault.
  // An item no longer there closes its detail. One that asks for the master
  // password now, and did not when it was opened, loses what was revealed or
  // loaded of it and is opened again as a click on its row would open it:
  // the public view, each value behind the prompt. Anything else is left as
  // it is, a confirmed re-prompt included.
  function reconcileOpenDetail() {
    var covered = currentScreen === "sshApproval"
    var screen = covered ? screenBeforeSshApproval : currentScreen
    if (!detailItem) return
    var id = String(detailItem.id)
    var onDetail = screen === "detail" || screen === "history"
    var editing = (screen === "edit" || (screen === "generator" && generatorReturnScreen === "edit"))
      && formIsEditing && String(formItemId) === id
    // A new item still being saved is in no list yet (followCreatedItem()).
    if ((!onDetail && !editing) || Model.isPendingItemId(id)) return
    var row = Model.findItemById(items, id)
    var newlyProtected = !!row && itemNeedsReprompt(row) && !itemNeedsReprompt(detailItem)
    if (row && !newlyProtected) {
      // Its code is the helper's answer for the new vault.
      if (currentScreen === "detail" && detailItem.hasTotp && totpWanted(detailItem)) fetchTotp(detailItem.id)
      return
    }
    clearRepromptGrant()
    liveTotp = ""
    detailPassword = ""
    if (covered) {
      // An SSH approval has the screen: the list is what it returns to, and
      // what would have gone on leaving the item goes now.
      screenBeforeSshApproval = "main"
      resetItemForm()
      detailItem = null
      return
    }
    if (row) {
      openDetail(row, true)
    } else {
      // As leaving it does (onCurrentScreenChanged: an edit form of it goes
      // too), and nothing of it is kept.
      currentScreen = "main"
      detailItem = null
      flashNotification("That item is no longer in the vault")
    }
  }

  function onDetailFinished(rawJson) {
    isLoading = false
    if (vaultReadIsStale("detail")) return
    var parsed = Model.parseItemDetail(rawJson)
    if (parsed) {
      detailItem = parsed
      detailPassword = parsed.password
    } else {
      errorMessage = "Could not load item details"
    }
  }

  // -------------------------------------------------------------------------
  // Attachments
  // -------------------------------------------------------------------------

  function cancelAttachmentDownloads() {
    attachmentQueue = []
    attachmentBusyId = ""
    attachmentBusyName = ""
    invalidateEpochOperation("attachment")
    // Its process group cleans up its staging dir and commits nothing after
    // a lock or close.
    if (attachmentProc.running) attachmentProc.running = false
  }

  function queueAttachment(att) {
    if (!detailItem || !att || !att.id) return
    if (attachmentBusyId === att.id) return
    for (var i = 0; i < attachmentQueue.length; i++) {
      if (attachmentQueue[i].id === att.id) return
    }
    resetAutoLockTimer()
    errorMessage = ""
    var next = attachmentQueue.slice()
    // The declared size lets the saver refuse early and check free space.
    next.push({ id: att.id, fileName: att.fileName, itemId: detailItem.id, size: att.size })
    attachmentQueue = next
    pumpAttachmentQueue()
  }

  function saveAllAttachments() {
    if (!detailItem || !detailItem.attachments) return
    for (var i = 0; i < detailItem.attachments.length; i++) {
      queueAttachment(detailItem.attachments[i])
    }
  }

  function pumpAttachmentQueue() {
    if (attachmentBusyId !== "" || attachmentQueue.length === 0) return
    if (!session) {
      attachmentQueue = []
      errorMessage = "Vault is locked or session expired. Please unlock your vault."
      return
    }
    // A cancelled download still holds the process until its exit arrives:
    // starting now would start nothing, and that run's answer would be taken
    // for this one's. The job waits in the queue; the exit pumps again.
    if (vaultProcBusy(attachmentProc)) return
    var next = attachmentQueue.slice()
    var job = next.shift()
    attachmentQueue = next
    attachmentBusyId = job.id
    attachmentBusyName = String(job.fileName || "")
    beginVaultRead("attachment")
    attachmentProc.command = Model.attachmentDownloadCommand(job.id, job.itemId, job.size)
    attachmentProc.running = true
  }

  function onAttachmentDownloaded(exitCode, savedPath, stderrText) {
    var id = attachmentBusyId
    attachmentBusyId = ""
    attachmentBusyName = ""
    // The exit of a cancelled download: nobody's answer. One asked for
    // meanwhile starts now.
    if (id === "") {
      pumpAttachmentQueue()
      return
    }
    if (vaultReadIsStale("attachment")) return
    var path = String(savedPath || "").trim()

    if (exitCode !== 0 || !path) {
      // bw's own message is the useful one ("Not found.", permissions).
      var err = String(stderrText || "").trim().split("\n")[0]
      errorMessage = err ? ("Could not save the attachment: " + err)
                         : "Could not save the attachment"
      attachmentQueue = []
      return
    }

    var saved = {}
    for (var k in attachmentSaved) saved[k] = attachmentSaved[k]
    saved[id] = path
    attachmentSaved = saved
    flashNotification("Saved " + Model.baseName(path))
    pumpAttachmentQueue()
  }

  function attachmentSavedPath(id) {
    return (attachmentSaved && attachmentSaved[id]) ? String(attachmentSaved[id]) : ""
  }

  function isAttachmentQueued(id) {
    for (var i = 0; i < attachmentQueue.length; i++) {
      if (attachmentQueue[i].id === id) return true
    }
    return false
  }

  // The path, which names the attachment, travels in the environment; the
  // opener gets a neutral link (Model.attachmentOpenCommand()).
  function openSavedAttachment(id) {
    var path = attachmentSaved[id]
    if (!path) return
    resetAutoLockTimer()
    var env = Model.withoutCompileCache({})
    env[Model.openPathEnvVar()] = String(path)
    Quickshell.execDetached({ command: Model.attachmentOpenCommand(), environment: env })
  }

  function revealSavedAttachment(id) {
    var path = attachmentSaved[id]
    if (!path) return
    var dir = Model.parentDirectory(path)
    if (!dir) return
    resetAutoLockTimer()
    Quickshell.execDetached(["xdg-open", dir])
  }

  function fetchTotp(itemId, copyWhenReady, bwOnly) {
    if (!session || !itemId) return
    // The list already holds the key: compute the code here rather than start
    // bw for it. Keys TotpModel.js does not mirror exactly still ask bw.
    var local = localTotp(String(itemId))
    if (local) {
      if (copyWhenReady) totpCopyItemId = String(itemId)
      applyTotpCode(String(itemId), local)
      return
    }
    if (copyWhenReady) totpCopyItemId = String(itemId)
    var listed = Model.findItemById(items, String(itemId))
    if (!bwOnly && vaultHelperActive && listed && listed.secretsHeld) {
      // The helper holds the key and computes the code; `bw` only for a key
      // it does not mirror either (SHA-512 and friends).
      var requested = String(itemId)
      var epoch = vaultEpoch
      vaultQuery("totp", { id: requested }, function(ok, value) {
        if (epoch !== root.vaultEpoch) return
        if (ok && value && value.code) root.applyTotpCode(requested, String(value.code))
        else root.fetchTotp(requested, false, true)
      })
      return
    }
    if (getTotpProc.running || totpRestartPending) {
      if (totpRequestItemId !== String(itemId)) {
        totpQueuedItemId = String(itemId)
        totpQueuedEpoch = vaultEpoch
      }
      return
    }
    startTotpFetch(String(itemId))
  }

  function startTotpFetch(itemId) {
    if (!session || !itemId) return
    totpRequestItemId = itemId
    beginVaultRead("totp")
    getTotpProc.command = Model.getTotpCommand(itemId)
    getTotpProc.running = true
  }

  function onTotpProcessExited(exitCode, code) {
    var itemId = totpRequestItemId
    totpRequestItemId = ""
    if (exitCode === 0) onTotpFinished(itemId, code)
    else {
      if (largeTypeFieldKey === "totp" && largeTypeItemId === itemId) {
        closeLargeType()
        errorMessage = "Could not read this TOTP code"
      }
      if (totpCopyItemId === itemId) {
        totpCopyItemId = ""
        errorMessage = "Could not read this TOTP code"
      }
    }

    continueTotpQueue(false)
  }

  function continueTotpQueue(collectorIsClean) {
    var queued = totpQueuedItemId
    var queuedEpoch = totpQueuedEpoch
    totpQueuedItemId = ""
    totpQueuedEpoch = -1
    if (queued) {
      // Reserve the Process before the deferred restart, so a newer request
      // cannot slip in and be overwritten.
      totpRestartPending = true
      totpRequestItemId = queued
      Qt.callLater(function() {
        root.totpRestartPending = false
        if (queuedEpoch === root.vaultEpoch && root.session) root.startTotpFetch(queued)
        else {
          if (root.totpRequestItemId === queued) root.totpRequestItemId = ""
          if (!collectorIsClean) root.clearProcessCollectorSoon(getTotpProc)
        }
      })
    }
    else if (!collectorIsClean) clearProcessCollectorSoon(getTotpProc)
  }

  // The code for `itemId` from its key in the list, or "" if bw must answer.
  function localTotp(itemId) {
    var key = ""
    if (detailItem && detailItem.id === itemId) key = detailItem.totpKey || ""
    if (!key) {
      for (var i = 0; i < items.length; i++) {
        if (items[i].id === itemId) {
          key = items[i].totpKey || ""
          break
        }
      }
    }
    if (!key) return ""
    var result = Totp.generate(key, Date.now())
    return result ? result.code : ""
  }

  function onTotpFinished(itemId, code) {
    if (vaultReadIsStale("totp")) return
    applyTotpCode(itemId, code)
  }

  function applyTotpCode(itemId, code) {
    var c = String(code || "").trim()
    if (largeTypeFieldKey === "totp" && largeTypeItemId === itemId) {
      if (largeTypeActive && c) largeTypeText = c
      else showLargeType(c)
    }
    // Shown only on the detail of that item, while it is up (an SSH approval
    // may cover it): an answer arriving after it was left is not kept.
    var screen = currentScreen === "sshApproval" ? screenBeforeSshApproval : currentScreen
    if (detailItem && detailItem.id === itemId && totpWanted(detailItem)
        && (previewing || screen === "detail" || screen === "history" || screen === "edit")) liveTotp = c
    if (totpFollowupActive && totpFollowupItem && totpFollowupItem.id === itemId) {
      totpFollowupCode = c
    }
    if (totpCopyItemId === itemId) {
      totpCopyItemId = ""
      if (c) copyToClipboard(c, "TOTP code")
      else errorMessage = "Could not read this TOTP code"
    }
  }

  // -------------------------------------------------------------------------
  // Create, edit, delete
  // -------------------------------------------------------------------------

  function customFieldTypeLabel(type) {
    switch (Number(type)) {
      case 1: return "Hidden"
      case 2: return "Boolean"
      case 3: return "Linked"
      default: return "Text"
    }
  }

  function customFieldBooleanValue(value) {
    return value === true || String(value).toLowerCase() === "true"
  }

  // Bitwarden LinkedIdType values. Notes have none, as in the browser
  // extension.
  function customFieldLinkedOptions(typeCode) {
    if (Number(typeCode) === 1) return [
      { id: 100, label: "Username" }, { id: 101, label: "Password" }
    ]
    if (Number(typeCode) === 3) return [
      { id: 300, label: "Cardholder name" }, { id: 304, label: "Brand" },
      { id: 305, label: "Number" }, { id: 301, label: "Expiry month" },
      { id: 302, label: "Expiry year" }, { id: 303, label: "Security code" }
    ]
    if (Number(typeCode) === 4) return [
      { id: 400, label: "Title" }, { id: 416, label: "First name" },
      { id: 401, label: "Middle name" }, { id: 417, label: "Last name" },
      { id: 418, label: "Full name" }, { id: 413, label: "Username" },
      { id: 409, label: "Company" }, { id: 410, label: "Email" },
      { id: 411, label: "Phone" }, { id: 412, label: "Social security number" },
      { id: 414, label: "Passport number" }, { id: 415, label: "Licence number" },
      { id: 402, label: "Address line 1" }, { id: 403, label: "Address line 2" },
      { id: 404, label: "Address line 3" }, { id: 405, label: "City / town" },
      { id: 406, label: "State / county" }, { id: 407, label: "Postal code" },
      { id: 408, label: "Country" }
    ]
    return []
  }

  function customFieldLinkedLabel(linkedId) {
    var options = customFieldLinkedOptions(formTypeCode)
    for (var i = 0; i < options.length; i++) {
      if (Number(options[i].id) === Number(linkedId)) return options[i].label
    }
    return "Choose a field"
  }

  function copyCustomFieldsForForm(fields) {
    var source = fields || []
    var out = []
    for (var i = 0; i < source.length; i++) {
      var field = source[i]
      if (!field) continue
      out.push({
        name: String(field.name || ""),
        value: Number(field.type) === 2
          ? customFieldBooleanValue(field.value)
          : (field.value === undefined || field.value === null ? "" : String(field.value)),
        type: Number(field.type || 0),
        linkedId: field.linkedId === undefined || field.linkedId === null
          ? null : Number(field.linkedId),
        revealed: false
      })
    }
    return out
  }

  function beginCustomFieldLabelEdit(index) {
    if (index < 0 || index >= formCustomFields.length) return
    formCustomFieldLabelDraft = String(formCustomFields[index].name || "")
    formPicker = "customLabel:" + index
  }

  function saveCustomFieldLabel(index) {
    var label = String(formCustomFieldLabelDraft || "").trim()
    if (!label || index < 0 || index >= formCustomFields.length) return
    var next = formCustomFields.slice()
    var old = next[index]
    next[index] = {
      name: label, value: old.value, type: old.type,
      linkedId: old.linkedId, revealed: old.revealed
    }
    formCustomFields = next
    formCustomFieldLabelDraft = ""
    formPicker = ""
  }

  function cancelCustomFieldLabelEdit() {
    formCustomFieldLabelDraft = ""
    formPicker = ""
  }

  // Write through the form's own array: a Repeater's modelData may be a
  // delegate-local copy that saveItemForm never sees. No reassignment, so
  // focus stays put while typing.
  function setFormCustomFieldValue(index, value) {
    if (index < 0 || index >= formCustomFields.length) return
    formCustomFields[index].value = value
  }

  function setFormCustomFieldLinkedId(index, linkedId) {
    if (index < 0 || index >= formCustomFields.length) return
    formCustomFields[index].linkedId = Number(linkedId)
  }

  function removeFormCustomField(index) {
    if (index < 0 || index >= formCustomFields.length) return
    var next = formCustomFields.slice()
    next.splice(index, 1)
    formCustomFields = next
    formCustomFieldLabelDraft = ""
    if (formPicker.indexOf("custom") === 0) formPicker = ""
  }

  function addFormCustomField() {
    var label = String(formNewCustomFieldName || "").trim()
    if (!label) return
    var type = Number(formNewCustomFieldType)
    var options = customFieldLinkedOptions(formTypeCode)
    if (type === 3 && options.length === 0) type = 0
    var next = formCustomFields.slice()
    next.push({
      name: label,
      value: type === 2 ? false : "",
      type: type,
      linkedId: type === 3 ? options[0].id : null,
      revealed: false
    })
    formCustomFields = next
    formNewCustomFieldName = ""
    formCustomFieldLabelDraft = ""
    formNewCustomFieldType = 0
    formPicker = ""
  }

  function changeFormType(typeCode) {
    var nextType = Number(typeCode)
    if (nextType === formTypeCode) return
    formTypeCode = nextType
    formPicker = ""
    // On a type change, reset a linked field to a valid target, or to plain
    // text for a note (which has none).
    var options = customFieldLinkedOptions(nextType)
    if (formNewCustomFieldType === 3 && options.length === 0) formNewCustomFieldType = 0
    var next = copyCustomFieldsForForm(formCustomFields)
    for (var i = 0; i < next.length; i++) {
      if (next[i].type !== 3) continue
      if (options.length === 0) {
        next[i].type = 0
        next[i].linkedId = null
        next[i].value = ""
      } else {
        next[i].linkedId = options[0].id
      }
    }
    formCustomFields = next
  }

  // Card or identity fields for the payload builders; null for logins and
  // notes, which tells buildEditPayload to leave the sub-object alone.
  function formTypeFields() {
    if (formTypeCode === 3) {
      return {
        cardholderName: formCardholderName, brand: formCardBrand,
        number: formCardNumber, expMonth: formCardExpMonth,
        expYear: formCardExpYear, code: formCardCode
      }
    }
    if (formTypeCode === 4) {
      return {
        title: formIdTitle, firstName: formIdFirstName,
        middleName: formIdMiddleName, lastName: formIdLastName,
        username: formIdUsername, company: formIdCompany,
        email: formIdEmail, phone: formIdPhone, ssn: formIdSsn,
        passportNumber: formIdPassport, licenseNumber: formIdLicense,
        address1: formIdAddress1, address2: formIdAddress2,
        address3: formIdAddress3, city: formIdCity, state: formIdState,
        postalCode: formIdPostalCode, country: formIdCountry
      }
    }
    return null
  }

  // An empty item form (a new login).
  function resetItemForm() {
    formIsEditing = false
    formItemId = ""
    formTypeCode = 1
    clearTypeFields()
    formName = ""
    formUsername = ""
    formPassword = ""
    formTotp = ""
    formUri = ""
    formNotes = ""
    formCustomFields = []
    formNewCustomFieldType = 0
    formNewCustomFieldName = ""
    formCustomFieldLabelDraft = ""
    formFavorite = false
    formOrgId = ""
    formFolderId = ""
    formPicker = ""
    formCollections = []
    formCollectionIds = []
    formCollectionsLoading = false
    newFolderName = ""
    creatingFolder = false
    formPasswordRevealed = false
  }

  // Empty every card and identity field on form reset.
  function clearTypeFields() {
    formCardholderName = ""; formCardBrand = ""; formCardNumber = ""
    formCardExpMonth = ""; formCardExpYear = ""; formCardCode = ""
    formIdTitle = ""; formIdFirstName = ""; formIdMiddleName = ""
    formIdLastName = ""; formIdUsername = ""; formIdCompany = ""
    formIdEmail = ""; formIdPhone = ""; formIdSsn = ""
    formIdPassport = ""; formIdLicense = ""; formIdAddress1 = ""
    formIdAddress2 = ""; formIdAddress3 = ""; formIdCity = ""
    formIdState = ""; formIdPostalCode = ""; formIdCountry = ""
  }

  function loadTypeFields(item) {
    clearTypeFields()
    if (!item) return
    var c = item.card || null
    if (c) {
      formCardholderName = String(c.cardholderName || "")
      formCardBrand = String(c.brand || "")
      formCardNumber = String(c.number || "")
      formCardExpMonth = String(c.expMonth || "")
      formCardExpYear = String(c.expYear || "")
      formCardCode = String(c.code || "")
    }
    var d = item.identity || null
    if (d) {
      formIdTitle = String(d.title || "")
      formIdFirstName = String(d.firstName || "")
      formIdMiddleName = String(d.middleName || "")
      formIdLastName = String(d.lastName || "")
      formIdUsername = String(d.username || "")
      formIdCompany = String(d.company || "")
      formIdEmail = String(d.email || "")
      formIdPhone = String(d.phone || "")
      formIdSsn = String(d.ssn || "")
      formIdPassport = String(d.passportNumber || "")
      formIdLicense = String(d.licenseNumber || "")
      formIdAddress1 = String(d.address1 || "")
      formIdAddress2 = String(d.address2 || "")
      formIdAddress3 = String(d.address3 || "")
      formIdCity = String(d.city || "")
      formIdState = String(d.state || "")
      formIdPostalCode = String(d.postalCode || "")
      formIdCountry = String(d.country || "")
    }
  }

  function startAddNewItem() {
    closeFilterGroup()
    resetItemForm()
    formOrgId = selectedOrg !== "all" ? selectedOrg : ""
    formFolderId = (selectedFolder !== "all" && selectedFolder !== "none") ? selectedFolder : ""
    if (formOrgId && formOrgId !== "personal") loadOrgCollections(formOrgId)
    errorMessage = ""
    currentScreen = "edit"
  }

  // The whole form, so a failed save can be reopened exactly.
  function captureItemForm() {
    return {
      isEditing: formIsEditing, itemId: formItemId, typeCode: formTypeCode,
      name: formName, username: formUsername, password: formPassword,
      totp: formTotp, uri: formUri, notes: formNotes, favorite: formFavorite,
      orgId: formOrgId, folderId: formFolderId,
      collectionIds: (formCollectionIds || []).slice(),
      typeFields: formTypeFields(),
      customFields: copyCustomFieldsForForm(formCustomFields)
    }
  }

  function restoreItemForm(f) {
    if (!f) return
    formIsEditing = f.isEditing
    formItemId = f.itemId
    formTypeCode = f.typeCode
    formName = f.name
    formUsername = f.username
    formPassword = f.password
    formTotp = f.totp
    formUri = f.uri
    formNotes = f.notes
    formFavorite = f.favorite
    formOrgId = f.orgId
    formFolderId = f.folderId
    formCollectionIds = (f.collectionIds || []).slice()
    formCustomFields = copyCustomFieldsForForm(f.customFields)
    formNewCustomFieldType = 0
    formNewCustomFieldName = ""
    formCustomFieldLabelDraft = ""
    loadTypeFields({ card: f.typeCode === 3 ? f.typeFields : null,
                     identity: f.typeCode === 4 ? f.typeFields : null })
    formPicker = ""
    formPasswordRevealed = false
    if (formOrgId && formOrgId !== "personal") loadOrgCollections(formOrgId)
    currentScreen = "edit"
  }

  // Reopens the form a refused save was made from.
  function reopenFailedSave() {
    if (status !== "unlocked") return
    if (!failedSave) return
    var f = failedSave.form
    // The draft holds the item's password and TOTP key as they were typed or
    // loaded. An edit goes back to it as an edit of that item would start
    // now: not at all if the item is gone, behind the prompt if it asks.
    var row = f && f.isEditing ? Model.findItemById(items, String(f.itemId)) : null
    if (f && f.isEditing && !row) {
      failedSave = null
      errorMessage = ""
      flashNotification("That item is no longer in the vault")
      return
    }
    var reopen = function() {
      if (root.failedSave === null || root.failedSave.form !== f) return
      root.failedSave = null
      root.errorMessage = ""
      // Gone while the prompt was up: the draft goes with it.
      if (row && !Model.findItemById(root.items, String(f.itemId))) {
        root.flashNotification("That item is no longer in the vault")
        return
      }
      root.restoreItemForm(f)
    }
    if (row) withReprompt(row, reopen)
    else reopen()
  }

  function startEditItem(item) {
    if (!item || item.typeCode === 5) {
      if (item && item.typeCode === 5) errorMessage = "SSH keys are read-only public records"
      return
    }
    // Not saved yet (a create has no id): editing would race the save.
    if (item.pending) {
      errorMessage = "Still saving this item -- one moment"
      return
    }
    // The form shows the password and TOTP secret, from the whole item.
    withRevealedDetail(item, function() {
      if (root.detailItem && String(root.detailItem.id) === String(item.id)) root.startEditItemNow(root.detailItem)
    })
  }

  function startEditItemNow(item) {
    formIsEditing = true
    formItemId = item.id
    formTypeCode = item.typeCode || 1
    formName = item.name || ""
    formUsername = item.username || ""
    formPassword = detailPassword || (item.rawObject && item.rawObject.login ? item.rawObject.login.password : "") || ""
    formTotp = item.totpKey || (item.rawObject && item.rawObject.login ? item.rawObject.login.totp : "") || ""
    // The first website exactly as stored, so an unchanged save keeps every
    // website and match rule (Model.editedUris()).
    var uriEntries = Model.loginUriEntries(item.rawObject ? item.rawObject.login : null)
    formUri = uriEntries.length > 0 ? uriEntries[0].uri
      : (item.uris && item.uris.length > 0 ? item.uris[0] : "")
    formNotes = item.notes || ""
    formFavorite = Boolean(item.favorite)
    formOrgId = item.organizationId || ""
    formFolderId = item.folderId || ""
    newFolderName = ""
    formPicker = ""
    formCollections = []
    // Editing keeps whatever collections the item already has until changed.
    formCollectionIds = (item.rawObject && item.rawObject.collectionIds)
      ? item.rawObject.collectionIds.slice() : []
    formCustomFields = copyCustomFieldsForForm(
      item.rawObject && item.rawObject.fields ? item.rawObject.fields : item.fields)
    formNewCustomFieldType = 0
    formNewCustomFieldName = ""
    formCustomFieldLabelDraft = ""
    // Open with the real card/identity values, not blanks saved over them.
    loadTypeFields(item)
    if (formOrgId && formOrgId !== "personal") loadOrgCollections(formOrgId)
    formPasswordRevealed = false
    errorMessage = ""
    currentScreen = "edit"
  }

  // The form closes as soon as the save starts; the list shows the item marked
  // as saving until the vault's answer replaces it. One save at a time (one
  // process); another is refused with a reason.
  function saveItemForm() {
    if (pendingSave) {
      errorMessage = "Still saving " + pendingSave.name + " -- one moment"
      itemChangeError = errorMessage
      return
    }
    // A save from before a lock has dropped its note (dropVaultState()) but
    // may still hold its process, whose exit would answer for this one.
    if (vaultProcBusy(editItemProc) || vaultProcBusy(createItemProc)) {
      errorMessage = "Still saving -- one moment"
      return
    }

    // The public view of a re-prompt item has no raw item to write back.
    if (formIsEditing && detailItem && detailItem.secretsWithheld) {
      errorMessage = "Open the item again to save it"
      return
    }

    // Catch what the CLI would refuse before the form is gone.
    var problem = Model.validateItemForm(formName, formOrgId, formCollectionIds, formCustomFields)
    if (problem) {
      errorMessage = problem
      return
    }

    var editing = formIsEditing
    var payload = editing
      ? Model.buildEditPayload(detailItem, formName, formUsername, formPassword, formTotp, formUri, formNotes, formFavorite, formOrgId, formFolderId, formCollectionIds, formTypeFields(), formCustomFields)
      : Model.buildCreatePayload(formTypeCode, formName, formUsername, formPassword, formTotp, formUri, formNotes, formFavorite, formOrgId, formFolderId, formCollectionIds, formTypeFields(), formCustomFields)
    if (!payload) {
      errorMessage = editing ? "This item is read-only" : "This item type is read-only"
      return
    }

    errorMessage = ""
    beginVaultRead("itemSave")

    // A create gets a provisional id until the server assigns one.
    var rowId = editing ? formItemId : Model.pendingItemId(Date.now())
    var optimistic = Model.optimisticItem(payload, rowId)

    pendingSave = {
      id: rowId,
      isCreate: !editing,
      name: String(formName || "Untitled").trim(),
      // The list's row before, restored if the save fails.
      previous: editing ? Model.findItemById(items, rowId) : null,
      // The form, reopenable if the save fails.
      form: captureItemForm()
    }

    itemPayloadJson = JSON.stringify(payload)
    if (editing) {
      editItemProc.command = Model.editItemCommand(formItemId, formTypeCode)
      editItemProc.running = true
    } else {
      createItemProc.command = Model.createItemCommand(payload)
      createItemProc.running = true
    }

    if (optimistic) {
      items = Model.replaceItemById(items, rowId, optimistic)
      itemsLoadedAt = Date.now()
      refreshDerivedFromItems()
    }
    currentScreen = "main"
  }

  // The star, `*` and the palette. Saved like an edit, with no form: the
  // vault's own item is fetched and written back by the command, so no secret
  // of it comes here. A re-prompt item asks first, as for any edit.
  function toggleFavorite(item) {
    closeFilterGroup()
    if (status !== "unlocked" || !item || !item.id || item.typeCode === 5) return
    var id = String(item.id)
    withReprompt(item, function() { root.toggleFavoriteNow(id) })
  }

  function toggleFavoriteNow(id) {
    var row = Model.findItemById(items, id)
    if (!row || row.typeCode === 5) return
    if (row.pending || Model.isPendingItemId(id)) {
      errorMessage = "Still saving this item -- one moment"
      return
    }
    if (pendingSave || vaultProcBusy(editItemProc) || vaultProcBusy(createItemProc)) {
      errorMessage = "Still saving -- one moment"
      return
    }
    var value = !row.favorite
    errorMessage = ""
    beginVaultRead("itemSave")
    pendingSave = { id: id, isCreate: false, name: row.name, previous: row, form: null, favorite: value }
    itemPayloadJson = ""
    editItemProc.command = Model.favoriteItemCommand(id, row.typeCode, value)
    editItemProc.running = true

    keepSelection()
    items = Model.replaceItemById(items, id, Model.favoriteRow(row, value))
    itemsLoadedAt = Date.now()
    syncDetailFavorite(id, value)
    refreshDerivedFromItems()
  }

  // The list sorts favourites first: the cursor stays on its item, not its row.
  property string reselectId: ""

  function keepSelection() {
    var selected = getSelectedItem()
    reselectId = selected ? String(selected.id) : ""
  }

  function syncDetailFavorite(id, value) {
    if (!detailItem || String(detailItem.id) !== String(id)) return
    detailItem = Model.favoriteRow(detailItem, value, true)
  }

  function onSaveItemFinished(exitCode, stdoutText, stderrText) {
    isLoading = false
    // Holds the password in clear; dropped once its process exits.
    itemPayloadJson = ""

    var save = pendingSave
    pendingSave = null
    if (save && save.rotation) {
      rotationSaving = false
      rotationSaveRef = ""
    }
    if (vaultReadIsStale("itemSave")) return
    settleOwedListRead()

    if (exitCode !== 0) {
      // Refused: restore the previous row (or remove a created one) and keep
      // the form for reopening.
      if (save) {
        if (save.favorite !== undefined) {
          keepSelection()
          syncDetailFavorite(save.id, !save.favorite)
        }
        items = Model.replaceItemById(items, save.id, save.previous)
        itemsLoadedAt = Date.now()
        refreshDerivedFromItems()
        // A rotation or favorite toggle has no form; a rotation's password stays staged.
        if (save.form) failedSave = { name: save.name, form: save.form }
        // A detail open on the row just removed has no item (the draft stays).
        if (save.isCreate) leaveProvisionalDetail(save.id)
        errorMessage = "Could not save " + save.name + ". " + (stderrText || "")
        if (save.rotation) finishRotationSave(save, false, stderrText)
      } else {
        errorMessage = stderrText || "Failed to save item"
      }
      itemChangeError = errorMessage
      return
    }

    if (save && save.favorite !== undefined) {
      flashNotification(save.favorite ? "Added to favorites" : "Removed from favorites")
      keepSelection()
    } else {
      flashNotification(save && save.rotation ? "Saved to vault -- the old password for " + save.name + " is kept in its history"
        : save && save.isCreate ? "Item created successfully!" : "Item updated successfully!")
      if (save && save.rotation) finishRotationSave(save, true)
    }

    // Update the list from the saved item the command printed. If it was not
    // sanitized (marker) or not recognised (null), reload the full list.
    var saved = String(stdoutText).indexOf(Model.savedUnsanitizedMarker()) === 0
      ? null : Model.savedItemOf(stdoutText)
    if (!saved) {
      // A provisional row must never survive a reload it is not part of, and
      // a detail open on it has no item to become: back to the list.
      if (save && save.isCreate) {
        items = Model.replaceItemById(items, save.id, null)
        leaveProvisionalDetail(save.id)
      }
      loadItems()
      return
    }
    // Once, under the id the vault gave it, whether or not a refresh listed
    // it first.
    items = Model.spliceSavedItem(items, saved, save ? save.id : "")
    itemsLoadedAt = Date.now()
    refreshDerivedFromItems()
    // Watchtower's report follows the saved item (a reload does it in
    // onListFinished()).
    if (watchtowerReport) runAudit()
    if (save && save.isCreate) followCreatedItem(save.id, saved.id)
  }

  // A new item's provisional row can be opened while its save runs. Once the
  // server has given it an id that row is gone, so a detail still open on it
  // is opened again on the saved item, the row under the id the save
  // answered with, as a click on it would: any re-prompt and on-demand read
  // apply. Under an SSH approval shown in the panel the detail is not on
  // screen and opening would take the screen from the approval, so that
  // waits until the detail is back.
  function followCreatedItem(provisionalId, savedId) {
    if (!detailItem || String(detailItem.id) !== String(provisionalId)) return
    if (currentScreen === "sshApproval" && screenBeforeSshApproval === "detail") {
      createdItemHandoff = { from: String(provisionalId), to: String(savedId) }
      return
    }
    if (currentScreen !== "detail") return
    var created = Model.findItemById(items, String(savedId))
    if (created) openDetail(created, true)
  }

  // The detail is on screen again (onCurrentScreenChanged): a handoff held
  // back under an SSH approval happens now, if the detail is still the
  // provisional one. A saved item no longer listed leaves nothing to show.
  function resumeCreatedItem() {
    var handoff = createdItemHandoff
    if (!handoff) return
    createdItemHandoff = null
    if (currentScreen !== "detail" || !detailItem || String(detailItem.id) !== handoff.from) return
    var created = Model.findItemById(items, handoff.to)
    if (created) openDetail(created, true)
    else currentScreen = "main"
  }

  // A detail open on a provisional row that will get no saved item to move
  // to: the list, now or when an SSH approval covering it is answered.
  function leaveProvisionalDetail(provisionalId) {
    if (!detailItem || String(detailItem.id) !== String(provisionalId)) return
    if (currentScreen === "detail") currentScreen = "main"
    else if (currentScreen === "sshApproval" && screenBeforeSshApproval === "detail") screenBeforeSshApproval = "main"
  }

  // The row disappears at once; if the vault refuses, it comes back. A
  // re-prompt item asks for the master password first.
  function deleteCurrentItem() {
    if (!detailItem || !detailItem.id || detailItem.typeCode === 5) return
    var target = detailItem
    withReprompt(target, function() {
      if (root.detailItem && root.detailItem.id === target.id) root.deleteCurrentItemNow()
    })
  }

  function deleteCurrentItemNow() {
    if (!detailItem || !detailItem.id || detailItem.typeCode === 5) return
    if (detailItem.pending || Model.isPendingItemId(detailItem.id)) {
      errorMessage = "Still saving this item -- one moment"
      return
    }
    if (pendingDelete) {
      errorMessage = "Still deleting " + pendingDelete.name + " -- one moment"
      itemChangeError = errorMessage
      return
    }
    // As for a save (saveItemForm()): one from before a lock.
    if (vaultProcBusy(deleteItemProc)) {
      errorMessage = "Still deleting -- one moment"
      return
    }

    var id = detailItem.id
    pendingDelete = {
      id: id,
      name: String(detailItem.name || "this item"),
      // The row as the list holds it, so a refusal can put it back exactly.
      previous: Model.findItemById(items, id)
    }

    beginVaultRead("itemDelete")
    deleteItemProc.command = Model.deleteItemCommand(id, detailItem.typeCode)
    deleteItemProc.running = true

    showDeleteConfirm = false
    items = Model.replaceItemById(items, id, null)
    itemsLoadedAt = Date.now()
    refreshDerivedFromItems()
    currentScreen = "main"
  }

  function onDeleteItemFinished(exitCode, stdoutText, stderrText) {
    isLoading = false
    showDeleteConfirm = false

    var removal = pendingDelete
    pendingDelete = null
    // A delete from a vault since closed tells the helper nothing: it has
    // forgotten that vault, and what it holds or has staged is another's.
    if (vaultReadIsStale("itemDelete")) return
    // Gone from this vault, whatever list the panel has read since: no
    // reload follows, so the helper would keep its secrets and go on
    // serving them. It takes the item out of a read it has staged as well.
    if (exitCode === 0 && removal) forgetVaultItem(removal.id)
    settleOwedListRead()

    if (exitCode === 0) {
      // Nothing else changed; no reload needed, unless a list snapshot was
      // held back for this delete (settleOwedListRead()).
      flashNotification("Item deleted")
      return
    }

    // Still in the vault: put the row back.
    if (removal && removal.previous) {
      items = Model.replaceItemById(items, removal.id, removal.previous)
      itemsLoadedAt = Date.now()
      refreshDerivedFromItems()
      errorMessage = "Could not delete " + removal.name + ". " + (stderrText || "")
    } else {
      errorMessage = stderrText || "Failed to delete item"
    }
    itemChangeError = errorMessage
  }

  // -------------------------------------------------------------------------
  // Filtering and selection
  // -------------------------------------------------------------------------

  // Everything derived from `items` (filter and suggestions); every change to
  // the list comes through here.
  function refreshDerivedFromItems() {
    invalidateHelperSearch()
    if (activeWindowData) {
      handleActiveWindowDetected(activeWindowData)
    } else {
      rebuildFilter()
    }
  }

  // Called per keystroke; the rebuild waits for typing to pause.
  function scheduleFilterRebuild() {
    searchDebounceTimer.restart()
  }

  // The one way a search is cleared. The field follows searchQuery (see the
  // search field in Panel.qml), so clearing it here clears what is shown.
  function clearSearch() {
    if (searchQuery === "") return
    searchQuery = ""
    selectedIndex = 0
    scheduleFilterRebuild()
  }

  // A chip's close button: its token goes from the text, by its place.
  function removeSearchToken(index) {
    var next = Model.removeSearchToken(searchQuery, index, folders, organizations)
    if (next === searchQuery) return
    searchQuery = next
    selectedIndex = 0
    scheduleFilterRebuild()
  }

  function applySearchSuggestion(suggestion) {
    var next = Model.applySearchFilterSuggestion(searchQuery, suggestion)
    if (next === searchQuery) return
    searchQuery = next
    selectedIndex = 0
    closeFilterGroup()
    scheduleFilterRebuild()
  }

  // While the helper is up it answers the text search: it has the notes the
  // list here no longer carries, and it is faster on a large vault. The list
  // keeps its previous result until the answer for the current text arrives.
  property string searchAnsweredQuery: ""
  property var searchAnsweredIds: null
  property string searchAskedQuery: ""

  // Moves with every question and every invalidation: an answer is for the
  // text in searchAskedQuery only while this is what it was when asked.
  property int searchAskSeq: 0

  function invalidateHelperSearch() {
    searchAnsweredQuery = ""
    searchAnsweredIds = null
    searchAskedQuery = ""
    searchAskSeq += 1
  }

  function askHelperSearch(query) {
    if (searchAskedQuery === query) return
    searchAskedQuery = query
    searchAskSeq += 1
    vaultQuery("search", { query: query }, searchAnswered(searchAskSeq, vaultEpoch))
  }

  // Made in a function of its own, as commitAnswered() is: a closure made in
  // askHelperSearch() would keep the search text until the helper answered,
  // across a lock.
  function searchAnswered(seq, epoch) {
    return function(ok, ids) {
      // An answer for a vault since closed is another vault's ids.
      if (epoch !== root.vaultEpoch || seq !== root.searchAskSeq) return
      var query = root.searchAskedQuery
      var found = {}
      var list = ok && Array.isArray(ids) ? ids
        : Model.filterItems(root.items, query, "all", "all", "all").map(function(it) { return it.id })
      for (var i = 0; i < list.length; i++) found[list[i]] = true
      root.searchAnsweredQuery = query
      root.searchAnsweredIds = found
      root.rebuildFilter()
    }
  }

  function rebuildFilter() {
    // Tokens (type:, folder:, ...) filter the list here; only the free text
    // is searched, by the helper when it is up.
    var parsed = Model.parseSearchQuery(searchQuery, folders, organizations)
    var query = parsed.textQuery
    // Quick Access searches the whole vault, whatever the panel's drawers
    // were left filtering.
    var category = quickAccessOpen ? "all" : selectedCategory
    var org = quickAccessOpen ? "all" : selectedOrg
    var folder = quickAccessOpen ? "all" : selectedFolder
    var baseList
    if (query !== "" && vaultHelperActive) {
      if (searchAnsweredIds === null || searchAnsweredQuery !== query) {
        askHelperSearch(query)
        return
      }
      var found = searchAnsweredIds
      baseList = Model.filterItems(items, "", category, org, folder)
        .filter(function(it) { return found[it.id] === true })
    } else {
      baseList = Model.filterItems(items, query, category, org, folder)
    }
    baseList = Model.applySearchFilters(baseList, parsed.filters)
    if (quickAccessOpen && searchQuery.trim() === "") {
      filteredItems = Model.quickAccessOrder(baseList, suggestionsDismissed ? [] : suggestedItems, recentIds)
    } else if (searchQuery.trim() === "" && selectedCategory === "all" && selectedOrg === "all" && selectedFolder === "all" && !suggestionsDismissed && suggestedItems.length > 0) {
      var suggestedIds = {}
      var topMatches = []
      for (var s = 0; s < suggestedItems.length; s++) {
        var sItem = Object.assign({}, suggestedItems[s], { isSuggested: true })
        topMatches.push(sItem)
        suggestedIds[sItem.id] = true
      }
      var otherItems = []
      for (var o = 0; o < baseList.length; o++) {
        if (!suggestedIds[baseList[o].id]) {
          otherItems.push(baseList[o])
        }
      }
      filteredItems = topMatches.concat(otherItems)
    } else {
      filteredItems = baseList
    }

    if (reselectId) {
      for (var r = 0; r < filteredItems.length; r++) {
        if (String(filteredItems[r].id) === reselectId) {
          selectedIndex = r
          break
        }
      }
      reselectId = ""
    }

    if (selectedIndex >= filteredItems.length) {
      selectedIndex = Math.max(0, filteredItems.length - 1)
    }
    if (selectedIndex < 0 && filteredItems.length > 0) {
      selectedIndex = 0
    }
  }

  // Empty-list text. For SSH, "no keys" and "server support unconfirmed"
  // differ.
  function emptyListMessage() {
    if (selectedCategory === "sshKey" && filteredItems.length === 0 && sshCapability
        && sshCapability.state === "unconfirmed") {
      return sshCapability.message
    }
    if (items.length === 0) return "Vault is empty"
    return "No items match '" + searchQuery + "'"
  }

  function selectCategory(catId) {
    selectedCategory = catId === "sshKey" && !sshUiAvailable ? "all" : catId
    selectedIndex = 0
    rebuildFilter()
  }

  function selectOrganization(orgId) {
    selectedOrg = orgId
    selectedIndex = 0
    rebuildFilter()
  }

  // Alt+O (vault scope) and Alt+F (folder): step the filter without
  // opening its drawer, over the same rows the drawer lists.
  function cycleFilter(group, delta) {
    var id = Model.nextFilterOptionId(filterOptions(group), delta)
    if (id === "") return
    openFilterGroup = ""
    if (group === "folders") selectFolder(id)
    else selectOrganization(id)
  }

  function cycleCategory(delta) {
    var currentIndex = 0
    for (var i = 0; i < visibleCategories.length; i++) {
      if (visibleCategories[i].id === selectedCategory) {
        currentIndex = i
        break
      }
    }
    var nextIndex = (currentIndex + delta + visibleCategories.length) % visibleCategories.length
    selectCategory(visibleCategories[nextIndex].id)
  }

  // Alt+letter, from inside the search box (bare letters are search text).
  // Same table as the bare letters, except Alt+s is Sends and Alt+, Settings;
  // on the list Panel takes Alt+f / Alt+o / Alt+t first, to cycle filters.
  function runAltShortcut(lower) {
    if (lower === "s") { openSends(); return true }
    if (lower === "a") { openAccounts(); return true }
    if (lower === ",") { openSettings(); return true }
    if (lower === "h") { openWatchtower(); return true }
    return runShortcut(lower)
  }

  function runShortcut(lower) {
    var item = getSelectedItem()
    switch (lower) {
      case "y": case "p": if (item) copyPassword(item); return true
      case "u": case "c": if (item) copyUsername(item); return true
      case "m": if (item && item.hasTotp) copyTotpCode(item); return true
      case "w": openItemUrl(item); return true
      case "e": if (item) openDetail(item); return true
      case "*": if (item) toggleFavorite(item); return true
      case "n": startAddNewItem(); return true
      case "l": lockVault(); return true
      case "r": syncVault(); return true
      case "f": toggleFilterGroup("folders"); return true
      case "o": toggleFilterGroup("organizations"); return true
      case "t": toggleFilterGroup("types"); return true
      case "g": openGenerator(); return true
      case "s": openSettings(); return true
    }
    return false
  }

  function moveCursor(delta) {
    if (filteredItems.length === 0) return
    // Done filtering: close the drawer off the results.
    openFilterGroup = ""
    selectedIndex = Math.max(0, Math.min(filteredItems.length - 1, selectedIndex + delta))
    presenter.revealListIndex(selectedIndex)
  }

  // Side by side, the arrows move through the list with an item open, and the
  // detail follows the cursor.
  // The cursor moves at once; the detail opens once it settles, so holding an
  // arrow down does not start a read per row passed.
  function browseDetail(delta) {
    if (filteredItems.length === 0) return
    moveCursor(delta)
    browseDetailTimer.restart()
  }

  function openBrowsedDetail() {
    if (currentScreen !== "detail" || status !== "unlocked") return
    var item = getSelectedItem()
    if (!item || (detailItem && String(detailItem.id) === String(item.id))) return
    // SSH keys without their record have no detail view; the last item stays.
    if (item.typeCode === 5 && !item.rawObject) return
    openDetail(item, true)
  }

  Timer {
    id: browseDetailTimer
    interval: 120
    onTriggered: root.openBrowsedDetail()
  }

  function getSelectedItem() {
    if (filteredItems.length === 0 || selectedIndex < 0 || selectedIndex >= filteredItems.length) {
      return null
    }
    return filteredItems[selectedIndex]
  }

  // -------------------------------------------------------------------------
  // Clipboard, and the password -> TOTP follow-up
  // -------------------------------------------------------------------------

  // Detached, so the copy (and its timed clear) outlives a shell restart; see
  // "Clipboard" in BitwardenModel.js. The value travels in the environment,
  // never argv.
  // `notice` replaces the "<label> copied!" notification. `field` marks that
  // field of the shown item as copied.
  function copyToClipboard(text, label, notice, field) {
    if (!text) return
    resetAutoLockTimer()
    var env = {}
    env[Model.clipboardEnvVar()] = String(text)
    Quickshell.execDetached({
      command: Model.clipboardCopyCommand(clearClipboardSec),
      environment: env
    })
    env = null
    noteSensitiveCopy(label)
    if (field && detailItem) markCopied(detailItem.id, field)
    flashNotification(notice || (label + " copied!"))
  }

  // Only a copy marked sensitive is cleared: something the user copied
  // after our copy is theirs to keep.
  function clearClipboard() {
    Quickshell.execDetached(Model.clipboardClearSensitiveCommand())
    forgetSensitiveCopy()
  }

  // -------------------------------------------------------------------------
  // Live status indicators (LiveStatusStrip.qml)
  // -------------------------------------------------------------------------
  //
  // What is still running unseen: an armed auto-type, a secret waiting for its
  // timed clear, SSH and secret approvals. The clipboard clear itself is wl-copy's own
  // `timeout`; only what it was and when it ends are held here, never the
  // value. One 1 s ticker, while the panel is open and something is live.
  // With it shut, liveExpiryTimer wakes once per lapse, so the bar tooltip
  // does not go on naming what has ended.
  property double liveNowMs: 0
  property string sensitiveClipboardLabel: ""
  property double sensitiveClipboardDeadlineMs: 0
  readonly property int autoTypeRemainingSec: Model.secondsUntil(autoTypeArmDeadlineMs, liveNowMs)
  readonly property string autoTypeArmedName: {
    var row = autoTypeItemId !== "" ? Model.findItemById(items, autoTypeItemId) : null
    return row ? String(row.name || "") : ""
  }
  readonly property int sensitiveClipboardRemainingSec: Model.secondsUntil(sensitiveClipboardDeadlineMs, liveNowMs)
  readonly property bool liveGrantsActive: sshAgentEnabled && sshGrants.length > 0
  readonly property bool liveIndicatorsActive: autoTypeItemId !== "" || sensitiveClipboardDeadlineMs > 0
    || liveGrantsActive || secretGrants.length > 0
  readonly property string liveStatusSummary: Model.liveStatusSummary(autoTypeItemId !== "",
    sensitiveClipboardDeadlineMs > 0, liveGrantsActive ? sshGrants.length : 0, secretGrants.length)

  // A secret copy just made. With no timed clear there is nothing to count.
  function noteSensitiveCopy(label) {
    var sec = Math.floor(Number(clearClipboardSec) || 0)
    if (sec <= 0) {
      forgetSensitiveCopy()
      return
    }
    liveNowMs = Date.now()
    sensitiveClipboardLabel = String(label || "Secret")
    sensitiveClipboardDeadlineMs = liveNowMs + sec * 1000
    scheduleLiveExpiry()
  }

  function forgetSensitiveCopy() {
    sensitiveClipboardLabel = ""
    sensitiveClipboardDeadlineMs = 0
  }

  function clearSensitiveClipboardNow() {
    clearClipboard()
    flashNotification("Clipboard cleared")
  }

  function liveTick() {
    liveNowMs = Date.now()
    sshGrantTick = liveNowMs
    if (sensitiveClipboardDeadlineMs > 0 && sensitiveClipboardDeadlineMs <= liveNowMs) forgetSensitiveCopy()
  }

  // The single shot for the next clipboard or grant lapse. The auto-type arm
  // has its own (autoTypeArmTimer).
  function scheduleLiveExpiry() {
    var now = Date.now()
    var next = sensitiveClipboardDeadlineMs > now ? sensitiveClipboardDeadlineMs : 0
    for (var i = 0; i < sshGrantsAnnounced.length; i++) {
      var at = Number(sshGrantsAnnounced[i].expiresAtMs) || 0
      if (at > now && (next === 0 || at < next)) next = at
    }
    if (next === 0) {
      liveExpiryTimer.stop()
      return
    }
    liveExpiryTimer.interval = Math.ceil(next - now)
    liveExpiryTimer.restart()
  }

  Timer {
    id: liveIndicatorTicker
    interval: 1000
    repeat: true
    triggeredOnStart: true
    running: root.opened && root.liveIndicatorsActive
    onTriggered: root.liveTick()
  }

  Timer {
    id: liveExpiryTimer
    repeat: false
    onTriggered: {
      root.liveTick()
      root.scheduleLiveExpiry()
    }
  }

  function requestPasswordCopy(itemId, typeCode, notice) {
    if (!session || !itemId) return
    if (copyPasswordProc.running) {
      errorMessage = "Another password copy is still loading"
      return
    }
    passwordCopyItemId = String(itemId)
    passwordCopyNotice = String(notice || "")
    beginVaultRead("passwordCopy")
    copyPasswordProc.command = Model.getPasswordCommand(itemId, typeCode)
    copyPasswordProc.running = true
  }

  function onPasswordCopyFinished(exitCode, text) {
    var requested = passwordCopyItemId
    passwordCopyItemId = ""
    var notice = passwordCopyNotice
    passwordCopyNotice = ""
    // Drop the collector's plaintext copy once wl-copy has it.
    clearProcessCollectorSoon(copyPasswordProc)
    if (vaultReadIsStale("passwordCopy")) return
    var password = String(text || "")
    if (exitCode === 0 && requested && password) {
      copyToClipboard(password, "Password", notice)
      markCopied(requested, "password")
      return
    }
    errorMessage = "Could not read this password"
  }

  // -------------------------------------------------------------------------
  // Auto-type (see "Auto-type" in BitwardenModel.js)
  // -------------------------------------------------------------------------

  // Turned off: nothing stays armed. Either way wtype's setup row follows.
  onAutoTypeEnabledChanged: {
    if (!autoTypeEnabled) disarmAutoType()
    if (depsChecked) checkDependencies()
    if (autoTypeEnabled) inspectAutoTypeKeybind()
  }

  // The key that runs the autoType IPC (see "Auto-type keybinding" in
  // BitwardenModel.js): what bindings.lua and Hyprland have, the chord field
  // under the setting, and the last register or remove's answer.
  property var autoTypeKeybind: Model.autoTypeKeybindState(null)
  // "" until the first inspection fills in a free suggestion.
  property string autoTypeChordText: ""
  readonly property var autoTypeChordCheck: Model.autoTypeChordCheck(autoTypeChordText, autoTypeKeybind)
  property bool autoTypeKeybindBusy: false
  property var autoTypeKeybindResult: null
  property bool autoTypeKeybindRecheck: false

  function inspectAutoTypeKeybind() {
    if (autoTypeKeybindInspectProc.running) {
      autoTypeKeybindRecheck = true
      return
    }
    autoTypeKeybindInspectProc.running = true
  }

  function onAutoTypeKeybindInspected(raw) {
    var inspection = Model.parseAutoTypeKeybindInspection(raw)
    autoTypeKeybind = Model.autoTypeKeybindState(inspection)
    if (autoTypeChordText === "") autoTypeChordText = Model.autoTypeChordSuggestion(autoTypeKeybind)
    quickAccessKeybind = Model.quickAccessKeybindState(inspection)
    if (quickAccessChordText === "") quickAccessChordText = Model.quickAccessChordSuggestion(quickAccessKeybind)
    if (autoTypeKeybindRecheck) {
      autoTypeKeybindRecheck = false
      inspectAutoTypeKeybind()
    }
  }

  function registerAutoTypeKeybind() {
    if (keybindBusy || !autoTypeKeybind.canRegister) return
    var check = autoTypeChordCheck
    if (!check.ok) {
      autoTypeKeybindResult = { ok: false, message: check.message }
      return
    }
    autoTypeKeybindBusy = true
    autoTypeKeybindResult = null
    autoTypeKeybindActionProc.chord = check.chord
    autoTypeKeybindActionProc.command = Model.autoTypeKeybindRegisterCommand(check.chord)
    autoTypeKeybindActionProc.running = true
  }

  // Only the pair this plugin wrote; parseBindingsLua() says when that is.
  function removeAutoTypeKeybind() {
    if (keybindBusy || !autoTypeKeybind.removable) return
    autoTypeKeybindBusy = true
    autoTypeKeybindResult = null
    autoTypeKeybindActionProc.chord = autoTypeKeybind.removableChord
    autoTypeKeybindActionProc.command = Model.autoTypeKeybindRemoveCommand(autoTypeKeybind.removableChord)
    autoTypeKeybindActionProc.running = true
  }

  function onAutoTypeKeybindActionFinished(exitCode, stdout) {
    autoTypeKeybindResult = Model.parseAutoTypeKeybindResult(exitCode, stdout, autoTypeKeybindActionProc.chord)
    autoTypeKeybindBusy = false
    inspectAutoTypeKeybind()
  }

  // The key that runs the quickAccess IPC, registered by the same engine.
  property var quickAccessKeybind: Model.quickAccessKeybindState(null)
  property string quickAccessChordText: ""
  readonly property var quickAccessChordCheck: Model.quickAccessChordCheck(quickAccessChordText, quickAccessKeybind)
  property bool quickAccessKeybindBusy: false
  property var quickAccessKeybindResult: null
  // Both keys live in one file, and a remove rewrites it: one writer at a time.
  readonly property bool keybindBusy: autoTypeKeybindBusy || quickAccessKeybindBusy

  function inspectQuickAccessKeybind() { inspectAutoTypeKeybind() }

  function registerQuickAccessKeybind() {
    if (keybindBusy || !quickAccessKeybind.canRegister) return
    var check = quickAccessChordCheck
    if (!check.ok) {
      quickAccessKeybindResult = { ok: false, message: check.message }
      return
    }
    quickAccessKeybindBusy = true
    quickAccessKeybindResult = null
    quickAccessKeybindActionProc.chord = check.chord
    quickAccessKeybindActionProc.command = Model.quickAccessKeybindRegisterCommand(check.chord)
    quickAccessKeybindActionProc.running = true
  }

  function removeQuickAccessKeybind() {
    if (keybindBusy || !quickAccessKeybind.removable) return
    quickAccessKeybindBusy = true
    quickAccessKeybindResult = null
    quickAccessKeybindActionProc.chord = quickAccessKeybind.removableChord
    quickAccessKeybindActionProc.command = Model.quickAccessKeybindRemoveCommand(quickAccessKeybind.removableChord)
    quickAccessKeybindActionProc.running = true
  }

  function onQuickAccessKeybindActionFinished(exitCode, stdout) {
    quickAccessKeybindResult = Model.parseQuickAccessKeybindResult(exitCode, stdout, quickAccessKeybindActionProc.chord)
    quickAccessKeybindBusy = false
    inspectQuickAccessKeybind()
  }

  function copyQuickAccessBindLine() {
    copyBindLine(quickAccessChordCheck.line || Model.quickAccessBindLine(quickAccessKeybind.chord))
  }

  // For users who keep their bindings elsewhere. Not a secret, so no
  // sensitive mark and no timed clear.
  function copyAutoTypeBindLine() {
    copyBindLine(autoTypeChordCheck.line || Model.autoTypeBindLine(autoTypeKeybind.chord))
  }

  function copyBindLine(line) {
    if (!line) return
    var env = {}
    env[Model.clipboardEnvVar()] = line
    Quickshell.execDetached({ command: Model.clipboardCopyPlainCommand(), environment: env })
    forgetSensitiveCopy()
    flashNotification("Keybinding line copied")
  }

  function autoTypeArmed() {
    return autoTypeItemId !== "" && autoTypeArmEpoch === vaultEpoch
  }

  function disarmAutoType() {
    autoTypeItemId = ""
    autoTypeArmEpoch = -1
    autoTypeArmReprompt = false
    autoTypeArmDeadlineMs = 0
    autoTypeArmTimer.stop()
  }

  // The armed item against the list just accepted: one that asks for the
  // master password now, and did not when it was armed, was armed with no
  // prompt and is disarmed. The password already copied is the clipboard's.
  function recheckArmedAutoType() {
    if (!autoTypeArmed() || autoTypeArmReprompt) return
    var row = Model.findItemById(items, autoTypeItemId)
    if (row && itemNeedsReprompt(row)) disarmAutoType()
  }

  // The TOTP follow-up to a password copy (armTotpFollowup()) against the
  // list just accepted. It copies the code with no prompt, as part of a copy
  // that passed any; `totpFollowupItem` is the row as it was then (held as
  // one that asks if the copy was confirmed, armTotpFollowup()). An item
  // gone, or one that asks for the master password now and did not then,
  // ends it: both timers, the code it held and a copy still being fetched.
  function recheckTotpFollowup() {
    var held = totpFollowupItem
    if (!held) return
    var row = Model.findItemById(items, held.id)
    if (row && (!itemNeedsReprompt(row) || itemNeedsReprompt(held))) return
    if (totpCopyItemId === String(held.id)) totpCopyItemId = ""
    totpFollowupItem = null
    totpFollowupActive = false
    totpFollowupCode = ""
    totpFollowupTimer.stop()
    autoTotpTimer.stop()
  }

  // Ends a type in flight without a report: the helper's late answer is
  // ignored (the sequence moves on) and wtype is killed (bash `exec`s it, so
  // the pid is its own); its exit then finds nothing busy.
  function stopAutoType() {
    autoTypeWatchdog.stop()
    autoTypeSeq += 1
    autoTypeBusy = false
    autoTypePendingText = ""
    autoTypeTypedItemId = ""
    autoTypeTypedEpoch = -1
    if (autoTypeProc.running) autoTypeProc.running = false
  }

  // Ctrl+C and the row's button: copy a login's password and arm it, both
  // after any re-prompt, so a cancelled prompt arms nothing, and arm the TOTP
  // follow-up as Enter's copy does. True when the copy (or its prompt)
  // started.
  function copyPasswordAndArm(item) {
    closeFilterGroup()
    if (!autoTypeEnabled || status !== "unlocked" || !item || !Model.isLoginItem(item)) return false
    if (!(item.hasPassword !== undefined ? item.hasPassword : Boolean(item.password))) return false
    withReprompt(item, function() {
      root.autoTypeItemId = String(item.id)
      root.autoTypeArmEpoch = root.vaultEpoch
      // Confirmed with the master password, or the row asks for it: by the
      // row the gate went by, not the one handed in. A row that stopped
      // asking while its prompt was up was confirmed all the same.
      root.autoTypeArmReprompt = root.repromptConfirmedFor(item.id)
        || root.itemNeedsReprompt(Model.findItemById(root.items, item.id) || item)
      root.liveNowMs = Date.now()
      root.autoTypeArmDeadlineMs = root.liveNowMs + Model.autoTypeArmMs()
      autoTypeArmTimer.restart()
      // The poll runs while armed; a reading now is normally in before the
      // key can be pressed, so the first type is not refused as stale.
      if (!screenLockStateProc.running) screenLockStateProc.running = true
      root.copyPasswordNow(item, "Password copied; auto-type armed for "
        + Math.round(Model.autoTypeArmMs() / 1000) + " s")
      root.armTotpFollowup(item)
      if (root.closeOnCopy) root.close()
    })
    return true
  }

  // The `autoType` IPC. The answer says whether a type started; how it ended
  // is only shown (finishAutoType()), since wtype runs after this returns.
  function requestAutoType() {
    if (!autoTypeEnabled) return "disabled"
    if (status !== "unlocked" || !session) return "locked"
    if (!autoTypeArmed()) return "not-armed"
    if (autoTypeBusy) return "busy"
    // Something of ours has the keyboard, and would get the text: the
    // panel (its search box, say), the SSH approval card, pinentry.
    // Quick Access too: its search box would get the text. And the secret
    // approval card: the Tab and a space would approve its request.
    if (opened || sshPrompt !== null || secretPrompt !== null || pinentryActive || root.quickAccessOpen) {
      if (opened) errorMessage = "Close the panel first: auto-type types into the window it returns to"
      return "panel-open"
    }
    // A stale or missing reading counts as locked; the arm is kept for the
    // next press, by which time the poll has one.
    if (!screenLockReadingFresh() || screenIsLocked) return "screen-locked"
    var item = Model.findItemById(items, autoTypeItemId)
    // One type per arm, whatever comes of it.
    disarmAutoType()
    if (!item || !Model.isLoginItem(item)) {
      finishAutoType(false, "gone")
      return "failed"
    }
    autoTypeTypedItemId = String(item.id)
    autoTypeTypedEpoch = vaultEpoch
    autoTypeSeq += 1
    var seq = autoTypeSeq
    autoTypeBusy = true
    if (vaultHelperActive) {
      // The helper reads and types it; the password never comes here. An
      // item it does not hold is not read with `bw` instead, which would.
      if (!item.secretsHeld) {
        finishAutoType(false, "not-held")
        return "failed"
      }
      autoTypeWatchdog.restart()
      vaultQuery("autoType", { id: String(item.id) }, function(ok, value) {
        if (seq !== root.autoTypeSeq) return
        root.finishAutoType(ok, ok ? "" : String(value || ""))
      })
      return "started"
    }
    // The vault is held here (no helper): the item's own password, or one
    // `bw get password`.
    if (item.password) {
      typeHere(item.username, item.password)
      return "started"
    }
    autoTypeReadProc.itemId = String(item.id)
    beginVaultRead("autoType")
    autoTypeWatchdog.restart()
    autoTypeReadProc.command = Model.getPasswordCommand(item.id, item.typeCode)
    autoTypeReadProc.running = true
    return "started"
  }

  function onAutoTypeRead(exitCode, text, itemId) {
    // The collector's plaintext copy goes once wtype has the text.
    clearProcessCollectorSoon(autoTypeReadProc)
    // Or given up on already (a lock, the watchdog): nothing to report.
    if (vaultReadIsStale("autoType") || !autoTypeBusy) {
      autoTypeBusy = false
      return
    }
    var item = Model.findItemById(items, itemId)
    if (exitCode !== 0 || !text || !item) {
      finishAutoType(false, "unread")
      return
    }
    typeHere(item.username, String(text))
  }

  // wtype from the shell: the text goes to its stdin as it starts
  // (autoTypeProc.onStarted), never into argv or the environment.
  function typeHere(username, password) {
    var typed = Model.autoTypeText(username, password)
    if (!typed.ok) {
      finishAutoType(false, typed.reason)
      return
    }
    autoTypePendingText = typed.text
    autoTypeProc.command = Model.autoTypeCommand()
    autoTypeProc.stdinEnabled = true
    autoTypeWatchdog.restart()
    autoTypeProc.running = true
  }

  // A wtype the lock or the watchdog killed has been dealt with (nothing is
  // busy); its exit is not a failure to report.
  function onAutoTypeExited(exitCode) {
    autoTypePendingText = ""
    if (!autoTypeBusy) return
    finishAutoType(exitCode === 0, exitCode === 127 ? "missing" : "failed")
  }

  // Success only from wtype's exit 0 (the helper answers after it). A type
  // the helper had to interrupt ("stopped": the vault locked, was left or
  // the helper shut down) ends quietly; the lock explains itself.
  function finishAutoType(ok, reason) {
    autoTypeWatchdog.stop()
    autoTypeBusy = false
    var typedId = autoTypeTypedEpoch === vaultEpoch ? autoTypeTypedItemId : ""
    autoTypeTypedItemId = ""
    autoTypeTypedEpoch = -1
    if (ok) {
      resetAutoLockTimer()
      flashNotification("Auto-typed")
      copyTotpAfterAutoType(typedId)
      return
    }
    if (reason === "stopped") return
    var message = Model.autoTypeFailureMessage(reason)
    errorMessage = message
    Quickshell.execDetached(Model.autoTypeFailedNoticeCommand(message))
  }

  // After a successful type, the login's TOTP code goes to the clipboard, as
  // it does autoCopyTotpSec after Enter's password copy, and 0 turns both
  // off. A fresh code (fetchTotp(); the helper computes it where it holds the
  // key), and the auto-copy still pending from the arm is stopped so an older
  // code cannot land over it. The code stays out of the notification.
  function copyTotpAfterAutoType(itemId) {
    if (!itemId || autoCopyTotpSec <= 0 || status !== "unlocked") return
    var item = Model.findItemById(items, itemId)
    if (!item || !Model.isLoginItem(item) || !item.hasTotp) return
    if (totpFollowupItem && totpFollowupItem.id === item.id) autoTotpTimer.stop()
    fetchTotp(item.id, true)
    notifyTotpCopied()
  }

  // Enter on a row: copy a login's password (then arm the TOTP follow-up);
  // for anything without a default secret, open the item.
  function handleSmartEnter(item) {
    openFilterGroup = ""
    if (!item) return

    var copyable = Model.isLoginItem(item)
      && (item.hasPassword !== undefined ? item.hasPassword : Boolean(item.password))
    if (!copyable) {
      openDetail(item)
      return
    }

    // If already in active TOTP follow-up mode for this item, copy TOTP now!
    // Part of the copy that armed it, which already passed any re-prompt.
    if (totpFollowupActive && totpFollowupItem && totpFollowupItem.id === item.id) {
      copyTotpCodeNow(item)
      totpFollowupActive = false
      if (closeOnCopy) close()
      return
    }

    withReprompt(item, function() { root.smartCopy(item) })
  }

  // Enter's copy, once any re-prompt has passed.
  function smartCopy(item) {
    copyPasswordNow(item)
    armTotpFollowup(item)
    if (closeOnCopy) {
      close()
    }
  }

  // After a login's password copy (Enter's, or the auto-type arm's), for an
  // item with TOTP: Enter again copies the code while the follow-up lasts,
  // and autoCopyTotpSec later it is copied anyway (autoTotpTimer). Called
  // only once any re-prompt has passed.
  function armTotpFollowup(item) {
    if (!item || !item.hasTotp) return
    // The current row, as the gate went by: recheckTotpFollowup() compares
    // a later list with what was true when this was armed. A copy that was
    // confirmed with the master password is held as a row that asks, even if
    // the list stopped saying so while the prompt was up: a later list that
    // asks again must not end what was confirmed.
    var row = Model.findItemById(items, item.id) || item
    totpFollowupItem = repromptConfirmedFor(item.id) && !itemNeedsReprompt(row)
      ? Object.assign({}, row, { reprompt: 1 }) : row
    totpFollowupActive = true
    fetchTotp(item.id)
    totpFollowupTimer.restart()
    if (autoCopyTotpSec > 0) {
      autoTotpTimer.interval = autoCopyTotpSec * 1000
      autoTotpTimer.restart()
    }
  }

  // The desktop notice for a TOTP copy made with the panel likely closed.
  // The code stays out of it (history, lock screen).
  function notifyTotpCopied() {
    Quickshell.execDetached(["omarchy-notification-send", "-g", "󰥔", "--app-name", "Bitwarden", "-t", "4000", "TOTP Code Copied", "2FA verification code ready to paste"])
  }

  // `closeAfter` (the action palette's copies, here and below): close as
  // Enter's copy does with closeOnCopy, once any re-prompt has passed. The
  // letters leave the panel open. The palette's password copy is Enter's
  // (smartCopy()): it arms the TOTP follow-up too.
  function copyPassword(item, closeAfter) {
    closeFilterGroup()
    if (!item || !Model.isLoginItem(item)) return
    withReprompt(item, function() {
      if (closeAfter) root.smartCopy(item)
      else root.copyPasswordNow(item)
    })
  }

  // `notice` replaces the "Password copied!" notification.
  function copyPasswordNow(item, notice) {
    closeFilterGroup()
    if (!item || !Model.isLoginItem(item)) return
    var copied = notice || "Password copied!"
    learnFromPick(item)
    if (item.secretsHeld && vaultHelperActive) {
      // The helper hands the password to wl-copy; it never comes here.
      var epoch = vaultEpoch
      vaultQuery("copyPassword", { id: String(item.id), clearSec: Math.max(0, Math.floor(Number(clearClipboardSec) || 0)) },
        function(ok) {
          if (epoch !== root.vaultEpoch) return
          if (ok) {
            root.resetAutoLockTimer()
            root.noteSensitiveCopy("Password")
            root.markCopied(item.id, "password")
            root.flashNotification(copied)
          } else {
            root.errorMessage = "Could not read this password"
          }
        })
      return
    }
    var pass = (detailItem && detailItem.id === item.id && detailPassword) ? detailPassword : (item.password || "")
    if (pass) {
      copyToClipboard(pass, "Password", copied)
      markCopied(item.id, "password")
      return
    }
    if (session) {
      requestPasswordCopy(item.id, item.typeCode, copied)
    } else {
      errorMessage = "Vault is locked or session expired. Please unlock your vault."
    }
  }

  function copyUsername(item, closeAfter) {
    closeFilterGroup()
    if (!item || !item.username) return
    noteRecentItem(item)
    copyToClipboard(item.username, "Username")
    if (closeAfter && closeOnCopy) close()
  }

  function copyTotpCode(item, closeAfter) {
    closeFilterGroup()
    if (!item || !Model.isLoginItem(item)) return
    noteRecentItem(item)
    // The follow-up to Enter's copy already passed any re-prompt.
    if (totpFollowupActive && totpFollowupItem && totpFollowupItem.id === item.id) {
      copyTotpCodeNow(item)
      if (closeAfter && closeOnCopy) close()
      return
    }
    withReprompt(item, function() {
      root.copyTotpCodeNow(item)
      if (closeAfter && root.closeOnCopy) root.close()
    })
  }

  // The detail screen's TOTP copy: the code of a re-prompt item is fetched
  // after the prompt.
  function copyDetailTotp() {
    var item = detailItem
    if (!item || !item.hasTotp) return
    withReprompt(item, function() { root.copyTotpCodeNow(item) })
  }

  function copyTotpCodeNow(item) {
    closeFilterGroup()
    if (!item || !Model.isLoginItem(item)) return
    if (liveTotp && item.id === (detailItem ? detailItem.id : "")) {
      copyToClipboard(liveTotp, "TOTP code")
      return
    }
    if (totpFollowupActive && totpFollowupItem && totpFollowupItem.id === item.id && totpFollowupCode) {
      copyToClipboard(totpFollowupCode, "TOTP code")
      return
    }
    fetchTotp(item.id, true)
  }

  // Shift+Enter: a login's first website and its password in one step -- armed
  // for auto-type when that is on, else copied. One re-prompt covers both, so
  // a cancelled one opens nothing. False when the item is not such a login.
  function openAndArm(item) {
    closeFilterGroup()
    if (status !== "unlocked" || !Model.canOpenAndArm(item)) return false
    withReprompt(item, function() {
      root.openUrl(item.uris[0])
      if (root.autoTypeEnabled) root.copyPasswordAndArm(item)
      else root.smartCopy(item)
    })
    return true
  }

  // An item's first website, which makes it a recent item.
  function openItemUrl(item) {
    if (!item || !item.uris || item.uris.length === 0) return
    noteRecentItem(item)
    openUrl(item.uris[0])
  }

  function openUrl(url) {
    if (!url) return
    // Only http and https are handed to xdg-open; see normalizeOpenableUrl().
    var resolved = Model.normalizeOpenableUrl(url)
    if (!resolved.ok) {
      errorMessage = resolved.reason === "ambiguous"
        ? "Refusing to open an ambiguous link (backslash, space or control character)"
        : resolved.scheme
        ? ("Refusing to open a " + resolved.scheme + ": link -- only http and https are opened")
        : "That item has no link to open"
      return
    }
    Quickshell.execDetached(["xdg-open", resolved.url])
    flashNotification("Opening " + resolved.url)
  }

  function flashNotification(msg) {
    flashMessage = msg
    flashTimer.restart()
  }

  function resetAutoLockTimer() {
    // Recorded even with auto-lock off, so enabling it counts from now.
    autoLockArmedAt = Date.now()
    if (autoLockMinutes > 0) {
      autoLockTimer.interval = autoLockMinutes * 60 * 1000
      autoLockTimer.restart()
    }
  }

  // -------------------------------------------------------------------------
  // Timers
  // -------------------------------------------------------------------------

  // One service owns this timer, including on multi-monitor setups. Never
  // unlocks the vault or refreshes the idle-lock deadline to do network work.
  Timer {
    id: autoSyncTimer
    interval: 30000
    repeat: true
    running: root.live && root.status === "unlocked" && root.session !== ""
      && (root.autoSyncMinutes > 0 || root.autoSyncReloadPending)
    onTriggered: root.maybeAutoSync()
  }

  Timer {
    id: lastSyncLabelTimer
    interval: 30000
    repeat: true
    triggeredOnStart: true
    running: root.opened && root.status === "unlocked" && root.lastSyncAt > 0
    onTriggered: root.lastSyncNow = Date.now()
  }

  Timer {
    id: searchDebounceTimer
    interval: 50
    repeat: false
    onTriggered: root.rebuildFilter()
  }

  Timer {
    id: deferredMetadataTimer
    // Metadata not already started with the list, and the account-naming
    // `bw status`, wait for the parsed list to render.
    interval: 50
    repeat: false
    onTriggered: {
      if (root.status !== "unlocked") return
      root.loadPendingMetadata()
      if (root.statusRefreshAfterItems) {
        root.statusRefreshAfterItems = false
        root.runStatusCheck(false)
      }
    }
  }

  Timer {
    id: flashTimer
    interval: 2500
    onTriggered: root.flashMessage = ""
  }

  Timer {
    id: totpFollowupTimer
    interval: 8000
    onTriggered: root.totpFollowupActive = false
  }

  Timer {
    id: autoTotpTimer
    repeat: false
    onTriggered: {
      if (root.totpFollowupItem && root.totpFollowupItem.hasTotp) {
        // Armed only by a copy that passed any re-prompt.
        root.copyTotpCodeNow(root.totpFollowupItem)
        root.notifyTotpCopied()
        root.totpFollowupActive = false
      }
    }
  }

  Timer {
    id: autoLockTimer
    interval: root.autoLockMinutes * 60 * 1000
    running: root.status === "unlocked" && root.autoLockMinutes > 0
    onTriggered: {
      if (root.status === "unlocked") {
        root.lockVault()
      }
    }
  }

  // The wall-clock half of the auto-lock: the Timer above stops during suspend
  // (see "Auto-lock" in BitwardenModel.js).
  Timer {
    id: autoLockWatchdog
    interval: Model.autoLockPollMs(root.autoLockMinutes)
    repeat: true
    running: root.status === "unlocked" && root.autoLockMinutes > 0
    onTriggered: {
      if (root.status !== "unlocked") return
      // An unlock that somehow reached us without arming the window starts it
      // here rather than reading a deadline of "1970 plus fifteen minutes".
      if (root.autoLockArmedAt <= 0) {
        root.autoLockArmedAt = Date.now()
        return
      }
      if (Model.autoLockExpired(root.autoLockArmedAt, root.autoLockMinutes, Date.now())) {
        root.lockVault()
      }
    }
  }

  // -------------------------------------------------------------------------
  // Locking on screen lock and on suspend
  // -------------------------------------------------------------------------
  //
  // Evidence the vault is unattended, alongside (not instead of) the auto-lock.

  // The last screen-lock reading and when it was taken. The agent needs it
  // even with lockOnScreenLock off: no prompt may appear over a locked screen.
  property bool screenIsLocked: false
  property double screenLockCheckedAt: 0

  // Not an unlock a terminal made (secretTerminalUnlockEpoch) while the
  // screen stays locked: that one lasts until the next lock. The screen
  // seen unlocked ends the exception, so locking it again locks the vault.
  function onScreenLockState(raw) {
    root.screenIsLocked = Model.screenIsLocked(raw)
    root.screenLockCheckedAt = Date.now()
    if (root.screenIsLocked) closeLargeType()
    else secretTerminalUnlockEpoch = -1
    if (!lockOnScreenLock || status !== "unlocked") return
    if (root.screenIsLocked && secretTerminalUnlockEpoch !== vaultEpoch) lockVault()
  }

  function onSleepSignal(line) {
    var token = String(line || "").trim()
    if (token === Model.wakeSignalToken()) {
      // Whatever the lock was doing, the suspend is over.
      suspendLockPending = false
      // The watchdog handles an expired countdown; just refresh stale state.
      if (opened) refreshStatus()
      return
    }
    if (token !== Model.sleepSignalToken()) return
    if (!lockOnSuspend || status !== "unlocked") {
      ackSleep()
      return
    }
    // The monitor holds the suspend until the ack (capped; see
    // Model.sleepMonitorCommand()), which waits for `bw lock` and the keyring
    // clear: a fixed second used to let the machine sleep before `bw lock`
    // (a 1-3 s cold start) had finished.
    suspendLockPending = true
    lockVault()
    maybeAckSleep()
  }

  // A suspend is waiting for the lock to finish.
  property bool suspendLockPending: false

  function maybeAckSleep() {
    if (!suspendLockPending) return
    if (lockRun !== null || lockQueue.length > 0) return
    if (sessionClearRun !== null || sessionClearSlots.length > 0) return
    suspendLockPending = false
    ackSleep()
  }

  function ackSleep() {
    if (sleepMonitorProc.running) sleepMonitorProc.write(Model.sleepAckLine())
  }

  Timer {
    id: screenLockPoll
    interval: Model.screenLockPollMs()
    repeat: true
    // Only when it could matter: the setting is on and the vault unlocked,
    // the agent is serving (it needs a current reading for prompts),
    // auto-type is armed (nothing may be typed onto the lock screen), or the
    // secret socket is open, locked or not (a request is refused without a
    // fresh reading).
    running: (root.lockOnScreenLock && root.status === "unlocked") || root.sshAgentGateOpen
      || (root.autoTypeEnabled && root.autoTypeItemId !== "") || root.secretSocketWanted
    onTriggered: {
      if (!screenLockStateProc.running) screenLockStateProc.running = true
    }
  }

  // Retries processes that were mid-read at lock time; stops when the queue
  // empties.
  Timer {
    id: scrubRetry
    interval: Model.scrubRetryMs()
    repeat: true
    onTriggered: {
      root.scrubStep()
      if (!root.scrubPending.length) stop()
    }
  }

  TextProcess {
    id: screenLockStateProc
    command: Model.screenLockStateCommand()
    onCollected: function(text) { root.onScreenLockState(text) }
  }

  TextProcess {
    id: sshAgentHelperProc
    onCollected: function(text) { root.onSshAgentHelperInspected(text) }
  }

  TextProcess {
    id: unlockKeyProc
    onCollected: function(text) { root.onUnlockKeyInspected(text) }
  }

  TextProcess {
    id: secretRunProc
    onCollected: function(text) { root.onSecretRunInspected(text) }
  }

  TextProcess {
    id: secretLinkInspectProc
    onCollected: function(text) { root.onSecretRunLinkInspected(text) }
  }

  TextProcess {
    id: shellPluginInspectProc
    command: Model.shellPluginsInspectCommand()
    onCollected: function(text) { root.onShellPluginsInspected(text) }
  }

  Process {
    id: shellPluginWriteProc
    stdout: StdioCollector { id: shellPluginWriteStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onShellPluginsWritten(exitCode, shellPluginWriteStdout.text) }
  }

  Process {
    id: shellRcProc
    stdout: StdioCollector { id: shellRcStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onShellRcFinished(exitCode, shellRcStdout.text) }
  }

  Process {
    id: secretLinkActionProc
    stdout: StdioCollector { id: secretLinkActionStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onSecretLinkActionFinished(exitCode, secretLinkActionStdout.text) }
  }

  TextProcess {
    id: vaultHelperInspectProc
    onCollected: function(text) { root.onVaultHelperInspected(text) }
  }

  // The vault helper itself: requests on stdin, replies one per line.
  Process {
    id: vaultHelperProc
    stdinEnabled: true
    stdout: SplitParser {
      onRead: function(line) { root.onVaultHelperLine(line) }
    }
    onStarted: root.onVaultHelperStarted()
    onExited: function(exitCode) { root.onVaultHelperExited(exitCode) }
  }

  TextProcess {
    id: quickUnlockPrereqProc
    command: Model.quickUnlockPrereqCommand()
    onCollected: function(text) { root.onQuickUnlockPrereqs(text) }
  }

  // Every envelope operation, one at a time; see queueEnvelopeJob().
  VaultProcess {
    id: envelopeProc
    vault: root
    stdout: VaultCollector { id: envelopeStdout }
    onExited: function(exitCode) { root.onEnvelopeJobExited(exitCode) }
  }

  Process {
    id: sshExportProc
    command: Model.sshExportCommand()
    environment: Model.withoutCompileCache({})
    stdinEnabled: true
    stdout: StdioCollector { id: sshExportStdout; waitForEnd: true }
    onExited: function(exitCode) {
      sshExportProc.stdinEnabled = true
      root.onSshExportFinished(exitCode, sshExportStdout.text)
    }
  }

  Process {
    id: sshExportClearProc
    command: Model.sshExportClearCommand()
    stdout: StdioCollector { id: sshExportClearStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onSshExportFinished(exitCode, sshExportClearStdout.text) }
  }

  TextProcess {
    id: loadIdProc
    command: Model.loadIdCommand()
    onCollected: function(text) { root.onSshAgentLoadIdRead(text) }
  }

  TextProcess {
    id: uwsmInspectProc
    command: Model.uwsmInspectCommand()
    onCollected: function(text) {
      root.uwsmFragment = Model.parseUwsmInspection(text)
      root.applyUwsmRestore()
    }
  }

  Process {
    id: pluginDataRemoveProc
    command: Model.pluginDataRemoveCommand()
    stdout: StdioCollector { id: pluginDataRemoveStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onPluginDataRemoved(exitCode, pluginDataRemoveStdout.text) }
  }

  Process {
    id: uwsmWriteProc
    command: Model.uwsmWriteCommand()
    stdout: StdioCollector { id: uwsmWriteStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onUwsmActionFinished(exitCode, uwsmWriteStdout.text) }
  }

  TextProcess {
    id: autoTypeKeybindInspectProc
    command: Model.autoTypeKeybindInspectCommand()
    onCollected: function(text) { root.onAutoTypeKeybindInspected(text) }
  }

  Process {
    id: autoTypeKeybindActionProc
    // The chord the running register or remove is for, for its message.
    property string chord: ""
    stdout: StdioCollector { id: autoTypeKeybindActionStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onAutoTypeKeybindActionFinished(exitCode, autoTypeKeybindActionStdout.text) }
  }

  Process {
    id: quickAccessKeybindActionProc
    property string chord: ""
    stdout: StdioCollector { id: quickAccessKeybindActionStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onQuickAccessKeybindActionFinished(exitCode, quickAccessKeybindActionStdout.text) }
  }

  Process {
    id: uwsmRemoveProc
    command: Model.uwsmRemoveCommand()
    stdout: StdioCollector { id: uwsmRemoveStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onUwsmActionFinished(exitCode, uwsmRemoveStdout.text) }
  }

  // The SSH companion: tracked, non-detached, so it dies with the shell and
  // owns the child (stdin EOF tells it to drop its keys and exit). Its
  // environment is cleared to just XDG_RUNTIME_DIR; it runs no `bw`.
  Process {
    id: sshAgentProc
    // The candidate the inspection accepted.
    command: Model.sshAgentHelperCommand(root.sshAgentPluginDir, root.sshAgentHelper.source, root.sshAgentHelper.arch)
    clearEnvironment: true
    environment: Model.sshAgentHelperEnv(root.sshAgentRuntimeDir) || ({})
    stdinEnabled: true
    // Attached from the start, so `ready` cannot be missed.
    stdout: SplitParser {
      onRead: function(line) { root.applySshAgentEvent({ kind: "line", line: line, nowMs: Date.now() }) }
    }
    onStarted: root.applySshAgentEvent({ kind: "started", nowMs: Date.now() })
    onExited: function(exitCode) {
      sshAgentTerminateTimer.stop()
      root.onSshAgentHelperExited(exitCode)
    }
  }

  // Handshake bound: a helper without `ready` in time is stopped and retried.
  Timer {
    interval: Model.sshAgentHandshakeTimeoutMs()
    repeat: false
    running: root.sshAgentPhase === "starting" || root.sshAgentPhase === "handshaking"
    onTriggered: root.applySshAgentEvent({ kind: "handshakeTimeout", nowMs: Date.now() })
  }

  Timer {
    id: sshCooldownCountdown
    interval: 1000
    repeat: true
    running: root.sshCooldownStatus.active
    onTriggered: root.noteSshCooldown()
  }

  Timer {
    id: secretPromptCountdown
    interval: 1000
    repeat: true
    running: root.status === "unlocked" && root.secretPrompt !== null
    onTriggered: {
      var remaining = Math.ceil((root.secretPrompt.deadlineMs - (Date.now() - root.secretPromptStartedMs)) / 1000)
      root.secretPromptRemainingSec = Math.max(0, remaining)
      // The helper refuses it at the same moment and says so.
      if (remaining <= 0) root.advanceSecretPrompt()
    }
  }

  // The helper refuses a held request at its deadline and says so; this only
  // stops showing it.
  Timer {
    id: secretUnlockCountdown
    interval: 1000
    repeat: true
    running: root.live && root.secretUnlockRequest !== null
    onTriggered: {
      var remaining = Math.ceil((root.secretUnlockRequest.deadlineMs - (Date.now() - root.secretUnlockStartedMs)) / 1000)
      root.secretUnlockRemainingSec = Math.max(0, remaining)
      if (remaining <= 0) root.endSecretUnlock()
    }
  }

  // A terminal's PIN or password is answered within the helper's minute.
  Timer {
    id: secretTerminalTimeout
    interval: 55000
    running: root.live && root.secretTerminalRun !== null
    onTriggered: root.expireSecretTerminalRun()
  }

  Timer {
    id: secretGrantCountdown
    interval: 1000
    repeat: true
    running: root.status === "unlocked" && root.secretGrantsAnnounced.length > 0
    onTriggered: root.secretGrantTick = Date.now()
  }

  Timer {
    id: sshPromptCountdown
    interval: 1000
    repeat: true
    running: root.sshPrompt !== null || root.sshUnlockRequest !== null
    onTriggered: {
      var elapsed = Date.now() - root.sshPromptStartedMs
      var remaining = Math.ceil((Model.sshAgentRequestDeadlineMs() - elapsed) / 1000)
      root.sshPromptRemainingSec = Math.max(0, remaining)
      if (remaining <= 0) root.expireSshRequest()
    }
  }

  // Grace between asking the helper to stop and killing it.
  Timer {
    id: sshAgentTerminateTimer
    interval: 2000
    repeat: false
    onTriggered: if (sshAgentProc.running) sshAgentProc.running = false
  }

  // Restart backoff; the reducer sets the interval.
  Timer {
    id: sshAgentRestartTimer
    repeat: false
    onTriggered: root.applySshAgentEvent({ kind: "restartTimer", nowMs: Date.now() })
  }

  // Holds the sleep inhibitor, so it runs whenever the setting is on, not only
  // while unlocked (it must already be listening when suspend is announced).
  Process {
    id: sleepMonitorProc
    running: root.live && root.lockOnSuspend
    // Closing this pipe tears down the monitor's entire process group.
    stdinEnabled: true
    command: Model.sleepMonitorCommand()
    stdout: SplitParser {
      onRead: function(line) { root.onSleepSignal(line) }
    }
  }

  Timer {
    id: totpCountdownTimer
    interval: 1000
    running: (root.opened || root.quickAccessOpen) && (root.currentScreen === "detail" || root.previewing || root.totpFollowupActive)
    repeat: true
    onTriggered: {
      var sec = 30 - (Math.floor(Date.now() / 1000) % 30)
      root.totpSecRemaining = sec
      if (sec === 30) {
        if ((root.currentScreen === "detail" || root.previewing) && root.detailItem && root.detailItem.hasTotp
            && root.totpWanted(root.detailItem)) {
          root.fetchTotp(root.detailItem.id)
        } else if (root.totpFollowupActive && root.totpFollowupItem) {
          root.fetchTotp(root.totpFollowupItem.id)
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // Processes
  // -------------------------------------------------------------------------

  VaultProcess {
    id: statusProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: statusStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(statusProc)) {
        root.onStatusProbeProcessFreed()
        return
      }
      root.onStatusFinished(exitCode === 0 ? statusStdout.text : "")
      if (root.statusCheckQueued) {
        root.statusCheckQueued = false
        Qt.callLater(root.runStatusCheck)
      }
    }
  }

  VaultProcess {
    id: sessionHandoffProc
    vault: root
    capture: "session"
    session: false
    // Set by refreshStatus(). Defaults to the discard form, so a run not
    // started there can never adopt a key.
    command: Model.sessionHandoffReadCommand(false)
    stdout: VaultCollector { id: sessionHandoffStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(sessionHandoffProc)) {
        root.onStatusProbeProcessFreed()
        return
      }
      root.onSessionHandoff(exitCode === 0 ? sessionHandoffStdout.text : "")
    }
  }

  VaultProcess {
    id: keyringLookupProc
    vault: root
    capture: "session"
    session: false
    command: Model.keyringLookupCommand(root.activeSlot)
    stdout: VaultCollector { id: keyringLookupStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(keyringLookupProc)) {
        root.onStatusProbeProcessFreed()
        return
      }
      root.onKeyringLookupFinished(exitCode === 0 ? keyringLookupStdout.text : "")
    }
  }

  VaultProcess {
    id: keyringStoreProc
    vault: root
    session: false
    // The session reaches `secret-tool` from the helper, not from here.
    inject: root.injectSession(Model.keyringSecretEnvVar())
    command: Model.keyringStoreCommand(root.activeSlot)
    onExited: function(exitCode) {
      root.onSessionStored(exitCode)
      if (root.logoutPending && root.allCredentialsClearPending)
        Qt.callLater(root.requestAllCredentialClear)
    }
  }

  Process {
    id: keyringClearProc
    command: Model.keyringClearCommand(root.activeSlot)
    // What waits behind this clear is run by busyRetryTimer.
    onExited: function(exitCode) { root.onSessionClearExited(exitCode) }
  }

  // ---- Fingerprint unlock ----

  VaultProcess {
    id: listFoldersProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: listFoldersStdout }
    onExited: function(exitCode) {
      var scrub = root.finishScrubRun(listFoldersProc)
      if (root.supersededVaultRead("folders") || scrub) return
      if (exitCode === 0) root.onListFoldersFinished(listFoldersStdout.text)
    }
  }

  VaultProcess {
    id: orgCollectionsProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: orgCollectionsStdout }
    onExited: function(exitCode) {
      var scrub = root.finishScrubRun(orgCollectionsProc)
      if (root.supersededVaultRead("collections") || scrub) return
      if (exitCode === 0) root.onOrgCollectionsLoaded(orgCollectionsStdout.text)
      else root.formCollectionsLoading = false
    }
  }

  VaultProcess {
    id: createFolderProc
    vault: root
    environment: root.folderEnv()
    stdout: VaultCollector { id: createFolderStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(createFolderProc)) return
      root.onFolderCreated(exitCode, createFolderStdout.text)
    }
  }

  VaultProcess {
    id: attachmentProc
    vault: root
    environment: root.bwEnv(Model.attachmentDownloadEnv(root.attachmentBusyName))
    stdout: VaultCollector { id: attachmentStdout }
    stderr: VaultCollector { id: attachmentStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(attachmentProc)) {
        root.pumpAttachmentQueue()
        return
      }
      root.onAttachmentDownloaded(exitCode, attachmentStdout.text, attachmentStderr.text)
    }
  }

  VaultProcess {
    id: listSendsProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: listSendsStdout }
    onExited: function(exitCode) {
      var scrub = root.finishScrubRun(listSendsProc)
      if (root.supersededVaultRead("sends") || scrub) return
      if (exitCode === 0) root.onSendsLoaded(listSendsStdout.text)
      else root.sendsLoading = false
    }
  }

  VaultProcess {
    id: createSendProc
    vault: root
    environment: root.sendEnv(root.sendPayloadJson)
    stdout: VaultCollector { id: createSendStdout }
    stderr: VaultCollector { id: createSendStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(createSendProc)) return
      root.onSendCreated(exitCode, createSendStdout.text, createSendStderr.text)
    }
  }

  VaultProcess {
    id: deleteSendProc
    vault: root
    environment: root.bwEnv()
    onExited: function(exitCode) { root.onSendDeleted(exitCode) }
  }

  VaultProcess {
    id: generateProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: generateStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(generateProc)) return
      if (root.generateCliStopping) {
        root.generateCliStopping = false
        var restart = root.currentScreen === "generator" && root.genRegeneratePending
        root.genBusy = false
        root.genRegeneratePending = false
        if (restart) Qt.callLater(root.regenerate)
        return
      }
      root.onGenerated(generateStdout.text, exitCode)
    }
  }

  // The generator server: managed, so it exits with the shell.
  Process {
    id: generateServeProc
    command: Model.generateServeCommand()
    environment: root.generatorServeEnv()
    onExited: function(exitCode) {
      generateServePoll.stop()
      var act = Model.generatorServeExitAction({
        stopping: root.generateServeStopping,
        wasReady: root.generateServeReady,
        busy: root.genBusy,
        onGeneratorScreen: root.currentScreen === "generator"
      })
      root.generateServeStarting = false
      root.generateServeReady = false
      root.generateServeStopping = false
      if (act.giveUp) root.generateServeFailed = true
      if (act.dropValue) root.genValue = ""
      if (act.useCli) root.regenerateViaCli()
    }
  }

  Process {
    id: generateServeRequestProc
    stdout: StdioCollector { id: generateServeRequestStdout; waitForEnd: true }
    stderr: StdioCollector { id: generateServeRequestStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (root.finishScrubRun(generateServeRequestProc)) {
        root.resumePendingGeneratorRequest()
        return
      }
      var stopped = root.generateServeRequestStopping
      root.generateServeRequestStopping = false
      var cb = root.generateServeRequestCallback
      root.generateServeRequestCallback = null
      if (root.resumePendingGeneratorRequest()) return
      if (stopped) return
      if (cb) cb(exitCode, generateServeRequestStdout.text, generateServeRequestStderr.text)
    }
  }

  Timer {
    id: generateServePoll
    property int attempts: 0
    interval: 250
    repeat: true
    onTriggered: {
      attempts++
      if (attempts > 40) {   // 10s, well past bw's usual couple of seconds
        stop()
        root.generateServeStarting = false
        root.generateServeFailed = true
        if (root.genBusy) root.regenerateViaCli()
        return
      }
      root.pollGeneratorServe()
    }
  }

  // ---- pinentry ----
  //
  // The Assuan client script runs in the vault helper; what it prints (the
  // answer) is decoded and held there, so nothing typed comes back here.

  VaultProcess {
    id: pinentryProc
    vault: root
    session: false
    stderr: VaultCollector { id: pinentryStderr }
    onExited: function(exitCode) { root.onPinentryExited(exitCode, pinentryProc.outputHeld, pinentryStderr.text) }
  }

  Process {
    id: pinentryProbeProc
    environment: Model.withoutCompileCache({})
    stdout: StdioCollector { id: pinentryProbeOut; waitForEnd: true }
    onExited: function(exitCode) { root.pinentryMissing = Model.pinentryProbeMissing(exitCode, pinentryProbeOut.text) }
  }

  // ---- Legacy PIN blob ----
  //
  // Decrypted in one process with the PIN from the environment, so only the
  // result reaches QML.

  VaultProcess {
    id: pinUnlockProc
    vault: root
    session: false
    command: Model.pinUnlockCommand(root.activeSlot)
    environment: root.pinEnv(root.heldPinName ? Model.heldSecretRef(root.heldPinName) : root.pinEntry)
    stdout: VaultCollector { id: pinUnlockStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(pinUnlockProc)) return
      root.onPinUnlockResult(exitCode, root.heldOutput(pinUnlockProc, pinUnlockStdout.text))
    }
  }

  TextProcess {
    id: keyringHasPinProc
    command: Model.keyringHasPinCommand(root.activeSlot)
    onCollected: function(text) { root.onPinConfiguredChecked(text) }
  }

  Process {
    id: keyringClearPinProc
    command: Model.keyringClearPinCommand(root.activeSlot)
    onExited: function(exitCode) {
      if (root.pinClearPending) Qt.callLater(root.requestPinCredentialClear)
    }
  }

  TextProcess {
    id: depsCheckProc
    command: Model.dependencyCheckCommand()
    onCollected: function(text) { root.onDependenciesChecked(text) }
  }

  Process {
    id: bwVersionProc
    property string probeId: ""
    command: Model.bwVersionCommand()
    environment: Model.withoutCompileCache({})
    stdout: StdioCollector { id: bwVersionStdout; waitForEnd: true }
    onExited: function(exitCode) { root.onBwVersionProbed(bwVersionStdout.text, bwVersionProc.probeId) }
  }

  // An install runs in a terminal we do not own, so re-probe while the setup
  // screen is open; the moment `bw` appears the panel moves on.
  Timer {
    interval: 2500
    running: root.opened && root.currentScreen === "setup" && root.setupActionsPending
    repeat: true
    onTriggered: root.checkDependencies()
  }

  // If the dependency probe never reports (broken PATH), probe status anyway
  // after a few seconds rather than sit on "checking".
  Timer {
    interval: 4000
    running: root.live && !root.statusProbeStarted
    repeat: false
    onTriggered: {
      if (root.statusProbeStarted || root.setupGated) return
      // Treat the silent probe as checked so refreshStatus() can proceed.
      root.depsChecked = true
      root.refreshStatus()
    }
  }

  TextProcess {
    id: pluginVersionProc
    onCollected: function(text) { root.pluginVersionInfo = Model.parsePluginVersionProbe(text) }
  }

  TextProcess {
    id: updateCheckStateProc
    onCollected: function(text) { root.onUpdateCheckStateRead(text) }
  }

  Process {
    id: updateCheckWriteProc
    command: Model.updateCheckWriteCommand()
    stdinEnabled: true
  }

  TextProcess {
    id: updateCheckProc
    onCollected: function(text) { root.onUpdateCheckFinished(text) }
  }

  Process {
    id: settingWriteProc
    stderr: StdioCollector { id: settingWriteStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.settingsFlash = ""
        root.errorMessage = (settingWriteStderr.text || "").trim() || "Could not save setting to shell.json"
      }
    }
  }

  // Its own process: settingWriteProc may be busy with a setting, and a
  // Process ignores a new command while it runs.
  Process {
    id: genOptsWriteProc
    onExited: function(exitCode) {
      if (root.genOptsWritePending) {
        if (exitCode !== 0) root.genOptsSaved = ""
        root.genOptsWritePending = false
        root.saveGeneratorOptions()
        return
      }
      // Not saved: tried once more, then left to the next change.
      if (exitCode !== 0) {
        root.genOptsSaved = ""
        if (root.genOptsRetries < 1) {
          root.genOptsRetries++
          genOptsSaveTimer.restart()
        }
      }
    }
  }

  Timer {
    id: genOptsSaveTimer
    interval: 800
    onTriggered: root.saveGeneratorOptions()
  }

  Timer {
    id: settingsFlashTimer
    interval: 1600
    onTriggered: root.settingsFlash = ""
  }

  TextProcess {
    id: keyringHasMasterProc
    command: Model.keyringHasMasterPasswordCommand(root.activeSlot)
    onCollected: function(text) { root.onFingerprintStoredChecked(text) }
  }

  VaultProcess {
    id: keyringLookupMasterProc
    vault: root
    session: false
    command: Model.keyringLookupMasterPasswordCommand(root.activeSlot)
    stdout: VaultCollector { id: keyringLookupMasterStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(keyringLookupMasterProc)) return
      if (exitCode === 0) {
        root.onFingerprintPasswordRetrieved(root.heldOutput(keyringLookupMasterProc, keyringLookupMasterStdout.text))
      } else {
        root.fingerprintAuthorized = false
        root.fingerprintStored = false
        root.fingerprintMessage = "Stored master password unavailable. Use your password."
      }
    }
  }

  Process {
    id: keyringClearMasterProc
    command: Model.keyringClearMasterPasswordCommand(root.activeSlot)
    onExited: function(exitCode) {
      if (root.masterClearPending) Qt.callLater(root.requestMasterCredentialClear)
    }
  }

  // Asks again for a sweep deferred behind a writer; see
  // requestAllCredentialClear().
  Timer {
    id: credentialClearRetry
    interval: 100
    repeat: false
    onTriggered: if (root.logoutPending && root.allCredentialsClearPending) root.requestAllCredentialClear()
  }

  // Logout's clean sweep; see forgetStoredCredentials().
  Process {
    id: keyringClearAllProc
    command: Model.keyringClearAllCommand(root.activeSlot)
    onExited: function(exitCode) {
      if (root.allCredentialsClearPending) {
        Qt.callLater(root.requestAllCredentialClear)
        return
      }
      root.onLogoutCredentialsFinished(exitCode)
    }
  }

  // Asks again for the reads above that found their process busy. A Process
  // can still read as running inside its own exit handler, so waiting on the
  // exit is not enough.
  Timer {
    id: busyRetryTimer
    interval: 150
    repeat: true
    running: root.live && (root.pinRecheck || root.masterRecheck || root.associationsReloadPending
      || root.sessionClearSlots.length > 0 || root.sessionStorePending)
    onTriggered: {
      root.pumpSessionKeyring()
      if (root.pinRecheck) root.refreshPinConfigured()
      if (root.masterRecheck) root.refreshLegacyFingerprint()
      if (root.associationsReloadPending) root.loadAssociations()
    }
  }

  // ---- Accounts ----

  // Not a VaultProcess: it runs no `bw` and is given no session, nor
  // anything else of the shell's environment but PATH.
  Process {
    id: bwCompileCacheProc
    property int probeSeq: 0
    command: Model.bwCompileCacheCommand(root.bwCompileCacheHome)
    clearEnvironment: true
    environment: Model.plainProbeEnv(Quickshell.env("PATH") || "")
    stdout: StdioCollector { id: bwCompileCacheOut; waitForEnd: true }
    onExited: function(exitCode) { root.onBwCompileCacheProbed(probeSeq, exitCode, bwCompileCacheOut.text) }
  }

  TextProcess {
    id: accountsReadProc
    command: Model.accountRegistryReadCommand()
    onCollected: function(text) { root.onAccountRegistryLoaded(text) }
  }

  Process {
    id: accountsWriteProc
    command: Model.accountRegistryWriteCommand()
    environment: root.accountsEnv()
    onExited: function(exitCode) { root.onAccountRegistryWritten(exitCode) }
  }

  Process {
    id: slotRemovalProc
    environment: Model.withoutCompileCache({})
    onExited: function(exitCode) {
      if (exitCode !== 0) console.warn("qs-bitwarden-cli: could not remove a signed-out account (exit " + exitCode + ")")
      Qt.callLater(root.pumpSlotRemovals)
    }
  }

  // ---- Learned associations ----

  TextProcess {
    id: associationsReadProc
    command: Model.associationsReadCommand(root.activeSlot)
    onCollected: function(text) {
      if (root.finishScrubRun(associationsReadProc)) return
      root.onAssociationsLoaded(text)
    }
  }

  Process {
    id: associationsWriteProc
    command: Model.associationsWriteCommand(root.activeSlot)
    stdinEnabled: true
    onExited: function(exitCode) {
      if (root.associationsClearPending) {
        root.associationsClearPending = false
        root.associationsWritePending = false
        root.pendingAssociationsJson = ""
        associationsClearProc.running = true
        return
      }
      if (exitCode !== 0) {
        console.warn("qs-bitwarden-cli: could not save learned suggestions (exit " + exitCode + ")")
      }
      // Never re-run with nothing to write: a lock empties the payload, and
      // an empty write would replace the file with nothing.
      if (root.associationsWritePending && root.pendingAssociationsJson !== "") {
        root.associationsWritePending = false
        // After this handler: the Process can still read as running in it.
        Qt.callLater(root.startAssociationsWrite)
        return
      }
      root.associationsWritePending = false
      root.pendingAssociationsJson = ""
    }
  }

  Process {
    id: associationsClearProc
    command: Model.associationsClearCommand(root.activeSlot)
  }

  PamContext {
    id: fingerprintPam
    config: "omarchy-lock-fingerprint"
    user: root.userName

    onCompleted: function(result) {
      root.onFingerprintResult(result)
    }

    onError: function(error) {
      root.fingerprintScanning = false
      root.fingerprintAuthorized = false
      root.fingerprintMessage = "Fingerprint verification unavailable"
    }
  }

  // Lid state, for the fingerprint reader's reachability.
  LidState {
    id: lidState
    vault: root
  }

  // FIDO2 unlock: given the vault and setting, returns a password after a
  // verified touch.
  FidoUnlock {
    id: fidoUnlocker
    vault: root
    armed: root.fidoUnlock

    onUnlocked: function(password) {
      root.pendingUnlockFrom = "fido"
      root.unlockVaultWithPassword(password)
    }
  }

  // Polled on the wall clock, like the auto-lock, so a login pending across a
  // suspend expires on real time.
  Timer {
    interval: 1000
    repeat: true
    running: root.secondFactorStartedAt > 0
    onTriggered: {
      if (!Model.secondFactorWindowOpen(root.secondFactorStartedAt, Date.now())) {
        root.abandonAuthSecrets()
      }
    }
  }

  VaultProcess {
    id: loginProc
    vault: root
    capture: "session"
    environment: root.loginProcessEnv()
    stdout: VaultCollector { id: loginStdout }
    stderr: VaultCollector { id: loginStderr }
    onExited: function(exitCode) {
      // A scrub started here briefly holds the process; a submit arriving then
      // is dispatched when the scrub exits (else it would need a second click).
      if (root.finishScrubRun(loginProc)) {
        if (!root.loginSubmitted) root.resumeDeferredLogin(false)
        return
      }
      if (!root.loginSubmitted) {
        root.resumeDeferredLogin(true)
        return
      }
      root.loginSubmitted = false
      root.onLoginOutput(loginStdout.text, loginStderr.text, exitCode)
    }
  }

  VaultProcess {
    id: authPasswordWriterProc
    vault: root
    session: false
    environment: root.authEnv(root.authPasswordWriteValue, "", "", "")
    onExited: function(exitCode) { root.onAuthPasswordWriterExited(exitCode) }
  }

  VaultProcess {
    id: unlockProc
    vault: root
    capture: "session"
    command: Model.unlockPrewarmCommand()
    environment: root.authEnv("", "", "", "")
    stdout: VaultCollector { id: unlockStdout }
    stderr: VaultCollector { id: unlockStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(unlockProc)) {
        if (root.sshAuthSurfaceActive && root.status === "locked") Qt.callLater(root.prepareUnlock)
        return
      }
      if (!root.unlockSubmitted) {
        root.clearProcessCollectorSoon(unlockProc)
        return
      }
      root.unlockSubmitted = false
      root.onUnlockOutput(unlockStdout.text, unlockStderr.text, exitCode)
    }
  }

  VaultProcess {
    id: logoutProc
    vault: root
    environment: root.bwEnv()
    onExited: function(exitCode) { root.onLogoutCliFinished(exitCode) }
  }

  VaultProcess {
    id: listProc
    vault: root
    capture: "vault"
    environment: root.bwEnv()
    stdout: VaultCollector { id: listStdout }
    stderr: VaultCollector { id: listStderr }
    onExited: function(exitCode) {
      root.onListProcessExited(exitCode, listStdout.text, listStderr.text)
    }
  }

  VaultProcess {
    id: listOrgsProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: listOrgsStdout }
    onExited: function(exitCode) {
      var scrub = root.finishScrubRun(listOrgsProc)
      if (root.supersededVaultRead("organizations") || scrub) return
      if (exitCode === 0) root.onListOrgsFinished(listOrgsStdout.text)
    }
  }

  VaultProcess {
    id: getItemProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: getItemStdout }
    stderr: VaultCollector { id: getItemStderr }
    onExited: function(exitCode) {
      var scrub = root.finishScrubRun(getItemProc)
      if (root.supersededVaultRead("detail") || scrub) return
      if (exitCode === 0) {
        root.onDetailFinished(getItemStdout.text)
      } else {
        root.isLoading = false
        if (!root.vaultReadIsStale("detail")) {
          root.errorMessage = String(getItemStderr.text || "").trim() || "Could not load item details"
        }
      }
    }
  }

  VaultProcess {
    id: getTotpProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: getTotpStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(getTotpProc)) {
        root.continueTotpQueue(true)
        return
      }
      root.onTotpProcessExited(exitCode, getTotpStdout.text)
    }
  }

  VaultProcess {
    id: copyPasswordProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: copyPasswordStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(copyPasswordProc)) return
      root.onPasswordCopyFinished(exitCode, copyPasswordStdout.text)
    }
  }

  // Auto-type's `bw get password`, only when the vault is held in the shell
  // (no helper).
  VaultProcess {
    id: autoTypeReadProc
    vault: root
    environment: root.bwEnv()
    property string itemId: ""
    stdout: VaultCollector { id: autoTypeReadStdout }
    onExited: function(exitCode) {
      if (root.finishScrubRun(autoTypeReadProc)) return
      root.onAutoTypeRead(exitCode, autoTypeReadStdout.text, autoTypeReadProc.itemId)
    }
  }

  // wtype from the shell (no helper): the text goes to its stdin and is
  // dropped once written.
  Process {
    id: autoTypeProc
    onStarted: {
      write(root.autoTypePendingText)
      root.autoTypePendingText = ""
      stdinEnabled = false
    }
    onExited: function(exitCode) { root.onAutoTypeExited(exitCode) }
  }

  // An arm is one gesture, not a standing authorization.
  Timer {
    id: autoTypeArmTimer
    interval: Model.autoTypeArmMs()
    repeat: false
    onTriggered: root.disarmAutoType()
  }

  // The helper's answer, or without it the `bw get password` and wtype, is
  // waited for this long; a stuck one is killed rather than left "busy".
  Timer {
    id: autoTypeWatchdog
    interval: Model.autoTypeAnswerMs()
    repeat: false
    onTriggered: {
      if (!root.autoTypeBusy) return
      if (autoTypeReadProc.running) autoTypeReadProc.running = false
      if (autoTypeProc.running) autoTypeProc.running = false
      root.autoTypeSeq += 1
      root.finishAutoType(false, "timeout")
    }
  }

  TextProcess {
    id: activeWindowProc
    command: Model.activeWindowCommand()
    onCollected: function(text) {
      if (text && text.trim()) {
        try {
          var data = JSON.parse(text)
          root.handleActiveWindowDetected(data)
        } catch (e) {
          root.windowDetectionFailed()
        }
      } else {
        root.windowDetectionFailed()
      }
    }
  }

  VaultProcess {
    id: createItemProc
    vault: root
    capture: "vaultMerge"
    environment: root.itemEnv()
    stdout: VaultCollector { id: createItemStdout }
    stderr: VaultCollector { id: createItemStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(createItemProc)) return
      root.itemPayloadJson = ""
      root.onSaveItemFinished(exitCode, createItemStdout.text, createItemStderr.text)
    }
  }

  VaultProcess {
    id: editItemProc
    vault: root
    capture: "vaultMerge"
    environment: root.itemEnv()
    stdout: VaultCollector { id: editItemStdout }
    stderr: VaultCollector { id: editItemStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(editItemProc)) return
      root.itemPayloadJson = ""
      root.onSaveItemFinished(exitCode, editItemStdout.text, editItemStderr.text)
    }
  }

  // Hands a rotation's new password to the helper as a held secret
  // (stageRotationPassword()): `cat` echoes stdin into a `secret:` capture.
  VaultProcess {
    id: rotationStageProc
    vault: root
    command: ["cat"]
    session: false
    onExited: function(exitCode) { root.onRotationStaged(exitCode) }
  }

  // One batch of the breach check's range fetches (nextBreachBatch()):
  // started only from the Watchtower screen's button.
  TextProcess {
    id: breachProc
    command: Model.breachRangeCommand()
    onCollected: function(text) { root.onBreachFetched(text) }
    onRunningChanged: if (!running) root.onBreachProcStopped()
  }

  VaultProcess {
    id: deleteItemProc
    vault: root
    environment: root.bwEnv()
    stdout: VaultCollector { id: deleteItemStdout }
    stderr: VaultCollector { id: deleteItemStderr }
    onExited: function(exitCode) {
      if (root.finishScrubRun(deleteItemProc)) return
      root.onDeleteItemFinished(exitCode, deleteItemStdout.text, deleteItemStderr.text)
    }
  }

  VaultProcess {
    id: syncProc
    vault: root
    environment: root.bwEnv()
    onExited: function(exitCode) {
      root.onSyncFinished(exitCode)
    }
  }

  // `bw lock`, and the `bw status` that checks a lock that failed twice; see
  // requestBwLock(). Its environment is set per run (no binding), so a retry
  // after an account switch still locks the account that was left.
  VaultProcess {
    id: lockProc
    vault: root
    // Its key comes from `inject`: the copy held when the lock was asked for.
    session: false
    stdout: VaultCollector { id: lockStdout }
    onExited: function(exitCode) { root.onBwLockExited(exitCode, lockStdout.text) }
  }

  // -------------------------------------------------------------------------
  // IPC
  // -------------------------------------------------------------------------

  IpcHandler {
    target: "io.github.elevate08.qs-bitwarden-cli"
    enabled: root.live
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    // The centered Quick Access launcher: opened, closed, or (vault locked or
    // signed out) the panel's unlock, which hands over to it once unlocked.
    function quickAccess(): string { return root.toggleQuickAccess() }
    function closeQuickAccess(): string { root.closeQuickAccess(); return "closed" }
    function lock(): string { root.lockVault(); return "locked" }
    function settings(): string { root.open(); root.openSettings(); return "settings" }
    function setup(): string {
      root.open()
      root.setupDismissed = false
      root.checkDependencies()
      root.currentScreen = "setup"
      return "setup"
    }
    function sync(): string { root.syncVault(); return "syncing" }
    function status(): string { return root.status }
    // Pending SSH requests as JSON (non-secret: what the approval card shows).
    function sshPending(): string { return root.sshPendingJson() }
    // Answers one by id: decision "allow" (once; needs sshAgentTerminalApproval)
    // or "deny". Returns allowed, denied, disabled, unlock-only, unknown or
    // invalid.
    function sshReply(id: string, decision: string): string {
      return root.replySshRequest(id, decision)
    }
    // Types the armed entry's username, Tab and password into the focused
    // window (see requestAutoType()). "started" is not delivery: the panel
    // says how it went.
    function autoType(): string { return root.requestAutoType() }
    // The accounts the panel holds (emails and servers only) and which is
    // active.
    function accounts(): string {
      var rows = root.accountRows
      var out = []
      for (var i = 0; i < rows.length; i++) {
        out.push({ email: rows[i].email, server: rows[i].server, active: rows[i].active })
      }
      return JSON.stringify({ adding: root.addingAccount, accounts: out })
    }
    // Switches to the account with this email (case-insensitive); locks the
    // one active now.
    function switchAccount(email: string): string {
      var want = String(email || "").trim().toLowerCase()
      var rows = root.accountRows
      for (var i = 0; i < rows.length; i++) {
        if (rows[i].email.toLowerCase() === want) {
          if (!root.canChangeAccount()) return "busy"
          root.switchAccount(rows[i].slot)
          return "switching"
        }
      }
      return "unknown"
    }
    // Which vault this view shows and how many views share it (non-secret).
    function vaultHost(): string {
      var screens = []
      for (var i = 0; i < root.views.length; i++) {
        screens.push({ screen: root.views[i].screenName, opened: root.views[i].opened === true })
      }
      return JSON.stringify({
        host: root.privateHost ? "private" : "shared",
        views: root.viewCount,
        privateHost: root.privateHost,
        opened: root.opened,
        presenter: root.presenter.screenName,
        focusedScreen: root.focusedScreen,
        screens: screens
      })
    }
    // Read-only desktop diagnostics. No field values, account identifiers,
    // item names, device identifiers or authentication errors are returned.
    function desktopState(): string {
      var views = []
      for (var i = 0; i < root.views.length; i++) {
        var view = root.views[i]
        views.push(typeof view.focusState === "function" ? view.focusState() : null)
      }
      return JSON.stringify({
        status: root.status,
        screen: root.currentScreen,
        opened: root.opened,
        pinentryActive: root.pinentryActive,
        unlocking: root.isUnlocking,
        typedSecretEntry: root.typedSecretEntry,
        pinReady: root.pinReady,
        fingerprintReady: root.fingerprintReady,
        fidoReady: root.fidoReady,
        fingerprintScanning: root.fingerprintScanning,
        fidoScanning: root.fidoScanning,
        // Automatic sync's health: times (ms epoch) and flags only.
        autoSyncMinutes: root.autoSyncMinutes,
        lastSyncAt: root.lastSyncAt,
        lastSyncAttemptAt: root.lastSyncAttemptAt,
        isSyncing: root.isSyncing,
        autoSyncReloadPending: root.autoSyncReloadPending,
        autoSyncIdle: root.autoSyncIdle(),
        views: views
      })
    }
    // Non-secret SSH agent diagnostics: no keys, fingerprints or paths.
    function sshAgentStatus(): string {
      return JSON.stringify({
        enabled: root.sshAgentEnabled,
        phase: root.sshAgentPhase,
        // The handshaked control channel, not "signing allowed" (see vaultState).
        helperChannelOpen: root.sshAgentGateOpen,
        vaultState: Model.sshAgentVaultState(root.sshAgentVaultContext()),
        setupState: root.sshAgentSetup.state,
        // Which binary runs and whether its digest was checked.
        helperSource: root.sshAgentHelper.source,
        helperChecksum: root.sshAgentHelper.checksum,
        // Why inspection rejected it (errorCode covers only the running helper).
        helperState: root.sshAgentHelper.state,
        // Routing as the settings screen sees it.
        routingFragment: root.uwsmFragment.state,
        routingNotice: root.sshRoutingNotice.text !== "",
        errorCode: root.sshAgentErrorCode,
        keyCount: root.sshAgentKeyCount,
        loadActive: root.sshAgentLoadActive,
        epoch: root.sshAgentEpoch,
        promptShowing: root.sshPrompt !== null,
        unlockShowing: root.sshUnlockRequest !== null,
        grants: Model.sshAgentGrantsAt(root.sshGrantsAnnounced, Date.now()).length,
        screenLocked: root.screenIsLocked,
        screenLockAgeMs: root.screenLockCheckedAt > 0 ? Math.round(Date.now() - root.screenLockCheckedAt) : -1,
        mayPrompt: root.sshAgentMayPrompt(),
        cooldownRefusals: root.sshCooldown ? root.sshCooldown.refusals : 0,
        cooldownActive: Model.sshAgentCooldownActive(root.sshCooldown, Date.now())
      })
    }
  }
}
