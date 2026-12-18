#!/usr/bin/env node
// Finds the English text the plugin passes to translation and checks the
// i18n/<code>.json catalogs against it. A maintenance tool, not part of the
// suite: a catalog that lacks a key shows that string in English, which is
// allowed, so a new string must not fail the tests until 49 languages have it.
//
//   node tests/i18n-check.js              every catalog
//   node tests/i18n-check.js de fr        only these
//   node tests/i18n-check.js --keys       the key set as JSON, for translators
//
// It reports, per catalog: keys it lacks, keys no code uses any more, values
// whose %1..%n differ from the key, and plural entries whose categories are
// not the ones Omarchy's Plural.js gives the language. Exits 1 on any.
//
// The keys are found by pattern, not by running the code:
// - in the QML: the first argument of t(), tn() and tr(), of fill(tr, ...),
//   and the English default of a string property named ...Text, ...Template,
//   ...Heading, ...Label or ...Title;
// - in BitwardenModel.js: the text given to fill(tr, ...) and say(...), the
//   cleared-data labels, UWSM_LOGIN_NOTE, label-like properties (label,
//   description, message...), and any other full English sentence, because
//   the vault translates the messages the model returns.
// "a" + "b" literals count as one string. A key built at run time cannot be
// found: write whole sentences with %1 placeholders instead.

const fs = require("fs")
const path = require("path")
const vm = require("vm")

const repoRoot = path.join(__dirname, "..")
const i18nDir = path.join(repoRoot, "i18n")

const one = '"(?:[^"\\\\]|\\\\.)*"'
const lit = "(" + one + "(?:\\s*\\+\\s*" + one + ")*)"

// The value of "a" + "b": JSON reads a double-quoted JS literal, save \'.
function literal(source) {
  return source.match(new RegExp(one, "g"))
    .map(piece => JSON.parse(piece.replace(/\\'/g, "'"))).join("")
}

function extractKeys() {
  const keys = new Set()
  const add = (source, trimmed) => {
    let text
    try { text = literal(source) } catch (e) { return }
    if (!/[A-Za-z]{2}/.test(text)) return
    if (trimmed && /^\s|\s$/.test(text)) return
    keys.add(text)
  }
  const qml = [
    ...fs.readdirSync(repoRoot).filter(f => f.endsWith(".qml")),
    ...fs.readdirSync(path.join(repoRoot, "pinentry")).filter(f => f.endsWith(".qml")).map(f => "pinentry/" + f),
  ]
  for (const file of qml) {
    const source = fs.readFileSync(path.join(repoRoot, file), "utf8")
    for (const m of source.matchAll(new RegExp("(?:\\b|\\.)(?:t|tn|tr)\\(\\s*" + lit, "g"))) add(m[1])
    for (const m of source.matchAll(new RegExp("fill\\([\\w.]+,\\s*" + lit, "g"))) add(m[1])
    for (const m of source.matchAll(new RegExp(
      "property string \\w*(?:Text|Template|Heading|Label|Title)\\s*:\\s*" + lit, "g"))) add(m[1])
  }
  const model = fs.readFileSync(path.join(repoRoot, "BitwardenModel.js"), "utf8")
  for (const m of model.matchAll(new RegExp("fill\\(\\w+,\\s*" + lit, "g"))) add(m[1])
  for (const m of model.matchAll(new RegExp(
    "(?:\\bsay\\(|cleared\\.push\\(|^var UWSM_LOGIN_NOTE = )\\s*" + lit, "gm"))) add(m[1])
  for (const m of model.matchAll(new RegExp("\\b(?:label|description|details|zeroLabel|unit|summary|title"
    + "|placeholder|hint|caption|text|body|message)\\s*:\\s*" + lit, "g"))) add(m[1], true)
  for (const m of model.matchAll(new RegExp(lit, "g"))) {
    let text
    try { text = literal(m[1]) } catch (e) { continue }
    if (/^[A-Z][a-z']+ [^\n]*[a-z][^\n]*[.!?…]$/.test(text) && !/[\\/{}=<>|$`]|^\s|https?:/.test(text)) keys.add(text)
  }
  // Labels the model builds from a table rather than a literal call.
  keys.add("SSH Key")
  // i18n/en.json holds the English plural forms and nothing else.
  const plural = JSON.parse(fs.readFileSync(path.join(i18nDir, "en.json"), "utf8"))
  const out = {}
  for (const key of [...keys].sort()) out[key] = plural[key] || key
  for (const key of Object.keys(plural)) out[key] = plural[key]
  return out
}

// Omarchy's own plural rules, the ones Translations.tn() picks a form with.
function pluralCategories() {
  const file = path.join(process.env.OMARCHY_PATH || path.join(process.env.HOME || "", ".local/share/omarchy"),
    "shell/Commons/Plural.js")
  if (!fs.existsSync(file)) return null
  const context = {}
  vm.createContext(context)
  vm.runInContext(fs.readFileSync(file, "utf8").replace(/^\.pragma.*$/m, ""), context)
  return code => [...context.categories(code)].sort().join(",")
}

const args = process.argv.slice(2)
const keys = extractKeys()
if (args.includes("--keys")) {
  process.stdout.write(JSON.stringify(keys, null, 2) + "\n")
  process.exit(0)
}

const categories = pluralCategories()
if (!categories) console.log("Omarchy's Plural.js not found (set OMARCHY_PATH): plural categories not checked")
const holes = text => (String(text).match(/%\d/g) || []).sort().join(",")
const codes = args.length ? args
  : fs.readdirSync(i18nDir).filter(f => f.endsWith(".json") && f !== "en.json").map(f => f.slice(0, -5)).sort()

let failed = 0
for (const code of codes) {
  const problems = []
  let catalog
  try {
    catalog = JSON.parse(fs.readFileSync(path.join(i18nDir, code + ".json"), "utf8"))
  } catch (e) {
    console.log(`${code}: unreadable: ${e.message}`)
    failed++
    continue
  }
  for (const key of Object.keys(keys)) if (!(key in catalog)) problems.push(`missing: ${key}`)
  for (const [key, value] of Object.entries(catalog)) {
    if (!(key in keys)) { problems.push(`unused: ${key}`); continue }
    if (typeof keys[key] === "object") {
      if (typeof value !== "object" || !value) { problems.push(`needs plural forms: ${key}`); continue }
      const got = Object.keys(value).sort().join(",")
      if (categories && got !== categories(code)) problems.push(`plural categories ${got}, want ${categories(code)}: ${key}`)
      for (const form of Object.values(value))
        if (holes(form) !== holes(key)) problems.push(`placeholders: ${key} -> ${form}`)
    } else if (typeof value !== "string" || !value) {
      problems.push(`needs a translation: ${key}`)
    } else if (holes(value) !== holes(key)) {
      problems.push(`placeholders: ${key} -> ${value}`)
    }
  }
  console.log(`${code}: ${problems.length ? problems.length + " problems" : "OK"}`)
  for (const problem of problems) console.log("  " + problem)
  if (problems.length) failed++
}
process.exit(failed ? 1 : 0)
