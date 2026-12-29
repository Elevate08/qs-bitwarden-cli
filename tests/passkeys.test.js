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

const on = Model.passkeyBrokerCommand(true, "/p q")
const off = Model.passkeyBrokerCommand(false, "/p q")
check('the switch installs and removes through polkit, with paths as arguments',
  on[5] === '/p q/passkey-broker/install.sh' && off[5] === '/p q/passkey-broker/uninstall.sh'
    && [on, off].every(c => c[2].includes('pkexec /usr/bin/bash "$2"') && !c[2].includes('/p q')))
const { execFileSync } = require('child_process')
const runs = (cmd, socket) => {
  const script = cmd[2].replace('exec pkexec /usr/bin/bash "$2"', 'echo asked')
  return execFileSync('bash', ['-c', script, 'bash', socket, 'x']).toString().includes('asked')
}
check('no dialog when the broker is already as wanted',
  !runs(off, '/nonexistent') && runs(on, '/nonexistent'))
check('only the switch raises the dialog',
  service.split('setPasskeyBroker(!on)').length === 2 && !/onPasskeysEnabledChanged/.test(service))

done()
