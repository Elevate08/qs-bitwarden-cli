// The Quick Access card (QuickAccessCard.qml), built with the real kit over a
// stand-in vault: typing starts at once, the arrows move the selection with
// the box keeping focus, Enter and the Alt letters reach the vault, Escape
// clears then closes, Ctrl+K opens the actions and its Escape only closes
// them, chips take their token out, and a password is drawn as the vault's
// reveal state says, never from the item it was handed.
//
//   tests/qml-kit/run.sh tests/qml-kit/tst_quick_access.qml
//
import QtQuick
import QtTest
import "../.."
import "../../BitwardenModel.js" as Model

TestCase {
  id: tc
  name: "QuickAccess"
  when: windowShown
  width: 900; height: 600
  visible: true

  property var calls: []

  QtObject {
    id: fakePanel
    property string fontFamily: "monospace"
    property color fg: "white"
    property color dim: "gray"
    property color urgent: "red"
  }

  QtObject {
    id: fakeVault

    // Translations: English, the catalog keys.

    function t(key) { return key }

    function tn(key, count) { return key }
    property string searchQuery: ""
    readonly property var searchParsed: Model.parseSearchQuery(searchQuery, [{ id: "f1", name: "Work" }], [])
    readonly property var searchSuggestions: Model.searchFilterSuggestions(searchQuery, [{ id: "f1", name: "Work" }], [])
      .filter(function(s) { return !s.starter || fakeVault.searchQuery === "" })
    function applySearchSuggestion(suggestion) {
      searchQuery = Model.applySearchFilterSuggestion(searchQuery, suggestion)
    }
    property var items: [
      { id: "a", name: "Bank", typeCode: 1, type: "login", username: "me", hasPassword: true,
        password: "HUNTER2-FROM-THE-ROW", uris: ["https://bank.example"], subtitle: "me", reprompt: 0 },
      { id: "b", name: "Mail", typeCode: 1, type: "login", username: "you", hasPassword: true, hasTotp: true,
        subtitle: "you", reprompt: 0, isRecent: true }
    ]
    property var filteredItems: items
    property int selectedIndex: 0
    property var detailItem: null
    property var revealedFields: ({})
    property int totpSecRemaining: 20
    property string liveTotp: ""
    property string detailCardExpiry: ""
    property string detailIdentityName: ""
    property string errorMessage: ""
    property string flashMessage: ""
    property bool autoTypeEnabled: true
    property bool showWebsiteIcons: false
    property string accountServer: ""
    property bool isLoading: false
    property bool repromptPending: false
    property string repromptItemName: ""
    property string repromptError: ""
    property bool repromptBusy: false
    property string typedSecretEntry: "field"
    property string pinentryNotice: ""
    function getSelectedItem() { return filteredItems[selectedIndex] || null }
    function isFieldRevealed(key) { return revealedFields[key] !== undefined }
    function shownSecret(key, listed) { return revealedFields[key] !== undefined ? revealedFields[key] : listed }
    function emptyListMessage() { return "No items" }
    function scheduleFilterRebuild() { tc.calls.push("rebuild") }
    function clearSearch() { tc.calls.push("clear"); searchQuery = "" }
    function closeQuickAccess() { tc.calls.push("close") }
    function quickAccessMove(delta) {
      tc.calls.push("move(" + delta + ")")
      selectedIndex = Math.max(0, Math.min(filteredItems.length - 1, selectedIndex + delta))
    }
    function quickAccessEnter() { tc.calls.push("enter") }
    function quickAccessArm() { tc.calls.push("arm"); return true }
    function quickAccessShortcut(letter) { tc.calls.push("alt:" + letter); return true }
    function quickAccessActions() { return Model.itemActions(getSelectedItem(), { screen: "main" }) }
    function runQuickAccessAction(id, itemId) { tc.calls.push("action:" + id + ":" + itemId) }
    function removeSearchToken(index) {
      tc.calls.push("removeToken(" + index + ")")
      searchQuery = Model.removeSearchToken(searchQuery, index, [{ id: "f1", name: "Work" }], [])
    }
    function copyUsername(item) { tc.calls.push("copyUsername:" + item.id) }
    function copyPassword(item) { tc.calls.push("copyPassword:" + item.id) }
    function copyTotpCode(item) { tc.calls.push("copyTotp:" + item.id) }
    function toggleFieldReveal(key) { tc.calls.push("reveal:" + key) }
    function copyDetailField(key, label) { tc.calls.push("copyField:" + key) }
    function noteRecentItem(item) {}
    function openUrl(url) { tc.calls.push("open:" + url) }
    function submitReprompt(password) {}
    function submitRepromptWithPinentry() {}
    function cancelReprompt() { repromptPending = false }
    function declinePinentry() {}
    function restoreScreenFocus() {}
  }

  QuickAccessCard {
    id: card
    width: 860
    height: 540
    panel: fakePanel
    vault: fakeVault
    active: true
  }

  function focused() { return card.Window.activeFocusItem }

  function findText(item, text) {
    if (!item || !item.visible) return null
    if (String(item.text || "") === text) return item
    for (var i = 0; i < item.children.length; i++) {
      var found = findText(item.children[i], text)
      if (found) return found
    }
    return null
  }

  function anyTextContains(item, needle) {
    if (!item) return false
    if (item.visible && String(item.text || "").indexOf(needle) !== -1) return true
    for (var i = 0; i < item.children.length; i++) {
      if (anyTextContains(item.children[i], needle)) return true
    }
    return false
  }

  function init() {
    fakeVault.searchQuery = ""
    fakeVault.selectedIndex = 0
    fakeVault.detailItem = null
    fakeVault.revealedFields = ({})
    fakeVault.repromptPending = false
    card.closePalette()
    card.refocus()
    tryVerify(function() { return focused() !== null }, 1000, "nothing took the keyboard")
    tc.calls = []
  }

  function test_typing_starts_at_once_in_the_search_box() {
    keyClick(Qt.Key_B)
    keyClick(Qt.Key_A)
    compare(fakeVault.searchQuery, "ba")
  }

  function test_the_arrows_move_the_selection_and_typing_carries_on() {
    keyClick(Qt.Key_Down)
    compare(fakeVault.selectedIndex, 1)
    keyClick(Qt.Key_Up)
    compare(fakeVault.selectedIndex, 0)
    keyClick(Qt.Key_X)
    compare(fakeVault.searchQuery, "x", "the box lost the keyboard to the list")
  }

  function test_enter_runs_the_vaults_enter() {
    keyClick(Qt.Key_Return)
    verify(tc.calls.indexOf("enter") !== -1, tc.calls.join())
  }

  function test_alt_letters_and_ctrl_c_reach_the_vault() {
    keyClick(Qt.Key_U, Qt.AltModifier)
    keyClick(Qt.Key_M, Qt.AltModifier)
    keyClick(Qt.Key_W, Qt.AltModifier)
    keyClick(Qt.Key_C, Qt.ControlModifier)
    compare(tc.calls.filter(function(c) { return c !== "rebuild" }).join(), "alt:u,alt:m,alt:w,arm")
    compare(fakeVault.searchQuery, "", "an Alt letter was typed into the box")
  }

  function test_escape_clears_the_search_then_closes() {
    keyClick(Qt.Key_Q)
    keyClick(Qt.Key_Escape)
    compare(fakeVault.searchQuery, "")
    verify(tc.calls.indexOf("clear") !== -1 && tc.calls.indexOf("close") === -1, tc.calls.join())
    keyClick(Qt.Key_Escape)
    verify(tc.calls.indexOf("close") !== -1, tc.calls.join())
  }

  function test_ctrl_k_opens_the_actions_and_their_escape_only_closes_them() {
    keyClick(Qt.Key_K, Qt.ControlModifier)
    verify(card.paletteShown, "Ctrl+K opened nothing")
    verify(card.paletteActions.length > 0, "the selected login has no actions")
    keyClick(Qt.Key_Escape)
    verify(!card.paletteShown, "Escape left the actions open")
    verify(tc.calls.indexOf("close") === -1, "Escape in the actions also closed Quick Access")
  }

  function test_an_action_runs_on_the_row_it_was_opened_for() {
    keyClick(Qt.Key_K, Qt.ControlModifier)
    keyClick(Qt.Key_Return)
    verify(tc.calls.some(function(c) { return /^action:[A-Za-z]+:a$/.test(c) }), tc.calls.join())
  }

  function test_a_chip_shows_per_token_and_its_click_takes_it_out() {
    fakeVault.searchQuery = "type:login folder:Work bank"
    waitForRendering(card)
    var chip = findText(card, "Logins  ×")
    verify(chip !== null, "no chip for type:login")
    fuzzyCompare(chip.x + chip.width / 2, chip.parent.width / 2, 1, "the chip's text is off center")
    fuzzyCompare(chip.y + chip.height / 2, chip.parent.height / 2, 1, "the chip's text is off center")
    verify(findText(card, "Folder: Work  ×") !== null, "no chip for folder:Work")
    mouseClick(chip)
    compare(fakeVault.searchQuery, "folder:Work bank")
  }

  function test_starters_show_on_an_empty_focused_box_and_a_click_applies_one() {
    waitForRendering(card)
    var pill = findText(card, "2FA")
    verify(pill !== null, "no starter pills")
    mouseClick(pill)
    compare(fakeVault.searchQuery, "has:totp ")
    compare(findText(card, "2FA"), null, "starters stayed over a typed query")
    keyClick(Qt.Key_X)
    compare(fakeVault.searchQuery, "has:totp x", "the cursor is not at the end of the box")
  }

  function test_tab_completes_a_typed_filter() {
    keyClick(Qt.Key_T)
    for (var c of "ype:ca") keyClick(c)
    waitForRendering(card)
    verify(findText(card, "Cards") !== null, "no completion pill")
    keyClick(Qt.Key_Tab)
    compare(fakeVault.searchQuery, "type:card ")
    keyClick(Qt.Key_Y)
    compare(fakeVault.searchQuery, "type:card y")
  }

  function test_tab_on_plain_text_types_nothing() {
    keyClick(Qt.Key_B)
    keyClick(Qt.Key_Tab)
    compare(fakeVault.searchQuery, "b")
  }

  function test_the_password_is_drawn_from_the_reveal_state_only() {
    verify(!anyTextContains(card, "HUNTER2-FROM-THE-ROW"), "the row's password was drawn")
    // The detail of another item is not this row's preview.
    fakeVault.detailItem = { id: "b", password: "HUNTER2-FROM-THE-ROW" }
    fakeVault.revealedFields = ({ password: "REVEALED-OTHER" })
    wait(0)
    verify(!anyTextContains(card, "REVEALED-OTHER"), "a reveal of another item showed on this row")
    fakeVault.detailItem = { id: "a", password: "HUNTER2-FROM-THE-ROW" }
    wait(0)
    verify(anyTextContains(card, "REVEALED-OTHER"), "the revealed value did not show once the detail matched")
    verify(!anyTextContains(card, "HUNTER2-FROM-THE-ROW"), "the detail's password was drawn")
  }

  function test_a_reprompt_is_asked_over_the_card() {
    fakeVault.repromptItemName = "Bank"
    fakeVault.repromptPending = true
    tryVerify(function() { return focused() !== null && focused().echoMode === TextInput.Password },
      1000, "the master password field did not take focus")
    fakeVault.repromptPending = false
    tryVerify(function() { return focused() !== null && focused().echoMode !== TextInput.Password },
      1000, "the search box did not get the keyboard back")
  }
}
