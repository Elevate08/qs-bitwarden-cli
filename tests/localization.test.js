const assert = require("node:assert/strict")
const { loadModule, read } = require("./harness")

const { translate } = loadModule("Russian.js")
assert.equal(translate("ru", "Password"), "Пароль")
assert.equal(translate("en", "Password"), "Password")
assert.equal(translate("de", "Password"), "Password")
assert.equal(translate("ru", "Untranslated"), "Untranslated")
assert.equal(translate("ru", "toString"), "toString")

const unlockForm = read("UnlockForm.qml")
for (const [source, expected] of [
  ["Enter Master Password", "Введите мастер-пароль"],
  ["Unlock Vault", "Разблокировать хранилище"],
]) {
  assert.ok(unlockForm.includes(`Russian.translate(Omarchy.I18n.language, "${source}")`))
  assert.equal(translate("ru", source), expected)
}

const fidoScreen = read("FidoSetupScreen.qml")
const fidoBody = "Your master password is already stored encrypted and sealed to this machine; this lets a touch of the key open it, so unlocking needs the key itself."
assert.ok(fidoScreen.includes(`body: Russian.translate(Omarchy.I18n.language, "${fidoBody}")`))
assert.notEqual(translate("ru", fidoBody), fidoBody)
