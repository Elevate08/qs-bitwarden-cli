#!/usr/bin/env node
// Passkeys in the panel: the lines it sends the helper, what it will draw
// from the helper's events, and that the card and setting are wired.
const { loadModule, createSuite, readPluginSource } = require('./harness')

const Model = loadModule('BitwardenModel.js')
const { check, done } = createSuite('passkeys')

const line = (text) => (text === '' ? '' : JSON.parse(text))
check('a refusal carries no choice', !('choice' in line(Model.passkeyDecisionLine(3, null))))
check('an approval carries the account picked', line(Model.passkeyDecisionLine(3, 1)).choice === 1)
check('nothing else is an answer',
  [-1, 1.5, '0', undefined, NaN].every(c => Model.passkeyDecisionLine(3, c) === ''))

const request = { id: 3, rpId: 'example.com', accounts: [{ user: 'ana', item: 'Example' }] }
check('a request becomes a card', Model.passkeyPromptView(request).accounts[0].user === 'ana')
check('a site ID that is not a host name is never drawn',
  ['<b>x</b>', 'a b', 'a\u202eb', '', 7].every(rpId => Model.passkeyPromptView({ ...request, rpId }) === null))
check('a request without accounts is not a card',
  Model.passkeyPromptView({ ...request, accounts: [] }) === null)

const setting = Model.settingSchemaEntry('passkeysEnabled')
check('the setting is off by default', setting && setting.defaultValue === false && setting.group === 'passkeys')

const service = readPluginSource('Service.qml')
check('a request over the lock screen is refused',
  /view === null \|\| !passkeysWanted \|\| !secretScreenAllowsPrompt\(\)/.test(service))
check('a departed helper drops the card', /if \(!vaultHelperActive\) resetPasskeys\(\)/.test(service))

done()
