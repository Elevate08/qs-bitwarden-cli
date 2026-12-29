# Changelog

## [Unreleased]

### Added

- **Sign in with your vault's passkeys, without the browser extension** (off by
  default). The plugin acts as a FIDO2 security key and asks on a card before
  every sign-in. Turning it on installs a small root broker for `/dev/uhid` and
  turning it off removes it, asking for your password. Sign-in only. See [docs/passkeys.md](docs/passkeys.md).

### Fixed

- **Large vaults no longer freeze the shell after a create, a rename, an SSH
  key or one breached login.** Item lists are sorted with a stable merge sort
  instead of Qt's, which took quadratic time on an almost-sorted list: a new
  item's row at 20,000 items appeared after 33 s, now 0.1 s.
- **Watchtower no longer freezes the shell on a large vault.** Its findings
  list builds only the rows on screen. Once Watchtower has been opened, a
  sync or a save no longer rebuilds every finding while another screen is
  open, and does nothing while the panel is closed.
- **A sync the server never answers fails after five minutes, and a cut-off sync is no longer reported as synced.**

### Changed

- **The breach check is about 9–17x faster and gives up on a dead link.** It fetches 64 password prefixes per `curl`, 16 at a time over one HTTP/2 connection (8 connections for 512 prefixes instead of 512), retries a rate limit (429) or server error, and stops as incomplete once Have I Been Pwned has been unreachable for 25 s instead of waiting out every lookup. Stopping it, locking or closing the shell ends all of its processes.
- **A new item list no longer costs every row.** The panel's list and Quick Access read each row by index instead of copying the whole list on each sync and keystroke; with 4,096 rows shown a refresh drops from about 70 ms a monitor to about 1 ms.
- **`qs-bitwarden-run` masks output faster.** The masker now tries only the
  values that start with the byte at hand, instead of every value at every
  byte, so masked output with many references runs several times faster.
  What it masks is unchanged.
- **The screen lock is heard, not just polled.** The vault also reads the lock from the bar's `sessionLocked`, so it locks as the screen does instead of up to 3 s later. Once the bar has been seen to change and a poll of `omarchy-shell lock isLocked` agrees, the poll slows from every 3 s (about 1,200 processes an hour) to every 30 s; until then, and after any disagreement, it runs every 3 s as before.

## [2.0.2] - 2026-12-18

### Changed

- **The marketplace request no longer claims standard installation.** The
  release workflow's marketplace verification request ticked "supports the
  standard Omarchy installation path and does not require manual setup",
  though vault access needs the separately installed Bitwarden CLI. It now
  leaves that box unticked, and the listing is to be marked as manual setup.
  The plugin itself is unchanged.

## [2.0.1] - 2026-12-17

### Changed

- **The install instructions say what has to be installed first.** The
  README's Install section claimed nothing else had to be installed, yet the
  Bitwarden CLI is required and comes separately. It is now step 1, before the
  plugin, including pacman's question about replacing Omarchy's `nodejs` with
  the `nodejs-lts-jod` the CLI needs. The Dependencies table says how each one
  is installed, or that Omarchy ships it. The plugin's own setup screen is
  unchanged.
- **serde_json 1.0.157, serde 1.0.230.** All four helpers are rebuilt with
  serde_json 1.0.157 (from 1.0.154), which validates `RawValue` contents and
  avoids a stack overflow on nested `RawValue` while deserializing, and with
  serde 1.0.230, as 1.0.229 was yanked upstream.

### Fixed

- **The keyring repair never replaces the file without an atomic swap.**
  With an `mv` older than coreutils 9.5, or on a filesystem that cannot swap
  two files, `repair-keyring.sh` fell back to a plain rename after checking
  the file, so a keyring write in the moment between the two was lost. It
  now stops with the file unchanged and says why; at start the plugin logs
  that instead of a failed repair. A file swapped out during the repair is
  also no longer removed on exit before it is checked, and the copy of the
  original is kept even if renaming it fails.

## [2.0.0] - 2026-12-05

### Added

- **Quick Access launcher and inline search filters.** A centered launcher
  (`quickAccess` / `closeQuickAccess` IPC) opens over the focused monitor with
  search already focused, a live detail preview, keyboard copy and auto-type,
  and items used since unlocking listed ahead of the rest (kept in memory only
  and dropped on lock). The search box in both the panel and Quick Access also
  parses inline filters (`type:`, `folder:`, `org:`, `has:totp`,
  `has:attachment`, `is:fav`) and shows them as clickable chips.
- **Tactile split-view preview, click-to-copy fields, inline favorites and
  Shift+Enter.** Side by side, the highlighted row is previewed automatically
  as you move without learning suggestions or loading secrets into QML. Click
  anywhere on a detail field, password, SSH key/fingerprint or URL row to copy
  it with an inline "Copied" badge; SSH keys and URLs gain dedicated copy
  buttons. Toggle favorites from the header star, `*` or Ctrl+K, and press
  Shift+Enter to open a login's website and copy (or arm) its password in one
  step.
- **Display in Large Type.** Spell out a password, card number, hidden custom
  field or TOTP code in numbered, color-coded character cells on a centered
  overlay (<kbd>Ctrl</kbd>+<kbd>L</kbd>, the action palette, or the field's
  button) for copying by hand onto a phone, console or BIOS. Honors master
  password re-prompt and closes on Escape, outside click, 60 seconds, screen
  change or vault lock.
- **Share via Send from any item.** A detail toolbar button and Ctrl+K action
  confirm what will be shared before reading any secret (behind any master
  password re-prompt), then open a pre-filled Bitwarden Send with hidden text,
  1-day deletion and 1 view. SSH keys share only their public key and
  fingerprint; identities omit SSN, passport and license numbers.
- **Live status strip and SSH key setup snippets.** Armed auto-type, sensitive
  clipboard clear countdowns and active SSH signing grants surface as compact
  live pills with one-click Disarm, Clear now and Revoke all actions (plus a
  matching bar tooltip line). SSH key details show per-key active approvals
  and copyable Git signing and `ssh_config` snippets for the projected `.pub`
  path.
- **Watchtower vault health check and guided password rotation.** Open with
  <kbd>Alt</kbd>+<kbd>H</kbd> or the header shield to audit reused and weak
  passwords, expiring/expired cards, plain-HTTP sites, and logins missing TOTP
  — computed locally inside `qs-bitwarden-vault` without returning secrets or
  hashes to QML. An explicit, opt-in Have I Been Pwned button fetches padded
  5-character SHA-1 prefixes and matches locally. **Rotate** opens the
  generator for that login; accepting the password (Enter, Copy, or **Copy,
  Save & Open Site**) copies it and saves it to the vault in one step, after
  any re-prompt, without passing the secret through QML. The old password
  stays in the item's password history until the site has the new one, and a
  failed save keeps the new one held for **Retry save**.
- **Opt-in terminal secret injection (`qs-bitwarden-run`).** New Rust helper
  (`secret-run/`) and opt-in vault-helper socket (**Settings → Secret
  Injection**, off by default) let `qs-bitwarden-run run`, `read` and `inject`
  resolve `bw://item/field` references into a command's environment (masked in
  child stdout/stderr), stdout, or a `0600` file after approving each request
  on a peer-checked centered card with optional time-bounded program grants.
- **A secret request on a locked vault asks you to unlock first.** The
  socket now stays open while you are signed in, not only while the vault is
  unlocked. A `qs-bitwarden-run` request on a locked vault is held, and the
  panel shows its unlock prompt, naming the program that asks; after the
  unlock the same request becomes the card. One two-minute limit covers both.
  **Not now** refuses every waiting request and pauses the prompt for 30
  seconds, then 2 minutes, then 5 minutes, until the next unlock. With the
  screen locked the request is still refused. `qs-bitwarden-run` says what it
  is waiting for on stderr; the protocol is now version 2, and version 1
  clients are still answered.
- **Unlock and approve from a terminal, for headless sessions.** A new
  setting, **Unlock and approve from a terminal (headless sessions)**
  (`secretInjectionHeadlessUnlock`), **off by default**, for when you reach
  the logged-in desktop session over SSH, Herdr or T3 Code and nobody is at
  the desktop. `qs-bitwarden-run unlock` unlocks with the PIN, or the master
  password with `--password`, typed with echo off; `unlock --stdin` takes a
  PIN only, for T3 Code's one-use secret file. `qs-bitwarden-run approve
  [<id>]` shows the request as the helper sees it and approves it once with
  the PIN, typed only at a terminal. A terminal unlock is an ordinary unlock
  even under a locked screen: **Lock when the screen locks** does not undo it
  while the screen stays locked, and until the vault locks every request is
  approved once without a card ("unlock is enough"), each shown as a desktop
  notification. Wrong attempts back off up to 5 minutes, and terminal PINs
  count toward the panel's five-wrong-PIN limit. A program that has seen your
  PIN can use it too: relay it to an agent only through T3 Code's one-use
  secret file.
- **Pick among items that share a name on the secret card.** A `bw://`
  reference by a name two or more items share (up to 20) is no longer
  refused outright: the card lists each of them, with its website icon,
  username and folder or organization, and the approve buttons wait until
  you pick one. Only the person at the card picks; the program asking
  cannot. **Approve Nm** remembers the pick, so the same request gets the
  same item until the window ends, and stops answering if that item is
  renamed or deleted. Approving from a terminal, and the "unlock is enough"
  approval after a terminal unlock, cannot pick: such a reference is refused
  with "more than one item is named \<name\>: use the item id (Ctrl+K →
  Copy bw:// reference in the panel)", which `qs-bitwarden-run approve`
  shows, for a request already on the card, before it asks for the PIN. The
  card also shows each item's website icon when **Show website icons** is
  on.
- **Start `bw` faster with Node's compile cache, if you choose to.** A new
  setting, **Start bw faster with Node's compile cache** (`bwCompileCache`),
  **off by default**. On, the `bw` commands that are not handed a password
  (status, sync, lists, item reads, saves and deletes, sends, attachment
  downloads, the generator, lock and logout) use Node's compile cache
  (`NODE_COMPILE_CACHE`, Node 22.1+) in
  `~/.cache/qs-bitwarden-cli/node-compile-cache` (about 11 MB; under
  `XDG_CACHE_HOME` if that is set). On one machine with bw 2026.2.0, `bw
  status` took 543 ms instead of 656 ms (17%, median of 11) and `bw
  --version` 529 ms instead of 647 ms: about a tenth of a second off each of
  those waits. Unlocking and logging in are not faster: a `bw` that is given
  the master password or a login's credentials never uses the cache, and
  the first list read after an unlock runs before the cache has been
  checked. The cache holds compiled code, nothing of the vault, but Node
  runs that code inside `bw`, which holds the session key: a program running
  as you that can write there can run code in `bw`, as it already can by
  editing the plugin's own files. So the directory is used only after a
  check (about 19 ms) that it, everything in it and every directory above it
  are yours (or root's, above it) and writable by no one else, with no
  symlink inside and a path of printable ASCII; the check runs at shell
  start, when the setting is turned on and every time the vault is unlocked,
  and its row in Settings says when it failed. The pinentry, the `bw -v`
  version probe, `bw login` in a terminal, the `bw logout` that retires a
  signed-out account and the plugin's own `node -e` checks never use the
  cache either. Turning the setting off leaves the directory;
  docs/uninstall.md says where it is.
- **An inherited `NODE_COMPILE_CACHE` is not passed on.** Whether the new
  setting is on or off, a `NODE_COMPILE_CACHE` the shell was started with is
  removed from the environment the plugin gives each `bw` and `node` it
  starts, and the terminal sign-in's script unsets it and starts its `bw`
  through `env -u`. What the plugin cannot do is stop your own shell
  startup file from setting it again: one named by `BASH_ENV` that exports
  the variable still applies inside the plugin's `bash` scripts.
- **Taking over Omarchy's password-manager key.** The README's Global hotkey
  section now shows the two `bindings.lua` lines that make
  `SUPER + SHIFT + SLASH` toggle the panel instead of launching 1Password,
  and the Install section links to it.
- **Password history.** A login with previous passwords shows a "Password
  history (N)" button on its detail screen (key <kbd>h</kbd>) that opens the
  list, newest first, each with the date it was last used, masked until its
  eye is pressed, with a copy button. Copying goes through the same
  clipboard path and auto-clear as the current password, and a master-password
  re-prompt item asks first. The helper keeps the old passwords like the
  current one: the panel gets only their dates, and reads one when it is
  revealed or copied (`passwordHistory:<n>`). This needs the rebuilt vault
  helper; with an older one the button does not appear. <kbd>Esc</kbd> /
  <kbd>b</kbd> / <kbd>q</kbd> go back to the detail.
- **Cycle the vault and folder filters without opening a drawer.** One
  scheme for all three filters: Alt+F steps the folder (all, No Folder, each
  folder), Alt+O the vault scope (all vaults, My Vault, each organization)
  and Alt+T the type; Shift goes backwards. Ctrl+Alt+F, Ctrl+Alt+O and
  Ctrl+Alt+T open the Folders, Organizations and Types
  drawers. All of them work from the list and the search box.
- **Website icons, where Bitwarden shows them.** Logins carry their site's
  icon from the account server's icon service, as in Bitwarden's own apps
  (`icons.bitwarden.net` on the US cloud, `icons.bitwarden.eu` on the EU
  cloud, `<server>/icons` when self-hosted); app URIs get an Android or
  Apple mark, and Visa, Mastercard, Amex, Discover, JCB and Diners Club
  cards their brand mark. The glyph stays until an icon has loaded and
  comes back if it fails. Only a login's first URI is used, and only a plain
  host name or IPv4 address from it goes into the request. **Show website
  icons** (`showWebsiteIcons`) turns the website icons and card marks on;
  it is off by default, and off nothing is fetched (see Security below).
  The app marks are built in and show either way.
- **The vault list and an item side by side.** An item opens in a pane
  beside the list, as in Bitwarden desktop, half each in a 470 px panel
  with the filter bar under both; the list drops its hover buttons and
  folder tags there, and the detail's actions are icons. With an item open,
  Up and Down walk the list and the detail follows (without teaching
  suggestions, unlike a pick). **Show details beside the list**
  (`sideBySide`, on by default) keeps the compact panel when off.
- **Version and update notice in Settings.** Settings shows the plugin
  version with where it came from (`1.13.0 (master @ abc1234)`, or `dev build
  (branch feat/x @ abc1234, uncommitted changes)`) and the `bw` version. At
  most once a day it asks GitHub for the latest release and, for a clean
  `master` install that is behind, offers "Update available" with a button
  running `omarchy plugin update` in a floating terminal. **Check for
  updates** (`checkForUpdates`, on by default) turns it off, and then no
  request is made.
- **An action palette on Ctrl+K.** A searchable list of what the highlighted
  item, or the open one, can do, each action with its existing letter
  (Copy password `p`, Copy username `u`, Copy TOTP `m`, Open website, Copy
  card number `n`, Copy security code `k`, Reveal `v`, Save attachments `a`,
  Edit `e`, Delete `x`), plus the card, identity and custom fields and notes
  that have a copy button. Typing filters, the arrows move, Enter runs it
  through the same handler as its letter, and Escape returns to where you
  were. It opens from the search box as well. On the list, its copies close
  the panel as Enter's does (`closeOnCopy`), after any re-prompt, and Copy
  password arms the TOTP follow-up as Enter does.
- **A desktop notification for an SSH request nobody answered.** A signing
  request still waiting about eight seconds after its card appeared is repeated
  through `notify-send`. Deny is its only action that decides the request
  (some daemons also draw its default action, Answer on the card, as a
  button; it decides nothing). It shows what the card shows
  (the key, the program's name and path with the "not verified" note, what
  is being signed) and nothing secret; as on the card, a path longer than 512
  UTF-16 code units of the text as written out (one of them the `…`) is shortened from the left. It cannot approve: that stays on
  the card. Deny denies; clicking the notification itself, dismissing it or
  the notification expiring leaves the request on the card and does not count
  toward the cooldown. The request's own two-minute deadline still does.
  **Notify when a prompt goes unanswered** (`sshAgentNotifyFallback`, on by
  default) turns it off.
- **Answering SSH requests from a terminal.** `omarchy-shell
  io.github.elevate08.qs-bitwarden-cli sshPending` lists pending requests as
  JSON and `sshReply <id> deny|allow` answers one. Allow is once, never a
  grant, and needs **Allow approving from a terminal**
  (`sshAgentTerminalApproval`, off by default, since any program running as you
  could otherwise approve its own request); deny is always available and an
  unlock request can only be denied.

### Security

- **No SSH login grant when the server is not reported.** A login with no
  session bind and not host-bound used to get a grant covering every other
  unreported login by the same program, to any server. It now asks each time.
  The comment in an exported `.pub` file is also cut to one line without
  invisible characters, so a vault item cannot add lines to it. Reported by
  @Henriklmao in #185.

- **A shipped helper with no `bin/SHA256SUMS` is refused.** It was run
  unchecked; only a missing line for it counted as a mismatch. The
  new-device verification code is also kept out of `bw login`'s environment:
  it only feeds the pipe. Reported by @Henriklmao in #185.

- **The keyring repair keeps a write it did not see.** gnome-keyring takes no
  lock, so a secret it stored while `repair-keyring.sh` ran was overwritten
  by the repaired copy. The repair now works from one snapshot of the file
  and replaces it only if it still holds those bytes; where `mv` can swap two
  files atomically (coreutils 9.5 or later), a write that lands after that
  check is found in the swapped-out file and put back. With an older `mv`, a
  write in the moment between the check and the rename is still lost. A
  repair that stops leaves no copy of the keyring behind. The pinentry's test prompt also needs an
  explicit `QSBW_PINENTRY_ALLOW_TEST_HOOKS=1`, so an inherited
  `QSBW_PINENTRY_TEST_UI` cannot replace the prompt. Reported by @Henriklmao
  in #185.

- **Auto-type stops when the vault helper dies.** If the helper crashed or was
  killed mid-type, `wtype` kept typing the rest of the password. It now gets
  the same parent-death signal as the helper's `bw` runs. Reported by
  @Henriklmao in #185.

- **A release refuses a `bin/` with anything beyond its seven files.** The
  release checked only for files outside the two architecture folders; it
  now requires exactly `SHA256SUMS` and the six helpers, all regular files.
  Its `cargo-deny` is a pinned, checksummed download instead of a build from
  crates.io, and a new read-only workflow rebuilds the helpers on every push
  to master and checks them against `bin/SHA256SUMS`. Reported by
  @Henriklmao in #185.

- **A canceled pinentry answer is not kept.** If pinentry was answered just
  as the panel canceled it, the vault helper stored the answer after the
  panel had forgotten it, until the panel's clean-up a moment later. The
  helper now refuses a secret under a name forgotten since the last lock.
  Reported by @Henriklmao in #185.

- **The SSH notification can no longer approve a signature.** As first
  written for this release (never shipped), the notification for an unanswered
  signing request had an Allow once button. A notification daemon lets any
  program running as you press a notification's buttons (`makoctl invoke`,
  `dunstctl action`, the Omarchy shell's `notifications` IPC), so a program
  could ask for a signature, wait for the notification and approve its own
  request with nobody at the screen. The notification's only deciding action is now
  Deny, and nothing it returns approves; approving is done on the card. It
  also shows the program's path with the "not verified" note, as the card
  does (shortened from the left past the display limit), where it showed only
  the file name. A notification that is
  dismissed, expires or is dropped by do-not-disturb used to deny the request
  and count toward the five-minute cooldown, which any program running as you
  could cause; it now leaves the request on the card. The notification
  carries a default action that decides nothing, so a daemon that runs "the"
  action on a click or a middle click (Dunst) does not land on Deny.
- **Invisible characters in an SSH request are written out.** The approval
  card, the notification and the approvals list already showed control,
  direction and zero-width characters in a program path or key name as
  `\uXXXX`. A soft hyphen and the other default-ignorable characters
  (fillers, variation selectors, invisible operators, tag characters) went
  through, so a path containing one drew exactly like the path without it.
  They are written out too, and the length limit now cuts between whole
  characters, never through a written-out one (written out here, or by the
  agent before the text arrives) or a surrogate pair, and reads no more of
  an over-long text than the limit. This shows
  that such a character is there; it is not a promise that two different
  paths always look different (a literal backslash is shown as it is, and a
  long path is shortened from the left).
- **The action palette acts on the item it was opened for.** On the list,
  as first written for this release (never shipped), a palette action ran on
  whichever row the cursor was on when Enter was pressed. A background sync
  that added or removed an item while the palette was open could shift the
  rows, so "Copy password" copied another item's password. The palette now
  remembers the item's id and runs the action on that item; if a sync removed
  it, or another item is open in its place, the action does nothing; the
  same holds on the detail screen, where an action also does nothing if a
  sync changed whether the item asks for the master password since it was
  opened. A master-password re-prompt item still asks first, as its letter
  does.
- **A re-prompt turned on elsewhere reaches an item that is open.** While
  an item's detail was open, a sync could bring it back with "ask for the
  master password" turned on, and the open detail kept the old answer, so a
  copy or reveal there read the now-protected value with no prompt. When a
  refreshed list arrives the open item is now checked against it: if it asks
  for the master password and did not when it was opened, whatever was
  revealed or loaded of it is dropped and it is shown again behind the
  prompt (an edit form of it closes); if it is gone, the panel returns to
  the list, and neither the detail nor an edit form of it is kept (under an
  SSH approval too). The same check runs on returning to a detail from
  Accounts or Settings. An item whose re-prompt was already confirmed, or
  whose setting did not change, is as it was. Until that list has arrived
  the open item still goes by the setting it was opened with.
- **The re-prompt goes by the list as it is now.** Whether an action asks
  for the master password was read from the row or detail it was started
  on, which could be older than the list: rows still drawn while a search
  waited for its answer, for one. It is now read from the item's row in
  the current list. "Reopen" after a refused edit asks first too if the
  item asks now, and discards the draft if the item is gone.
- **An armed auto-type or TOTP follow-up does not outlast a re-prompt
  turned on elsewhere.** A password armed for auto-type with no prompt, and
  the TOTP code that follows a password copy, stayed armed if a sync then
  brought the item back with "ask for the master password" turned on. The
  refreshed list now ends both (the follow-up also when the item is gone);
  an item that asked when it was armed stays armed, and so does one you
  confirmed with the master password even if a refresh had stopped it asking
  while the prompt was open.

- **The vault helper refuses a vault read it does not recognize.** It used
  to remove secrets only from items sitting where it expected them and hand
  the rest back to the shell as it came. Two kinds of thing got through.
  The first the panel's own filter never writes, so only a broken filter
  would have shown it: a read with another top-level key, an item list that
  was not a list, a whole SSH item among the key records, an SSH private key
  (which was not on the helper's list of secrets). The second the filter
  passes on exactly as `bw` wrote it, because it hands ordinary items over
  whole: a `login` that is not an object, a hidden custom field whose type
  is written as text, and, on servers that send one (Vaultwarden does), an
  attachment's signed download link, which `bw` prints with the item and so
  reached the panel. Nothing else is known to have got through. A list read of another shape now fails like any failed read: the
  rows on screen stay, the panel says it could not safely read the vault,
  and nothing of the read is passed on. Inside an item, a secret's place
  holding something unexpected is dropped; a custom field keeps its value
  only as plain text or a boolean; an attachment keeps its id, name and
  size, losing the link and, as a precaution, anything else an entry
  carries (`bw` prints no attachment key, and one would be dropped too); a password-history date that is not a date is blanked; SSH key
  records are cut down to their public fields; and an item whose re-prompt
  flag is anything but a plain "no" has its notes left out of search. SSH
  private keys go to the SSH agent from an earlier branch of the vault read
  and normally never reach this helper; one that does is discarded as the
  read is parsed. This needs the rebuilt vault helper.
- **RSA signatures are blinded.** The SSH agent computed an RSA signature
  directly on the data, so how long it took depended only on that data and
  the key, which is what the `rsa` crate's open timing advisory
  (RUSTSEC-2023-0071) is about. Each signature is now computed on the data
  multiplied by a fresh random factor, which is divided out after; the
  signature is byte for byte the same. The factor comes from the
  `rand_chacha` crate's ChaCha20 generator, keyed with 32 bytes read from
  the kernel (`/dev/urandom`) before the key is touched, and a request
  fails, alone, if they cannot be read. The advisory
  is fixed in `rsa` 0.10.0; this release is still on 0.9, so it stays listed
  in `deny.toml` until that upgrade. Ed25519 keys never
  had the problem. Known limit, to be fixed later: the generator's own
  state is not wiped after a signature (`rand_chacha` 0.3 has no way to),
  only dropped. This needs the rebuilt SSH agent helper.
- **A forwarded login's server is shown as the remote host's claim when
  that is all it is.** With agent forwarding (`ssh -A`), everything after
  your own `ssh`'s forwarding bind is written by the remote host, and it
  could send a session bind of its own naming any server. The prompt showed
  that as "Server host key SHA256:…", a fingerprint that checks out with
  `ssh-keygen -lF` and proves nothing. The helper now records which binds
  came from the remote host, never lets one replace a bind your own `ssh`
  sent for the same session, and marks a login whose server only such a bind
  names (`hostKeyClaimed`); the card (in the warning color), the
  notification and `sshPending` then read "Server claimed by the remote
  host, not verified: SHA256:…". A host-bound login, whose host key is in
  the signed data, is not marked. Forwarded requests could already neither
  open nor use a grant. With a helper from before this change the panel
  treats every forwarded login's server as claimed. This needs the rebuilt
  SSH agent helper.
- **The unlock prompt opens on Wayland or not at all.** The prompt the
  master password and PIN are typed into is a Quickshell of its own, which
  took its display platform from the session: commonly `wayland;xcb`, and
  the same when unset. Had it failed to reach the compositor it would have
  opened as an X11 window under Xwayland, where every X11 program can read
  what is typed. It is now started with `QT_QPA_PLATFORM=wayland`; where
  Wayland cannot be reached the prompt fails, and the panel says so and
  offers its own field.
- **Website icons are off by default.** The icon is loaded by handing Qt
  the icon service's URL, which holds the site's name. Turning **Show
  website icons** on therefore tells the icon service which sites you have
  saved, and for every login the service has no icon for, or whose icon Qt
  cannot read, Qt writes that URL to the system journal. What the service
  sends is decoded by whichever image plugin Qt has installed claims it.
  The setting's text now says so, and nothing is fetched until you turn it
  on.
- **A list the panel refuses is no longer what the vault helper answers
  from.** The helper took each list read as its items the moment `bw` printed
  it, before the panel decided whether to show it. When the panel refused one
  (it was started before a save, delete or sync finished, or a newer read
  replaced it) and the read that should have replaced it failed or could not
  start, the helper went on serving the refused one: an edited item's old
  password could be copied, revealed or typed. A list read is now set aside in
  the helper, one at a time and under an id, and becomes its items only when
  the panel accepts that list, which it shows once the helper has taken it
  (and then always, reading it again if a save or delete finished
  meanwhile); a refused or replaced one is dropped and wiped, as it is by a
  save that finishes meanwhile and by a lock, logout or account switch. What the helper
  serves (searches, reveals, copies, auto-type, its TOTP codes) comes only
  from the last list both sides accepted; the panel can still copy a TOTP
  code it already holds, or get one from `bw get totp`. This needs the
  rebuilt vault helper (it says `staged-lists` in `--version`); with one from
  before it, or one restarted after it stopped and not checked again, the
  panel asks the old way and behaves as it did.
- **A lock leaves less behind.** Found in a last review of what the shell
  still holds after a lock, logout or account switch, and now dropped with
  the rest: a save's form and a delete's row while their `bw` was still
  running (another save or delete waits for it, as before); a legacy PIN
  typed for an unlock the lock interrupted; the helper's last search answer,
  and one arriving afterwards; a Send draft's name and error, a confirmed
  re-prompt's item name, a save's or delete's error and a notice that named
  a link or file; what a `bw status` check of a failed lock printed; and,
  with the vault helper off, the environment (a password, the session key)
  of every `bw` that has finished. A master password check still waiting or
  running at the lock is canceled, not left to finish with the password.
  SSH approval and unlock cards and listed approvals the lock refused are
  taken down when the agent confirms it, or stops. A Send still being made
  or deleted at the lock no longer answers for one started after it (that
  one waits), and a save or Send too large for the vault helper fails with
  a reason instead of staying "Still saving" for good; a PIN or password
  too large to send is not counted as a wrong one. And an unlock that the
  vault helper kept no key for, because a lock overtook it, says "Unlock was
  interrupted. Try again." where it used to show an unlocked vault that
  could read nothing.

- **Website icons never name a private or local address.** With **Show
  website icons** on, no icon is asked for a login whose host is an IP
  address, a single-label name, or ends in `.local`, `.lan`, `.internal`,
  `.home.arpa`, `.localhost` or `.test`, so the icon service does not learn
  your home or work network's names.

- **Secret injection: nothing is approved unseen that re-prompts, and every
  unseen approval stays on screen.** After a terminal unlock under a locked
  screen, a request for an item with master password re-prompt is no longer
  approved without a card; it waits for `qs-bitwarden-run approve`. A
  terminal unlock at an unlocked screen is an ordinary unlock, so the next
  screen lock locks the vault. The notifications for requests approved
  without a card, or from a terminal, are critical, so they stay until seen.

- **SSH requests held for an unlock are not shown over a locked screen.** A
  vault unlocked from a terminal under a locked screen used to turn the SSH
  request waiting for that unlock into an approval card; those requests are
  now refused.

### Changed

- **Settings rows are one short line each.** Every setting now says what it
  does in a single line; the security and privacy notes, requirements and
  how-it-works text that used to sit under it are behind an info icon beside
  its name (hover it, or press <kbd>i</kbd> on the highlighted row). Two names
  are shorter: **Unlock and approve from a terminal** and **Start bw faster
  (compile cache)**. No setting, default or behavior changes.
- **American English throughout.** Text in the panel, the helpers' messages
  and the docs uses American spelling ("License number", "not recognized",
  "canceled"). Searching "favourite" or "organisation" still works.
- **Alt+F, Alt+O and Alt+T cycle their filter instead of opening its
  drawer.** On the vault list they now step the folder, vault scope and type
  (see "Cycle the vault and folder filters without opening a drawer");
  Ctrl+Alt with the letter opens the drawer, from the search box too, with
  the arrows then moving in it. The bare f, o and t still open the drawers,
  and Tab still cycles types.
- **Show website icons says that Google can be asked too.** By its published
  default, Bitwarden's icon service looks an icon up at Google.
- **Item icons are a little larger.** The icons in the vault list, Quick
  Access and Watchtower rows, and beside an item's name in its detail, have
  grown.
- **Entries show sooner after an unlock.** The folder and organization lists
  are read once the items are on screen, no longer beside them. Every `bw`
  locks its `data.json` for each read of its state and waits 100 ms or more
  when another `bw` holds it, so the three reads started together slowed the
  item list. With `bw` 2026.2.0 and a 500-item test vault the rows appeared
  about 0.4 s sooner (1.9 s to 1.5 s); folder and organization names follow
  about a second after the rows, where they used to be ready first.
- **The release workflows take less on trust.** One file,
  `.github/release-assets.txt`, now names every asset of a release. The job
  that attests and publishes stops unless the run's artifacts hold exactly
  the reports and debug symbols on that list, and uploads the listed names
  and no others. The binaries it attests are checked against a `SHA256SUMS`
  digest recorded by an earlier job, not only against the file beside them.
  It never touches a release that is already published; it refills a draft
  only for the same commit and only if the draft holds nothing off the list;
  and before uploading it checks that the tag still names the commit the run
  built. A manual run publishes only from a tag named `v` and a version.
  When the commit reaches master, the workflow that takes the draft public
  first reads it back from GitHub and stops unless the tag still names the
  commit the draft was built from and the draft holds exactly the listed
  assets, each fully uploaded. A release has the same assets as before.
  Moving a release tag is still not prevented by the workflows themselves:
  that needs a tag ruleset in the repository's settings (see `REVIEWING.md`).
- **Opening the panel works out its suggestions once, not twice.** An open
  matched the vault against the window it already knew and then again when
  the focused window was reported. It now matches only when the window, the
  list or the learned picks have changed since the suggestions on show were
  made: while the vault and the learned picks are unchanged, once for an
  open from another window (5,000 items: 14.8 ms to 6.9 ms on one machine;
  500 items: 1.2 ms to 0.6 ms) and not at all for an open from the same one.
  Two passes still happen when both hold: the suggestions for the
  window last seen are out of date (a pick was learned since) and the open
  is from a different window. A window whose data cannot be keyed exactly
  (a number that is not finite) is matched on each pass in which it is the
  window being matched: once when only the newly focused window is such a
  one and the suggestions for the window last seen are current, twice when
  the open is from that same window. The suggestions are the same, except that an emptied vault
  and a locked one no longer keep showing the last ones.
- **Internal cleanup, no behavior change.** Unused ids, properties and
  test-only model functions are gone, and repeated panel markup and model
  script builders are shared. The helper binaries are untouched.
- **Suggestions for the focused window cost less on a large vault.** Matching
  5,000 items against a window title took about 14.5 ms and takes about
  9 ms (2,000 items: 6.7 ms to 5.3 ms); the suggestions are the same.
- **CI decides whether it may commit rebuilt helpers before it runs anything
  from the pull request.** `helper-rebuild.yml` asked the base branch's
  eligibility script only after the pull request's own build had run in the
  same job, so that build could have answered for it. The script now runs
  first, in a read-only job that runs nothing from the pull request; the
  build checks the pull request out only when the answer is yes, and the job
  that pushes requires that same answer. A pull request that is not eligible
  is no longer built by this workflow at all; `agent-build.yml` still reports
  its drift, and now asks the same script about the same two commits, with
  the same actor, before its own build runs (it left out the actor, so a
  Dependabot run's drift could pass unfixed, and it judged the merge
  preview). Both name the base by commit id, so a tag called
  `origin/<branch>` cannot stand in for the branch. A pull request that
  changes anything under `scripts/` or `.github/` is now rebuilt by hand
  too, a gate that could not run says why in its log, and the file names in
  a refusal are printed shell-escaped.
- **qs-bitwarden-run says "canceled" either way.** A request the vault
  helper withdrew printed "cancelled" while a canceled terminal prompt said
  "canceled"; the helper now uses the American spelling too.
- **The license reports attached to a release are spelled "licenses".** They
  are `dependency-licenses.json`, `unlock-key-dependency-licenses.json`,
  `vault-dependency-licenses.json` and `secret-run-dependency-licenses.json`.

### Fixed

- **`bw` no longer leaves its lock behind.** The preload that lets `bw` exit
  as soon as it has answered could end it while it was taking or releasing
  the lock on its `data.json`. The lock then stayed until it counted as
  stale, and the next `bw` command -- the item list, a copy, a TOTP code --
  waited about 10 s. The preload now waits for file requests in flight,
  which adds about 0.1 s to the item list read.
- **Bar shield icon sizing and badge placement.** The custom bar shield now
  sizes itself from the glyph's painted ink bounds plus badge overhang instead
  of filling a zero-sized parent loader, keeping the lock and install badges
  properly tucked in the bottom-right corner without shrinking the shield.
- **An answer given as the vault opens reaches its SSH request.** A request
  held for an unlock gets a new number once the keys are loaded; the helper
  now names the request the new number belongs to and answers to the old one
  until the panel has it, so a Deny pressed in that instant (or sent with
  `sshReply` under the old number) is no longer lost. The request also keeps
  the two minutes it was first given instead of starting them again.
- **A restarted SSH agent helper cannot be answered through an old card.**
  When the helper stops, every approval card, queued prompt and notification
  of its requests is withdrawn, and an answer is only sent for a card the
  running helper raised. A helper also starts numbering its requests at a
  random value, so two runs do not share numbers. Before, Allow on a card
  left by a helper that had exited could approve a different request of the
  next one.
- **Listing SSH keys is not activity.** `ssh-add -l` and ssh connections that
  only ask for identities never move the auto-lock deadline; a test now holds
  that. Approving a signature, a person's own action, does.
- **Vaults with more than 4,096 items.** Looking an item up by id stopped
  at the 4,096th, so whatever finds its item that way (auto-type, an edit or
  delete already under way, a detail reopened by id) found nothing for a
  later one. A save or delete also dropped the rows past that point from the
  list on screen until the next reload. Both now work over the whole list,
  without copying it.
- **A list read left over from another account is not taken for the new
  one's.** Each of the panel's readers (items, folders, organizations,
  collections, Sends, a single item) runs one command at a time. A read
  asked for while the previous run was still going (an account just left, a
  lock's cleanup run, a refresh from before a sync) started nothing, and the previous
  run's answer was then accepted as the new read's: after an account switch
  that could be an empty list shown as the vault, with the list error
  cleared. A read now waits for the run before it to exit and that run's
  answer is dropped; the same goes for a second organization's collections
  or a second item asked for while the first is being read. A refresh
  asked for again while one of the same vault is running is still served by
  that one, unless a sync has finished since it started.
- **SSH prompt text is cut at whole escapes, and long text costs no more
  than short.** The agent writes control characters out as `\uXXXX` before
  the panel gets the text, and the panel cut that text one character at a
  time: a path could start with `…009` (the tail of a tab's `\u0009`), and a
  program's name, written out first and cut afterwards, could end in `\u`.
  A written-out character already in the text, spelled as the agent or the
  panel writes one (lowercase, and only for a character they write out), is
  now kept or dropped whole, and the name is written out and cut in one step. The limits (512 UTF-16
  code units for a path, one of them the `…`; 256 for a name) also bound
  the work again: a 64,000-character path or key name was read to its end
  on every prompt, and now only the part that can be shown is.
- **A failed status check no longer wipes the only error on screen.** When
  the item list could not be read and the status check after it failed too,
  the vault was dropped for the sign-in screen and the list's message
  ("Could not safely read vault items.") went with it, leaving no reason
  on screen. That message now stays up there, and asking for the status
  check does not clear it either. A lock, a logout, an account
  switch and a vault that `bw` reports locked still take it along.
- **Saving a new item while the list refreshes.** If the refresh already
  listed the new item when its save answered, the item appeared twice and a
  detail opened on it stayed on its "saving" row, where nothing works; if a
  list read from before the save answered after it, the new row vanished
  again (and a deleted one could come back). The saved item now goes in
  once, under the id the save answered with, and the open detail moves to
  that id. A list read that started before a save or delete finished is not
  shown: the list is read again. A save whose answer carries no item returns
  that detail to the list, and when an SSH approval is covering the detail
  as the save answers, the move happens once the detail is back. A create
  the vault refuses also returns that detail to the list, with the draft
  kept for reopening.
- **SSH keys from a list that was not shown.** A list read replaced by a
  newer one, or taken before a save, delete or sync finished, handed the
  SSH agent its keys, and the keys of the list that was shown were then not
  loaded. They are now loaded after the list that is shown, once no SSH
  approval is waiting. While one is waiting, a list from before an
  automatic sync is not read again at once but with that sync's own
  reload, so it cannot fail the signing request being approved. A list
  read that fails also leaves the list due to be read again the next time
  the panel wants it.
- **Collections of an organization the form no longer has.** Choosing an
  organization, then "personal" (or another one) while the first one's
  collections were still being read, could offer those collections, and
  pre-select a single one, in the item being edited. A read still waiting
  is dropped and an answer is shown only for the organization the form has.
- **A password-history date with a second of 60 is not passed on as a
  date.** The vault helper's check of those dates allowed a leap second
  (`23:59:60`), which `bw` never writes and the panel cannot read as a date.
  Such a value is now blanked like any other that is not a date, and the
  entry shows "Unknown date". This needs the rebuilt vault helper.
- **A lock's cleanup after a canceled list read.** A list read stopped by
  the lock, whose exit had not arrived yet, was handed the cleanup command
  without it running, and that read's exit then counted as the cleanup:
  without the vault helper, the read's output could stay in the shell's
  memory after the lock. The cleanup now waits for that exit.
- **A command that cannot start no longer stalls its reader.** Without the
  vault helper, a `bw` run that could not be started at all never reported
  an exit, so that reader (the item list, say) started nothing again until
  the shell was restarted. It now ends as a command that was not found.
- **A download started right after another was canceled.** Closing the
  panel (or locking) stops an attachment that is still downloading; a
  download asked for before that stopped one had ended started nothing and
  took the stopped one's answer for its own: usually "Could not save the
  attachment", rarely a row marked saved that opened the other file. It now
  waits for the stopped download to end, whose answer is nobody's.
- **A learned-picks file holding `null`.** A suggestions file
  (`associations.json`) whose whole content was the word `null` made its
  reader throw instead of starting from an empty store: the store was left
  as it stood and the suggestions for the focused window were not worked
  out again. Anything that is not an object now reads as empty, as broken
  JSON already did. The version and a pick's count are now accepted only
  as a number or as a string of one to nine digits: an object there threw
  the same way, `true` passed for version 1, and forms such as `"1.0"`,
  which used to be read as numbers, no longer are. A file with any other
  version reads as empty, and any other count counts as one.
- **A failure to write the SSH public key files is shown.** When the
  `.pub` files Git signs with could not be written or removed (something
  that is not a directory, or a symlink, at
  `~/.local/share/qs-bitwarden-cli/ssh`, or no data directory), the reason
  was recorded and drawn nowhere. It is now added to the line under **SSH
  agent status** in Settings until an export or a removal succeeds. A
  removal that could not delete a file no longer counts as one that
  succeeded. The messages say "the public key directory" and no longer
  name `~/.local/share/qs-bitwarden-cli/ssh`, which is not where it is
  when `XDG_DATA_HOME` is set to another directory (empty, or
  `$HOME/.local/share`, it is the same one).
- **Deny on the notification of a request that was waiting for an unlock.**
  A signing request that arrived while the vault was locked is shown on the
  card as soon as the vault opens and is given its final number when its
  keys have loaded. A notification put up in between kept the earlier
  number, so its **Deny** was ignored and the request stayed on the card.
  The notification now follows its request. It still cannot approve, and a
  notification never answers for any request but the one it was shown for.
  Where two waiting requests cannot be told apart (same key, program and
  operation), the notification answers for neither, and the card is the
  way to answer.

- **The bar widget loads on Omarchy 4.6**
  ([#187](https://github.com/Elevate08/qs-bitwarden-cli/issues/187)).
  Omarchy 4.6 ships its own `WheelScroll` in `qs.Ui`, which took the place
  of the plugin's component of the same name and stopped the widget from
  loading. The plugin's component is now `BitwardenWheelScroll`, and
  scrolling keeps the panel's own rate. Reported, with the cause and the fix,
  by Henrik Bernhardt (@Henriklmao).
- **Moving through settings no longer shifts the text.** The selected
  category or setting kept its accent bar but also moved its text right;
  every row now leaves room for the bar, so only the bar moves.
- **The marketplace's security scan can read the plugin again.** It refuses
  any file over 512 KiB, and `Service.qml` had grown past that. The service is
  now `Service.qml` on top of `ServiceCore.qml`, with no change in behavior,
  and a test keeps every scanned file under the limit.
- **Theme colors are read the way Qt 6.12 expects.** The plugin's views now use
  `Commons.Color`, like Omarchy's built-in plugins, so Qt 6.12's own `Color`
  type cannot shadow the theme palette. This also clears the marketplace's
  `qt612-unqualified-color` warning.

## [1.13.2] - 2026-12-01

### Changed

- **zeroize 1.9.2.** The three helpers are rebuilt with zeroize 1.9.2 (from
  1.9.1), the crate that wipes secrets from their memory.
- **The README's comparison table no longer carries a dated claim** about
  when it was checked against Bitwarden's documentation.

### Fixed

- **A flaky helper test.** The vault helper's stand-in `wl-copy` now writes
  its arguments before the clipboard, so the test that reads both once the
  clipboard matches no longer sees stale arguments.
- **The dependency check passes again.** RUSTSEC-2026-0620 is recorded as
  an accepted exception: it affects an AVX-512 backend that the helpers'
  pinned stable toolchain never builds.

## [1.13.1] - 2026-11-18

### Added

- **A guide for reviewing the plugin, and one command to verify its
  helpers.** `REVIEWING.md` is for marketplace and security reviewers. It
  covers what the three bundled helpers do and what bounds them, how CI
  proves each binary in `bin/` is built from this source, and where each
  capability an automated scan flags lives (the helpers themselves, the
  dependency install through `sudo pacman`, and the build script's
  `sudo -n docker`), with why each exists. `scripts/verify-helpers.sh`
  checks `bin/SHA256SUMS` and every helper's build-provenance attestation,
  then rebuilds the helpers in the pinned image and compares them byte for
  byte. Release notes now say how to verify the attached helpers.

### Changed

- **CI runs the rebuild a reviewer would.** A new job runs
  `scripts/verify-helpers.sh --rebuild` from a plain runner on release
  branches and tags, so the path that re-enters the pinned image is tested,
  not just the in-image build. `scripts/build-agent.sh` no longer needs Rust
  on the host to re-enter the image. It works under rootful docker, and it
  explains instead of failing obscurely when run from a git worktree.
- **A bare release-branch cut no longer leaves canceled checks on master**,
  and the panel end-to-end job retries a stalled Arch archive download
  (from 2.0.0's branch, brought to this release). The panel tests job
  likewise retries an apt index update that a runner mirror rejects.

The helper binaries are byte-identical to 1.13.0.


## [1.13.0] - 2026-11-12

### Added

- **ARM64 (aarch64) Linux is supported out of the box**
  ([#150](https://github.com/Elevate08/qs-bitwarden-cli/issues/150)). The
  three helpers (vault, quick unlock, SSH agent) now ship for aarch64 as
  well as x86_64, in `bin/aarch64-linux/` beside `bin/x86_64-linux/`, and the
  panel picks the build for the machine's processor from `uname -m`. Before,
  an ARM laptop (Asahi Linux on Apple Silicon, for one) got only the x86_64
  helpers; with a `qemu-x86_64` binfmt handler registered they failed with
  "did not report a usable version" and the vault stayed locked for good.
  A machine neither build is for now says so ("not shipped for this
  machine's processor") instead, and a locally built helper still serves it.

  The aarch64 bytes are held to the same trust path as the x86_64 ones: CI
  builds them natively on an arm64 runner in the same digest-pinned
  multi-arch image, twice from different paths, and fails if the committed
  bytes differ from that build; the helper rebuild commits both
  architectures; and a release checks, runs and attests both, attaching them
  as `<name>-x86_64-linux` and `<name>-aarch64-linux` with an SBOM, a
  dependency tree and debug symbols for each. The helpers' tests run on
  aarch64 too. `scripts/build-agent.sh --arch aarch64` rebuilds them on any
  machine whose container runtime can run arm64 images.

## [1.12.0] - 2026-11-05

### Added

- **The unlock prompt is the plugin's own, drawn like Omarchy's**
  ([#131](https://github.com/Elevate08/qs-bitwarden-cli/issues/131)). The
  master password and PIN are typed into a card over the monitor that was
  focused when the prompt opened, drawn like the shell's own polkit prompt:
  the theme's `[polkit]` scrim over the monitor, no blur, a padlock and a
  masked field in the system font, the theme's colors, border and rounding,
  and a theme applied while it is open. Clicking the padlock shows what is
  typed and hides it again; submitting, canceling or opening it again masks
  it. Enter submits, Escape cancels, a wrong password or PIN shows the reason
  above the field, and it closes itself after two minutes as before.

  It is the pinentry, by default and with no other choice: the plugin runs
  `pinentry/omarchy-pinentry` from its own directory and never another
  program, so `pinentry-qt` is no longer used or needed, and a
  `pinentryProgram` (or `omarchyPinentry`) left in `shell.json` is ignored.
  It is a pinentry, not part of the panel: it speaks the pinentry protocol
  to the vault helper and starts a short-lived Quickshell of its own for
  each prompt, so what you type still goes only to the helper and never
  enters the shell, and both processes keep the helper's zero core-file
  limit (with Quickshell's crash handler off). The answer travels from the
  prompt to the frontend over a socket in a private directory under
  `$XDG_RUNTIME_DIR`, removed when the prompt ends. It needs `quickshell`,
  `node` (which `bw` already needs) and a Wayland display; where its check
  at start says it cannot run, the panel says so and offers its own field,
  as it did for a missing pinentry. "Type secrets in pinentry" is now "Type
  secrets in a separate prompt" (`usePinentry`, still on by default).
- **The vault syncs itself every 15 minutes** (`autoSyncMinutes`; `0` turns it off)
  ([#124](https://github.com/Elevate08/qs-bitwarden-cli/pull/124)). A vault
  on a self-hosted server that is not always reachable stayed as it was
  until you synced by hand after the server came back. **Settings → General
  → Automatically sync every** now syncs the open vault at the interval you
  choose, with the panel open or closed, and tries again at the same
  interval while the server is offline. It waits while you are editing, while
  another vault operation or an SSH approval is pending, and when the vault
  is about to auto-lock; it never unlocks the vault and never extends the
  auto-lock. A sync that fails keeps the vault you have and says so in the
  panel, without a desktop notification each time, and the next one that
  succeeds clears that notice. On by default, every 15 minutes.
- **The panel can type a login into another window for you** (opt-in,
  `autoTypeEnabled`)
  ([#119](https://github.com/Elevate08/qs-bitwarden-cli/pull/119)). With
  **Settings → General → Auto-type logins** on, <kbd>Ctrl</kbd>+<kbd>C</kbd>
  on the highlighted login (the first suggestion when the panel opens, from
  the search box too) or its row's new button copies the password as before and
  arms that login for 30 seconds; the `autoType` IPC, bound to a key of your
  choosing, then types its username, <kbd>Tab</kbd> and password into the
  focused window with `wtype`, once. It is off by default because of what it
  trades away: whatever window has focus when it types gets your password,
  and while a login is armed any program running as you can make it type,
  since the IPC cannot tell your keybinding from anything else that calls it.
  Turning it on asks you to confirm, and `wtype` is listed and installed only
  once it is on. The vault helper types the login itself, so the password
  never passes through the shell (without the helper it goes to `wtype` on
  its stdin), and it is never in an argument or environment variable. A
  username or password with a line break, tab or other control character in
  it is not typed, and nothing is typed while the panel, an SSH approval or
  pinentry has the keyboard, or while the screen is locked. The arm is
  dropped on lock, logout or account switch, and when the setting is turned
  off. The key that calls it can be set up from the settings screen: under
  the setting, the panel shows whether one is bound, suggests a free key
  combination and says which binding holds one that is taken, and
  **Register Keybinding** appends a commented `o.bind(...)` line to
  `~/.config/hypr/bindings.lua` and reloads Hyprland (**Remove Keybinding**
  takes out only that line again, and **Copy Line** is there for bindings
  kept elsewhere). The setup screen shows the key next to `wtype`. For a
  login with TOTP, its code is copied to the clipboard once the type has
  worked, as Enter copies it after a password (`autoCopyTotpSec` `0` turns
  both off).

### Changed

- **A release asks the Omarchy plugin marketplace to verify itself.** Once
  `publish-on-master.yml` takes a release out of draft, it opens the
  marketplace's "[Verify]: verify and publish a newer upstream commit" issue
  for the tagged commit, which until now was filed by hand after each
  release. It needs a `MARKETPLACE_ISSUE_TOKEN` repository secret (a classic
  token with the `public_repo` scope, the least that can open an issue on a
  public repository one does not own); without it the job says so and the
  issue is filed by hand as before. Prereleases are not sent, a tag that is
  no longer master's head is left to a human, and a request still open from
  an earlier release is moved to the new commit (the marketplace re-validates
  an edited issue) rather than duplicated, unless a maintainer has already
  approved it. The step runs no repository code.

### Security

- **Turning fingerprint unlock off now deletes the stored password.** The
  fingerprint's way in holds the stored password's encryption key in the
  clear (a fingerprint releases no secret), and that key was never changed:
  removing the way in left the same key sealing every later copy, so a
  program running as you that had read it while fingerprint unlock was on
  could still open the stored password after you turned it off, and after a
  password change. Turning fingerprint unlock off now deletes the stored
  password of every account whose copy had a fingerprint way in, so PIN and
  FIDO2 unlock for those accounts must be set up again; the next unlock with
  your master password stores it under a new key. Accounts without a
  fingerprint way in are left alone, and the settings screen, README and
  SECURITY.md say so. A key recovered by guessing the PIN from a copy still
  outlives a password change until the stored password is deleted (logging
  out does that too).
- **Auto-type no longer trusts a lock-screen reading it is not taking.** The
  check that keeps auto-type off the lock screen read a value the panel only
  polls while "Lock when the screen locks" is on (or the SSH agent is
  serving), so with that setting off it was never current. The lock state is
  now polled while a login is armed, a reading that is missing or stale
  refuses the type (the arm is kept for the next press), and a vault lock,
  logout, account switch or helper shutdown stops a type still in progress:
  the helper kills `wtype` and answers that it was stopped, and the panel
  does the same without the helper and ignores a late answer.
- **The pinentry script drops the account text from its environment before
  anything runs.** The plugin's own pinentry's `--check` started before the
  description and error were cleared from the environment, so that short-lived
  `node` carried the account email. They are cleared first now, and the typed
  PIN is counted in characters whatever the shell's locale.
- **The envelope job's output is scrubbed on lock with the other secret
  readers.** Without the vault helper, a quick-unlock verification leaves a
  fresh `bw` session key in that process's buffer for one event-loop turn; it
  is now on the list a lock wipes.
- **The quick-unlock tool fails closed on a method without its key.** A
  `--via` or `--auth` other than fingerprint with no key is a usage error
  instead of falling through to the fingerprint method. Nothing reaches that
  path today; it is now impossible by construction.
- **Documented limits.** SECURITY.md now lists what the IPC target lets any
  program running as you do (open, close, lock, sync, switch the active
  account, see which accounts exist, trigger an armed auto-type; never unlock,
  read an item or change a setting), and that the quick-unlock envelope keeps
  one data key for its life: a method turned off or a password change re-wraps
  the same key, so a program that could already open the envelope and kept the
  key can open later copies until every method is turned off and set up
  again. The helper's documentation notes that replies carrying a secret go
  through serde_json, whose buffers are not zeroed. CI's dependency gate
  installs cargo-deny 0.20.2 by recorded checksum instead of resolving the
  latest release.

### Fixed

- **A monitor that fell back to a private vault joins the shared one once it
  appears.** A shell slow to publish the service left each monitor with a
  vault of its own, so a lock on one monitor was not a lock on the others.
  A private host now keeps asking for the service, slowly; when it appears,
  the private vault is locked, its helpers retired, and the view moves to the
  shared vault.
- **An automatic sync no longer shows "Syncing..." in the header** or
  disables the sync button; only a sync you asked for does, and clicking
  sync during an automatic one takes it over as before.
- **The vault helper wipes the replies that carry a secret.** An item, a
  field, a TOTP code and a run's output were serialized through `serde_json`
  copies that were dropped unwiped; they are now built into a buffer sized
  up front and wiped once written. The vault `bw` prints is still parsed by
  `serde_json`, whose own buffers are not wiped (docs/vault-helper.md). The
  SSH agent's signing gate opens when keys are published rather than on
  `hello`, matching the key store's own check (no visible change), and the
  helper's slot counter no longer uses a deprecated atomic call.
- **Auto-type cannot stay "busy" without the helper.** The watchdog that
  gave up on a silent helper now covers the shell's own `bw get password`
  and `wtype` too, and kills a stuck one; its message says it timed out
  rather than blaming the helper.
- **A sync whose reload cannot run no longer stays "syncing" until a lock.**
  When the item read is blocked (`bw` or `jq` missing since the dependency
  probe), an automatic or manual sync now ends with the blocked message
  instead of leaving the header on "Syncing..." and refusing every later sync.
- **Locking while signed out shows no unlock form.** The `lock` IPC and a lost
  helper run the cleanup without switching an unauthenticated account to the
  locked screen, which asked for a master password `bw` would refuse.
- **Pinentry returns to a view that still exists.** If the monitor the panel
  was hidden from is unplugged during the prompt, the panel comes back on the
  focused monitor instead of touching the destroyed view.
- **The unlock prompt cleans up after a SIGKILL.** A prompt directory
  left under `$XDG_RUNTIME_DIR` by a kill it could not catch (its prompt.json
  names the pid that made it) is removed by the next run; a very long run of
  UTF-8 continuation bytes in an answer is split across `D` lines instead of
  truncated; a `SETDESC` with a malformed `%` escape is stripped of control
  characters like any other.
- **Clicking between an item row's buttons opens the item.** The row's click
  area passed a click anywhere over the button group down to the buttons, so
  a click in the gaps did nothing; only a click on a button is passed down.
- `scripts/repair-keyring.sh` says where it put the copy of the original
  keyring and to delete it once the keyring works again.

- **The buttons on a row in the item list do what they say**
  ([#119](https://github.com/Elevate08/qs-bitwarden-cli/pull/119)). The
  row's own click area was drawn over its copy buttons, so clicking one
  opened the item instead of copying. A click on the buttons now reaches
  them, and a click anywhere else on the row still opens the item.
- **Pinentry gets the keyboard when you open the panel on a locked vault**
  ([#132](https://github.com/Elevate08/qs-bitwarden-cli/issues/132)). The
  unlock screen opens pinentry by itself as soon as it shows, and it showed
  while the panel was still opening, before the plugin counted the panel as
  open. The panel was then never hidden for pinentry and kept the keyboard,
  so you had to Alt+Tab to pinentry before you could type. A panel that
  finishes opening while pinentry is asking is now hidden for it like one
  that was already open, and comes back once pinentry answers or is
  canceled. A panel that was closed when pinentry asked, as for the SSH
  unlock popup, still stays closed.

## [1.11.8] - 2026-10-26

### Security

- **A forwarded SSH agent no longer tells the remote host your key item
  names.** The agent listed each key with its vault item name as the comment,
  so with `ssh -A` any process on the remote host could run `ssh-add -l` and
  read the name of every SSH key in your vault, without a prompt. Connections
  OpenSSH marks as forwarded (or whose bind the helper refused) now list their
  keys with an empty comment; local connections still show the names.
- **Your account email, user id and server no longer show in other local
  users' process lists.** The pinentry prompt's "Unlock Bitwarden for
  <email>" was an argument to the script that runs pinentry, the quick-unlock
  tool took the account's user id and server URL as `--account-id` and
  `--server` on every PIN, fingerprint or security-key unlock, and
  remembering a two-step login method wrote every remembered email into the
  arguments of `omarchy bar set`, all readable from `/proc`. The prompt text
  and the account now travel in the environment, which only you can read, and
  the two-step map is keyed by a SHA-256 of the email, so neither its
  arguments nor `shell.json` hold the address in plain text; an older map is
  read as it is and rewritten on the next login. The hash is not keyed, so
  anyone who can read those arguments or `shell.json` and guesses the address
  can confirm it with one hash, and see which two-step method it uses.
  `bw login` and `bw config server` still take the email and server as
  arguments, since `bw` reads them no other way; SECURITY.md now says so, and
  that a link you open is given to the browser the same way.
- **A release no longer runs the bundled helpers beside its write token.**
  The release job ran each helper's `--self-test` with the token that
  publishes the release and signs its attestation still in reach, so a
  compromised dependency built into a helper could have used it. The helpers
  now run in a separate read-only job first, checkouts no longer keep the
  token, the report tools are pinned to exact versions, and CI no longer
  rebuilds and commits helpers by itself unless every Rust change in the
  pull request is plain source under a helper's `src/`: a `Cargo.toml`,
  `Cargo.lock` or `rust-toolchain` file at any depth (the repository root
  included, which Cargo also reads), a `.cargo` config, a `build.rs`, the
  build script or any other file in a helper's directory now leaves the
  rebuild to a person.

### Fixed

- **Dismissing the SSH unlock popup no longer leaves the vault's real state
  unseen.** When you submitted a PIN or fingerprint while the
  plugin was still busy setting up, the `bw status` result that arrived
  meanwhile was held back until the unlock finished. If the popup was then
  dismissed or timed out before the unlock got to run, nothing asked again,
  so a vault that had been unlocked elsewhere, logged out or had its
  remembered session rejected kept showing the old state. Canceling the
  unlock now runs the held-back check once nothing else is in flight.
- **A correct PIN or fingerprint unlock is no longer silently lost when the
  panel's startup checks land during it**
  ([#110](https://github.com/Elevate08/qs-bitwarden-cli/issues/110)). The
  `bw status` and remembered-session checks that run when the panel opens
  could arrive while the PIN or fingerprint was being opened, cancel it
  without a word and leave the next PIN ignored until the panel was closed,
  so it took several tries. Those checks now wait for a quick unlock to
  finish (and run again afterwards), a remembered session is no longer
  counted as confirmed before `bw status` agrees, and an unlock that is
  dropped anyway says "try again" and frees the next attempt. A password that
  never reached `bw` is now reported as not delivered instead of as an
  invalid master password.
- **The notice that the vault helper stopped stays on screen.** When the
  helper exits and the vault locks, an SSH approval that was waiting at the
  time is canceled a moment later, and closing it cleared the panel's
  message, so the reason for the lock could vanish before you saw it. A
  delayed status probe or background refresh also keeps this notice until
  you reopen the panel or start another unlock, and a sign-in from the
  terminal that unlocks the vault clears it.
- **A wrong PIN no longer hides a logout or unlock that happened
  elsewhere.** If the vault was logged out or unlocked somewhere else while a
  PIN unlock was running, a wrong PIN dropped the status check that had been
  held back for it, so the panel kept showing the PIN prompt (and could keep
  spinning) with the real state unseen. The check now runs again once the PIN
  attempt is over.
- **Unlocking another way while a PIN or fingerprint was being opened no
  longer leaves the panel unable to notice the vault's state.** If a FIDO
  key touch or a typed password unlocked the vault while both a PIN and a
  fingerprint were waiting to open, the leftover PIN attempt was never
  cleared, and the panel then ignored every later vault status check until
  it was closed. Each quick unlock now clears its own leftovers when it is
  dropped, whatever the other method is doing.
- **Enter saves a new or edited item again.** Since 1.11.5 the item form's
  text fields kept Enter to themselves, so pressing it in the name, username
  or any other unmasked field did nothing and saving meant scrolling down to
  the Save button. Enter (Return or keypad Enter) in any field now saves,
  with the button's checks, except in the new-folder and custom-field label
  boxes, where it still adds the folder or field.
- **The password generator remembers its options.** Length, character sets,
  minimum numbers and special characters, and the passphrase options went
  back to the defaults every time the shell restarted. They are now saved to
  the plugin's entry in `shell.json` (`generatorOptions`) shortly after each
  change and restored when the generator opens; a value that is missing or
  out of range uses its default. Only the options are saved, never a
  generated password.

### Changed

- The helpers are rebuilt with `serde_json` 1.0.154 and, for the SSH agent,
  `tokio` 1.53.3, both upstream bug-fix releases.

## [1.11.7] - 2026-10-14

### Security

- **Exporting SSH public keys no longer shows their item names to other
  local users.** With the SSH agent on, each key load writes one `.pub` file
  per key, named after its vault item, and the script that wrote and pruned
  them passed those names to `mv`, `basename` and `rm` as arguments, which
  any local user can read from `/proc`. Clearing the files on logout did the
  same through `rm`. The names now reach a short Node step on standard input,
  which writes, renames and prunes the files itself, and clearing matches
  them with `find`, so no process's arguments hold them.

### Fixed

- **Installing the Bitwarden CLI works when another Node.js package is
  installed** ([#101](https://github.com/Elevate08/qs-bitwarden-cli/issues/101)).
  Arch's `bitwarden-cli` needs `nodejs-lts-jod`, which conflicts with
  `nodejs` -- installed, for one, alongside Zed -- and Omarchy's installer
  runs pacman with `--noconfirm`, which declines the swap, so the install
  failed every time. The setup screen now spots the conflict, says what will
  be replaced and how to keep it instead, and installs with pacman itself in
  Omarchy's floating terminal, so pacman can ask you. Without a conflict
  nothing changes.

## [1.11.6] - 2026-10-12

### Security

- **Saving an attachment no longer shows its file name to other local
  users.** The decrypted name was written into the download script's
  `bash -c` arguments, which any local user can read from `/proc` for the
  whole transfer, with or without the vault helper. It now travels in the
  process environment, which only you can read, and the final name is claimed
  by a short Node step that reads it from there, so no process's arguments
  hold it.
- **Opening a saved attachment no longer shows its file name to other local
  users either.** `xdg-open`, and the app it starts, were given the saved
  path as an argument for as long as the app stayed open. The app now gets a
  neutral link, `attachment.<ext>`, in a private directory under
  `$XDG_RUNTIME_DIR`, so it shows that name rather than the original. The
  link is opened with `gio open`, which works out the file type itself;
  `xdg-open` is used only where `gio` is missing, and while it works out the
  type it briefly runs `file` with the real path.

### Changed

- On a download folder without hard links (some removable or FUSE
  filesystems), a save that fails or is canceled partway can now leave an
  empty file under the name it claimed, and says so. The name is claimed
  before the bytes are copied in, since the move that used to place the file
  took its name as an argument; deleting the name afterwards could remove a
  different file that had taken its place.

## [1.11.5] - 2026-10-12

### Security

- **Another program's clipboard can no longer stall or exhaust the shell
  through the panel's fields.** Under Qt 6.12.0, every editable text input
  reads the whole Wayland clipboard on each clipboard change, in the shell's
  GUI thread and with no size limit. The panel's text and number fields no
  longer use one. Paste runs outside the shell instead: text only, capped at
  64 KiB and three seconds, and stopped, with its whole process group, when
  the field closes. Number fields do not paste.

### Changed

- With `pinentryProgram` unset, the plugin now runs `pinentry-qt` when it is
  runnable and falls back to `pinentry` from `PATH` otherwise. `pinentry` on
  Arch picks `pinentry-gnome3`, which has no show/hide control and types into
  `gcr-prompter`, outside the vault helper's core-dump protection. The choice
  is made each time pinentry runs. An explicit `pinentryProgram`, including
  `pinentry`, is used exactly as given.
- The helpers are rebuilt with `zeroize` 1.9.1 and, for the SSH agent,
  `tokio` 1.53.2, both upstream bug-fix releases.

## [1.11.4] - 2026-10-09

### Security

- **The two-step login code no longer reaches `bw`'s command line.** It was
  passed as `--code`, and `bw` kept it there while deriving the key and
  logging in, so another local user could read it from `/proc/<pid>/cmdline`.
  A preload, `bw-login-code.js`, now hands the code to `bw` in memory. A
  standalone `bw` binary ignores the preload, so the panel asks you to finish
  that login in the terminal instead of exposing the code.

## [1.11.3] - 2026-10-08

### Security

Fixes for [GHSA-6qjw-gmvg-7hvw](https://github.com/Elevate08/qs-bitwarden-cli/security/advisories/GHSA-6qjw-gmvg-7hvw),
reported by Nicolas Falesy (@nicolasfalesy). Secrets the shell itself had held
could be in its core dump. Four kills of the vault helper, or one kill of its
check as the shell started, moved the vault into the shell.

- **Opening an item no longer loads its secrets into the shell.** A value is
  fetched from the vault helper only when you reveal it, and copies go from
  the helper to the clipboard. Notes are hidden until you show them. A value
  you revealed can stay in the shell's memory after you hide it.
- **The master password and PIN for unlocking, and the reprompt's password,
  are typed into `pinentry`** when it is installed. It runs under the vault
  helper, so what you type does not reach the shell. If pinentry fails or is
  stopped, the panel says so and the next attempt opens it again. Its own
  field is used only when you pick "Type it here instead", so another program
  cannot switch pinentry off by killing it. Pinentry closes after two minutes
  without an answer. Turn it off with `usePinentry`.
  - While the vault helper is starting, restarting or left stopped, the
    unlock screen and the reprompt wait for it instead of offering the
    panel's own field, which four kills of the helper used to bring up.
  - A killed check for pinentry no longer counts as pinentry missing.
  - Opening the panel while pinentry asks for a reprompt no longer leaves the
    question stuck on "Checking...".
  - An answer pinentry gave just as it was canceled is forgotten by the
    vault helper too.
  - Unlock fields that are not shown no longer take keys sent to them.
  - A helper that never answers `hello` is stopped after ten seconds, with
    a retry banner. A late answer cannot activate the stopped helper.
    A requested retry waits for the old process to exit before checking again.
  - Abandoned quick-unlock answers are forgotten, and queued authentication
    opens cannot run after a lock or account change.
    Closing and reopening during a legacy PIN attempt keeps its held-password
    capture owned by that attempt until the process exits.
    Dismissing or expiring the SSH unlock popup also waits for that exit, so
    a second submission cannot rename the capture or charge a failed PIN attempt.
  - Failed removal of a legacy quick-unlock entry is surfaced and retried
    at most three times; an absent entry counts as already removed.
  - Leaving an account settles canceled cleanup so returning can retry.
    Reenabling a method invalidates its old purges and their callbacks, so
    an obsolete retry cannot remove a newly added wrap. Failed or killed
    envelope lookups cannot be mistaken for an absent envelope.
- **A vault helper that keeps stopping leaves the vault locked.** It used to
  fall back to holding the vault in the shell. The restart count also clears
  once the helper has stayed up for a minute.
- **A vault helper that cannot be used when the shell starts leaves the vault
  locked**, with a banner that offers to check again. It used to hold the
  vault in the shell, and killing the check was enough to cause that. Set
  `allowVaultWithoutHelper` to `true` in `shell.json` for the old behavior,
  on a platform the helper is not built for.
- **The master password a PIN, fingerprint or FIDO2 unlock recovers is
  forgotten once the unlock is done**, instead of at the next lock.
- **A disabled quick-unlock method's legacy keyring entry is removed** even
  when it has no envelope entry.

- **Locking the vault outside the panel locks the SSH agent.** When the vault
  helper stopped, or `bw lock` or `bw logout` ran in a terminal, the panel
  showed the vault locked but the SSH agent kept its keys. It is now locked
  (or logged out) as the lock button does. A stopped helper also clears the
  remembered session, the clipboard copy and the item list.
- **SSH approvals match the request shown.** With several requests held while
  the vault was locked, an approval could apply to a different program's
  request than the one on screen.
- **A `bw` command that finishes after a lock is discarded.** Its session key,
  password or item list was kept by the vault helper.
- **Search skips the notes of items that ask for the master password.**
  Matching on them showed whether a protected note contained a search term.
- **The SSH approval prompt escapes hidden characters** (control,
  right-to-left and zero-width characters) in program paths and key names,
  and long paths keep their end visible.
- **The SSH agent rechecks the client program before each signature.** A
  connection whose program has changed is closed.
- **SSH keys are passed to the agent base64-encoded**, so decoding them leaves
  fewer copies in memory.
- **Deleted items are removed from the vault helper.**
- **Secret entry fields opt out of predictive text and input methods.**
- **Links containing spaces or control characters are not opened.**

### Fixed

- **A vault helper that stops during a status check no longer signs you
  out.**
- **SSH keys load on the first try after logging out and back in.**
- **Output over the vault helper's 24 MiB limit is reported as a failure**
  instead of being passed on with parts missing.
- **The vault helper refuses duplicate run ids** and limits background
  commands.
- **otpauth parameters need two hex digits after `%`**, so `%+f` is refused.
- **A wrong master password says so** with bw 2026.2, which reports it as
  "The provided key is not the expected type" after a logged decryption
  error; the panel showed that text as it was.
- **A vault helper that cannot be located is reported at once** instead of
  leaving every command waiting with no message.

### Documentation

- Neither helper locks its memory, so secrets can reach swap; encrypted swap
  or zram avoids that.
- The vault helper does not protect against code running in the shell, and
  the master-password reprompt is checked by the panel.
- What the shell has shown or you typed into it can stay in its memory after
  it is cleared, and so be in a shell core dump. That includes the email
  login, quick-unlock setup (its master password and new PIN), item forms,
  and the master password or PIN when pinentry is not used. The plugin leaves
  the shell's core dumps on: lowering the limit would also turn them off for
  every other shell plugin and every app started from the launcher.
- `pinentry-gnome3` hands the prompt to `gcr-prompter`, which D-Bus starts
  outside the vault helper, so the helper's zero core-file limit does not
  cover what is typed there. A pinentry that draws its own prompt (such as
  `pinentry-qt`) is covered.

## [1.11.2] - 2026-09-29

### Security

Fixes for [GHSA-wrwr-vr5r-56hv](https://github.com/Elevate08/qs-bitwarden-cli/security/advisories/GHSA-wrwr-vr5r-56hv),
reported by Nicolas Falesy (@nicolasfalesy), with fixes he contributed.

- **A shell crash no longer writes your open vault to disk.** The session key
  and every item's secrets are now held by a new helper,
  `qs-bitwarden-vault`, which turns its own core dumps off and cannot be
  attached to; the shell holds names, usernames and websites, and only the
  item you open. Copies go from the helper to the clipboard, and TOTP codes
  and search are answered there. The shell's own crash dumps are unchanged.
  If the helper is unavailable the panel works as before and says crash
  protection is off. See [docs/vault-helper.md](docs/vault-helper.md).
- **The SSH agent treats a refused session bind as forwarded.** A server
  could make its bind unreadable and have its relayed requests treated as
  local, so a live grant answered them without asking. Any refused bind now
  marks the connection as forwarded: it always asks, and can neither open
  nor use a grant.
- **SSH approval and unlock cards ignore keys for their first 800 ms.** A card
  that appeared while you were typing could be approved by Tab and Enter.
- **PIN guessing is described honestly, and new PINs need six digits.** A
  program running as you can unseal the stored item and try PINs offline on
  every core; the five-try limit only applies to the panel's own screen. The
  README and settings now give measured offline times, new PIN wraps cannot
  use a cheaper Argon2 cost, and a PIN set earlier still works.
- **Bitwarden's master password re-prompt is honored** for logins, cards and
  identities, before a secret is shown, copied or edited.
- **Turning a quick-unlock method off removes it from every account**, and one
  turned off in `shell.json` while the shell was stopped is removed at the next
  start.
- **The clipboard clear survives a shell restart, and a lock clears only a
  copy the panel made**, not something you copied since.
- **The password generator's `bw serve` listens on a private socket** instead
  of a loopback port other users on the machine could reach.
- **Suspend waits for `bw lock` to finish**, and a failed lock or keyring clear
  is retried and reported.
- **Turning "remember session" off removes the stored session at once.**
- **A lock also forgets the old master password held for a re-seal, and a
  refused save's form**, which could be reopened into another account.
- **Masked values no longer show their length.**
- **Learned suggestions learn a window title's words only from "Suggest
  here"**, so a look-alike title cannot borrow a real site's login, and they
  keep saving past 128 KiB.
- **The SSH agent recovers from a key load that arrived after its reader
  had gone**, which had left signing dead until the helper restarted.

### Fixed

- **Saving an item changes only what you edited.** An unchanged save or a
  rename used to trim a password's edge spaces, keep only the first website
  and reset its match rule.
- **The search box clears when the panel closes**, and after Escape or the
  clear button a later clear (closing the panel, a lock) empties it too.

### Changed

- **The vault opens faster.** `bw` prints its answer and then idles about two
  seconds before it exits, and the panel waited on every one of those exits.
  A small preload (`bw-fast-exit.js`, given to `bw` alone through
  `NODE_OPTIONS`, after any options of your own) lets it exit once it has
  answered, so each vault read, copy and sync is 1.4-2 s sooner, with the same
  output. On top of that, the first reads no longer wait on each other: with a
  session remembered in the keyring, the item list loads alongside the status
  check, and folders and organizations load with the list rather than after
  it. Nothing shows, and the SSH agent gets no keys, until the status has
  confirmed the vault is unlocked. On the machine it was measured on, the list
  was ready about 4 s after a shell restart instead of about 7.5 s, and about
  3 s after a fingerprint unlock.
- **TOTP codes appear instantly.** They are computed from the item's key (by
  the vault helper, or the panel if the helper is unavailable), the same way
  the Bitwarden SDK does, instead of starting `bw get totp` (about 3 s) for
  each one. A key the panel does not
  read exactly like the SDK (SHA-512, 0 or 10 digits, an unusual `otpauth://`
  link) is still read by `bw`.
- **Opening the panel no longer starts `bw -v`.** The setup check ran it on
  every open, costing about a second of Node start-up before the status check
  on the first open, and competing with the unlock prewarm on a locked one.
  The version is now read once, alongside the status check, and again only
  when the `bw` binary changes, as after an upgrade.
- **CI builds every helper twice instead of four times.** One pass
  (`scripts/build-agent.sh --ci`) builds twice from different paths, compares
  the first build with the committed binaries, and writes it as the candidate;
  the lint and test gates share one build directory across the three helpers.

## [1.11.1] - 2026-09-25

### Fixed

- **The sealed quick-unlock secret is stored on one line.** `systemd-creds`
  wraps what it seals at 79 columns, and Omarchy's passwordless default
  keyring is a text file that gnome-keyring writes a secret into verbatim.
  The line breaks made gnome-keyring refuse the whole default collection
  after the next login ("keyring was in an invalid or unrecognized format"),
  so every app's saved secrets vanished and apps asked for a new keyring. The
  envelope is now written without them, and the first start after updating
  repairs what an earlier build stored. An envelope the keyring still serves
  is stored again on one line, before the next login can trip on it. A
  default keyring file gnome-keyring has already refused has the envelope
  joined back onto one line in place, with the original kept beside it, and a
  notification asks for a restart to get the collection back. Quick
  unlock carries on with nothing to set up again. `scripts/repair-keyring.sh`
  does the file repair by hand, and `--check` reports without changing
  anything.

## [1.11.0] - 2026-09-24

### Added

- **Several accounts at once.** The panel holds up to ten Bitwarden accounts
  side by side. **Add Account** signs another one in without signing the
  first out, and **Switch Account** (on the locked screen, and the account
  button in the header) moves between them. Each account keeps its own
  sign-in and its own PIN, fingerprint and FIDO2 unlock, so switching never
  means a master password, a two-step code or setting quick unlock up again.
  The same finger or key unlocks every account; nothing is re-enrolled.
  Only one account is unlocked at a time: switching locks the one being left,
  drops its items from memory and tells the SSH agent the account changed.

  `bw` keeps one account per data directory, so each account added beside the
  first gets a private one under `~/.local/share/qs-bitwarden-cli/accounts/`,
  given to `bw` in `BITWARDENCLI_APPDATA_DIR`, and its keyring entries are
  named with its slot (`unlock_envelope@<slot>`). The first account stays in
  `bw`'s own directory under the names it always had, so upgrading changes
  nothing for it and a terminal `bw` still sees it. The IPC target gains
  `accounts` and `switchAccount <email>`.

### Fixed

- **Approving for a program also answers the requests already queued from
  it.** Three `ssh -T git@github.com` at once queued three prompts, and
  approving the first "for this program" left the other two waiting to be
  approved one by one: the helper only consulted a grant for requests that
  arrived after it. It now also settles the queued ones the new grant covers
  -- same program, key, kind of signature and server, the same rule a new
  request meets -- and anything else stays queued.

- **A logout right after a sign-in no longer hangs on "Finishing logout".**
  The keyring sweep waits for any write still running, and the write's own
  exit asked for the sweep while it still read as running, so the sweep was
  deferred with nothing left to ask again. It is now retried until it runs.

- **Keyring work still running when you switch accounts finishes for the
  account it started for.** Switching the moment an account unlocked could
  leave its remembered session in the keyring (its cleanup ran against the
  account switched to), drop a pending learned-suggestions write into the
  other account's file, or, on an upgrade from 1.10 or earlier, report the
  first account's old PIN or fingerprint entry as the new one's. After a
  switch from an unlocked account, the new account's learned suggestions now
  load too. Work that found its process busy is asked again by a timer rather
  than from the process's own exit, where it could still read as running.

### Changed

- **Log Out signs out of the account on screen only.** It used to clear every
  keyring entry the plugin had written; it now clears that account's entries,
  learned suggestions and data directory, and moves to the next account. The
  locked screen's **Switch / Log Out** is now two buttons, **Switch Account**
  (or **Add Account** with one account) and **Log Out**.

- **Every unlock method is one click away.** The locked screen (and the SSH
  unlock popup) used to show one method at a time, with a "Use ... instead"
  button to step through the others. Every method that is turned on and
  usable now sits in one row, a column each -- FIDO2 key, fingerprint, PIN,
  master password -- with the current one highlighted. A method turned off
  in settings is not shown, and with only the master password there is no
  row at all. The title follows the method picked ("Enter PIN" for the PIN).

- **The SSH approval prompt's decisions sit in one row.** Deny, Deny all,
  Approve once and the time-boxed approval (now labeled "Approve 2m", with
  the full wording in its tooltip) are tiles in a single row, like the
  unlock methods, instead of wrapping onto a second line. Deny is still
  first and still takes the keyboard focus. Deny, and Not now on the SSH
  unlock prompt, show a plain X, with the Esc hint moved to their tooltip.

- **Fingerprint and FIDO2 unlock are forgotten only from settings.** The
  locked screen's **Forget Fingerprint** and **Forget FIDO2 Key** buttons, and
  their copies on the settings screen, are gone: turning **Unlock with
  fingerprint** or **Unlock with FIDO2 key** off is the one way to remove it,
  as it already was for the PIN.

- **Learned suggestions are kept per account**, in
  `associations@<slot>.json` for an account added beside the first.

- **Remove Plugin Data also removes the accounts added in the panel**, whose
  sign-ins live in the plugin's data directory. `bw`'s own sign-in is left
  alone, as before.

## [1.10.1] - 2026-09-23

### Security

- **A login grant covers one server.** A grant for SSH logins as `git`
  covered `git` on every server for its window, and the prompt never said
  which server a login was for. The helper now reads the server host key from
  OpenSSH's `session-bind@openssh.com` (and from host-bound logins, which must
  agree with it), shows its `SHA256:` fingerprint in the prompt and under
  **ACTIVE APPROVALS**, and scopes the grant to it. A client that reports no
  server gets a prompt saying so. The fingerprint is what the SSH client
  reported; the helper does not verify the server's signature on the bind.

- **Suggestions say they come from the window title.** A page writes its own
  title, so a phishing page titled `github.com` was offered your GitHub login
  under a "Suggested for github.com" banner that read like a verified
  address. The banner now reads "Matches window title", and the README says
  suggestions are no defense against a look-alike site.

- **The public-key export refuses a symlinked parent.** Only the final `ssh`
  directory was checked, so a symlinked `~/.local/share/qs-bitwarden-cli`
  made export and clear write and delete `*.pub` files elsewhere. Both
  directories the plugin owns are now refused if they are symlinks.

- **No private key is committed.** The screenshot fixture carried a throwaway
  Ed25519 private key. `demo/capture.sh` now generates one per run and
  deletes it afterwards; the old key remains in history and was never used
  for anything but screenshots.

- **CI's helper-commit gate comes from the base branch.** The eligibility
  script ran from the pull request's own checkout, so a pull request could
  change the rule that decides whether CI commits its binaries. Both
  workflows now run the base branch's copy, and anything that stops it
  running counts as "not eligible".

- **A signing grant covers one kind of signature.** Approving a program for a
  window used to cover any signature that program asked for with that key, so
  approving `ssh-keygen` for Git's commit signatures also let anything the
  helper attributed to `ssh-keygen` log in to a server as you. The helper now
  reads what it is asked to sign and scopes the grant to it: SSHSIG signatures
  in one namespace (`git` for commits and tags), or SSH logins as one user.
  Anything else is approved once and never for a window. The prompt and
  **ACTIVE APPROVALS** say which kind a request or grant is.

- **Forwarded requests are recognized, and never granted.** The helper refused
  OpenSSH's `session-bind@openssh.com`, so it could not tell a remote host's
  forwarded request from your own `ssh` -- and a grant for `/usr/bin/ssh`
  answered both, letting the far end of an `ssh -A` session sign without a
  prompt for as long as the grant ran. Binds are now read, a forwarded request
  is labeled in the prompt, and it can neither open a grant nor use one. The
  documentation said forwarded requests were already labeled; they were not.

- **Quick unlock keeps your master password once, encrypted.** Fingerprint and
  FIDO2 unlock each kept a plaintext copy of the master password in the login
  keyring, readable by any program running as you, and PIN unlock kept a third
  copy under AES-CBC with a PBKDF2-derived key and no MAC -- a 6-digit PIN
  space fell to one GPU in about a minute, and about 1 in 256 wrong PINs
  "decrypted". Now there is one keyring item: the password encrypted with
  XChaCha20-Poly1305 under a random key, sealed to this machine and user with
  `systemd-creds --user`, and bound to your Bitwarden account. It is written
  the first time `bw` accepts a password you typed. Each method adds its own
  way to the key, and none stores the password:
  - **PIN**: Argon2id (256 MiB, 4 passes) from the OS `argon2` tool -- about
    0.75 s of one CPU core per guess, on this machine only. A wrong PIN
    always fails. PIN rules are unchanged; the weak-PIN warning now gives
    real numbers.
  - **FIDO2**: the key's `hmac-secret` for the credential Omarchy already
    registered through pam-u2f, so nobody re-enrolls. The key refuses to
    produce it without a touch, so unlocking now needs the key itself. The
    plugin's PAM stack is gone.
  - **Fingerprint**: a finger releases no secret, so its way in is protected
    by the machine seal alone -- still better than plaintext, and the settings
    screen says plainly that with it on the stored password is only as safe
    as fingerprint unlock.

  Turning a method on asks for your master password as a check against the
  stored one; a wrong one is refused and nothing typed there is stored. A
  master password changed elsewhere re-seals the stored copy at the next
  unlock with the new one, keeping every method. Upgrading needs nothing: the
  old entries move in as each method is next used and are deleted once the
  new copy opens. The encryption runs in a new helper,
  `qs-bitwarden-unlock-key`, built, checked, attested and shipped like the
  SSH helper; without it quick unlock is unavailable and the master password
  still works.

### Fixed

- **No unlock before the vault status is known.** For a few seconds after the
  shell starts the lock screen is still checking the vault, and a master
  password submitted then failed with "Could not deliver the password", while a
  PIN was silently discarded. The Unlock button now says it is checking and
  waits; what you type is kept.
- **Removing the plugin with the SSH agent on leaves no runtime files.** The
  helper is killed rather than shut down in that case, so its socket, FIFO and
  lock stayed in `$XDG_RUNTIME_DIR` until logout. The panel now removes them
  once the helper's lock is free.
- **Quick-unlock descriptions match the envelope.** The FIDO2 setup screen,
  the settings rows and the Forget buttons still described the master password
  as kept as-is in the login keyring; they now describe the encrypted copy.

### Dependencies

- **`rustix` 1.1.4 -> 1.1.5** in both helpers (`agent/`, `unlock-key/`), the
  crate behind their core-dump and no-debugger hardening and runtime-file
  handling. Reviewed against upstream's release commit: timeout rounding,
  `Debug` output and test-macro changes, and an unstable module renamed
  behind a feature neither helper enables. Both helpers are rebuilt with it.

## [1.10.0] - 2026-09-17

### Added

- **The fingerprint option steps aside when the laptop lid is closed.** The
  reader sits on the laptop body, so with the lid shut -- clamshell mode, or a
  lid simply closed on a docked machine -- the locked screen hides **Unlock with
  Fingerprint**, the SSH prompt hides it too, and the reader is not armed on
  open. Nothing is forgotten: the stored password and the settings toggle are
  untouched, and the option is back when the lid opens. Omarchy's own detector
  (`omarchy-hw-laptop-closed`) decides, so a machine with no lid never reports
  one; a FIDO2 key on a cable is unaffected.

- **Unlock with a FIDO2 key** (opt-in, `fidoUnlock`). A YubiKey or any other
  FIDO2 authenticator can now unlock the vault, beside the fingerprint reader
  and the PIN. It reuses the registration `omarchy setup security fido2` writes
  to `/etc/fido2/fido2` -- the same one the system's own authentication prompts
  already use --
  and verifies the key through a PAM stack shipped inside the plugin and loaded
  from the plugin's own directory (Quickshell's `configDirectory`), so enabling
  it needs no privileged change to `/etc/pam.d`. Like fingerprint unlock, the
  master password is kept in the OS login keyring behind the verified touch,
  under its own `account=fido_password` entry; the trade-off is the same and is
  documented alongside the fingerprint's. When both are set up, the key is armed
  on lock if one is plugged in and the reader otherwise.

  The lock screen offers the key first when one is plugged in, and arms it
  wherever it is offered -- including a lock taken with the panel already open,
  which used to arm the reader instead and send the touch to the focused
  password field. Readiness is probed on startup rather than only when the
  setting changes, so a key present at login is offered without a visit to
  settings. Exactly one gate is ever armed, and a method that stops being
  offered -- a key unplugged, a lid shut -- takes its device with it.

  A key holds an abandoned request until its own presence timeout, and nothing
  on the host can cancel it, so closing the panel no longer abandons one: the
  conversation is kept, a touch with no panel up is discarded rather than
  opening the vault, and reopening adopts the request instead of asking a busy
  authenticator for a second one.

### Fixed

- **The SSH agent no longer dies after loading 17 or more keys.** Public-key
  announcements filled a 16-slot control channel on a runtime that could not
  drain it mid-loop, so a successful load of a larger vault took the helper
  down and dropped `SSH_AUTH_SOCK`. The channel is now sized for the largest
  burst one load can produce: a full 128-key vault plus every held sign
  request released at once.
- **A bad key-load payload no longer kills the helper.** A timeout, truncated
  JSON, or nonce mismatch now locks and keeps serving instead of leaving
  clients with a dead socket, and the panel retries the load once.
- **Secret fields stay attached to the vault after a sync.** Syncing a field
  wrote a plain value into its `text`, which detached it from the property
  behind it for good, so a later clear that skipped a sync could leave stale
  text on screen. Syncs now re-point each field at the vault instead of
  copying a value. The unlock, PIN, item-form, and Send fields get the same
  sync as the login form.
- **The panel lock screen's password eye resets when the screen hides**, so
  relocking no longer shows a revealed master password field. The SSH unlock
  popup already did this.
- **An SSH identity listing no longer leaves its prompt on screen** after the
  unlock that answered it. The panel keeps a released prompt open because a
  released signing request comes straight back as an approval; a listing is
  simply answered, and its prompt now closes with the keys it returned.
- **A failed save's Reopen action no longer treats the item name as HTML**, and
  the notice no longer overflows when that button is shown.
- **The SSH unlock popup now shows why a stored PIN was rejected**, matching
  the panel lock screen. Those two UIs share one form so they cannot drift
  again.
- **A generic login error from `bw` is sanitized** before it is drawn, the
  same way device-verification errors already were.
- **An SSH identity listing waiting on unlock-on-demand is withdrawn** when
  every waiting client disconnects, instead of leaving the prompt up for the
  full deadline.

### Changed

- **The lock screen offers one unlock method at a time.** Fingerprint leads
  when it is enrolled, then a configured PIN, then the master password, and a
  button moves to the next one that is set up. PIN and password share a single
  **Unlock Vault** button; fingerprint asks for a finger and nothing else. Too
  many PIN attempts clears the PIN, so that screen hands over on its own, and a
  rejected PIN or an unreadable finger keeps its reason on the screen that
  follows. The panel and the SSH popup share the form, so both behave alike.
- **The fingerprint prompt says what is happening.** The button reads
  "Waiting for fingerprint...", then "Unlocking..." once the finger is read
  rather than inviting another touch, and the glyph and message hold the accent
  color for the whole attempt. The touch prompt no longer follows you to the
  PIN or password screen.
- **The SSH unlock popup is shorter**: one line naming the key and the process
  asking, without restating that the vault is locked or that signing is
  approved separately.
- The SSH helper's protocol unit tests no longer expose a signing path on the
  production library surface.
## [1.9.0] - 2026-09-14

### Added

- **Custom fields are shown and can be edited.** An item's custom fields were
  parsed but never drawn, so they could only be seen with `bw get item`. They
  now appear on the detail screen -- hidden fields masked and revealed one at a
  time, linked fields showing the value they point at -- and the item form can
  add, rename, edit and delete text, hidden, boolean and linked fields. Types,
  link targets, order and boolean values are written back the way Bitwarden's
  own clients write them, so an item edited here still autofills in the browser
  extension. A linked field whose target is empty is not shown on the detail
  screen. (#34, closes #31)

### Fixed

- **The first unlock after a reboot no longer fails with "Could not deliver the
  password".** The password writer gave up at once if the plugin's runtime
  directory did not exist yet, and after a reboot it usually started before the
  reader had created it. It now waits for the directory and the FIFO together,
  within the same two-second window. Setups where the SSH agent had already
  created the directory never saw this. (#35)
- **Opening a locked vault focuses the PIN field when PIN unlock is set up**,
  rather than the master password field. (#33, closes #32)
- **Reloading the plugin no longer leaves suspend monitors behind.** Each reload
  orphaned the previous monitor's `systemd-inhibit`, `gdbus` and `sed`, and they
  accumulated for the life of the session. The monitor now runs in its own
  process group and is torn down with it. Needs `setsid` (util-linux). Monitors
  already orphaned by an earlier version are cleared by a reboot, and the fix
  takes effect after a full shell restart rather than a plugin reload. (#29)
- **Several monitors now share one vault.** Omarchy draws its bar once per
  monitor, and every copy of the widget used to run a vault of its own: its own
  session, lock timers, IPC handler and SSH agent supervisor. Unlocking on one
  monitor left the others locked, and the copies raced for the SSH agent's
  socket -- the loser reported that the helper "keeps failing to start" while
  the winner served it fine. The vault now lives in a service the shell loads
  once, and each monitor's widget is a view of it: unlock and lock apply
  everywhere, there is one agent and one sleep inhibitor, the panel moves to the
  monitor whose icon is clicked, and signing prompts appear where you are. A
  single monitor behaves as before. (#30)
- **Another process serving the SSH agent is no longer reported as a crash.**
  When something else already holds the agent's socket -- a second shell, say --
  settings now say so and retry every 30 seconds instead of counting it toward
  the crash-loop limit.
- An item with no password no longer logs "Unable to assign [undefined] to
  bool" when its detail view opens.

## [1.8.1] - 2026-09-05

### Added

- **Colorized menu-bar icon.** The primary Bitwarden shield can follow the
  active Omarchy theme accent, while locked, setup and urgent indicators keep
  their status colors.

### Fixed

- **The panel-open underline stays centered under the shield.** The custom
  glyph now preserves fractional positioning at non-integer display scales,
  while the indicator keeps Omarchy's standard width.
- **The shield no longer renders with colored edges.** The glyph was drawn
  through a different text renderer than the rest of the bar, which left
  saturated blue and gold along its edges -- visible against every theme, and
  on no other icon. It now uses the renderer Omarchy uses everywhere else. The
  centering above is unaffected: both renderers place the painted center on the
  same pixel at fractional scales.

## [1.7.1] - 2026-09-04

### Fixed

- **A button could be laid out past the edge of the panel and vanish.** Opening an item while the panel recognized the active window added a fourth button -- **Suggested here** -- to the detail header, and that header was a `Row`: a positioner that can neither shrink a control nor start a second line, so the fourth pushed **Delete** off the panel entirely. It went only once the suggestion was pinned, because "Suggested here" is one character wider than "Suggest here", and that character was the one that overflowed. The header wraps now rather than overflowing, and **Back to list (Esc)** is **Back (Esc)** -- what the Sends screen already called it, and enough on its own to keep all four on one line.
- **The folder, organization and type filters had the same fault and worse odds.** Their labels carry vault names of no fixed length, and the row is centered, so a long folder or organization name spilled off both edges at once -- and it did not take an unusual name: *Unfiled / Personal / Favorites* was already over. The row wraps too, and stays centered while the three fit a line. A name past twenty characters is clipped, with the whole of it still in the tooltip: a wrapping row can move a button to the next line but can never make one narrower than the panel, so the clip is the only thing that bounds a single button.
- The SSH agent's client-routing buttons in Settings could overflow the same way, if the four that share that row were ever shown together.
- **Seven spacers meant to push a control to the right-hand edge were doing nothing at all.** `Item { Layout.fillWidth: true }` is a QtQuick.Layouts instruction, and these sat inside plain `Row`s, which ignore it -- so each laid out at zero width and the control after it stopped short. The countdown beside **VERIFICATION CODE (TOTP)** sat against the heading instead of at the margin, and so did the controls beside **ATTACHMENTS**, **NOTES** and **PASSWORD**. Those rows are `RowLayout`s now, which is what the spacers were written for.

## [1.7.0] - 2026-09-03

### Added

- **Centered SSH approval popup** (`sshAgentApprovalPopup`, on by default). Shows SSH unlock and signing requests in a transient card centered on the active screen instead of opening the full Bitwarden panel. Users who prefer prompts in the anchored panel can disable the popup in Settings or config. If the vault is locked, the card presents configured unlock options (PIN, fingerprint, or master password) before transitioning to the signing approval once unlocked. Escape or clicking outside the card denies the request, and initial focus defaults to Deny.
- **Concurrent SSH request queueing**. Multiple simultaneous SSH requests are sequentially queued in order (up to 4 deep, matching helper capacity) instead of dropping or overwriting in-flight prompts. The approval screen surfaces a `1 of N` queue counter, advances to the next request upon approval or denial, offers a `Deny all (N)` action (`Shift+Escape` in the popup), and automatically purges requests when clients cancel or time out.
- **Card and identity items are fully supported.** Both were already listed and filterable, but opening one showed its name and nothing else -- the fields were parsed and then discarded. A card now shows its cardholder, brand, number, expiry and security code, with the number and code masked until revealed, each independently of the other; an identity shows its name, username, company, email, phone, its SSN, passport and license numbers, and its address as one copyable block. Empty fields are not drawn, so a sparsely filled identity stays short. Both types can now be created and edited as well as read.
- Cards and identities are searchable by whatever the list shows them as: a card by brand, cardholder or last four digits, an identity by name, email, username or company. Deliberately not by the middle of a card number.
- Detail shortcuts cover the new types. `y` copies what an item is for -- the password on a login, the number on a card -- while `n` and `k` reach a card's number and security code directly, and `u` and `c` split into username and email on an identity.

### Changed

- **The settings screen is organized into sections.** It had grown into one undifferentiated scroll of fourteen settings, the SSH agent status block and a row of action buttons. The settings are now grouped under **General**, **Security** and **SSH Agent** headings, with Behavior and Suggestions -- one and two rows each -- merged into General, and the SSH agent's status and client-routing block moved inside the section it describes rather than trailing every group.
- **The section you are reading is named above the scroll area, and stays there as you scroll.** Its own heading in the list yields to it, so nothing is drawn twice, and it clears once you scroll past the last section into the maintenance rows. **Back (Esc)** is pinned alongside it on the right, instead of scrolling out of reach with everything else.
- Scrollbars have a lane of their own throughout the panel rather than floating over the right edge of the content. They were overlays drawn on top of whatever was under them -- toggles and number fields on the settings screen, copy buttons on an item, the ends of elided names in the vault list. Every scrolling view now reserves the same width, so nothing is covered and the right-hand edges line up from screen to screen.
- **Destructive actions have their own section.** **Remove Plugin Data** sat in a row visually identical to **Dependencies**, so the button that clears your keyring entries looked exactly as safe to press as the one that opens a checklist. The action buttons are now split under **MAINTENANCE** and a separated **DANGER ZONE**.

### Fixed

- **Deleting an item no longer holds the panel either.** It cost the same second or two of `bw`, spent on a frozen detail screen, and then re-read the whole vault to learn about the one row that had gone. The row goes immediately and the panel comes back; if the vault refuses, the row returns with the reason.
- **Enter saves the item form**, from any field, so a long item does not have to be scrolled to the bottom to be committed. Not while a folder, organization or collection picker is open, where Enter belongs to the list being picked from.
- **The panel scrolls at its own rate.** Qt moves a view by the platform's wheel-scroll-lines, which suits a full-screen document and crawls in a panel a few hundred pixels tall. Every scrolling view in the panel now moves about twice as far per notch, and all of them at the same rate.
- **Saving no longer holds the panel.** A save costs whatever `bw` costs -- a second or two of CLI startup, vault decryption and a round trip, none of which this plugin can shorten -- and it used to spend all of it on a frozen form. The form now closes as soon as the command is launched and the list shows the item as it will be, its icon replaced by a spinner until the vault answers, at which point the authoritative version takes its place. An item still being saved cannot be edited or deleted, and a second save waits for the first. If the vault refuses one, the list goes straight back to what the vault actually holds and the message offers to reopen what you typed rather than costing you the edit.
- **Saving an item no longer re-reads the whole vault.** A save was followed by re-listing and re-decrypting every item in order to learn about the one just written. `bw create item` and `bw edit item` both print the item the vault now holds, so the list is brought up to date from that instead. The saved response is a complete decrypted cipher, so it passes through the same strict-JSON and allowlisting stages the item list does before anything reaches the panel; if either stage fails, or the envelope is not one the filter produced, the panel falls back to the full reload rather than showing a list that disagrees with the vault. A save that succeeded is never reported as a failure because a later stage did.
- **Saving an item is about 2.7 seconds faster.** Every save, folder creation and Send piped its payload through `bw encode`, which base64-encodes stdin and does nothing else -- no vault, no session, no network -- for the price of a full Bitwarden CLI startup. `base64` from coreutils produces byte-identical output in about two milliseconds. The payload still travels in the environment and is still piped rather than interpolated, so nothing about where a password lives has changed.
- Enter on a list row now opens items that have nothing to copy. It still copies the password on a login, and still arms the TOTP follow-up; but on a card, an identity, a note, an SSH key, or a login saved without a password it opens the item instead of doing nothing at all. Enter on the detail screen copies the primary secret -- the password on a login, the number on a card -- which the "Copy password (y / Enter)" tooltip had been promising all along without anything implementing it.
- Transient status and error messages now float at the bottom of the panel instead of changing its measured height, so updates such as a successful unlock no longer shift the active screen down and back up. Errors use the same compact notice surface and can be dismissed in place.

## [1.6.0] - 2026-08-31

### Added

- **Server region** on the login screen: **US** (the default), **EU**, or **Custom**. EU points the CLI at `https://vault.bitwarden.eu`; Custom reveals the server URL field for self-hosted Bitwarden and Vaultwarden. The choice applies to email/password, API key and the interactive terminal login alike, so an EU account no longer has to be told its own server's address. Refs #6.

### Changed

- Dependabot proposes lockfile-only cargo updates, so a bump moves `agent/Cargo.lock` within the bounds `agent/Cargo.toml` already allows and never raises a floor on its own. The crypto crates are coupled -- `ssh-key`, `rsa` and the traits they re-export have to move together or cargo resolves two generations side by side and nothing compiles -- and README's **Dependencies** section records why that upgrade is a manual, all-at-once edit, along with the binary rebuild every accepted bump needs.

## [1.5.0] - 2026-08-31

Opt-in SSH agent. Implements #1.

### Added

- **SSH agent** (`sshAgentEnabled`, off by default). Serves the SSH keys in your vault to `ssh`, Git and `ssh-keygen -Y sign` while the vault is unlocked. Ed25519 and RSA SHA-2, over a socket in `$XDG_RUNTIME_DIR` that only your own UID may use. Private keys live in a separate helper process, never on disk and never in QML, and are dropped on lock, logout and exit.
- **Every signature is approved in the panel**, which names the key, its fingerprint and the program asking. One approval can cover further signatures from the same program and key for `sshAgentApprovalWindowSec` seconds (default 120), so a twenty-commit rebase is one prompt. Live approvals are listed with the time they have left and can be revoked.
- **A cooldown after two unanswered prompts**, five minutes, during which signing is refused without reopening the panel. A banner says so and counts down; **Resume Signing Now** ends it early.
- **Public keys are projected** to `~/.local/share/qs-bitwarden-cli/ssh/*.pub`, public material only, so Git SSH signing has the file paths it requires.
- **Client routing** through one plugin-owned UWSM fragment, written when the agent is enabled and removed when it is disabled, taking effect at the next login. An agent that already owns `SSH_AUTH_SOCK` is named and confirmed before it is replaced; a file this plugin did not write is reported and left alone.
- **`sshAgentUnlockOnDemand`** (off by default) lets an identity listing raise the unlock prompt when the vault is locked with no keys loaded. Signing a key the helper already holds always prompts, with or without it.
- **Remove Plugin Data** on the settings screen clears the keyring entries, learned suggestions and exported public keys in one confirmed action. Your vault is untouched.
- **`sshAgentStatus` diagnostics**: which helper is running, whether its checksum matched, and what the panel believes about client routing.
- The helper ships as a **reproducibly built, checksum-validated binary**, with releases carrying a GitHub build-provenance attestation, an SBOM and a dependency report. Any validation failure disables SSH support alone and leaves the rest of the plugin working; a locally built helper is used as a fallback and says so on a banner.

### Security

- The vault read is split before it reaches the panel: SSH private material goes to the helper over a private FIFO carrying a per-load nonce, and QML receives a sanitized list with it removed.
- A signature is refused unless the vault is unlocked at the epoch its key was loaded under, so a lock racing a load, an approval or a signature cannot leave a key usable.
- Agent forwarding is not supported in this release; a forwarded request is labeled as such in the prompt, because the process it names is not the one that would use the signature.
- `ecdsa` keys are not supported.

## [1.4.1] - 2026-08-31

### Fixed

- The password generator, both Copy password buttons, the generator's Password type and the field-level **Generate...** shortcut wear a key icon again. 1.4.0 replaced all five with the refresh icon: a bulk glyph edit meant to correct one new button rewrote every other use of the same codepoint. Cosmetic only -- no button changed what it does -- and now pinned per button by test rather than by count, since a count moves with exactly this kind of mistake.

## [1.4.0] - 2026-08-30

### Added

- **Two-step method selection.** An account is asked which two-step method it uses before any code is collected, because a code sent without its method is a code the server will reject. The choice goes to Bitwarden on its own first, so a method the account does not have costs a round trip rather than a typed code -- and choosing **Email** is what makes Bitwarden send the email, since `bw` posts it only for a request carrying no token yet. It is asked once per account, not once per login.
- The method that worked is remembered per login address in `twoFactorMethods`, so the question is asked once per account rather than once per login, and two vaults on one machine each keep their own answer. **Change method** on the code screen asks again. A remembered method the account rejects is dropped for that account alone and retried without one.

### Fixed

- Fixes #4: a login on a machine Bitwarden has not seen before now completes in the panel. It used to ask for the emailed code over and over, because `bw login` has no flag for it -- `--code` carries the two-step token, which the device-verification step never reads. The challenge is told apart from a rejected two-step code by the attempt it answers: both say `Code is required.`, but only device verification says it again to a login that already sent a code. The panel then answers bw's prompt directly, on stdin, and a terminal is offered only if that login meets something it cannot answer.
- Two-step login now asks which method an account uses before collecting any code, and never sends a code without it. `bw` only puts the token on the wire when a provider came with it, so `--code` alone makes the request a bare password grant -- and an email provider answers that by issuing a *fresh* code, invalidating the one being submitted. Measured against `bw` 2026.2.0: the same login succeeds with `--method` and returns `Two-step token is invalid.` without it. Authenticator codes survived the omission because the server does not issue them; emailed ones never could.
- An account with more than one two-step method can log in again. The panel never sent `--method`, which `bw` needs as soon as an account has a choice to make; without it the login failed with `Login failed. No provider selected.` and no way forward.
- A login waiting on an emailed code survives the panel closing. It could not before: closing dropped the master password and the login stage, so going to read the code meant coming back to a blank form. That made both email two-step and new-device verification impossible to complete in the panel -- neither code can be read without leaving it. The login is now held for five minutes, on the wall clock so a suspend counts against it, and reopening lands on the field that was waiting.
- A `bw status` check no longer cancels the login it lands in the middle of. That check takes seconds and answers about the world as it was when it started -- a world where the login had not happened yet -- so it reported `unauthenticated` and the panel acted on it, sending SIGTERM to the login the user had just submitted and clearing the progress indicator on the way past. The button dropped out of "Verifying..." and nothing was shown, which is why a second press was needed. A submitted login is now the newer news, and a status result that raced it is discarded.
- A verification code typed into the panel is no longer discarded on the way out. Typing into a field assigns to its own `text`, which breaks the binding back to the state behind it -- so clearing that state left the field showing the code while the login read an empty value, sent no `--code` at all, and reported back that the code had been rejected. Retyping it repaired the state, which is why a second attempt worked and why the first code had expired by then. Fields and the state behind them are now cleared together, everywhere.
- A login no longer has to be submitted twice. Pressing the submit button while the panel was scrubbing the login process's output buffer queued the login against that scrub's exit, and the exit handler returned early for a scrub -- so the queued login was dropped and the click did nothing at all. The next click worked because by then nothing held the process. Both ways the process can end now dispatch whatever was queued, and a scrub is no longer started over a submit that is already waiting.
- A login no longer has to be submitted twice when handing the password to `bw` misses its window. The writer polls for `bw`'s FIFO and gives up if `bw` has not opened it in time, which a cold start after the panel has been closed can outrun; unlock has always re-armed itself there, while login left the button for you to press again. It now retries once on its own, and still reports if the second attempt fails too.
- A vault that has never synced is no longer shown as an empty vault. `bw login` calls its full sync without `allowThrowOnError`, so a sync that fails is swallowed: login still exits 0 and prints a working session, onto a local vault holding no ciphers. The panel now notices `lastSync` is unset on an unlocked vault and syncs once to repair it, which also covers the terminal handoff and a session restored from the keyring.
- An account whose only two-step methods are ones the CLI cannot perform -- a passkey, or Duo -- now says so and points at API key login, instead of reporting a bare `No providers available for this client.`

### Changed

- Every login result is logged with the branch it took, the exit code, and how many bytes came back -- lengths and flags only, never a session, never a code, and stderr through the same sanitizer the panel shows. Read it with `quickshell log -f | grep qs-bitwarden`. A failed login happens on someone else's machine against someone else's account, and this is the difference between a bug report and a guess.
- Email login is three stages where it was two: credentials, the two-step method, then the code. The method is asked once per account and remembered, so only a first login on an account sees the middle stage.

### Security

- A closed panel now holds one thing it did not before: a login stopped on a second factor keeps the master password and its stage for five minutes. That is a deliberate exception to the panel dropping everything on close, and it is what makes an emailed code answerable at all. It is bounded on the wall clock rather than a monotonic timer, so a machine suspended mid-login wakes past it rather than into it; it expires while the panel is closed rather than at the next open; and locking, logging out, and a successful login all end it early.
- The one login that runs with bw's prompts enabled -- new-device verification, the only challenge bw accepts from no flag -- keeps the guarantee `BW_NOINTERACTION` was there for, by answering on a pipe rather than a pty. A pipe ends: measured against the inquirer 8.2.6 bw bundles, a prompt with nothing left to read exits rather than blocking, so an unexpected prompt still ends the login instead of hanging it with the master password loaded. `timeout` covers a bw that never prompts at all. The code is read from the environment by the command's own `printf`, so unlike `--code` it reaches no argv, and bw's prompt echo is stripped of escape sequences and redacted of the code before any of it is shown.
- Logging out no longer takes the cursor out of the master password field a few seconds later. A logout sets the status itself and then confirms it with `bw status`; that confirmation re-focused the login screen mid-typing, so the rest of the master password was typed into the unmasked email field, which the next submit would have sent as an email address. Focus now moves only onto a screen that does not already hold it. The same fix covers the API key form's client secret and master password.

## [1.3.1] - 2026-08-26

### Fixed

- Fixes #2: ask for a verification code only after Bitwarden requires one, including Bitwarden CLI 2026.2.0's standalone `Code is required.` challenge.

## [1.3.0] - 2026-08-24

### Added

- Authentication prewarming for substantially quicker locked-vault unlocks and logged-out sign-ins.
- Deterministic vault fixture tiers and performance regression coverage from 100 to 5,000 items.
- Visible, compact sync progress while fresh vault data is loading.

### Changed

- Render vault items before deferred folder, organization, and status metadata work.
- Coalesce generator, TOTP, and learned-association work to keep rapid interaction responsive and correct.
- Refresh the fixture screenshots and marketplace preview under the title “Bitwarden Vault Plugin.”

### Security

- Keep authentication secrets out of command arguments and deliver passwords through private runtime FIFOs.
- Scrub process collectors and transient plaintext after use, lock, logout, or cancellation.
- Cancel attachment and generator subprocess groups safely when their owning vault or screen closes.
- Serialize logout with credential writers and verify that session, PIN, and fingerprint credentials are absent from the OS keyring before allowing another login.
- Harden custom-server validation, session handoff, bounded subprocess output, and attachment destination handling.

### Fixed

- Prevent stale asynchronous results from crossing vault generations or mutating a newer session.
- Preserve folder and organization filtering during the faster initial-load sequence.
- Keep generator and TOTP requests correct across rapid option changes, cancellation, scrubbing, and reopen cycles.
