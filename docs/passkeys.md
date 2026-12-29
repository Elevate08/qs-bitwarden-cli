# Passkeys

With **Settings → Passkeys → Act as a security key** on, the vault's passkeys
sign you in to sites without the Bitwarden browser extension. The plugin shows
up to browsers as a FIDO2 USB security key. Off by default.

## The broker

A virtual USB device is made through `/dev/uhid`, which only root can open. A
small root service does that and nothing else
([`passkey-broker/`](../passkey-broker)). Turning the setting on installs it and
turning the setting off removes it; polkit asks for your password each time. If
you dismiss the dialog, **Install Broker** on the settings page asks again.

The scripts run as root from the plugin's directory, which your user can write:
a program running as you could change them before you type your password.

The setting changed any other way (editing `shell.json`) installs and removes
nothing. By hand: `sudo passkey-broker/install.sh`, or `uninstall.sh`. A plugin
update does not update an installed broker: turn the setting off and on.
Turn it off before removing the plugin.

## Signing in

In the browser's passkey dialog choose the security key (not "this device" or a
phone). A card names the site and the account; nothing is signed until you press
**Sign in**. Unanswered for 30 seconds is a refusal. On a locked vault you get a
notification: unlock, then try again. If the Bitwarden extension is installed it
may answer first; turn off its passkey prompts to use this key.

## What it does not do

- Save new passkeys (sign-in only).
- Offer passkeys of items that ask for the master password again, deleted
  items, passkeys with a signature counter, or anything but ES256.
- CTAP PIN, extensions (hmac-secret and the like), phone (hybrid) or U2F.

## Security

- **User verification** is reported when you approve the card: the unlocked
  vault plus that click. No PIN or fingerprint is asked per sign-in, which is
  weaker than a hardware key that asks for one.
- The helper checks nothing about which site is asking beyond the ID the client
  sends. A browser enforces that the ID matches the page; another program
  running as you can ask for any site, and gets a signature only if you approve
  the card.
- The broker's socket (`/run/qs-bitwarden-fido.sock`, mode 600) opens only for
  the user it was installed for. Through it that user gets one FIDO security
  key, not `/dev/uhid`: no keyboards or mice. Any program of that user can
  connect while the plugin does not hold the one connection, and could pose as
  a security key to your browser.
- The key is visible to the active desktop session, as any USB key is.
- Private keys stay in the vault helper and never reach the shell.
