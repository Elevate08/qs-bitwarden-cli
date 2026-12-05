# Vault helper

The unlocked vault is held by a small helper process, `qs-bitwarden-vault`,
not by the shell. If the shell crashes while your vault is open, the core
dump systemd keeps (in `/var/lib/systemd/coredump`, readable by you, for about
two weeks) does not contain your session key or your items' secrets. The
shell's own core dumps are left alone, so a shell crash can still be
diagnosed.

The [README](../README.md#how-your-vault-is-held) has the short version.

## What the helper holds, and what the shell holds

| | Helper | Shell |
|---|---|---|
| Session key | yes | a placeholder that says the helper has it |
| The item list | every item in full | names, usernames, websites, folders, flags such as "has a password" |
| Passwords, TOTP keys, passkeys, password history, notes, card numbers and codes, identity numbers, hidden custom fields | yes | only a value you reveal, while it is revealed; the whole item while you edit it |
| The master password a PIN, fingerprint or FIDO2 key opens | yes, for that unlock | a reference by name |
| What you type: the master password and PIN for unlocking, and the master password for a re-prompt | yes: typed into pinentry, a separate process, and passed to the helper; or typed in a terminal (`qs-bitwarden-run unlock` / `approve`) and passed to the helper over the secret socket | a reference by name |
| What else you type: the email login, the master password and new PIN when setting up PIN, fingerprint or FIDO2 unlock, and an item's fields | | yes, until you submit, and in memory after |

Opening an item shows its name, username, websites, card brand, holder and
expiry, identity name, email, address and phone, plain custom fields and
attachment names. Each secret is a masked row, and notes are hidden until you
click their eye button. Revealing one asks the helper for that one value; the
shell keeps it until you hide it, close the item or open another, leave the
screen, close the panel or lock. Editing asks for the whole item and drops it
when the form is left. These values are dropped, not wiped: a dropped value
can stay in the shell's memory until that memory is reused, so a shell core
dump taken after you revealed something can still contain it.

A password or other secret you copy goes from the helper straight to
`wl-copy` (with the same timed clear and "sensitive" marking); it never passes
through the shell. Auto-type, when you turn it on, works the same way: the
helper reads the armed login's username and password and writes them to
`wtype`'s stdin, and tells the shell only whether `wtype` typed them. A value
holding a control character (a newline, tab, backspace, delete or escape,
which `wtype` would press as keys) is not typed at all. TOTP codes are
computed in the helper, and only the code
reaches the shell, not the key. Search runs in the helper too, so it still
finds text in notes the shell does not have, and it stays fast on a large
vault. Notes of an item that asks for the master password are not searched.

An item that asks for the master password asks for it before a value is
revealed, copied or edited, and its TOTP code is fetched only when you reveal
or copy it. Whether it asks is read from the item's row in the current
list, not from the row or detail an action was started on. An item that is
open is checked again when a refreshed list arrives (and on returning to it
from Accounts or Settings): one that asks for the master password now, and
did not when it was opened, has what was revealed dropped and is shown again
behind the prompt, and one that is gone closes, with nothing of it kept.

Locking, logging out and switching accounts tell the helper to forget
everything. A lock that is still running `bw lock` keeps its own copy of the
key until it finishes.

A list read does not become the helper's items when `bw` prints it. The
helper sets it aside (one read at a time, under an id it tells the panel) and
goes on answering searches, reveals, copies, auto-type and its TOTP codes from
the items it held. When the panel accepts that list it tells the helper to
take the read, by that id, and shows the list once the helper has answered
that it did: always then, and not before, and no other list read starts
until it has answered. If a save or delete began or finished while that
answer was on its way, the list just shown is from before it and is read
again. When the panel refuses a list snapshot (one started
before a save, delete or sync finished) or a newer read replaces it, the
helper drops what it set aside, wiped as its items are; so does the next
staged read being asked for, a save that finishes meanwhile, and a lock,
logout or account switch (a delete that finishes meanwhile takes its item out
of both; one left over from a vault since closed is not passed to the helper
at all). A staged read that was still running when a newer one was asked for
sets nothing aside. If the read that should replace a refused snapshot fails or cannot
start, the helper stays on the last list both sides accepted, with what was
saved or deleted since: it does not serve an edited item's old password. If
the helper refuses to take a list (the read is no longer the one it set
aside), the panel does not show it and reads the list again, once; refused
again, that is a failed read.

This is about what the helper serves. The panel can still copy a TOTP code it
fetched earlier and still holds, and when the helper has no code for an item
it falls back to `bw get totp`, which asks Bitwarden's own data.

After a failed read the panel shows the list error, treats its list as stale
and reads it again the next time it is wanted. A replacement read that could
not start (a missing dependency), or a save that succeeds afterwards, leaves
the list counted as fresh, and then the next read is the next sync or
refresh; and when the read owed is an automatic sync's reload that a missing
dependency is holding back, no list error is shown: the reload stays owed
until the dependency is back.

Whether a helper sets reads aside is what it says in its `--version`
(`staged-lists`, which the panel's check of the helper looks for). One that
does not say so is asked the old way and takes each list read as `bw` prints
it, so a refused snapshot whose replacement fails is then held, an edited
item's old password included, until the next list read succeeds. That is a
helper built locally from before this, never the one shipped with a release;
and a helper restarted after it stopped ([below](#if-the-helper-is-missing-or-fails)),
which may be another executable than the one checked, until the helper is
checked again (the banner's "check again", or a shell restart).

## How the shell talks to it

The shell starts the helper as its own child process and talks to it only on
the helper's stdin and stdout, one JSON object per line. There is no socket,
FIFO or port that takes the shell's requests. A program running as you can
still reach the shell's end of those pipes through `/proc`, which the threat
model in `SECURITY.md` already leaves out of scope. The one socket the helper
can open is for secret injection, which is off by default: it answers only
`qs-bitwarden-run` requests you approve on the panel's card, or from a
terminal with your PIN or master password
([secret-injection.md](secret-injection.md)).

That socket stays open while the vault is locked, as long as you are signed
in and secret injection is on. The panel tells the helper the vault's state
on its `secretSocket` line: `vault: "locked"` until the first list after an
unlock is in, and no `vault` (unlocked) from then on. While it is locked:

- a request is held, not looked up: the store is empty. The helper sends
  `secretUnlockRequest` with the items as typed, and the panel shows its
  unlock prompt. Once the panel reports the vault unlocked, each held
  request is looked up and sent as the card under the same id. Dismissing
  the prompt is `secretDecision` with `decision: "deny"` for that id;
- a lock drops every card and held request, each closed with
  `secretRequestClosed` and reason `locked`, and keeps the socket, the
  strikes and the cooldowns;
- with **Unlock and approve from a terminal** on, the socket also takes
  `unlock` and `authorize` with a PIN or master password. The helper keeps
  the value as a held secret under a name of its own and hands the panel
  only the name, which the panel passes to the same unlock and check it
  runs for pinentry. The shell never holds the value, and the helper forgets
  it when the attempt ends.

On the card (`secretRequest`), each found item carries its `id`, and a name
several items share carries `candidates`, their ids, which the panel draws
from its own list. The panel's approval (`secretDecision`) carries the item
picked for each as `picks: {"<reference index>": "<item id>"}`; the helper
gives only an id it offered for that reference. Neither goes to the client.

Every `bw` command the panel runs goes through the helper, which adds
`BW_SESSION` (or a held password) to that one command's environment. Its
output is handed back as it is, except:

- a session key in it (`bw unlock`, `bw login`, a remembered session) is kept
  by the helper and replaced by a placeholder;
- the item list and a saved item are kept, and handed back with their
  secrets removed (the shell then asks for one value at a time: `field` to
  show it, `copyField` to copy it, `item` to edit). A list read that is
  not exactly the shape the panel's filter writes -- another top-level key,
  or an item list that is not a list of items -- is refused whole and
  reported as a failed read: the panel keeps the rows it had and says it
  could not safely read the vault, and what the helper held stays. A save
  whose answer is refused makes the panel read the list again. Inside an
  item, a secret's place holding something unexpected (a `login` that is a
  list) is dropped rather than passed on; a custom field keeps its value
  only if it is plainly text or a boolean, and a linked one is shown from
  the field it links to; an attachment keeps its id, file name and size: the
  signed download link `bw` prints for some servers is dropped, and so is
  anything else an entry carries (`bw` prints no attachment key; one would
  go the same way); a password-history date that is not a date is
  blanked. The helper knows the secret fields listed above; a field
  Bitwarden adds later is not among them until the helper learns it;
- SSH private keys normally never reach this helper: the vault read splits
  before the panel's filter, and that branch writes them straight to the SSH
  agent ([docs/ssh-agent.md](ssh-agent.md)), while the filter leaves only
  public key records in the half that comes here. If one arrives all the
  same, it is in the helper's read buffer until the read has been parsed,
  then discarded: it is not kept with the item, not handed to the shell, and
  no request reads it back;
- the master password a quick-unlock method opens is kept, and the shell gets
  a reference to it;
- a password or PIN typed into pinentry (below) is kept, and the shell gets
  only whether there was an answer.

## Watchtower: the health check and the breach check

The Watchtower screen (Alt+H) is worked out in the helper, so it needs no
password in the shell. `audit` reads the held items and answers with item
ids and what is wrong with each: a password reused across items (in numbered
groups), a weak one (a score from 0 to 4 and the reasons), a card expired or
expiring within 60 days, a plain `http://` website (not `localhost`,
`127.*` or `[::1]`), a login with no TOTP. No password, hash or part of one
is in the answer. A vault held in the shell (`allowVaultWithoutHelper`) is
audited the same way by `auditItems()` in `BitwardenModel.js`;
`tests/watchtower.test.js` holds the two to the same answers.

The breach check runs only when its button is pressed. `breachPrefixes`
answers with the first five hex digits of each login password's SHA-1,
sorted and each once, so nothing ties one to an item; the shell fetches
those ranges from Have I Been Pwned (`breachRangeCommand()`, padded) and
hands them back in `breachMatch`, at most 64 ranges a request, and the
helper compares the full hashes and answers with ids and counts. A range
that is not exactly `SUFFIX:COUNT` lines (an error page, a cut-off read) is
not counted as checked, so a failed fetch is never read as "not breached".

A helper says it answers these in its `--version` (`audit`, before the
protocol). One from before them refuses them without naming the request, so
the panel does not ask it and says it needs an update instead.

Rotating a password from Watchtower is one step: accepting the generated
password (Enter, the generator's Copy, or "Copy, Save & Open Site") asks any
re-prompt once, copies it, holds it in the helper as a held secret (a `cat`
run into a `secret:` capture) and saves it as soon as it is held ("Copy,
Save & Open Site" opens the website only then, so a password that could not
be held never reaches it). The save
(`rotationSaveCommand()`) reads the item with `bw get item` and sets its
password from that held secret, which the helper puts in the command's
environment, so neither the item nor the new password passes through the
shell. Everything else in the item, its password history included, is
written back as it was, and `bw edit` moves the replaced password to the
top of that history (Bitwarden keeps the last five), so the vault can take
the new password before the website does: until the website accepts it, the
old one is under **h** on the login. A saved rotation ends, and the banner
offers the website; another password for the same login is another Rotate,
and the history keeps each one replaced. A save that fails keeps the
password held (and in the clipboard until it clears) for **Retry save** or
**Discard**, and no other accept or Rotate replaces it meanwhile. Without
the helper the held secret is kept in the shell instead, as every held
value is then. A lock, logout or account switch drops the held password
with every other held secret.

## Typing into pinentry

A string typed into the panel stays in the shell's memory after the field is
cleared, so a shell core dump could hold it. The master password for
unlocking and for a re-prompt, and the PIN, are therefore typed into the
plugin's own pinentry, a separate process ([the prompt](#the-prompt)). The
panel hides while it runs so it can take the keyboard, and shows again after.

The helper runs a small script that speaks the pinentry protocol, and keeps
what it prints, decoded, under a name; the shell only learns whether you
answered or cancelled. The held password or PIN goes to `bw unlock`, the
quick-unlock check or the re-prompt check by name, and is forgotten as soon as
that has finished. A wrong password or PIN opens pinentry again with the
reason.

The prompt closes itself after two minutes without an answer, which counts as
a cancel.

The pinentry is always the plugin's own, `pinentry/omarchy-pinentry`, run by
absolute path from the plugin's directory; no other program is ever run in
its place, and a `pinentryProgram` or `omarchyPinentry` left in `shell.json`
is ignored. The setting "Type secrets in a separate prompt" (`usePinentry`)
turns it off. The panel's own field is used instead only when that setting is
off, when the prompt cannot run here, or when the vault is held in the shell
because `allowVaultWithoutHelper` allows it (below). "Cannot run here" is what
the prompt's own `--check`, run at start, says when it runs to its end: no
Wayland display, no `quickshell`, no `node`, no Omarchy shell kit or no
`XDG_RUNTIME_DIR`; the panel then says so. A check that was killed says
nothing, and the prompt is still used.

Pinentry runs under the helper, so while the helper is starting, restarting
or left stopped the unlock screen and the re-prompt wait for it ("Waiting for
the vault helper...") with no field to type into. Offering the field then
would put the master password into the shell, and killing the helper is
something any program running as you can do.

A helper that does not answer `hello` within ten seconds is stopped with a
retry banner. A retry waits for the old process to exit before checking and
starting another helper; a late `ready` cannot activate the stopped process.

When the prompt fails to run or stops before answering, the panel says so
and the next attempt opens it again. The panel's field is used only when you
pick "Type it here instead", and only until the panel closes or the vault
locks or unlocks. A failure is never remembered: any program running as you
can kill pinentry, and it must not be able to turn pinentry off that way and
have your master password typed into the shell.

When pinentry is ended from the panel's side (you open the panel, the vault
locks, another method unlocks it), the screen that asked is told, and an
answer pinentry gave just before is forgotten by the helper as well.

Quick-unlock answers that arrive after their authentication surface closes
are forgotten too. Locking cancels queued authentication opens and rejects
their late results by account and vault generation; envelope setup, re-seal
and purge writes keep their place in the queue. Removing a disabled method
also clears its legacy entry. A missing entry counts as already removed;
a keyring error is shown and cleanup gets at most three attempts, after
which restarting the shell permits another cleanup attempt. Account changes
settle cancelled purges and restore their attempt budget. Reenabling a method
invalidates its old queued purges, retries and completions across accounts,
so those cannot remove a newly stored wrap or mark it already removed.
Envelope lookup errors, including killed lookups, fail cleanup; only a
missing entry (exit 1 with no stderr) counts as already removed.

### The prompt

`pinentry/omarchy-pinentry` is a Node program that speaks the pinentry
protocol to the helper, and for each `GETPIN` it starts a Quickshell of its
own, separate from the shell, that shows a card over the monitor that was
focused when the prompt opened, drawn like the shell's polkit prompt: the
theme's `[polkit]` scrim, a padlock and a masked field in the system font, the
theme's colours, border and rounding. It quits once it has answered. Both are
children of the helper and have its zero core-file limit; Quickshell's crash
handler, which would write a dump and its log under `~/.cache/quickshell`, is
turned off for that process. It needs `quickshell`, `node` (which `bw` needs
anyway), the Omarchy shell kit and a Wayland display, and is not installed
separately: it ships in the plugin. It is started with
`QT_QPA_PLATFORM=wayland`, whatever the session sets: a prompt that cannot
reach the compositor fails instead of opening as an X11 window, where other
X11 programs could read what is typed.

The two are your own processes and take no special protection from other
programs running as you: such a program can already change the plugin's
files, and can as well take the answer socket's place before the prompt
connects, or draw a prompt of its own. The frontend honours
`QSBW_PINENTRY_TEST_UI` (a program run in place of Quickshell, for the test
suites) only when `QSBW_PINENTRY_ALLOW_TEST_HOOKS=1` is set as well, which the
plugin never does; a program that can set both can equally put its own
`quickshell` on `PATH`.

Before 1.12.0 the plugin ran `pinentry-qt` or `pinentry` from `PATH`, and on
some systems `pinentry` picks `pinentry-gnome3`, which hands the prompt to
`gcr-prompter` outside the helper's core-dump protection. None of them is
used any more, and none needs to be installed.

What it is told and what you type travel apart from any command line. For
each prompt it makes a private directory (mode 0700) under
`$XDG_RUNTIME_DIR`: the title, description, prompt and error the helper set
are written there to `prompt.json` (mode 0600), and the answer comes back over
a Unix socket in the same directory. The directory is removed when the prompt
answers, is cancelled, times out or fails, and when the frontend is ended by a
signal; only a frontend killed outright (`SIGKILL`) leaves it behind, and it
never holds what you typed. A second directory,
`$XDG_RUNTIME_DIR/qsbw-pinentry-ui-<id>`, holds only the links and the small
`shell.qml` the prompt's Quickshell loads. Quickshell writes a log for every
run under `$XDG_RUNTIME_DIR/quickshell/by-id`; nothing typed is logged.

Where what you type lives, and what is wiped: in the prompt's Quickshell it is
a JavaScript string (the field's value and the encoded line it sends), which
cannot be wiped; the field is emptied as the answer is sent and the process
exits straight after. The frontend assembles the answer in buffers that it
zeroes once it has written the `D` line to the helper; the socket's own read
buffers inside Node are not zeroed, and the frontend exits when the helper
says `BYE`. Neither process is made non-dumpable, so a program running as you
can read their memory while a prompt is open, as it can the shell's
([Limits](#limits)). The field is the panel's own `LineField`, so a clipboard
change while the prompt is open does not pull the clipboard (perhaps a
password the panel copied) into the prompt.

The email login, the setup of PIN, fingerprint and FIDO2 unlock (the master
password and the new PIN) and the item forms are not covered.

## Hardening

Before it reads anything, the helper sets its core-file limit to zero (soft
and hard) and makes itself non-dumpable, so no core is written for it and
other programs cannot attach to it or read its memory. Buffers holding
secrets are wiped when dropped; as with the SSH helper, that is best effort
and cannot cover memory the allocator or the kernel keeps. Neither helper
locks its memory, so the session key can be written to swap; encrypted swap,
or zram with no disk swap, avoids that. Release builds abort on panic rather
than unwinding.

The commands it runs inherit the zero core limit, so a `bw` that crashes
while holding your decrypted vault does not leave a core either. So does the
unlock prompt and the Quickshell it starts ([the prompt](#the-prompt)), but
not a program a command reaches some other way, over D-Bus for instance.

## Limits

- **Other programs running as you are not kept out.** `bw` takes the session
  key only in its environment, and Linux lets any process running as the same
  user read another's `/proc/<pid>/environ`, so the key is readable while a
  `bw` command runs. That was true before the helper and is true of `bw`
  everywhere; see [SECURITY.md](../SECURITY.md) for what is in scope.
- **What is on screen, and what you type, is in the shell.** That is what you
  type into the panel's own fields (the email login, item fields, quick-unlock
  setup, and the master password or PIN when the unlock prompt is not used).
  Clearing it does not wipe it, so it can stay in the shell's memory and be in
  a shell core dump.
- **The shell's core dumps are left on.** The plugin does not lower the
  shell's core-file limit. The limit is per process and inherited, so it would
  also turn off core dumps for every other plugin in the shell and for every
  app started from the shell's launcher, until the shell restarts. The plugin
  keeps secrets out of the shell instead.
- **The unlock prompt holds what you type in strings it cannot wipe**
  until its Quickshell exits, right after it answers
  ([the prompt](#the-prompt)).
- **The vault `bw` prints is parsed with serde_json**, whose own buffers are
  not zeroed, so pieces of an item can linger in the helper's freed heap
  memory after the parse (the parsed tree itself is wiped, and a reply that
  carries a secret is built into a pre-sized buffer that is wiped once
  written). The process is undumpable; swap is covered in
  [SECURITY.md](../SECURITY.md).
- **Code running in the shell.** The helper does not protect against it.
  Such code can ask the helper to run a command with the session key or a
  held password in its environment.
- **The master-password reprompt** is checked by the panel, not the helper.

## If the helper is missing or fails

It is checked like the other helpers: the build for this machine's
processor (`bin/x86_64-linux/` or `bin/aarch64-linux/`), present, executable,
the right architecture, the checksum in `bin/SHA256SUMS`, its own self-test, and the
protocol version. A locally built one (`vault/target/debug/`) is used if the
shipped one is absent or unusable.

If none can be used when the shell starts, the vault stays locked: commands
wait, and a banner says why and offers to check again, which runs the whole
check afresh (so a helper rebuilt or repaired meanwhile is found). The check
is a child of the shell, so a program running as you can kill it, which
reads as a missing helper; that must not move the vault into the shell.

Only with `allowVaultWithoutHelper` set to `true` in `shell.json` (it is not
in the settings screen) does the panel work as it did before the helper: the
session and the items are held in the shell, and a banner says crash
protection is off and why. That is for a platform the helper is not built
for (anything but x86_64 and aarch64 Linux), or a source checkout without one.

If the helper stops while the vault is open, the session key goes with it, so
the vault locks as the lock button would: the SSH agent drops its private keys
and grants, the remembered session is cleared, and the panel asks you to
unlock again. The helper is restarted up to three times; the count clears
once it has stayed up for a minute. If it keeps stopping, the vault stays
locked and the banner offers to try again. The panel does not move the vault
into the shell in that case, even with `allowVaultWithoutHelper`.

## Verifying the shipped binary

The binary is built reproducibly and attested like the SSH helper
([docs/ssh-agent.md](ssh-agent.md#verifying-the-helper)):

```bash
./scripts/build-agent.sh --compare-tracked             # this machine's architecture
./scripts/build-agent.sh --compare-tracked --arch aarch64  # another, via qemu binfmt
gh attestation verify bin/x86_64-linux/qs-bitwarden-vault --repo Elevate08/qs-bitwarden-cli
bin/x86_64-linux/qs-bitwarden-vault --self-test
```

On an ARM64 machine, use `bin/aarch64-linux/`. CI builds each architecture
natively, on an x86_64 and an arm64 runner, in the same digest-pinned
multi-arch image.
