#!/usr/bin/env node
// Synthetic-vault performance guardrails for the work after `bw list items`
// returns; no real vault or network.
//
//   node tests/performance.test.js


const { createSuite, functionBody, loadModule, read } = require("./harness")

const Model = loadModule()

// The service's own open path, as written, for the contextual-match work one
// panel open does: ensureItemsFresh() with the window the panel already
// knew, then the compositor's answer. The list rebuild is left out, so the
// time is the matching alone.
function openPath(items) {
  const svc = read("Service.qml")
  const v = { Model, suggestOnOpen: true, items, associations: Model.emptyAssociations(),
    activeWindowData: null, suggestedItems: [], detectedContext: null, learnedIds: {},
    contextMatchKey: "", contextInputsGen: 1, itemsLoadedAt: Date.now(), itemsFreshMs: 60000,
    rebuildFilter() {}, beginInitialVaultLoad() {} }
  const names = ["handleActiveWindowDetected", "ensureItemsFresh"]
  Object.assign(v, new Function("scope", "with (scope) {\n" + names.map(nm => functionBody(svc, nm)).join("\n")
    + "\nreturn { " + names.join(", ") + " } }")(v))
  v.open = win => { v.ensureItemsFresh(); v.handleActiveWindowDetected(JSON.parse(JSON.stringify(win))) }
  return v
}

const MIB = 1024 * 1024
const tiers = [
  { name: "small", items: 100, bytes: Math.round(0.25 * MIB), folders: 10, orgs: 1,
    parseP95Ms: 75, filterP95Ms: 50, contextP95Ms: 75 },
  { name: "typical", items: 500, bytes: 1 * MIB, folders: 50, orgs: 3,
    parseP95Ms: 100, filterP95Ms: 75, contextP95Ms: 100 },
  { name: "large", items: 2000, bytes: 5 * MIB, folders: 200, orgs: 10,
    parseP95Ms: 175, filterP95Ms: 100, contextP95Ms: 150 },
  { name: "stress", items: 5000, bytes: 14 * MIB, folders: 500, orgs: 25,
    parseP95Ms: 300, filterP95Ms: 150, contextP95Ms: 250 }
]

const { check, done } = createSuite("performance")

function fakeItem(index, tier) {
  const ordinal = String(index).padStart(5, "0")
  const kind = index % 10
  const item = {
    object: "item",
    id: `00000000-0000-4000-8000-${String(index).padStart(12, "0")}`,
    organizationId: index % 4 === 0 ? null : `org-${index % tier.orgs}`,
    folderId: `folder-${index % tier.folders}`,
    type: kind < 7 ? 1 : kind === 7 ? 2 : kind === 8 ? 3 : 4,
    name: `Service ${ordinal}`,
    notes: `Synthetic fixture note ${ordinal}`,
    favorite: index % 17 === 0,
    fields: [{ name: "fixture-field", value: `value-${ordinal}`, type: index % 2 }],
    attachments: index % 23 === 0
      ? [{ id: `attachment-${index}`, fileName: `fixture-${ordinal}.txt`, size: "1024" }]
      : []
  }

  if (item.type === 1) {
    item.login = {
      username: `user-${ordinal}@example.test`,
      password: `not-a-real-password-${ordinal}`,
      totp: index % 11 === 0 ? "JBSWY3DPEHPK3PXP" : null,
      uris: [{ match: null, uri: `https://service-${index % 80}.example.test/login/${ordinal}` }]
    }
  } else if (item.type === 3) {
    item.card = {
      cardholderName: "Fixture Person", brand: "Visa", number: "4111111111111111",
      expMonth: "04", expYear: "2030", code: "123"
    }
  } else if (item.type === 4) {
    item.identity = {
      firstName: "Fixture", lastName: ordinal, email: `identity-${ordinal}@example.test`,
      phone: "5550100", address1: "1 Fixture Road", city: "Testville",
      state: "TS", postalCode: "00000", country: "US"
    }
  }
  return item
}

function buildFixture(tier) {
  const items = []
  for (let i = 0; i < tier.items; i++) items.push(fakeItem(i, tier))

  // Spread deterministic padding across the entries so parseItems still does
  // realistic per-item work instead of parsing one giant outlier note.
  let raw = JSON.stringify(items)
  const remaining = tier.bytes - Buffer.byteLength(raw)
  if (remaining > 0) {
    const paddingPerItem = Math.floor(remaining / tier.items)
    const tail = remaining % tier.items
    for (let i = 0; i < items.length; i++) {
      items[i].notes += "x".repeat(paddingPerItem + (i < tail ? 1 : 0))
    }
    raw = JSON.stringify(items)
  }
  return raw
}

function timed(fn) {
  const start = process.hrtime.bigint()
  const value = fn()
  return { value, ms: Number(process.hrtime.bigint() - start) / 1e6 }
}

function p95(values) {
  const sorted = values.slice().sort((a, b) => a - b)
  return sorted[Math.ceil(sorted.length * 0.95) - 1]
}

const results = []
for (const tier of tiers) {
  const raw = buildFixture(tier)
  const actualBytes = Buffer.byteLength(raw)
  check(`${tier.name}: fixture payload size`,
    actualBytes >= tier.bytes && actualBytes <= tier.bytes + tier.items * 2,
    `expected approximately ${tier.bytes} bytes, got ${actualBytes}`)

  // Warm V8 before collecting the samples so the guard measures steady-state
  // panel work rather than Node's compilation of the test itself.
  let parsed = Model.parseItems(raw)
  Model.filterItems(parsed, "service 0004", "all", "all", "all")
  Model.findContextualMatches(parsed,
    { class: "firefox", title: "Service 42 - Mozilla Firefox" }, {})

  const parseSamples = []
  const filterSamples = []
  const contextSamples = []
  for (let sample = 0; sample < 20; sample++) {
    const parseRun = timed(() => Model.parseItems(raw))
    parsed = parseRun.value
    parseSamples.push(parseRun.ms)
    filterSamples.push(timed(() => Model.filterItems(parsed,
      sample % 2 ? "service 0042" : "user-0004", "all", "all", "all")).ms)
    contextSamples.push(timed(() => Model.findContextualMatches(parsed,
      { class: "firefox", title: "Service 42 login - Mozilla Firefox" }, {})).ms)
  }

  // One panel open, from a window other than the last one and from the same
  // one. Before the match was keyed by its inputs each took two passes.
  const panel = openPath(parsed)
  const windows = [{ class: "firefox", title: "Service 42 login - Mozilla Firefox" },
    { class: "firefox", title: "Service 43 login - Mozilla Firefox" }]
  panel.open(windows[0])
  const openNewSamples = []
  const openSameSamples = []
  for (let sample = 0; sample < 20; sample++) {
    openNewSamples.push(timed(() => panel.open(windows[(sample + 1) % 2])).ms)
    openSameSamples.push(timed(() => panel.open(windows[(sample + 1) % 2])).ms)
  }

  const row = {
    tier: tier.name,
    items: tier.items,
    mib: actualBytes / MIB,
    parse: p95(parseSamples),
    filter: p95(filterSamples),
    context: p95(contextSamples),
    openNew: p95(openNewSamples),
    openSame: p95(openSameSamples)
  }
  results.push(row)
  check(`${tier.name}: parse p95`, row.parse <= tier.parseP95Ms,
    `${row.parse.toFixed(2)}ms > ${tier.parseP95Ms}ms`)
  check(`${tier.name}: filter p95`, row.filter <= tier.filterP95Ms,
    `${row.filter.toFixed(2)}ms > ${tier.filterP95Ms}ms`)
  check(`${tier.name}: contextual match p95`, row.context <= tier.contextP95Ms,
    `${row.context.toFixed(2)}ms > ${tier.contextP95Ms}ms`)
}

// --- the whole vault is parsed once per load ------------------------------
// The panel's list read used to parse the sanitized document four times and
// serialize it twice (capability, items, and a re-serialize inside each), on
// the GUI thread. Count the calls rather than time them: the count is what
// regressed, and it does not depend on the machine.
{
  const items = JSON.parse(buildFixture(tiers[1]))
  const envelope = JSON.stringify({ sshCapability: "unconfirmed", items, sshKeys: [] })
  const realParse = JSON.parse
  const realStringify = JSON.stringify
  let parses = 0
  let stringifies = 0
  JSON.parse = function () { parses++; return realParse.apply(JSON, arguments) }
  JSON.stringify = function () { stringifies++; return realStringify.apply(JSON, arguments) }
  let vault
  try {
    vault = Model.readSanitizedVault(envelope)
  } finally {
    JSON.parse = realParse
    JSON.stringify = realStringify
  }
  check("one vault read parses the document once", parses === 1, `${parses} JSON.parse calls`)
  check("one vault read never re-serializes the vault", stringifies === 0, `${stringifies} JSON.stringify calls`)
  check("the single parse still yields every item and the capability",
    vault.items.length === items.length && vault.sshCapability.state === "unconfirmed",
    `${vault.items.length} items, ${JSON.stringify(vault.sshCapability)}`)
  check("an unreadable document yields no items and the unknown capability",
    Model.readSanitizedVault("{not json").items.length === 0
      && Model.readSanitizedVault("{not json").sshCapability.state === "unknown",
    JSON.stringify(Model.readSanitizedVault("{not json")))
}

// "open" columns: the matching one panel open does (p95), from another
// window than last time and from the same one; it was two passes for both.
console.log("tier     items    MiB  parse p95  filter p95  context p95  open (new window)  open (same window)")
for (const row of results) {
  console.log(`${row.tier.padEnd(8)} ${String(row.items).padStart(5)}  ${row.mib.toFixed(2).padStart(5)}`
    + `  ${(row.parse.toFixed(2) + "ms").padStart(9)}`
    + `  ${(row.filter.toFixed(2) + "ms").padStart(10)}`
    + `  ${(row.context.toFixed(2) + "ms").padStart(11)}`
    + `  ${(row.openNew.toFixed(2) + "ms").padStart(17)}`
    + `  ${(row.openSame.toFixed(2) + "ms").padStart(18)}`)
}
// Six hidden buttons a row cost about 1 ms each to build, on every row drawn.
check("a list row builds its action buttons only once it is selected or hovered",
  /Loader \{\s*id: actionButtonsRow[\s\S]{0,400}active: \(isSelected \|\| isHovered\) && !root\.splitView/.test(read("Panel.qml")), "")
// An unbuilt Loader is 0 wide: the name would move as the buttons appear.
check("the row's name keeps room for the buttons before they are built",
  /- \(root\.splitView \? 0 : itemRow\.actionButtonsWidth\)/.test(read("Panel.qml"))
    && !/actionButtonsRow\.implicitWidth/.test(read("Panel.qml")), "")
// An array model is copied whole, every row, on each new list; 4,096 rows
// cost about 70 ms a monitor. A count costs nothing for the rows not drawn.
check("the item lists are a count, each row reading its item by index",
  /model: root\.vault\.filteredItems\.length\n/.test(read("Panel.qml"))
    && /itemData: root\.vault\.filteredItems\[index\]/.test(read("Panel.qml"))
    && /model: qa\.active \? qa\.vault\.filteredItems\.length : 0/.test(read("QuickAccessCard.qml"))
    && /modelData: qa\.vault\.filteredItems\[index\]/.test(read("QuickAccessCard.qml")), "")
done()
