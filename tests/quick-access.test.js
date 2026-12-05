#!/usr/bin/env node
// Quick Access and the search's filter tokens: the query parser and the
// filters it applies, the recent items it orders by (memory only, dropped
// with the vault), the quickAccess IPC and its unlock hand-off, the panel
// and Quick Access never showing together, and the overlay's view rules.
// The card's keys and drawing are tests/qml-kit/tst_quick_access.qml.
//
//   node tests/quick-access.test.js

const { createSuite, functionBody, loadModule, read, readPluginSource } = require("./harness")

const Model = loadModule()
const src = readPluginSource("Service.qml")
const body = name => functionBody(src, name)
const overlaySrc = read("QuickAccessOverlay.qml")
const cardSrc = read("QuickAccessCard.qml")

const { check, eq, done } = createSuite("quick-access")

const folders = [{ id: "f1", name: "Client Work" }, { id: "f2", name: "Personal" }]
const orgs = [{ id: "o1", name: "Acme" }]

// --- the parser ---------------------------------------------------------------

{
  const p = Model.parseSearchQuery('type:login folder:"client work" has:totp bank org:acme is:fav', folders, orgs)
  eq("the free text is what is left once the tokens are out", p.textQuery, "bank")
  eq("each token is read into its filter", JSON.stringify(p.filters), JSON.stringify({
    type: "login", folder: "f1", org: "o1", hasTotp: true, hasAttachment: false, hasHistory: false, favoriteOnly: true
  }))
  eq("a token is shown by its label", p.tokens.map(t => t.label).join("|"),
    "Logins|Folder: Client Work|Has TOTP|Org: Acme|Favorites")
}

for (const [query, why] of [
  ["https://bank.example", "a URL's scheme"],
  ["SHA256:abc", "an SSH fingerprint"],
  ["folder:Nowhere", "a folder that does not exist"],
  ["type:spaceship", "an unknown type"],
]) {
  const p = Model.parseSearchQuery(query, folders, orgs)
  check(`${why} stays free text`, p.tokens.length === 0 && p.textQuery === query, JSON.stringify(p))
}

{
  const p = Model.parseSearchQuery("folder:none org:personal is:ssh has:attachments", folders, orgs)
  eq("none, personal, ssh and attachments are read", JSON.stringify(p.filters), JSON.stringify({
    type: "sshKey", folder: "none", org: "personal", hasTotp: false, hasAttachment: true, hasHistory: false, favoriteOnly: false
  }))
}

eq("taking a token out leaves the rest of the query",
  Model.removeSearchToken('type:login folder:"client work" bank', 1, folders, orgs), "type:login bank")

// --- filtering ----------------------------------------------------------------

{
  const items = [
    { id: "a", type: "login", folderId: "f1", hasTotp: true, favorite: true },
    { id: "b", type: "login", folderId: "f1", hasTotp: false, favorite: true },
    { id: "c", type: "card", folderId: "f1", hasTotp: true, favorite: true },
    { id: "d", type: "login", folderId: null, hasTotp: true, favorite: true },
    { id: "e", type: "login", folderId: "f1", hasTotp: true, favorite: false },
  ]
  const { filters } = Model.parseSearchQuery('type:login folder:"client work" has:totp is:fav', folders, orgs)
  eq("only an item matching every token is kept",
    Model.applySearchFilters(items, filters).map(i => i.id).join(), "a")
}

{
  // has:history keeps logins with previous passwords: from the helper's dates,
  // or the row's own item without the helper (blank entries do not count).
  const rows = Model.parseItems([
    { id: "h", type: 1, name: "H", login: {}, qsbwHeld: { password: true, passwordHistory: ["2024-05-01T10:00:00.000Z"] } },
    { id: "r", type: 1, name: "R", login: {}, passwordHistory: [{ password: "old", lastUsedDate: "2024-05-01T10:00:00.000Z" }] },
    { id: "n", type: 1, name: "N", login: {}, qsbwHeld: { password: true } },
    { id: "b", type: 1, name: "B", login: {}, passwordHistory: [{ password: "", lastUsedDate: "" }] },
  ])
  const { filters } = Model.parseSearchQuery("has:history", folders, orgs)
  eq("has:history keeps the logins with previous passwords",
    Model.applySearchFilters(rows, filters).map(i => i.id).sort().join(), "h,r")
}

check("the helper's search gets the free text only",
  /parsed\.textQuery/.test(body("rebuildFilter")) && !/searchQuery\.trim\(\)\.toLowerCase\(\)/.test(body("rebuildFilter")),
  body("rebuildFilter"))

// --- recents and the order with no query --------------------------------------

{
  let ids = []
  for (const id of ["a", "b", "c", "a"]) ids = Model.rememberRecentId(ids, id, 3)
  eq("recents are newest first, once each, and capped", ids.join(), "a,c,b")
  for (let i = 0; i < 20; i++) ids = Model.rememberRecentId(ids, "x" + i, Model.recentItemLimit())
  eq("the cap is eight", ids.length, 8)
}

{
  const list = [
    { id: "plain" }, { id: "fav", favorite: true }, { id: "recent" }, { id: "sugg" }, { id: "both", favorite: true },
  ]
  const ordered = Model.quickAccessOrder(list, [{ id: "sugg" }], ["both", "recent", "gone", "sugg"])
  eq("suggestions, then recents, then favorites, then the rest, each once",
    ordered.map(i => i.id).join(), "sugg,both,recent,fav,plain")
  check("rows say why they are on top", ordered[0].isSuggested && ordered[1].isRecent && !ordered[3].isRecent)
}

{
  const v = { status: "unlocked", recentIds: [], Model }
  const note = new Function("scope", "with (scope) {\n" + body("noteRecentItem") + "\nnoteRecentItem(scope.item) }")
  v.item = { id: "a" }; note(v)
  v.status = "locked"; v.item = { id: "b" }; note(v)
  eq("an item is remembered only while unlocked", v.recentIds.join(), "a")
}

for (const name of ["copyUsername", "copyTotpCode", "copyDetailFieldNow", "learnFromPick", "openItemUrl"]) {
  check(`${name} notes the item as recent`, /noteRecentItem\(/.test(body(name)), body(name))
}

check("dropping the vault drops the recents and closes Quick Access",
  /recentIds = \[\]/.test(body("dropVaultState")) && /quickAccessOpen = false/.test(body("dropVaultState")),
  body("dropVaultState"))

// Set when noted, emptied when dropped, read to order the list: nothing else
// (no state file, no helper call) ever sees it.
eq("recents never reach disk", (src.match(/recentIds/g) || []).length, 5)

// --- the IPC and the unlock hand-off -------------------------------------------

check("the IPC has quickAccess and closeQuickAccess",
  /function quickAccess\(\): string \{ return root\.toggleQuickAccess\(\) \}/.test(src)
    && /function closeQuickAccess\(\): string \{/.test(src))

function toggleWith(state) {
  const calls = []
  const v = Object.assign({
    quickAccessOpen: false, quickAccessUnlockPending: false, opened: false, status: "unlocked",
    open: () => calls.push("open"), openQuickAccess: () => calls.push("openQuickAccess"),
    closeQuickAccess: () => calls.push("closeQuickAccess"),
  }, state)
  const result = new Function("scope", "with (scope) {\n" + body("toggleQuickAccess") + "\nreturn toggleQuickAccess() }")(v)
  return { result, calls: calls.join(), pending: v.quickAccessUnlockPending }
}

{
  // The search row's button and Settings' launch button, with the panel up.
  const calls = []
  const v = { quickAccessOpen: false, quickAccessUnlockPending: false, opened: true, status: "unlocked",
    currentScreen: "settings", pinentryWasOpen: false, pinentryView: null, recentIds: [] }
  for (const n of ["closeLargeType", "clearShareState", "resetAutoLockTimer", "detectActiveWindowContext",
    "ensureItemsFresh", "rebuildFilter", "closeQuickAccess", "open"]) v[n] = () => calls.push(n)
  v.close = () => { calls.push("close"); v.opened = false }
  v.quickAccessPreviewTimer = { restart() {} }
  const result = new Function("scope", "with (scope) {\n" + body("openQuickAccess") + "\n" + body("toggleQuickAccess")
    + "\nreturn toggleQuickAccess() }")(v)
  check("from an open panel the toggle closes it and opens Quick Access off its settings",
    result === "opened" && v.quickAccessOpen && !v.opened && v.currentScreen === "main"
      && calls.includes("close") && !calls.includes("open"),
    JSON.stringify({ result, calls, screen: v.currentScreen }))
}

// --- the filter assist ----------------------------------------------------------

{
  const folders = [{ id: null, name: "No Folder" }, { id: "f1", name: "Work" }, { id: "f2", name: "Client Work" },
    { id: "f3", name: "None" }, { id: "f4", name: "say \"hi\"" }]
  const orgs = [{ id: "o1", name: "Acme Corp" }]
  const suggest = q => Model.searchFilterSuggestions(q, folders, orgs)
  const apply = (q, s) => Model.applySearchFilterSuggestion(q, s)

  eq("an empty box offers the starters", suggest("").map(s => s.insert).join("|"),
    "type:login |type:ssh |type:card |has:totp |is:fav |folder:")
  check("without a folder there is no Folder starter",
    !Model.searchFilterSuggestions("", [folders[0]], []).some(s => s.insert === "folder:"))
  eq("a starter is added after what is typed", apply("bank ", suggest("bank ")[0]), "bank type:login ")
  for (const q of ["bank", "SHA256:", "SHA256:abc", "https://x.example", "type:zzz"]) {
    eq(`${q} offers nothing`, suggest(q).length, 0)
  }
  for (const [q, want] of [
    ["type:", "type:login "], ["type:l", "type:login "], ["bank TYPE:ss", "bank type:ssh "], ["is:", "is:fav "],
    ["has:", "has:totp "], ["has:att", "has:attachment "], ["folder:wo", "folder:Work "],
    ["folder:cli", "folder:\"Client Work\" "], ["x folder:\"Client W", "x folder:\"Client Work\" "],
    ["org:ac", "org:\"Acme Corp\" "],
  ]) {
    const first = suggest(q)[0]
    eq(`${q} completes`, first && apply(q, first), want)
  }
  // Whatever is offered has to be read back as a filter.
  for (const q of ["", "type:", "is:", "has:", "folder:", "org:"]) {
    for (const s of suggest(q).filter(s => !s.keepTyping)) {
      eq(`${s.insert.trim()} is a filter`, Model.parseSearchQuery(apply("", s), folders, orgs).tokens.length, 1)
    }
  }
  check("names that cannot be typed as a token are left out, and six is the most",
    !suggest("folder:").some(s => /None|hi/.test(s.insert.slice(7))) && suggest("is:").length === 6)
}

eq("unlocked, it opens", JSON.stringify(toggleWith({})), JSON.stringify({ result: "opened", calls: "openQuickAccess", pending: false }))
eq("open, it closes", toggleWith({ quickAccessOpen: true }).calls, "closeQuickAccess")
eq("locked, the panel opens on its unlock and Quick Access waits for it",
  JSON.stringify(toggleWith({ status: "locked" })), JSON.stringify({ result: "unlocking", calls: "open", pending: true }))

check("the unlock it waited for opens it, once pinentry is done",
  /quickAccessUnlockPending && !pinentryActive/.test(body("syncQuickAccess"))
    && /quickAccessUnlockPending = false/.test(body("resumeQuickAccessAfterUnlock"))
    && /onStatusChanged[\s\S]{0,4000}syncQuickAccess\(\)/.test(src) && /onPinentryActiveChanged: syncQuickAccess\(\)/.test(src),
  body("syncQuickAccess"))

check("a lock or sign-out closes it", /status !== "unlocked"\) \{\s*closeQuickAccess\(\)/.test(body("syncQuickAccess")))

// --- never with the panel ------------------------------------------------------

check("opening Quick Access closes the panel", /if \(opened\) close\(\)/.test(body("openQuickAccess")))
check("opening the panel closes Quick Access", /closeQuickAccess\(\)/.test(body("open"))
  && /function onOpenedChanged\(\) \{ if \(root\.opened\) root\.closeQuickAccess\(\) \}/.test(src))
check("auto-type will not type into Quick Access's own search box",
  /root\.quickAccessOpen/.test(body("requestAutoType")) || /quickAccessOpen/.test(body("requestAutoType")))
check("the TOTP countdown runs for Quick Access too",
  /running: \(root\.opened \|\| root\.quickAccessOpen\) && \(root\.currentScreen === "detail"/.test(src))

// --- the overlay's view rules --------------------------------------------------

for (const [file, text] of [["QuickAccessOverlay.qml", overlaySrc], ["QuickAccessCard.qml", cardSrc]]) {
  check(`${file} has no bare text input`, !/\b(TextField|TextInput)\s*\{/.test(text))
  const texts = text.match(/\bText \{[\s\S]*?\n\s*\}/g) || []
  check(`${file}: every Text is plain`, texts.every(t => /textFormat: Text\.PlainText/.test(t)), texts.join("\n"))
  const views = (text.match(/\b(Flickable|ListView) \{/g) || []).length
  const wheels = (text.match(/BitwardenWheelScroll \{/g) || []).length
  eq(`${file}: every Flickable and ListView scrolls at the panel's rate`, wheels, views)
}

check("the card draws a password only through the vault's reveal state",
  !/detailPassword|\.password\b|\.notes\b/.test(cardSrc) && /shownSecret\("password"/.test(cardSrc))

check("the overlay shows on the presenting monitor, unlocked, and never over pinentry or an SSH question",
  /presenter === panel/.test(overlaySrc) && /vault\.status === "unlocked"/.test(overlaySrc)
    && /!vault\.pinentryActive/.test(overlaySrc) && /vault\.sshPrompt === null/.test(overlaySrc))

check("a click outside closes it", /onClicked: overlay\.vault\.closeQuickAccess\(\)/.test(overlaySrc))

for (const member of new Set([...cardSrc.matchAll(/vault\.(\w+)/g), ...overlaySrc.matchAll(/vault\.(\w+)/g)].map(m => m[1]))) {
  check(`vault.${member} exists in Service.qml`,
    new RegExp(`(property [\\w<>]+ ${member}\\b|function ${member}\\(|readonly property [\\w<>]+ ${member}\\b|signal ${member}\\b)`).test(src))
}

done()
