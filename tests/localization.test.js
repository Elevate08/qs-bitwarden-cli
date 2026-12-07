const assert = require("node:assert/strict")
const { loadModule } = require("./harness")

const { translate } = loadModule("Russian.js")
assert.equal(translate("ru", "Password"), "Пароль")
assert.equal(translate("en", "Password"), "Password")
assert.equal(translate("de", "Password"), "Password")
assert.equal(translate("ru", "Untranslated"), "Untranslated")
assert.equal(translate("ru", "toString"), "toString")
