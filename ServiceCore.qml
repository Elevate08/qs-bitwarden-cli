import QtQuick
import Quickshell
import Quickshell.Hyprland
import Quickshell.Io
import Quickshell.Services.Pam
import qs.Commons
import "BitwardenModel.js" as Model
import "TotpModel.js" as Totp

// The lower half of the vault service: Service.qml derives from this file
// and is still the shell's one entry point. They are two files only so each
// stays under the marketplace scanner's 512 KiB limit. Names declared in
// either file are plain in both; a process or timer used from both sides is
// declared here and exposed as a same-named alias, because an id is only
// visible in its own file.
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
  readonly property bool passkeysEnabled: Model.boolSetting("passkeysEnabled", setting("passkeysEnabled", false))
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
  // mark beside it. Set only once the copy is under way, so a canceled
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
      // Canceled, replaced or locked meanwhile: nothing to run.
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
  // lock is canceled afterwards.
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
    } else if (message.type.indexOf("passkey") === 0) {
      onPasskeyEvent(message)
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

  // Whether screenIsLocked can be trusted: any reading while the bar is
  // trusted to tell of changes, else one from the last few polls. Without one (the poll is not
  // running) the screen counts as locked, for SSH prompts and auto-type alike.
  function screenLockReadingFresh() {
    return root.screenLockCheckedAt > 0 && (root.screenLockTrusted
      || (Date.now() - root.screenLockCheckedAt) < (Model.screenLockPollMs() * 4))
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
      // The request was canceled by the client, timed out, released on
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

  // Close the load window on success, failure or a canceling lock. The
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
  // Worked out at once only while Watchtower is on screen in an open panel,
  // their one reader: the report stays until a lock, and every change to the
  // items (a sync, a save, a favorite) would rerun them. Elsewhere in the open
  // panel they catch up a moment after a change, once for a burst, so the way
  // back finds them ready; with the panel closed they wait for it to open.
  // In between the last ones stay: a return with nothing changed costs
  // nothing, and a closing panel's list does not empty.
  readonly property bool watchtowerShown: Boolean(watchtowerReport) && activeScreen === "watchtower" && opened
  // The last rows and counts and what they were worked out from. A plain
  // object, so bindings do not track it; dropVaultSecrets() empties it.
  readonly property var watchtowerMemo: ({})
  readonly property var watchtowerRows: !watchtowerReport ? []
    : watchtowerShown ? watchtowerMemoRows(watchtowerReport, items, watchtowerBreached, watchtowerFilter)
    : (watchtowerCaughtUp, watchtowerMemo.rows || [])
  readonly property var watchtowerCounts: !watchtowerReport ? ({})
    : watchtowerShown ? watchtowerMemoCounts(watchtowerReport, items, watchtowerBreached)
    : (watchtowerCaughtUp, watchtowerMemo.counts || ({}))

  function watchtowerMemoRows(report, list, breached, filter) {
    var m = watchtowerMemo
    if (!m.rows || m.rowsFrom[0] !== report || m.rowsFrom[1] !== list || m.rowsFrom[2] !== breached || m.rowsFrom[3] !== filter) {
      m.rows = Model.watchtowerRows(report, list, breached, filter)
      m.rowsFrom = [report, list, breached, filter]
    }
    return m.rows
  }

  function watchtowerMemoCounts(report, list, breached) {
    var m = watchtowerMemo
    if (!m.counts || m.countsFrom[0] !== report || m.countsFrom[1] !== list || m.countsFrom[2] !== breached) {
      m.counts = Model.watchtowerCounts(report, list, breached)
      m.countsFrom = [report, list, breached]
    }
    return m.counts
  }

  // Bumped when the rows catch up away from the screen, so the bindings
  // above pick up what the memo holds.
  property int watchtowerCaughtUp: 0

  Timer {
    id: watchtowerCatchUp
    interval: 100
    onTriggered: {
      if (!root.watchtowerReport || root.watchtowerShown || !root.opened) return
      root.watchtowerMemoRows(root.watchtowerReport, root.items, root.watchtowerBreached, root.watchtowerFilter)
      root.watchtowerMemoCounts(root.watchtowerReport, root.items, root.watchtowerBreached)
      root.watchtowerCaughtUp++
    }
  }

  function watchtowerChanged() {
    if (watchtowerReport && opened && !watchtowerShown) watchtowerCatchUp.restart()
  }

  Connections {
    target: root
    function onItemsChanged() { root.watchtowerChanged() }
    function onWatchtowerReportChanged() { root.watchtowerChanged() }
    function onWatchtowerBreachedChanged() { root.watchtowerChanged() }
  }

  function forgetWatchtowerMemo() {
    var m = watchtowerMemo
    m.rows = m.rowsFrom = m.counts = m.countsFrom = null
  }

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
  // When the last fetch started, and since when every lookup has found the
  // service unreachable (`?`, 0 once one is answered or refused): past
  // Model.breachGiveUpMs() the rest are counted failed, not waited on.
  property double breachLaunchedAt: 0
  property double breachUnreachableSince: 0

  function startBreachCheck() {
    // A canceled fetch still ending would answer for the new one.
    if (status !== "unlocked" || breachBusy || breachProc.running) return
    breachRunSeq += 1
    var run = breachRunSeq
    var epoch = vaultEpoch
    breachError = ""
    breachChecked = 0
    breachTotal = 0
    breachFailed = 0
    breachUnreachableSince = 0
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
    var batch = breachPending.slice(0, Model.breachFetchSize())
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
    breachLaunchedAt = Date.now()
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
    if (parsed.unreachable.length < asked.length) breachUnreachableSince = 0
    else {
      if (!breachUnreachableSince) breachUnreachableSince = breachLaunchedAt
      if (Date.now() - breachUnreachableSince >= Model.breachGiveUpMs()) {
        breachFailed += breachPending.length
        breachPending = []
      }
    }
    // The helper matches the fetched ranges a batch at a time, keeping its
    // request lines small.
    var left = Object.keys(parsed.ranges)
    var matchNext = function() {
      if (run !== root.breachRunSeq || epoch !== root.vaultEpoch || !root.breachBusy) return
      if (left.length === 0) {
        root.nextBreachBatch()
        return
      }
      var ranges = {}
      left.splice(0, Model.breachBatchSize()).forEach(function(p) { ranges[p] = parsed.ranges[p] })
      var settle = function(ok, value) {
        if (run !== root.breachRunSeq || epoch !== root.vaultEpoch || !root.breachBusy) return
        var checked = ok && value && Array.isArray(value.checked) ? value.checked.length : 0
        root.breachChecked += checked
        root.breachFailed += Object.keys(ranges).length - checked
        if (ok && value && Array.isArray(value.breached)) {
          var marks = Object.assign({}, root.watchtowerBreached)
          value.breached.forEach(function(hit) {
            if (hit && typeof hit.id === "string") marks[hit.id] = Math.max(Number(marks[hit.id]) || 0, Number(hit.count) || 0)
          })
          root.watchtowerBreached = marks
        }
        matchNext()
      }
      if (root.vaultHelperActive) root.vaultQuery("breachMatch", { ranges: ranges }, settle)
      else settle(true, Model.breachMatchItems(root.shellHeldItems(), ranges))
    }
    matchNext()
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
  // pinentry, canceled or not, does not open it again; a real close of the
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
    // Canceled meanwhile. cancelPinentry() forgot the name, but pinentry may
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

  TextProcess {
    id: sshAgentHelperProc
    onCollected: function(text) { root.onSshAgentHelperInspected(text) }
  }

  TextProcess {
    id: unlockKeyProc
    onCollected: function(text) { root.onUnlockKeyInspected(text) }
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
  readonly property alias vaultHelperProc: vaultHelperProc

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
  readonly property alias envelopeProc: envelopeProc
  readonly property alias envelopeStdout: envelopeStdout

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
  readonly property alias sshAgentProc: sshAgentProc

  // Grace between asking the helper to stop and killing it.
  Timer {
    id: sshAgentTerminateTimer
    interval: 2000
    repeat: false
    onTriggered: if (sshAgentProc.running) sshAgentProc.running = false
  }
  readonly property alias sshAgentTerminateTimer: sshAgentTerminateTimer

  // -------------------------------------------------------------------------
  // Processes
  // -------------------------------------------------------------------------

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
  readonly property alias pinUnlockProc: pinUnlockProc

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
  readonly property alias fidoUnlocker: fidoUnlocker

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
  readonly property alias listProc: listProc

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
  readonly property alias createItemProc: createItemProc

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
  readonly property alias editItemProc: editItemProc

  // Hands a rotation's new password to the helper as a held secret
  // (stageRotationPassword()): `cat` echoes stdin into a `secret:` capture.
  VaultProcess {
    id: rotationStageProc
    vault: root
    command: ["cat"]
    session: false
    onExited: function(exitCode) { root.onRotationStaged(exitCode) }
  }
  readonly property alias rotationStageProc: rotationStageProc

  // One batch of the breach check's range fetches (nextBreachBatch()):
  // started only from the Watchtower screen's button.
  TextProcess {
    id: breachProc
    command: Model.breachRangeCommand()
    onCollected: function(text) { root.onBreachFetched(text) }
    onRunningChanged: if (!running) root.onBreachProcStopped()
  }
}
