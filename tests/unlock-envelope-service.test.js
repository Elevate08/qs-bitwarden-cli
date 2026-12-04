#!/usr/bin/env node
// When Service.qml runs the envelope commands (the commands themselves are
// tested in unlock-envelope.test.js):
//
//   - the stored password comes only from one typed and accepted by `bw`;
//   - an enable form's password is a check and stores nothing new;
//   - a password changed elsewhere re-seals rather than dropping methods;
//   - one envelope process at a time, and logout outlasts them all.
//
//   node tests/unlock-envelope-service.test.js

const { createSuite, functionBody, loadModule, read } = require("./harness")
const Model = loadModule()
const path = require("path")

const service = read("Service.qml")
const panel = read("Panel.qml")
const manifest = JSON.parse(read("manifest.json"))

const { check, done } = createSuite("unlock-envelope-service")

const bodyOf = name => functionBody(service, name)

// -------------------------------------------------------------------------
// One writer
// -------------------------------------------------------------------------

// Calls, not mentions: comments name it too.
const callers = service.split("\n").filter(l => !/^\s*\/\//.test(l))
  .join("\n").match(/storeAcceptedMasterPassword\(/g).length
const unlockSuccess = bodyOf("onUnlockSuccess")
check("a typed, accepted password reaches the writer from the unlock path",
  /if \(pendingUnlockPassword && pendingUnlockFrom === ""\) \{[\s\S]{0,200}?storeAcceptedMasterPassword\(pendingUnlockPassword[,)]/
    .test(unlockSuccess), unlockSuccess)
check("the only other caller is an enable form, after bw has checked the password",
  callers === 3 // the definition, onUnlockSuccess, addQuickUnlockMethodWith
    && /verifyWithBw\(pw, function\(ok, refused\)[\s\S]{0,200}?storeAcceptedMasterPassword\(pw/.test(bodyOf("addQuickUnlockMethodWith")),
  `${callers} occurrences`)

const loginOutput = bodyOf("onLoginOutput")
check("a login hands its typed password over before clearing it",
  /pendingUnlockPassword = String\(loginPassword \|\| ""\)\s*\n\s*pendingUnlockFrom = ""\s*\n\s*loginPassword = ""/
    .test(loginOutput), loginOutput.slice(loginOutput.indexOf("rememberTwoFactorMethod"), 2000))

// -------------------------------------------------------------------------
// Enable forms check; they do not store
// -------------------------------------------------------------------------

const fpSetup = bodyOf("submitFingerprintSetup")
check("fingerprint setup adds a wrap through the master-password check",
  /addQuickUnlockMethod\(typed, \{ kind: "add-fingerprint" \}/.test(fpSetup), fpSetup)
check("and drops the typed password as soon as it is handed over",
  /var typed = fpSetupMaster\s*\n\s*fpSetupMaster = ""/.test(fpSetup), fpSetup)
check("a wrong password is named as such, at both setup forms",
  /root\.fpError = root\.quickUnlockErrorText\(why,/.test(fpSetup)
    && /root\.pinError = root\.quickUnlockErrorText\(why,/.test(bodyOf("submitPinSetup"))
    && /why === "wrong-password"\) return "That is not your master password\."/.test(bodyOf("quickUnlockErrorText")), fpSetup)
check("with no envelope, bw checks the password and its new session is adopted",
  /Model\.bwVerifyPasswordCommand\(\)/.test(bodyOf("verifyWithBw"))
    && /root\.session = s\s*\n\s*root\.storeCurrentSession\(\)/.test(bodyOf("verifyWithBw")),
  bodyOf("verifyWithBw"))

// -------------------------------------------------------------------------
// A password changed elsewhere
// -------------------------------------------------------------------------

const unlockOutput = bodyOf("onUnlockOutput")
// A password changed elsewhere: the method is kept, and the old password held
// to feed the re-seal.
check("a refused envelope password keeps fingerprint (or face) unlock and holds the old password",
  /var fromPam = pendingUnlockFrom === "fingerprint" \|\| pendingUnlockFrom === "face"/.test(unlockOutput)
    && /if \(fromPam && fingerprintFromEnvelope\) \{[\s\S]{0,600}?rotationOldPassword = pendingUnlockPassword/
      .test(unlockOutput)
    && !/fingerprintFromEnvelope\) \{[\s\S]{0,400}?requestMasterCredentialClear/.test(unlockOutput),
  unlockOutput.slice(0, 2400))
check("a refused PAM password clears progress and writes to the method's error property",
  /if \(fromPam && fingerprintFromEnvelope\) \{[\s\S]{0,400}?root\[pamKind \+ "Message"\] = ""\s*root\[pamKind \+ "Error"\] = "Your master password was changed\./.test(unlockOutput)
    && /else if \(fromPam\) \{[\s\S]{0,400}?root\[pamKind \+ "Message"\] = ""\s*root\[pamKind \+ "Error"\] = "Stored password no longer valid\./.test(unlockOutput),
  unlockOutput)
for (const method of ["pin", "fido"]) {
  check(`a refused envelope password from ${method} unlock keeps the method and holds the old password`,
    new RegExp(`pendingUnlockFrom === "${method}" && ${method}FromEnvelope\\) \\{[\\s\\S]{0,600}?rotationOldPassword = pendingUnlockPassword`)
      .test(unlockOutput),
    unlockOutput.slice(0, 2400))
}
const writer = bodyOf("storeAcceptedMasterPassword")
check("the next typed unlock rotates with it, keeping every method",
  /if \(oldPassword\)[\s\S]{0,300}?kind: "rotate", auth: \{ kind: "master" \}/.test(writer), writer)
check("without it, fingerprint's wrap can supply the key",
  /envelopeSummary\.fingerprint\)[\s\S]{0,200}?kind: "rotate", auth: \{ kind: "fingerprint" \}/.test(writer), writer)
check("otherwise the envelope is only marked stale, and nothing is dropped",
  /kind: "mark-stale"/.test(writer) && !/remove/.test(writer), writer)
check("the held old password is taken once, and cleared when no typed unlock uses it",
  /oldPassword = rotationOldPassword\s*\n\s*rotationOldPassword = ""/.test(writer)
    && /\} else \{\s*forgetHeldPassword\(rotationOldPassword\)\s*rotationOldPassword = ""/.test(unlockSuccess)
    && /rotationOldPassword = ""/.test(bodyOf("dropEnvelopeState")),
  writer.slice(0, 400))

// A master password a quick unlock produced is held by reference; it goes once
// nothing needs it.
check("a quick unlock's password is forgotten when the unlock succeeds, unless the legacy PIN migration still needs it",
  /migrateLegacyPin\(pendingUnlockPassword, pendingPinForMigration\)\s*\} else \{\s*if \(pendingUnlockFrom !== ""\) forgetHeldPassword\(pendingUnlockPassword\)/.test(unlockSuccess),
  unlockSuccess)
check("the legacy PIN migration forgets it when it ends, on every path",
  /!quickUnlockAvailable\) \{\s*forgetHeldPassword\(password\)/.test(bodyOf("migrateLegacyPin"))
    && /onDone: function\(code\) \{\s*root\.forgetHeldPassword\(password\)/.test(bodyOf("migrateLegacyPin"))
    && /function\(\) \{\s*root\.forgetHeldPassword\(password\)/.test(bodyOf("migrateLegacyPin")),
  bodyOf("migrateLegacyPin"))
check("a refused unlock forgets the password, except the one kept for a re-seal",
  /if \(!fromEnvelope\) \{\s*forgetHeldPassword\(pendingUnlockPassword\)\s*pendingUnlockPassword = ""/.test(unlockOutput)
    && /rotationOldPassword = pendingUnlockPassword/.test(unlockOutput),
  unlockOutput)
check("the kept old password is forgotten when the re-seal ends",
  /var finish = function\(ok\) \{\s*root\.forgetHeldPassword\(oldPassword\)/.test(writer), writer)
check("an unlock that returns no key, or whose password never reached bw, forgets it too",
  /if \(!s\) \{\s*forgetHeldPassword\(pendingUnlockPassword\)/.test(unlockSuccess)
    && /forgetHeldPassword\(pendingUnlockPassword\)\s*pendingUnlockPassword = ""\s*if \(unlockProc\.running\)/.test(bodyOf("onAuthPasswordWriterExited")),
  "")

// -------------------------------------------------------------------------
// Review findings, 2026-09-22 (/code-review of release/1.10.1)
// -------------------------------------------------------------------------

// 1. A changed password with no method set up used to leave an envelope that
//    nothing could open again, and every enable form calling the right password
//    wrong. With only the master wrap there is nothing to keep: recreate.
check("a master-only envelope is recreated when bw accepts a password it refuses",
  /else if \(!root\.envelopeHasMethods\(\)\) \{[\s\S]{0,700}?unlockEnvelopeCreateCommand\(tool, account\), env, finish\)/
    .test(writer), writer)
check("and an unread summary counts as having methods, so nothing is dropped on a guess",
  /if \(!envelopeSummary\) return envelopeChecked \? false : true/.test(bodyOf("envelopeHasMethods")),
  bodyOf("envelopeHasMethods"))
check("a stale envelope is named as stale at an enable form, not as a wrong password",
  /envelopeSummary\.stale \? "stale" : "wrong-password"/.test(bodyOf("addQuickUnlockMethodWith"))
    && /why === "stale"[\s\S]{0,200}?has not caught up yet/.test(bodyOf("quickUnlockErrorText")), "")
// 2. The account id outlived logout, binding the next account's password to it.
check("logout forgets which account the envelope belonged to",
  /accountId = ""\s*\n\s*accountServer = ""/.test(bodyOf("dropEnvelopeState")), bodyOf("dropEnvelopeState"))
// 3. bw could mint a session after the vault locked, and the panel adopted it.
check("a session bw mints after the vault locked is not adopted",
  /beginEpochOperation\("bwVerify"\)/.test(bodyOf("verifyWithBw"))
    && /epochOperationIsStale\("bwVerify"\) \|\| root\.logoutPending \|\| root\.status !== "unlocked"\) \{[\s\S]{0,60}?s = ""[\s\S]{0,40}?done\(false\)/
      .test(bodyOf("verifyWithBw")), bodyOf("verifyWithBw"))
// 4. Removal returned early without a summary, so an abandoned setup's wrap
//    written on the no-envelope path stayed.
check("removing a method does not wait for a summary to exist",
  !/if \(!envelopeSummary\) return/.test(bodyOf("removeQuickUnlockMethod")), bodyOf("removeQuickUnlockMethod"))
// 5. A failed bw status never called back, leaving setup forms busy forever.
check("an account that cannot be learned still answers its caller",
  /function withEnvelopeAccount\(then, otherwise\)[\s\S]{0,600}?else if \(otherwise\) \{\s*otherwise\(\)/.test(service)
    && /\}, function\(\) \{ finish\(false\) \}\)/.test(writer)
    && /\}, function\(\) \{ done\(false, "failed", 0\) \}\)/.test(bodyOf("addQuickUnlockMethodWith")), "")

// -------------------------------------------------------------------------
// One at a time, and logout last
// -------------------------------------------------------------------------

check("a job's secrets are dropped the moment it starts",
  /envelopeProc\.environment = Object\.assign\(\{\}, job\.accountEnv \|\| \{\}, job\.env \|\| \{\}\)\s*\n\s*job\.env = null/.test(bodyOf("pumpEnvelopeJobs"))
    && /envelopeProc\.environment = \{\}/.test(bodyOf("onEnvelopeJobExited")),
  bodyOf("pumpEnvelopeJobs"))
check("every job carries the account in its environment, not its argv",
  /job\.accountEnv = Model\.envelopeAccountEnv\(envelopeAccount\(\)\)/.test(bodyOf("queueEnvelopeJob")),
  bodyOf("queueEnvelopeJob"))
check("a job that printed the password has its collector scrubbed",
  /job\.secretOutput\) clearProcessCollectorSoon\(envelopeProc\)/.test(bodyOf("onEnvelopeJobExited")),
  bodyOf("onEnvelopeJobExited"))

// -------------------------------------------------------------------------
// Reading, migrating, and saying what it costs
// -------------------------------------------------------------------------

check("fingerprint and face unlock read the envelope when it has a fingerprint wrap",
  /onPamResult\("fingerprint", result\)/.test(bodyOf("onFingerprintResult"))
    && /onPamResult\("face", result\)/.test(bodyOf("onFaceResult"))
    && /envelopeSummary\.fingerprint\) \{\s*openEnvelopeForPam\(kind\)/.test(bodyOf("onPamResult")),
  bodyOf("onPamResult"))
check("face opens through the fingerprint way, never a way of its own",
  /unlockEnvelopeOpenCommand\(envelopeTool\(\), envelopeAccount\(\), \{ kind: "fingerprint" \}\)/.test(bodyOf("openEnvelopeForPam"))
    && !/kind: "face"/.test(service) && !/add-face/.test(service),
  bodyOf("openEnvelopeForPam"))
check("face has its own PAM directory, service and PamContext",
  /PamContext \{\s*id: facePam\s*configDirectory: Model\.facePamDir\(\)\s*config: Model\.facePamService\(\)/.test(service)
    && /PamContext \{\s*id: fingerprintPam\s*config: "omarchy-lock-fingerprint"/.test(service)
    && /onCompleted: function\(result\) \{\s*root\.onFaceResult\(result\)/.test(service),
  "face must not share the fingerprint's PAM service")
check("PAM unlock falls back to the legacy entry via startLegacyMasterLookup only before migration",
  /\(code === 7 \|\| code === E\.absent\) && root\.legacyFingerprintStored\)\s*\{\s*root\.startLegacyMasterLookup\(kind\)/.test(bodyOf("openEnvelopeForPam")),
  bodyOf("openEnvelopeForPam"))
check("migration runs once per session, and only when everything it needs is there",
  /legacyMigrationAttempted \|\| !legacyFingerprintStored \|\| !quickUnlockAvailable \|\| !accountId/
    .test(bodyOf("maybeMigrateLegacyFingerprint")), bodyOf("maybeMigrateLegacyFingerprint"))
check("the account comes from bw status",
  /accountId = st\.userId\s*\n\s*accountServer = st\.serverUrl/.test(service), "")
check("argon2 and systemd-creds are probed at start",
  /root\.inspectQuickUnlockPrereqs\(\)/.test(service)
    && /quickUnlockAvailable: unlockKeyReady && quickUnlockPrereqs\.ready/.test(service), "")
check("forgetting fingerprint or face deletes the envelope, whose key its wrap exposed, as well as any legacy entry",
  /forgetPresenceUnlock\("fingerprint"\)/.test(bodyOf("forgetFingerprintUnlock"))
    && /forgetPresenceUnlock\("face"\)/.test(bodyOf("forgetFaceUnlock"))
    && /requestMasterCredentialClear\(\)[\s\S]{0,300}?envelopeSummary\.fingerprint\) \{\s*removeQuickUnlockMethod\(\{ kind: "delete" \}\)/
    .test(bodyOf("forgetPresenceUnlock")) && !/method: "fingerprint"/.test(bodyOf("forgetPresenceUnlock")),
  bodyOf("forgetPresenceUnlock"))
check("unless the other presence method still uses the wrap",
  /if \(presenceSettingOn\(otherPamKind\(kind\)\)\) \{[\s\S]{0,300}?writeSetting\(t\.setting, false, "bool"\)[\s\S]{0,200}?return\s*\}\s*requestMasterCredentialClear/
    .test(bodyOf("forgetPresenceUnlock")),
  bodyOf("forgetPresenceUnlock"))
check("and says so when a PIN or key went with it",
  /s\.fingerprint && \(s\.pin \|\| \(Array\.isArray\(s\.fido\) && s\.fido\.length > 0\)\)/.test(bodyOf("presenceForgottenText"))
    && /stored password was deleted, so set up PIN or security-key unlock again/.test(bodyOf("presenceForgottenText"))
    && /flashNotification\(notice\)/.test(bodyOf("forgetPresenceUnlock")), bodyOf("presenceForgottenText"))
check("a wrap from a cancelled setup is still a plain removal",
  /epochOperationIsStale\("fingerprintAdd"\)[\s\S]{0,300}?removeQuickUnlockMethod\(\{ kind: "remove", method: "fingerprint" \}\)/
    .test(bodyOf("submitFingerprintSetup")), bodyOf("submitFingerprintSetup"))
check("settings state the floor rule where it applies",
  /!\(fingerprintUnlock \|\| faceUnlock\) \|\| !fingerprintStored\) return ""[\s\S]{0,600}?only as protected as/
    .test(bodyOf("settingNote"))
    && /root\.vault\.settingNote\(modelData\)/.test(panel), bodyOf("settingNote"))

// -------------------------------------------------------------------------
// PIN
// -------------------------------------------------------------------------

const pinSetup = bodyOf("submitPinSetup")
check("PIN setup adds a wrap through the master-password check, with the PIN in the environment",
  /addQuickUnlockMethod\(typed, \{ kind: "add-pin" \}, pin,/.test(pinSetup)
    && /pin\[Model\.pinEnvVar\(\)\] = pinSetupPin/.test(pinSetup), pinSetup)
check("PIN rules: validated first, numeric, the setup floor",
  /Model\.validatePin\(pinSetupPin, pinSetupConfirm\)/.test(pinSetup), pinSetup)
const pinUnlock = bodyOf("submitPinUnlock")
check("PIN unlock opens the envelope when it has a PIN wrap",
  /envelopeSummary\.pin\)[\s\S]{0,300}?kind: "pin"/.test(pinUnlock), pinUnlock)
check("a wrong PIN counts against the attempts, as before",
  /code === 3\) \{\s*countWrongPin\(\)/.test(bodyOf("onEnvelopePinResult"))
    && /pinAttempts >= pinMaxAttempts\) \{[\s\S]{0,300}?clearPin\(\)/.test(bodyOf("countWrongPin")),
  bodyOf("onEnvelopePinResult"))
check("an envelope answer is only acted on for a live, submitted unlock",
  /pinUnlockSubmitted && sshAuthSurfaceActive && status === "locked"/.test(bodyOf("onEnvelopePinResult")),
  bodyOf("onEnvelopePinResult"))
check("a legacy blob's PIN is held only until that unlock settles, then migrated",
  /pendingPinForMigration = heldPin \? [^\n]*: String\(pinEntry \|\| ""\)/.test(bodyOf("onPinUnlockResult"))
    && /pendingUnlockFrom === "pin" && !pinFromEnvelope && pendingPinForMigration && pendingUnlockPassword\) \{\s*migrateLegacyPin/
      .test(unlockSuccess)
    && /pendingPinForMigration = ""/.test(unlockSuccess)
    && /pendingPinForMigration = ""/.test(unlockOutput),
  bodyOf("onPinUnlockResult"))
check("removing the PIN removes its wrap as well as any legacy blob",
  /requestPinCredentialClear\(\)[\s\S]{0,200}?removeQuickUnlockMethod\(\{ kind: "remove", method: "pin" \}\)/
    .test(bodyOf("clearPin")), bodyOf("clearPin"))

// -------------------------------------------------------------------------
// FIDO2
// -------------------------------------------------------------------------

check("the FIDO flag is cleared with the others",
  /fidoFromEnvelope = false/.test(bodyOf("dropEnvelopeState"))
    && /fidoFromEnvelope = false/.test(unlockSuccess), "")
for (const key of ["pinUnlock", "fidoUnlock", "fingerprintUnlock", "faceUnlock"]) {
  const entry = manifest.barWidget.schema.find(e => e.key === key)
  const schemaEntry = Model.SETTINGS_SCHEMA.find(e => e.key === key)
  check(`the ${key} option in manifest says the password is stored once, encrypted`,
    entry && /stored once, encrypted/.test(entry.description), entry && entry.description)
  check(`the ${key} option in SETTINGS_SCHEMA says the password is stored once, encrypted`,
    schemaEntry && /stored once, encrypted/.test(schemaEntry.description), schemaEntry && schemaEntry.description)
}

// -------------------------------------------------------------------------
// The keyring repair at start
// -------------------------------------------------------------------------

{
  const loaded = bodyOf("onAccountRegistryLoaded")
  check("the keyring repair is queued as soon as the accounts are known",
    /accountsLoaded = true\s*repairKeyring\(\)/.test(loaded), loaded)
  const repair = bodyOf("repairKeyring")
  check("once per start, through the envelope queue, for every account",
    /if \(keyringRepairQueued\) return/.test(repair) && /queueEnvelopeJob\(/.test(repair)
      && /Model\.keyringRepairCommand\(sshAgentPluginDir, slots\)/.test(repair), repair)
  check("a repaired file is announced on the desktop",
    /r\.file === "repaired"[\s\S]{0,200}execDetached\(Model\.repairedKeyringNoticeCommand\(\)\)/
      .test(bodyOf("onKeyringRepaired")), "")
}

// -------------------------------------------------------------------------
// A method turned off is removed from every account
// -------------------------------------------------------------------------
//
// The settings are shared switches; each account's envelope has its own
// ways in. Turning one off used to remove only the account on screen's.

const pinChanged = service.slice(service.indexOf("onPinUnlockChanged:"), service.indexOf("onPinUnlockChanged:") + 700)
const fpChanged = bodyOf("presenceSettingChanged")
const fidoSrc = read("FidoUnlock.qml")
const fidoArmed = fidoSrc.slice(fidoSrc.indexOf("onArmedChanged:"), fidoSrc.indexOf("onArmedChanged:") + 900)
check("turning PIN off purges it from every account", /purgeQuickUnlockMethod\("pin"\)/.test(pinChanged), pinChanged)
check("turning fingerprint off purges it from every account",
  /purgeQuickUnlockMethod\("fingerprint"\)/.test(fpChanged), fpChanged)
check("but only once the other presence method is off too",
  /if \(presenceSettingOn\(otherPamKind\(kind\)\)\) return[\s\S]{0,800}?purgeQuickUnlockMethod\("fingerprint"\)/.test(fpChanged)
    && /onFingerprintUnlockChanged: presenceSettingChanged\("fingerprint"\)/.test(service)
    && /onFaceUnlockChanged: presenceSettingChanged\("face"\)/.test(service), fpChanged)
check("and the notice is settled from the summary before the purge empties it",
  /var notice = presenceForgottenText\(kind\)[\s\S]{0,200}?purgeQuickUnlockMethod\("fingerprint"\)\s*if \(!suppressNotice\) flashNotification\(notice\)/.test(fpChanged), fpChanged)
check("turning FIDO2 off purges it from every account",
  /vault\.purgeQuickUnlockMethod\("fido"\)/.test(fidoArmed), fidoArmed)
check("the purge names every account slot the panel holds",
  /accountRegistry\.accounts\[i\]\.slot/.test(bodyOf("accountSlotsForPurge"))
    && /var slots = accountSlotsForPurge\(\)/.test(bodyOf("purgeQuickUnlockMethod"))
    && /queueQuickUnlockPurge\(slots, method,/.test(bodyOf("purgeQuickUnlockMethod"))
    && /Model\.quickUnlockPurgeCommand\(envelopeTool\(\), slots, method\)/.test(bodyOf("queueQuickUnlockPurge"))
    && /writes:\s*true/.test(bodyOf("queueQuickUnlockPurge")),
  bodyOf("purgeQuickUnlockMethod"))
check("a purge asked for before the unlock tool is ready runs once it is",
  /pendingPurges/.test(bodyOf("purgeQuickUnlockMethod")) && /runPendingPurges\(\)/.test(bodyOf("envelopeReadinessChanged")),
  bodyOf("envelopeReadinessChanged"))

// A setting turned off in shell.json while the shell was stopped.
const refresh = bodyOf("refreshEnvelope")
check("every envelope read reconciles methods whose setting is off",
  /reconcileDisabledMethods\(\)/.test(refresh), refresh)
check("only a setting explicitly false counts as off, never one not loaded yet",
  /settings\[name\] === false/.test(bodyOf("quickUnlockSettingOff")), bodyOf("quickUnlockSettingOff"))
const reconcile = bodyOf("reconcileDisabledMethods")
check("a shared presence way is reconciled only once fingerprintUnlock and faceUnlock are off",
  /if \(!quickUnlockWayOff\(c\.settings\)\) continue/.test(reconcile)
    && /method: "fingerprint", settings: \["fingerprintUnlock", "faceUnlock"\]/.test(reconcile)
    && /queueQuickUnlockPurge\(\[activeSlot\], c\.method, key\)/.test(reconcile),
  reconcile)
check("every setup notes a method just enabled, so it is not taken for off while its setting write lands",
  /noteQuickUnlockEnabled\("pin"\)/.test(bodyOf("submitPinSetup"))
    && /noteQuickUnlockEnabled\("fingerprint"\)/.test(bodyOf("submitFingerprintSetup"))
    && /noteQuickUnlockEnabled\("fido"\)/.test(fidoSrc), "")
check("an account with no envelope at all is reconciled too",
  /code === Model\.envelopeExitCodes\(\)\.absent\) \{\s*root\.reconcileDisabledMethods\(\)/.test(refresh), refresh)

done()
