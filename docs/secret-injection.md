# Secret injection

`qs-bitwarden-run` gives a terminal command values from your vault, in the
way `op run`, `op read` and `op inject` do for 1Password. You write
`bw://<item>/<field>` where the value would go. Each request shows a card
on the panel, and nothing is given until you approve it there.

It is off by default. Turn on **Answer qs-bitwarden-run in terminals** in
Settings → Secret Injection. The vault helper then opens a socket while the
vault is unlocked, and closes it on lock, logout, account switch, when you
turn it off, and when the helper exits.

## Setting it up

**Install on PATH.** With the setting on, Settings → Secret Injection offers
**Install on PATH**, which links `~/.local/bin/qs-bitwarden-run` to the
command, so you can type `qs-bitwarden-run` if `~/.local/bin` is on your
`PATH`. The plugin replaces or removes that path only while it is a symlink
into the plugin's own directory; a file, or a link to anything else, is left
alone, and the settings screen says so. Turning the setting off removes the
link. Turning the setting on installs the link by itself when that path is free
or holds an older link of this plugin's. Remove the link before you remove the
plugin, or it is left pointing at nothing. **Copy Path** copies the command's
full path.

**Copy a reference.** With the setting on, `Ctrl+K` on an item offers
**Copy bw:// reference** for its main field (a login's password, a card's
number, a note's text); in Quick Access it also offers **Copy .env line**. At
the foot of an item's detail, **Use in CLI, .env & MCP** opens its `.env` line,
MCP server entry and reference for any field. The reference uses the item's
name, or its id where the name is shared or would need quoting. A reference
holds no value, so it is copied as ordinary text and not cleared. A custom field
is not offered if its name holds `/` or quoting characters, or is used twice in
the item.

## CLI tool integrations

Bind an item to a tool in Settings → Secret Injection → **Add CLI tool**, or
from the item's detail, and typing the tool's name asks Bitwarden for its key.

| Tool | Variables |
|---|---|
| `gh` | `GH_TOKEN` (password) |
| `claude` | `ANTHROPIC_API_KEY` (password) |
| `codex` | `OPENAI_API_KEY` (password) |
| `aws` | `AWS_ACCESS_KEY_ID` (username), `AWS_SECRET_ACCESS_KEY` (password) |
| `stripe` | `STRIPE_API_KEY` (password) |
| `psql` | `PGPASSWORD` (password) |
| `wrangler` | `CLOUDFLARE_API_TOKEN` (password) |
| custom | your command and variable name |

A tool with one variable can take another field instead. Shell words (`cd`,
`eval`, `sudo`, `bash` and the like) and variables the shell or loader depends
on (`PATH`, `LD_*` and the like) are refused.

The plugin writes these files, which hold names, item ids and `bw://`
references, never a value:

- `~/.config/qs-bitwarden/shell-plugins.json`: the bindings (0600, in a 0700
  directory). Item names are in it.
- `~/.config/qs-bitwarden/shell-plugins.sh`: a bash and zsh function per tool,
  plus `bw-run`.
- `~/.config/fish/conf.d/qs-bitwarden-plugins.fish`: the same for fish, only if
  `~/.config/fish` exists and something is bound.

For bash or zsh, press **Connect to bash** (or zsh), which appends a comment and
this line to the rc file; **Disconnect** removes exactly those:

```sh
[ -f "$HOME/.config/qs-bitwarden/shell-plugins.sh" ] && source "$HOME/.config/qs-bitwarden/shell-plugins.sh"
```

A symlinked `~/.bashrc` or `~/.zshrc` (GNU Stow and other dotfile managers) is
never written: copy the line and add it yourself. Open a new shell after any
change. Turning the setting off removes the `.sh` and fish files and keeps the
bindings; shells already open keep their functions until you close them.

A wrapper runs the tool with `--no-masking`, and needs `qs-bitwarden-run` on
your `PATH` and the vault unlocked. It covers what you type in that shell, not
scripts or other programs.

`bw-run <command>` runs `qs-bitwarden-run run -- <command>`, adding
`--env-file .env.secrets` when the current directory has that file. A
repository's `.env.secrets` can name any item, so read the card.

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

## Recipes

These are the same things by hand, for what the integrations above do not
cover. They assume `qs-bitwarden-run` is on your `PATH` and that the items named
exist. The vault must be unlocked, and each run asks on the card.

**Shell functions**, so a tool asks Bitwarden instead of reading a credential
stored on disk. `--no-masking` hands the tool your terminal, which interactive
tools need; its output is then not masked.

```sh
# bash and zsh
gh()     { GH_TOKEN='bw://GitHub/custom:TOKEN' qs-bitwarden-run run --no-masking -- gh "$@"; }
stripe() { STRIPE_API_KEY='bw://Stripe/password' qs-bitwarden-run run --no-masking -- stripe "$@"; }
psql()   { PGPASSWORD='bw://Prod DB/password' qs-bitwarden-run run --no-masking -- psql "$@"; }
aws() {
  AWS_ACCESS_KEY_ID='bw://AWS/username' AWS_SECRET_ACCESS_KEY='bw://AWS/password' \
    qs-bitwarden-run run --no-masking -- aws "$@"
}
```

```fish
# ~/.config/fish/functions/gh.fish
function gh --wraps gh
    GH_TOKEN='bw://GitHub/custom:TOKEN' qs-bitwarden-run run --no-masking -- gh $argv
end
```

A function covers what you type in that shell; scripts and other programs run
the tool without it. Remove the credential the tool had already stored (for
example with `gh auth logout`, or from `~/.aws/credentials` or `~/.pgpass`),
or it is still on disk.

**An env file you can commit.** `.env.secrets` holds references, not values.
Item and field names are still visible to anyone who reads the repository.

```sh
# .env.secrets
DATABASE_PASSWORD=bw://Prod DB/password
STRIPE_API_KEY=bw://Stripe/password
```

```sh
qs-bitwarden-run run --env-file .env.secrets -- npm run dev
```

**mise** tasks:

```toml
# mise.toml
[tasks.dev]
run = "qs-bitwarden-run run --env-file .env.secrets -- npm run dev"
```

**direnv** can set references for a directory. They stay references except in
a command run through `qs-bitwarden-run`.

```sh
# .envrc
export DATABASE_PASSWORD='bw://Prod DB/password'
```

```sh
qs-bitwarden-run run -- npm run dev
```

**Coding agents.** Wrap the agent the same way, with whichever variable it
reads its key from:

```sh
claude() { ANTHROPIC_API_KEY='bw://Anthropic/password' qs-bitwarden-run run --no-masking -- claude "$@"; }
```

**MCP servers.** Put a reference where the config would hold
an API key, and start the server through `run`. `--no-masking` leaves the
server's standard input and output untouched. Give the full path as `command`
if the client does not see `~/.local/bin`.

```json
{
  "mcpServers": {
    "example": {
      "command": "qs-bitwarden-run",
      "args": ["run", "--no-masking", "--", "npx", "-y", "your-mcp-server"],
      "env": { "EXAMPLE_API_KEY": "bw://Example/password" }
    }
  }
}
```

The server asks when the client starts it, so have the vault unlocked; a
client with a short startup timeout may give up before you answer. This keeps
the key out of the config file, not out of reach: the server has it, and any
program running as you, the agent included, can read the server's
environment. An agent can also make requests of its own, so read the card
before you approve.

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
