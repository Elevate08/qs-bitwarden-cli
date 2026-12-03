# Secret injection

`qs-bitwarden-run` gives a terminal command values from your vault, in the
way `op run`, `op read` and `op inject` do for 1Password. You write
`bw://<item>/<field>` where the value would go. Each request shows a card
on the panel, and nothing is given until you approve it there.

It is off by default. Turn on **Answer qs-bitwarden-run in terminals** in
Settings → Secret Injection. The vault helper then opens a socket while the
vault is unlocked, and closes it on lock, logout, account switch, when you
turn it off, and when the helper exits.

## References

```
bw://<item>/<field>
```

- **item**: the item's id or its exact name. A name may contain slashes, so
  the field is whatever follows the last `/`. A name that two items share is
  refused; use the id instead.
- **field**: one of `password`, `username`, `totp` (the current code),
  `notes`, `number` (a card's number), `code` (a card's security code) or
  `custom:<name>` (a custom field, text, hidden, boolean or linked).

## Commands

The command is at `bin/<arch>-linux/qs-bitwarden-run` in the plugin's
directory; the settings screen gives its full path. In a source checkout,
`cargo build --manifest-path secret-run/Cargo.toml --locked` builds it to
`secret-run/target/debug/qs-bitwarden-run`.

```sh
# Environment variables whose whole value is a reference are filled in for
# the command only; the values are masked in what it prints.
export DB_PASSWORD='bw://Prod DB/password'
qs-bitwarden-run run -- psql -h db.example.com

# From dotenv files too (KEY=value lines; no variable expansion).
qs-bitwarden-run run --env-file .env.secrets -- ./deploy.sh

# One value. A newline follows only on a terminal; -n drops it there too.
qs-bitwarden-run read 'bw://GitHub/custom:TOKEN' | gh auth login --with-token

# A template: each {{ bw://item/field }} replaced. -o writes a new file only
# you can read (0600); without it, the result goes to stdout.
qs-bitwarden-run inject -i app.env.tmpl -o app.env
```

`run` exits with the command's exit code, or 128 plus the signal that ended
it. `--no-masking` hands the terminal straight to the command. A value
shorter than four bytes is never masked, since masking every `1` or `yes`
would hide nothing. Masking holds back output that might be the start of a
value until the next output settles it. After a short pause the held output
is let through, with any whole value in it still masked, so a prompt is never
left hidden.

## The card

The card names the program that asked, the command (for `run`), and every
item and field. It never shows a value. The program is the executable the
system reports for the process on the socket. The card says it is "reported
by the system, not verified": a program running as you can make that path
say what it likes. An item that does not exist, or a name that two items
share, is marked on the card, and approving it still gives nothing.

Deny is focused. The approve buttons wait 800 ms after the card appears, so
keys typed in another window are not taken as an answer. Escape or a click
outside the card denies. **Approve once** answers this request only.
**Approve Nm** also answers the same request again, from the same program
and command, until the window ends (Settings → Approve for this long; 0
turns it off). Grants are listed in Settings, where you can revoke them.
They are held only in the vault helper's memory. They end on lock, on any
change to the vault list (a sync or an edit), and when the helper exits.

A request waits two minutes for an answer. Four can wait at once. After
three denied or unanswered requests in a row, new ones are refused for a
minute. While the screen is locked, requests are refused without a card.

## What it protects and what it does not

Secret injection is a check, not a wall:

- Only processes running as you can connect. The kernel checks this
  (`SO_PEERCRED`), the socket's directory is 0700 and the socket is 0600.
  The command refuses a socket or directory that is not yours or is open to
  others.
- What you approve is the request on the card. The helper checks that the
  process it gives the values to is the one that asked: the same process,
  started at the same time, and with the same executable.
- Once given, a value is wherever you asked for it. `run` puts it in the
  command's environment, which any process running as you can read through
  `/proc/<pid>/environ`. `read` prints it, and `inject` writes it to a file.
  Masking hides values in what the command prints, not from the command.
- An item that asks for your master password again in Bitwarden (master
  password re-prompt) can be approved here only once at a time. The card
  does not ask for the master password: approving is the only check.
- `qs-bitwarden-run` turns core dumps off before it reads anything, and the
  command it runs inherits that. Once a request is approved, and before the
  values arrive, it also stops other processes from reading its memory. It
  leaves that until approval so that the helper can still check its
  executable.

## Protocol

One JSON line each way, one exchange per connection. The full description is
in `vault/src/secret_socket.rs`:

```
client: {"v":1,"type":"resolve","mode":"run","refs":[{"item":"..","field":".."}],"command":"/abs/path"}
helper: {"v":1,"type":"approved"}      (or "denied" / "error" with a "reason")
client: {"v":1,"type":"ready"}         (once it is undumpable)
helper: {"v":1,"type":"resolved","values":["<hex>", ...]}
```

`qs-bitwarden-run --version` prints `qs-bitwarden-run <version> (protocol 1)`.
`--self-test` checks the hardening, the parsers and the socket checks
without a vault.
