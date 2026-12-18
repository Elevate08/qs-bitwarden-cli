// The i18n/<code>.json catalogs Omarchy's Translations reads. Keys are the
// English text, so a translation must keep the key's %1..%n placeholders:
// a lost one drops a value from the sentence, an extra one shows "%2".
const assert = require("node:assert/strict")
const fs = require("node:fs")
const path = require("node:path")
const { repoRoot } = require("./harness")

const dir = path.join(repoRoot, "i18n")
const holes = text => (String(text).match(/%\d/g) || []).sort().join(",")

for (const file of fs.readdirSync(dir).filter(f => f.endsWith(".json"))) {
  const catalog = JSON.parse(fs.readFileSync(path.join(dir, file), "utf8"))
  for (const [key, value] of Object.entries(catalog)) {
    const forms = typeof value === "string" ? [value] : Object.values(value)
    for (const form of forms)
      assert.equal(holes(form), holes(key), `${file}: "${key}" -> "${form}"`)
  }
}
