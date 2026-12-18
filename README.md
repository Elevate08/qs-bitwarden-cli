# qs-bitwarden-cli

Your Bitwarden vault in the **Omarchy** status bar. Search, copy, and manage
every item type without opening a browser.

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Release](https://img.shields.io/github/v/release/Elevate08/qs-bitwarden-cli?color=green)](https://github.com/Elevate08/qs-bitwarden-cli/releases)
[![Platform: Omarchy](https://img.shields.io/badge/platform-Omarchy%20%2F%20Hyprland-7c3aed.svg)](https://omarchy.org/)
[![Requires: Bitwarden CLI + jq](https://img.shields.io/badge/requires-bw%20CLI%20%2B%20jq-175ddc.svg)](https://bitwarden.com/help/cli/)

![Bitwarden Vault Plugin preview](preview.png)

Built on Quickshell and the official Bitwarden CLI. Keyboard-first, fast, and
it never writes your vault to a cache of its own.

---

## Language

The panel follows the language picked under Setup > Region > Language, in
every language Omarchy offers, and switches with it live. Vault entries and
commands are shown as entered. To correct or add a translation, see
[docs/translating.md](docs/translating.md).

## Install

The plugin needs the Bitwarden CLI (`bw`), which neither Omarchy nor the plugin
ships. It is a separate install, and the vault stays out of reach until it is
done:

1. Install the `bitwarden-cli` package by running pacman yourself in a
   terminal. It needs `nodejs-lts-jod`, so pacman asks to replace the `nodejs`
   Omarchy ships; answer yes. Omarchy's package menu and `omarchy pkg add`
   cannot answer that question, so they fail here. To keep your Node instead, install `bw` with mise or npm and put
   it on the shell's `PATH`.
2. Add the plugin:

   ```bash
   omarchy plugin add https://github.com/Elevate08/qs-bitwarden-cli --enable
   ```

That clones the plugin, enables it and puts it in the bar. It runs on x86_64
and aarch64; its small helper programs ship prebuilt for both, built by CI from
this repository's source ([how to verify](REVIEWING.md)).

Skip step 1 and the plugin still enables, but it opens on a setup screen
instead of your vault until `bw` is installed. Its **Install** button runs the
pacman install in a terminal, where you answer the same prompt.

- **Update:** `omarchy plugin update io.github.elevate08.qs-bitwarden-cli`, or
  the button **Settings → About** shows when a release is newer.
- **Move it in the bar:** `omarchy bar move io.github.elevate08.qs-bitwarden-cli --section right`
- **Uninstall:** see [docs/uninstall.md](docs/uninstall.md) for what to clear first.

### Sign in

<img src="docs/screenshots/12-login.png" width="420" align="right" alt="Login screen">

Email and password; the 2FA prompt appears only when Bitwarden asks for one.
**Server region** picks US, EU, or a custom URL for self-hosted Bitwarden and
Vaultwarden.

SSO, a Duo push or a hardware key? **Launch Terminal** runs `bw login` in a
real terminal and hands the session straight back to the panel. The
standalone `bw` binary also finishes two-step codes there.

Unlocking later asks for your master password or PIN in the plugin's own
prompt, a short-lived process drawn like Omarchy's polkit prompt, so what you
type never enters the shell.

<br clear="all">

---

## Features

<img src="docs/screenshots/01-vault-list.png" width="420" align="right" alt="Vault list">

- **Search** by name, username, URL, public key or fingerprint, with filters in
  the query: `type:login|card|note|identity|ssh`, `folder:"Client Work"`,
  `folder:none`, `org:Acme`, `org:personal`, `has:totp`, `has:attachment`,
  `has:history`, `is:fav`.
- **<kbd>Enter</kbd> copies the password**, then the live TOTP code a few
  seconds later (or press <kbd>Enter</kbd> again), so a login and its second
  factor are one keystroke apart.
- **Suggestions** pin the credential matching the focused window or browser tab
  to the top. They come from the window *title*, which a page chooses itself:
  a phishing page titled `github.com` gets your GitHub login suggested. Check
  the address bar before you paste.
- **Every item type**: logins, cards, identities, secure notes and SSH keys,
  with custom fields, password history (<kbd>h</kbd>) and attachments. Masked
  fields reveal one at a time; **Master password re-prompt** is honored.
- **Add and edit** logins, notes, cards and identities without the panel
  waiting on `bw`; a refused save offers to reopen what you typed.
- **Generator** with every browser-extension option, from Bitwarden's own
  generator, in milliseconds instead of a `bw generate`'s seconds.
- **Send**: text Sends with expiry, view limit and password; the link is copied
  on creation. **Share via Send** starts one from an item.
- **Watchtower** (<kbd>Alt</kbd>+<kbd>h</kbd>): reused, weak and breached
  passwords, expiring cards, plain-HTTP sites and logins without 2FA, with a
  guided rotate; the breach check runs only when you press its button ([details](docs/vault-helper.md#watchtower-the-health-check-and-the-breach-check)).
- **Quick unlock** with a [PIN](#pin-unlock), [fingerprint](#fingerprint-unlock)
  or [FIDO2 key](#fido2-key-unlock), and auto-lock on idle, screen lock and suspend.
- **Up to ten accounts**, each with its own sign-in and quick unlock; only one
  is unlocked at a time (<kbd>Alt</kbd>+<kbd>a</kbd>).
- **Quick Access**: a centered search over the whole vault from a hotkey.
- Opt-in: [auto-type](#auto-type), the [SSH agent](#ssh-agent),
  [secret injection](#secret-injection) for terminal commands, and website icons.

<br clear="all">

<p>
<img src="docs/screenshots/02-login-detail.png" width="270" alt="Login detail">
<img src="docs/screenshots/04-card-detail.png" width="270" alt="Card detail">
<img src="docs/screenshots/08-generator.png" width="270" alt="Password generator">
</p>

Every feature, and why it works the way it does: **[docs/features.md](docs/features.md)**.

### Compared with the official clients

| | This plugin | Bitwarden CLI | Bitwarden Desktop |
| :--- | :---: | :---: | :---: |
| Lives in the Omarchy bar | ✅ | ❌ | ❌ |
| View / create / edit logins, notes, cards, identities, custom fields | ✅ | ✅ | ✅ |
| View SSH keys | ✅ | ✅ | ✅ |
| Create / import SSH keys | ❌ | ❌ | ✅ |
| SSH agent | ✅ | ❌ | ✅ |
| TOTP auto-copied after the password | ✅ | ❌ | ❌ |
| Download attachments | ✅ | ✅ | ✅ |
| Upload attachments, file Sends | ❌ | ✅ | ✅ |
| Text Sends, folders, collections, organizations, generator | ✅ | ✅ | ✅ |
| Unlock with PIN / fingerprint | ✅ | ❌ | ✅ |
| Unlock with FIDO2 key | ✅ | ❌ | ❌ |
| Auto-lock on idle, screen lock, suspend | ✅ | ❌ | ✅ |
| Suggests by focused window / browser tab | ✅ | ❌ | ❌ |
| Self-hosted and Vaultwarden | ✅ | ✅ | ✅ |
| Import / export, restore from trash | ❌ | ✅ | ✅ |
| Organization admin (confirm members, approve devices) | ❌ | ✅ | ❌ |

A delete here is a delete: there is no trash view and no restore.
Sources: [CLI](https://bitwarden.com/help/cli/) ·
[SSH agent](https://bitwarden.com/help/ssh-agent/) ·
[PIN unlock](https://bitwarden.com/help/unlock-with-pin/) ·
[Biometrics](https://bitwarden.com/help/biometrics/)

---

## Keyboard shortcuts

The panel opens with the list focused, so single letters work straight away.
In the search box every letter is search text; hold <kbd>Alt</kbd> for the same
shortcuts, or press <kbd>↓</kbd> to return to the list.

### Vault list

| Key | Action |
| :--- | :--- |
| <kbd>Enter</kbd> | Copy password and arm the TOTP follow-up (again: copy the code now); opens items with no password |
| <kbd>Shift</kbd>+<kbd>Enter</kbd> | Open the login's website and copy its password |
| <kbd>p</kbd> / <kbd>y</kbd> · <kbd>u</kbd> / <kbd>c</kbd> · <kbd>m</kbd> | Copy password · username · TOTP code |
| <kbd>w</kbd> · <kbd>e</kbd> · <kbd>n</kbd> | Open website · open / edit item · new item |
| <kbd>*</kbd> | Toggle favorite |
| <kbd>Ctrl</kbd>+<kbd>K</kbd> | Action palette for the highlighted item (works from search) |
| <kbd>Ctrl</kbd>+<kbd>L</kbd> | Show the password or card number in large type |
| <kbd>Ctrl</kbd>+<kbd>C</kbd> | With [auto-type](#auto-type) on: copy and arm the login for 30 s |
| <kbd>↑</kbd> <kbd>↓</kbd> / <kbd>j</kbd> <kbd>k</kbd> | Move |
| <kbd>/</kbd> | Search |
| <kbd>f</kbd> · <kbd>o</kbd> · <kbd>t</kbd> | Folder · organization · type drawer (<kbd>Ctrl</kbd>+<kbd>Alt</kbd>+letter from search) |
| <kbd>Alt</kbd>+<kbd>f</kbd> / <kbd>o</kbd> / <kbd>t</kbd> | Step that filter without a drawer (<kbd>Shift</kbd> goes back; <kbd>Tab</kbd> cycles types) |
| <kbd>g</kbd> · <kbd>s</kbd> · <kbd>r</kbd> · <kbd>l</kbd> | Generator · settings · sync · lock |
| <kbd>Alt</kbd>+<kbd>s</kbd> · <kbd>Alt</kbd>+<kbd>,</kbd> · <kbd>Alt</kbd>+<kbd>a</kbd> · <kbd>Alt</kbd>+<kbd>h</kbd> | Send · settings · accounts · Watchtower |
| <kbd>Esc</kbd> | Close drawer, clear search, or close the panel |

### Open item

| Key | Action |
| :--- | :--- |
| <kbd>Enter</kbd> / <kbd>p</kbd> / <kbd>y</kbd> | Copy the password (login) or number (card) |
| <kbd>u</kbd> / <kbd>c</kbd> · <kbd>m</kbd> | Copy username (on an identity <kbd>c</kbd> is the email) · TOTP code |
| <kbd>n</kbd> · <kbd>k</kbd> | Copy a card's number · security code |
| <kbd>v</kbd> | Reveal the main secret |
| <kbd>h</kbd> · <kbd>a</kbd> | Password history · save all attachments |
| <kbd>e</kbd> · <kbd>x</kbd> · <kbd>*</kbd> | Edit · delete (asks first) · toggle favorite |
| <kbd>Ctrl</kbd>+<kbd>K</kbd> · <kbd>Ctrl</kbd>+<kbd>L</kbd> | Action palette (every field and action) · large type |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Beside the list: previous / next item |
| <kbd>Esc</kbd> / <kbd>b</kbd> / <kbd>q</kbd> | Back |

Clicking a field copies it.

### Drawers, settings and Send

| Screen | Keys |
| :--- | :--- |
| Filter drawer | <kbd>↑</kbd> <kbd>↓</kbd> move, <kbd>Enter</kbd> applies, <kbd>Esc</kbd> closes; the cursor starts on the current option |
| Settings | <kbd>↑</kbd> <kbd>↓</kbd> move, <kbd>Enter</kbd> / <kbd>→</kbd> open a category, <kbd>Enter</kbd> / <kbd>Space</kbd> toggle, <kbd>←</kbd> <kbd>→</kbd> change a number, <kbd>Esc</kbd> / <kbd>Backspace</kbd> back |
| Send | <kbd>n</kbd> new, <kbd>r</kbd> refresh, <kbd>x</kbd> delete, <kbd>Enter</kbd> copy link, <kbd>Esc</kbd> back |
| Quick Access | <kbd>Enter</kbd> copy password, <kbd>Alt</kbd>+<kbd>U</kbd> / <kbd>M</kbd> / <kbd>W</kbd> username / TOTP / website, <kbd>Ctrl</kbd>+<kbd>K</kbd> actions, <kbd>Esc</kbd> clear, then close |

---

## Global hotkeys

Add lines like these to `~/.config/hypr/bindings.lua`; Hyprland reloads when
the file is saved.

```lua
-- Open and close the panel
o.bind("SUPER + CTRL + SLASH", "Bitwarden vault", "omarchy-shell io.github.elevate08.qs-bitwarden-cli toggle")
-- Quick Access: a centered search over the whole vault
o.bind("SUPER + SHIFT + BACKSLASH", "Bitwarden Quick Access", "omarchy-shell io.github.elevate08.qs-bitwarden-cli quickAccess")
```

- If a key is one of Omarchy's defaults (`omarchy menu keybindings --print`),
  put `hl.unbind("<KEY>")` on the line before it.
- **Replace Omarchy's password-manager key** (`SUPER + SHIFT + SLASH`, which
  launches 1Password):

  ```lua
  hl.unbind("SUPER + SHIFT + SLASH")
  o.bind("SUPER + SHIFT + SLASH", "Bitwarden vault", "omarchy-shell io.github.elevate08.qs-bitwarden-cli toggle")
  ```

- The auto-type key is set up from the panel; see [Auto-type](#auto-type).

---

## Unlock and storage

### How your vault is held

While the vault is open, its session key and every item's secrets are held by
a small helper process (`bin/<arch>-linux/qs-bitwarden-vault`), not the shell,
so a shell crash dump holds no session key or passwords (except a value you had
revealed or were editing). Copies go from the helper straight to the clipboard.
If the helper is missing or fails its check, the vault stays locked and a
banner says why. **[How it works and its limits →](docs/vault-helper.md)**

### How quick unlock stores your password

`bw unlock` accepts only the master password, so PIN, fingerprint and FIDO2
unlock all open one stored copy of it per account: a keyring item
(`service=qs-bitwarden-cli`, `account=unlock_envelope`) encrypted with
XChaCha20-Poly1305 and sealed to this machine and user with
`systemd-creds --user`.

- It is stored the first time `bw` accepts a password you typed. Each method
  adds its own way to the key; none stores the password again.
- Turning a method on asks for your master password as a check, not a new copy.
- A master password changed elsewhere is picked up at the next unlock.
- Logging out deletes that account's copy.

**The honest limit:** the stored password is only as safe as the weakest
method you turn on. A copy taken off this machine is useless, but a program
running as you can unseal it here. With fingerprint on, that is enough; with a
PIN, it can then guess the PIN offline; a FIDO2 key cannot be bypassed that way.
To get a fresh encryption key, log out, sign in again and set the methods up
again.

If gnome-keyring asks you to create a new keyring after login, the plugin
repairs the item at its next start and asks you to restart the computer. The
repair needs an `mv` that can swap two files atomically (GNU coreutils 9.5 or
later) and otherwise leaves the file unchanged;
`scripts/repair-keyring.sh --check` reports without changing anything.

### PIN unlock

Turn on **Settings → Unlock → Unlock with PIN**, confirm your master password
and choose **at least 6 digits; 8 or more is recommended**. The PIN goes
through Argon2id (256 MiB, 4 passes), but a program running as you can copy
the stored item and guess offline on every core: on a 16-thread laptop, every
6-digit PIN falls in about 16 hours, 7 digits in about 7 days, 8 digits in
about 2 months. Five wrong tries at the panel remove the PIN until you confirm
your master password again.

### Fingerprint unlock

Needs a reader set up with `omarchy setup security fingerprint`; the option
stays hidden until it is. Turn on **Unlock with fingerprint** and confirm your
master password; opening the panel on a locked vault then arms the reader, and
the password field stays available. With the lid closed the option is hidden.

**Trade-off:** a fingerprint releases no secret, so **a program running as you
can open the stored password without your finger** -- the same trade
Bitwarden desktop makes. Leave it off on a shared or unattended machine.
Turning the setting off deletes the stored password itself, for every account
that had a fingerprint way in, so
PIN and FIDO2 unlock for those accounts must be set up again.

### FIDO2 key unlock

Needs a key registered with `omarchy setup security fido2` (the panel offers
it) that supports `hmac-secret`. Turn on **Unlock with FIDO2 key**, confirm
your master password and touch the key. Unlocking then needs the key itself,
not just keyring access. Every registered key plugged in at setup gets its own
way in, so a backup key works too. Registrations with `+pin` or
`+verification` are not used.

---

## Optional features

### Auto-type

Off by default. **Whatever window has focus gets your password**, and **while
a login is armed, any program running as you can make it type**. Turn it on in
**Settings → Quick Access & auto-type → Auto-type logins** (it asks you to
confirm).

1. <kbd>Ctrl</kbd>+<kbd>C</kbd> on a login in the panel copies its password and
   arms it for 30 seconds.
2. The `autoType` key types the username, <kbd>Tab</kbd> and password into the
   focused window with `wtype` (the setup screen offers to install it), once.
   For a login with TOTP, a fresh code is then copied.

**Register Keybinding** under the setting picks a free key, adds it to
`~/.config/hypr/bindings.lua` and reloads Hyprland; **Remove Keybinding**
takes it out again, and **Copy Line** gives you the `o.bind(...)` line to place
yourself. Nothing is typed while the panel, Quick Access, an approval card or
the unlock prompt has the keyboard, or while the screen is locked.

### SSH agent

Off by default. Serves your vault's SSH keys to `ssh`, Git and
`ssh-keygen -Y sign` while the vault is unlocked; private keys stay in a helper
process, never on disk. Every signature shows the key and the program asking,
and one approval can cover a whole rebase.
**[Setup, verification and threat model →](docs/ssh-agent.md)**

### Secret injection

Off by default. `qs-bitwarden-run` gives terminal commands values from your
vault, written as `bw://<item>/<field>` references, each request approved on a
card in the panel. Recipes include `gh`, AWS, database passwords, `.env`
files, Home Assistant, MCP server tokens, Docker login and direnv / mise.
**[Setup, syntax and threat model →](docs/secret-injection.md)**

---

## Settings

The settings screen (<kbd>s</kbd>) has eight pages: **Unlock**, **Lock &
clipboard**, **Panel**, **Quick Access & auto-type**, **Sync**, **SSH Agent**,
**Secret Injection** and **About** (version, updates, **Dependencies**, and
the danger zone). It writes each key inline on the plugin's bar entry in
`~/.config/omarchy/shell.json` through `omarchy bar set`, so editing by hand is
optional. Numbers out of range are clamped.

| Key | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| **Unlock** | | | |
| `pinUnlock` | `boolean` | `false` | Unlock with a PIN of 6+ digits. See [PIN unlock](#pin-unlock). |
| `fingerprintUnlock` | `boolean` | `false` | Unlock with a fingerprint. Turning it off deletes the stored password. See [Fingerprint unlock](#fingerprint-unlock). |
| `fidoUnlock` | `boolean` | `false` | Unlock with a FIDO2 key. See [FIDO2 key unlock](#fido2-key-unlock). |
| `usePinentry` | `boolean` | `true` | Type the master password and PIN in the plugin's own prompt, outside the shell ([details](docs/vault-helper.md#typing-into-pinentry)). |
| **Lock & clipboard** | | | |
| `autoLockMinutes` | `number` | `15` | Lock after this many idle minutes (`0` off, max `1440`). |
| `clearClipboardSec` | `number` | `30` | Clear copied secrets after this many seconds (`0` off, max `300`). |
| `lockOnScreenLock` | `boolean` | `true` | Lock when the screen locks. |
| `lockOnSuspend` | `boolean` | `true` | Lock before the machine sleeps. |
| `rememberSession` | `boolean` | `true` | Keep the session in the OS keyring so it survives a shell restart (never a reboot). |
| **Panel** | | | |
| `suggestOnOpen` | `boolean` | `true` | Suggest items for the focused window or tab. |
| `closeOnCopy` | `boolean` | `true` | Close the panel after an <kbd>Enter</kbd> copy. |
| `autoCopyTotpSec` | `number` | `3` | Seconds before the TOTP code replaces the password on the clipboard (`0` off, max `30`). |
| `sideBySide` | `boolean` | `true` | Show an item beside the list instead of replacing it. |
| `showWebsiteIcons` | `boolean` | `false` | Show website icons and card brand marks. Sends each login's first host name to your server's icon service (Bitwarden's may ask Google); `.onion`, `.i2p` and non-ASCII names are never sent. |
| `colorizeIcon` | `boolean` | `false` | Tint the bar icon with the theme accent. |
| **Quick Access & auto-type** | | | |
| `autoTypeEnabled` | `boolean` | `false` | Let <kbd>Ctrl</kbd>+<kbd>C</kbd> arm a login for the `autoType` IPC. See [Auto-type](#auto-type). |
| **Sync** | | | |
| `autoSyncMinutes` | `number` | `15` | Sync the unlocked vault this often, retrying an offline server (`0` off, max `1440`). Never unlocks or extends auto-lock. |
| `bwCompileCache` | `boolean` | `false` | Start most `bw` commands faster with Node's compile cache in `~/.cache/qs-bitwarden-cli/` (Node 22.1+). Code in that cache runs inside `bw`, so the plugin checks the directory is yours and writable by no one else at each unlock; unlock and login never use it. [Details](docs/features.md#faster-bw-commands-bwcompilecache). |
| **SSH Agent** | | | |
| `sshAgentEnabled` | `boolean` | `false` | Serve vault SSH keys while unlocked. See [docs/ssh-agent.md](docs/ssh-agent.md). |
| `sshAgentUnlockOnDemand` | `boolean` | `false` | Let a key listing on a locked vault raise the unlock prompt. |
| `sshAgentApprovalPopup` | `boolean` | `true` | Show requests on a centered card instead of the panel. |
| `sshAgentNotifyFallback` | `boolean` | `true` | Repeat an unanswered request as a notification with **Deny**. |
| `sshAgentTerminalApproval` | `boolean` | `false` | Let `sshReply <id> allow` approve from a terminal. |
| `sshAgentApprovalWindowSec` | `number` | `120` | How long one approval covers the same program and key (`0` asks every time, max `900`). |
| **Secret Injection** | | | |
| `secretInjectionEnabled` | `boolean` | `false` | Answer `qs-bitwarden-run` requests, each approved on a card. See [docs/secret-injection.md](docs/secret-injection.md). |
| `secretInjectionHeadlessUnlock` | `boolean` | `false` | Let `qs-bitwarden-run unlock` / `approve` work from a terminal ([headless sessions](docs/secret-injection.md#headless-sessions-ssh-herdr-t3-code)). |
| `secretInjectionApprovalWindowSec` | `number` | `120` | How long one approval covers the same program and command (`0` asks every time, max `900`). |
| **About** | | | |
| `checkForUpdates` | `boolean` | `true` | Ask GitHub once a day whether a newer release exists. |
| **`shell.json` only** | | | |
| `allowVaultWithoutHelper` | `boolean` | `false` | Hold the vault in the shell when the vault helper cannot run, with no crash protection ([details](docs/vault-helper.md#if-the-helper-is-missing-or-fails)). |

The plugin also writes `twoFactorMethods` (each account's last two-step method,
keyed by a hash of the email) and `generatorOptions` (the generator's last
options, never a password) to the same entry. Learned suggestions live in
`~/.local/state/qs-bitwarden-cli/associations.json`; delete it to reset them.

---

## Dependencies

The Bitwarden CLI is installed separately, before the plugin works
([Install](#install)); everything else ships with Omarchy or comes with its setup
commands. **Settings → About → Dependencies** checks each one and installs or
sets it up.

| Dependency | | For | Install |
| --- | --- | --- | --- |
| Bitwarden CLI (`bitwarden-cli`) | required | your vault | pacman, before the plugin ([Install](#install)) |
| `jq` | required | stripping SSH private keys before the panel reads the vault | ships with Omarchy |
| `wtype` | optional | [auto-type](#auto-type) | ships with Omarchy |
| `fprintd` | optional | [fingerprint unlock](#fingerprint-unlock) | `omarchy setup security fingerprint` |

---

## Scripting

```bash
omarchy-shell io.github.elevate08.qs-bitwarden-cli toggle        # also: open, close
omarchy-shell io.github.elevate08.qs-bitwarden-cli quickAccess   # also: closeQuickAccess
omarchy-shell io.github.elevate08.qs-bitwarden-cli status        # unlocked | locked | unauthenticated
omarchy-shell io.github.elevate08.qs-bitwarden-cli lock
omarchy-shell io.github.elevate08.qs-bitwarden-cli sync
omarchy-shell io.github.elevate08.qs-bitwarden-cli settings      # also: setup
omarchy-shell io.github.elevate08.qs-bitwarden-cli autoType      # started, or why not
omarchy-shell io.github.elevate08.qs-bitwarden-cli accounts      # emails and servers only
omarchy-shell io.github.elevate08.qs-bitwarden-cli switchAccount work@example.com
omarchy-shell io.github.elevate08.qs-bitwarden-cli vaultHost     # which monitor presents the vault
```

With several monitors there is one vault, one SSH agent and one IPC target;
the panel opens on the monitor you click or the focused one.

---

## More

- **[Features in detail](docs/features.md)** -- every feature and why it works the way it does.
- **[SSH agent](docs/ssh-agent.md)** -- setup, verification, threat model.
- **[Secret injection](docs/secret-injection.md)** -- `bw://` references for terminal commands.
- **[Vault helper](docs/vault-helper.md)** -- what holds your open vault, and what a crash can leave behind.
- **[Uninstall](docs/uninstall.md)** -- what to clear before removing the plugin.
- **[Reviewing](REVIEWING.md)** -- how to verify the shipped helpers and what the install commands run.
- **[Security policy](SECURITY.md)** -- how to report a vulnerability privately.
- **[Development](docs/development.md)** -- linting and the test suite.

## License

MIT -- see [LICENSE](LICENSE).
