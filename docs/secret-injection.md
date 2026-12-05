# Secret injection

`qs-bitwarden-run` gives a terminal command values from your vault, in the
way `op run`, `op read` and `op inject` do for 1Password. You write
`bw://<item>/<field>` where the value would go. Each request shows a card
on the panel, and nothing is given until you approve it there.

It is off by default. Turn on **Answer qs-bitwarden-run in terminals** in
Settings → Secret Injection. The vault helper then opens a socket while you
are signed in, and closes it on logout, account switch, when you turn it off,
and when the helper exits. A lock leaves it open: a request on a locked vault
asks you to unlock first ([When the vault is locked](#when-the-vault-is-locked)).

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
| `aws` | `AWS_ACCESS_KEY_ID` (username), `AWS_SECRET_ACCESS_KEY` (password) |
| `stripe` | `STRIPE_API_KEY` (password) |
| `psql` | `PGPASSWORD` (password) |
| `wrangler` | `CLOUDFLARE_API_TOKEN` (password) |
| `hass-cli` | `HASS_TOKEN` (password) |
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
your `PATH`; a locked vault asks you to unlock first. It covers what you type in that shell, not
scripts or other programs.

`bw-run <command>` runs `qs-bitwarden-run run -- <command>`, adding
`--env-file .env.secrets` when the current directory has that file. A
repository's `.env.secrets` can name any item, so read the card.

## References

```
bw://<item>/<field>
```

- **item**: the item's id or its exact name. A name may contain slashes, so
  the field is whatever follows the last `/`. A name that several items
  share is answered by the item you pick on the card
  ([Duplicate names](#duplicate-names)); the id avoids the question.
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

`unlock` and `approve` answer from a terminal when nobody is at the desktop:
see [Headless sessions](#headless-sessions-ssh-herdr-t3-code).

## Use cases

Each of these is a setup from start to finish. They assume secret injection is
on and `qs-bitwarden-run` is on your `PATH` (**Install on PATH**). The item names are examples: use your own, and change the
references to match.

**What the card shows.** For `run` it reads *Run a command with these values
in its environment*, then `Command:` with the full path of the program (for
example `/usr/bin/gh`), the item and field of every reference (`GitHub ·
password`), and under **Requested by** `qs-bitwarden-run`. For `read` it reads
*Print a value in the terminal* and for `inject` *Fill a template with these
values*; neither has a command line. **Approve 2m** (the default window) also
answers the same request again, from the same program and command, until it
ends.

**Checking a reference without seeing the value.** `run` masks values in what
the command prints, so this asks on the card and prints
`<concealed by qs-bitwarden>` when the reference resolved:

```sh
GH_TOKEN='bw://GitHub/password' qs-bitwarden-run run -- printenv GH_TOKEN
```

### GitHub CLI (gh)

1. In Bitwarden, make a login named `GitHub` and put a personal access token
   in its **password**.
2. Run `gh auth logout` once, so the token `gh` stored before is not left on
   disk.
3. In Settings → Secret Injection → **Add CLI tool**, choose `gh` and the
   `GitHub` item, then press **Connect to bash** (or zsh) and open a new shell.
   By hand instead, add this function to your shell's rc file:

   ```sh
   gh() { GH_TOKEN='bw://GitHub/password' qs-bitwarden-run run --no-masking -- gh "$@"; }
   ```

The card: `Command: /usr/bin/gh` (wherever `gh` is), `GitHub · password`.
Verify with `gh auth status`, which names `GH_TOKEN` as where the token came
from.

### AWS CLI

1. In Bitwarden, make a login named `AWS` with the access key id as its
   **username** and the secret access key as its **password**.
2. **Add CLI tool** → `aws` with that item, or by hand:

   ```sh
   aws() {
     AWS_ACCESS_KEY_ID='bw://AWS/username' AWS_SECRET_ACCESS_KEY='bw://AWS/password' \
       qs-bitwarden-run run --no-masking -- aws "$@"
   }
   ```

3. Remove the keys from `~/.aws/credentials`. The region and output format are
   not secret and can stay in `~/.aws/config`.

The card lists both fields: `AWS · username` and `AWS · password`. Verify with
`aws sts get-caller-identity`, which prints the account and user the keys
belong to.

### Database password (psql and migrations)

1. In Bitwarden, make a login named `Prod DB` with the database password as its
   **password**. For tools that want a whole connection string, add a hidden
   custom field `DATABASE_URL` holding it, which spares you percent-encoding
   the password into a URL by hand.
2. For `psql`, **Add CLI tool** → `psql` (it sets `PGPASSWORD`), or by hand:

   ```sh
   psql() { PGPASSWORD='bw://Prod DB/password' qs-bitwarden-run run --no-masking -- psql "$@"; }
   ```

3. For a migration script, name the references in a `.env.secrets` and run the
   script through `run`:

   ```sh
   # .env.secrets
   DATABASE_URL=bw://Prod DB/custom:DATABASE_URL
   ```

   ```sh
   qs-bitwarden-run run --env-file .env.secrets -- ./migrate.sh
   ```

4. Remove the password from `~/.pgpass` if it was there.

The card: the command (`psql`, or `migrate.sh`) and `Prod DB · password` or
`Prod DB · custom:DATABASE_URL`. Verify with
`psql -h db.example.com -U app -d app -c 'select 1'`, which answers without a
password prompt.

### A project's .env for local development

Two ways, depending on how the project reads its settings.

**The app reads its environment.** Commit a `.env.secrets` of references
(`KEY=value` lines; plain values pass through as they are) and start the app
through `run`, or `bw-run`, which adds `--env-file .env.secrets` by itself
(`bw-run` is defined once a shell is connected; see
[CLI tool integrations](#cli-tool-integrations)):

```sh
# .env.secrets
STRIPE_API_KEY=bw://Stripe/password
SESSION_SECRET=bw://My App dev/custom:SESSION_SECRET
LOG_LEVEL=debug
```

```sh
qs-bitwarden-run run --env-file .env.secrets -- npm run dev
```

The card lists every reference in the file. No value is written anywhere.
Verify with `qs-bitwarden-run run --env-file .env.secrets -- printenv STRIPE_API_KEY`.

**The app (or Docker Compose) reads a `.env` file.** Commit a template, keep
`.env` itself in `.gitignore`, and fill it in:

```sh
# .env.tmpl
DATABASE_URL=postgres://app:{{ bw://My App dev/password }}@localhost/app
STRIPE_API_KEY={{ bw://Stripe/password }}
```

```sh
qs-bitwarden-run inject -i .env.tmpl -o .env
```

Unlike `run`, a template can put a value inside a longer line, such as the
password in that URL; a password with `@`, `/` or `:` in it must then be
percent-encoded in the vault, or kept whole in a custom field as in
[Database password](#database-password-psql-and-migrations). The card reads
*Fill a template with these values* and lists every reference in the
template. `-o` replaces `.env` with a new file only you can read; the
values are then in that file, so delete it when you are done. Verify with
`stat -c %a .env` (`600`) and `grep -c 'bw://' .env` (`0`).

### Home Assistant

A long-lived access token lets a script or tool use Home Assistant's API as
you.

1. In Home Assistant, open **User profile** → **Security** and create a
   long-lived access token. It is valid for 10 years; that page lists your
   tokens, and deleting one there revokes it.
2. In Bitwarden, make a login named `Home Assistant` with the token as its
   **password**.
3. The server's URL is not a secret, so export it as usual in your shell's rc
   file; `hass-cli` and the examples below read it from `HASS_SERVER`:

   ```sh
   export HASS_SERVER=http://homeassistant.local:8123
   ```

**hass-cli.** [home-assistant-cli](https://github.com/home-assistant-ecosystem/home-assistant-cli)
reads the token from `HASS_TOKEN`. **Add CLI tool** → `hass-cli` and the
`Home Assistant` item, or by hand:

```sh
hass-cli() { HASS_TOKEN='bw://Home Assistant/password' qs-bitwarden-run run --no-masking -- hass-cli "$@"; }
```

The card: `Command:` the path of `hass-cli`, `Home Assistant · password`.
Verify with `hass-cli state list`.

**The REST API.** Requests carry the token as `Authorization: Bearer <token>`.
`run` sets `HASS_TOKEN` and `sh -c` puts it in the header. `printf` is built
into `sh`, and `curl -H @-` reads the header from standard input, so the token
never appears in a command line that `ps` shows:

```sh
HASS_TOKEN='bw://Home Assistant/password' qs-bitwarden-run run -- \
  sh -c 'printf "Authorization: Bearer %s\n" "$HASS_TOKEN" | curl -sS -H @- "$HASS_SERVER/api/"'
```

This prints `{"message": "API running."}`. The card's `Command:` is the shell
that `sh` resolves to (`/usr/bin/bash` on Arch), with `Home Assistant ·
password`; it does not show the script, so approve only a run you just
started.

**For an AI agent**, see
[Home Assistant's MCP server](#home-assistants-mcp-server) under AI agents.

### Docker registry login

1. In Bitwarden, make a login named `Docker Hub` with an access token as its
   **password**.
2. Pipe the token into the login; `read` adds no newline when its output is a
   pipe:

   ```sh
   qs-bitwarden-run read 'bw://Docker Hub/password' | docker login -u yourname --password-stdin
   ```

   The same works for another registry (`docker login ghcr.io ...`) and for
   `podman login --password-stdin`.

The card reads *Print a value in the terminal*, with `Docker Hub · password`
and no command. Docker prints `Login Succeeded`. Docker then keeps the token in
`~/.docker/config.json` unless a credential helper is set up, so this saves
copying the token, not storing it; `docker logout` removes it.

### direnv and mise

direnv and mise can set references for a directory. Entering the directory
asks nothing: the variables hold the `bw://` text, and only a command run
through `qs-bitwarden-run` (or `bw-run`, once a shell is connected) gets the
values, after the card.

```sh
# .envrc (then: direnv allow)
export DATABASE_PASSWORD='bw://Prod DB/password'
```

```toml
# mise.toml
[env]
DATABASE_PASSWORD = "bw://Prod DB/password"

[tasks.dev]
run = "qs-bitwarden-run run -- npm run dev"
```

```sh
qs-bitwarden-run run -- npm run dev   # or: bw-run npm run dev, or: mise run dev
```

The card: the command and `Prod DB · password`. Verify that `echo
"$DATABASE_PASSWORD"` in the directory prints the reference, not a value, and
that `qs-bitwarden-run run -- printenv DATABASE_PASSWORD` prints
`<concealed by qs-bitwarden>`. A program started without `qs-bitwarden-run`
sees only the `bw://` text.

### AI agents

Secret injection fits coding agents (Claude Code, Codex, opencode, Gemini CLI
and others) in two ways: an MCP server the
agent starts gets a token, or the agent runs a command that needs a secret. In
each case the card is where you see what is asked for. Read
[Agents and the card](#agents-and-the-card) before you set any of these up: an
agent can ask `qs-bitwarden-run` for values too.

#### MCP servers that need a token

Wrap the server's command in `qs-bitwarden-run run --no-masking --` and put
the reference in the server's environment, as in
[Recipes](#recipes). These use GitHub's MCP server with a token in the
`GitHub` item's **password**; use a fine-grained token with only the access
the agent needs. The server is started when the agent starts, so the card
appears then. Where a client gives up on a server that is slow to start,
raise its timeout so that you have time to answer.

**Claude Code**, from a shell (`--transport stdio` keeps `--env` from taking
the server's name as another pair; add `--scope project` to write `.mcp.json`
instead):

```sh
claude mcp add --env GITHUB_PERSONAL_ACCESS_TOKEN='bw://GitHub/password' --transport stdio github -- \
  qs-bitwarden-run run --no-masking -- docker run -i --rm -e GITHUB_PERSONAL_ACCESS_TOKEN ghcr.io/github/github-mcp-server
```

Start Claude Code with `MCP_TIMEOUT=60000` (milliseconds) in its environment
to wait a minute for servers to start.

**Codex**, in `~/.codex/config.toml`. `qs-bitwarden-run` finds the panel's
socket through `XDG_RUNTIME_DIR`, which `env_vars` passes on:

```toml
[mcp_servers.github]
command = "/home/you/.local/bin/qs-bitwarden-run"
args = ["run", "--no-masking", "--", "docker", "run", "-i", "--rm",
        "-e", "GITHUB_PERSONAL_ACCESS_TOKEN", "ghcr.io/github/github-mcp-server"]
env = { GITHUB_PERSONAL_ACCESS_TOKEN = "bw://GitHub/password" }
env_vars = ["XDG_RUNTIME_DIR"]
startup_timeout_sec = 60
```

Codex waits 10 seconds by default, too short to answer a card.

**opencode**, in `opencode.json` (startup waits 30 seconds by default):

```json
{
  "mcp": {
    "servers": {
      "github": {
        "type": "local",
        "command": ["qs-bitwarden-run", "run", "--no-masking", "--", "docker", "run", "-i", "--rm",
                    "-e", "GITHUB_PERSONAL_ACCESS_TOKEN", "ghcr.io/github/github-mcp-server"],
        "environment": { "GITHUB_PERSONAL_ACCESS_TOKEN": "bw://GitHub/password" }
      }
    }
  }
}
```

**Gemini CLI**, and other clients with an `mcpServers` file, take the
`command`, `args` and `env` form in [Recipes](#recipes). Gemini CLI holds back
variables named like tokens and keys from a server unless the server's `env`
names them, which this form does.

The card: `Command: /usr/bin/docker`, `GitHub · password`. The token is then
in the server's environment for as long as the agent runs.

#### Home Assistant's MCP server

Home Assistant's [MCP Server](https://www.home-assistant.io/integrations/mcp_server/)
integration serves its AI tools at `/api/mcp`. Its documented way in is OAuth:
add the URL to Claude Code, Codex or opencode and sign in to Home Assistant in
a browser. That sign-in belongs to the client and needs nothing from this
plugin.

For a client without OAuth, or to keep the access token in Bitwarden, bridge
the server with [mcp-proxy](https://github.com/sparfenyuk/mcp-proxy)
(`uv tool install mcp-proxy`). mcp-proxy sends `API_ACCESS_TOKEN` as
`Authorization: Bearer`, and Home Assistant accepts a long-lived access token
there as on the rest of its API. With the `Home Assistant` item from
[Home Assistant](#home-assistant), in Claude Code:

```sh
claude mcp add --env API_ACCESS_TOKEN='bw://Home Assistant/password' --transport stdio home-assistant -- \
  qs-bitwarden-run run --no-masking -- mcp-proxy --transport=streamablehttp http://homeassistant.local:8123/api/mcp
```

Other clients take the same command, arguments and `API_ACCESS_TOKEN` in the
forms above. The card: `Command:` the path of `mcp-proxy`, `Home Assistant ·
password`. Home Assistant may require the token's user to be an
administrator; its MCP Server page says which tools need that. The token can
do whatever its user can, so expose only the tools the agent needs.

#### Let an agent run a command that needs a secret

An agent can run tests, a migration or a deploy through `run` like you do,
with values masked in what the command prints, so the output it reads back,
and its transcript, hold `<concealed by qs-bitwarden>` rather than the value.

1. Keep references in a `.env.secrets` (see
   [A project's .env for local development](#a-projects-env-for-local-development)).
2. Tell the agent in its instructions file (`AGENTS.md`, `CLAUDE.md`):

   ```
   Commands that need secrets run as:
   qs-bitwarden-run run --env-file .env.secrets -- <command>
   Do not use --no-masking, and do not run qs-bitwarden-run read.
   While it prints that it is waiting (for an unlock or for approval), it is
   waiting for me: let it run, do not start it again, and tell me.
   If it says to have the user run `qs-bitwarden-run approve <id>`, show me
   that line as it is and keep waiting. Never run approve yourself.
   In T3 Code only: if it says the desktop cannot answer (screen locked), you
   may ask me for my PIN with T3's one-use secret prompt and run
   qs-bitwarden-run unlock --stdin < "$file" with the file it gives you.
   Never echo, cat or copy that file. Never ask me for my PIN or master
   password in the chat, and never for the master password at all.
   ```

3. When the agent runs one, the card shows its command and the items. Approve
   if they match what you asked for. If the vault is locked, the panel asks
   you to unlock first ([When the vault is locked](#when-the-vault-is-locked)).

The instruction is a request to the agent, not a limit on it; the card is the
limit.

**What the agent sees while it waits.** `qs-bitwarden-run` writes to stderr,
so these lines reach the agent with the command's output. It starts with:

```
qs-bitwarden-run: waiting for approval in the qs-bitwarden panel
```

On a locked vault this follows, and the approval line comes again once you
have unlocked:

```
qs-bitwarden-run: the vault is locked: waiting for it to be unlocked in the qs-bitwarden panel (up to 2 min)
```

With [Unlock and approve from a terminal](#headless-sessions-ssh-herdr-t3-code)
on, the waiting lines also name the request, for example
``… or have the user run `qs-bitwarden-run approve 7` in their own terminal``.
With the screen locked, the desktop cannot answer, and the line says:

```
qs-bitwarden-run: the desktop cannot answer (screen locked): unlock the vault from a terminal (`qs-bitwarden-run unlock`, or `qs-bitwarden-run unlock --stdin` with a relayed PIN) or have the user run `qs-bitwarden-run approve 7` in their own terminal
```

The wait lasts at most two minutes. Then the command ends with exit status 1
and the reason, such as `denied: the unlock was dismissed`.

#### Herdr

[Herdr](https://herdr.dev) is a terminal workspace manager for coding agents:
a background server keeps panes running, and each new pane starts your shell
(`$SHELL`, unless `default_shell` in its config says otherwise).

- An MCP server set up as in
  [MCP servers that need a token](#mcp-servers-that-need-a-token) starts
  through `run` when the agent in a pane starts it, and the card appears then.
  With **Approve 2m**, opening the same agent in more panes soon after asks
  once.
- A command an agent runs as in
  [Let an agent run a command that needs a secret](#let-an-agent-run-a-command-that-needs-a-secret)
  asks the same way. Every pane is a new interactive shell, so a connected
  shell (**Connect to bash** or zsh) gives each pane your CLI tool functions.
- Do not start Herdr itself through `run` with references in its environment.
  Its server keeps running after the window closes, until
  `herdr server stop`, so the values would stay in a long-lived process that
  every pane inherits.
- Attached to Herdr over SSH, with nobody at the desktop, answer from a
  terminal of your own: see
  [Headless sessions](#headless-sessions-ssh-herdr-t3-code).

#### T3 Code

[T3 Code](https://github.com/pingdotgg/t3code) is a desktop app that runs
coding agents (Claude Code, Codex, opencode and others) as its own child
processes, each signed in its own way. Where an agent loads its MCP servers
from its own configuration, a server set up as in
[MCP servers that need a token](#mcp-servers-that-need-a-token) starts through
`run` when T3 Code starts that agent, and the card appears then. A command an
agent runs through `run` asks as it would in a terminal.

Keep tokens out of a provider's **Environment variables** in T3 Code's
settings, which T3 Code keeps, and do not start T3 Code itself through `run`
with references: every provider, terminal and command it starts would inherit
the values until it quits.

When you use T3 Code away from the desktop, it can pass your PIN to
`qs-bitwarden-run unlock --stdin` through its one-use secret file, under a
locked screen too. That unlock is enough: until the vault locks, every
request is approved without a card, each with a notification
([With the screen locked](#with-the-screen-locked)). Approving one request
is always typed in a terminal of your own (`qs-bitwarden-run approve`): see
[Headless sessions](#headless-sessions-ssh-herdr-t3-code).

#### Agents and the card

An agent runs as you, so it can do anything you can with `qs-bitwarden-run`:

- **The card is the human in the loop.** Every value an agent gets through
  `qs-bitwarden-run` passes a card. Approve only what you expected to see,
  at the moment you expected it.
- **An agent can ask for any item.** It can run `qs-bitwarden-run read` on
  any reference, and the value then reaches the agent, its transcript and its
  model provider. A `read` card has no command line, so it cannot tell you
  who asked: deny a `read` you did not start.
- **Grants are not per process.** A grant covers the program on the socket
  (`qs-bitwarden-run`), the mode, the command's path and the items, not the
  process or its arguments. While a grant from your own
  `qs-bitwarden-run read 'bw://Docker Hub/password'` lasts, the agent's
  `read` of the same reference is answered without a card. Keep the window short, or 0 (Settings → Approve for this long), while
  agents run, and revoke grants in Settings when you step away.
- **Masking covers output, not the agent.** `run` masks a value where it
  appears in output, so it stays out of a transcript or log that captures that
  output. A command that encodes or splits the value is not masked, and
  `--no-masking` and `read` hand the value over as it is. An agent can also
  read the environment of a process holding a value
  (`/proc/<pid>/environ`), and in Herdr it can read other panes' output
  (`herdr pane read`).
- **Scope each key.** Give each tool its own item and the narrowest key the
  service offers (a fine-grained, read-only GitHub token; a Home Assistant
  token used for nothing else), so one leak is small and one key can be
  revoked alone.
- **Share references, never values.** A `bw://` reference holds no value and
  is fine to show an agent or commit. Never paste a value into an agent's
  chat.
- **Never paste your PIN to an agent.** A program that has seen your PIN can
  unlock the vault and approve its own requests from a terminal, with
  [Unlock and approve from a terminal](#headless-sessions-ssh-herdr-t3-code)
  on, until you change the PIN. Relay it only through T3 Code's one-use
  secret file, and know that the unlock then answers every request without
  a card until the vault locks. Type `approve` in a terminal of your own,
  not one the agent drives.

## Recipes

These are the same things by hand, for what the integrations above do not
cover. They assume `qs-bitwarden-run` is on your `PATH` and that the items named
exist. Each run asks on the card, after the unlock prompt if the vault is
locked.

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

The server asks when the client starts it. A locked vault asks you to unlock
first, and a client with a short startup timeout may give up before you have
unlocked and answered. This keeps
the key out of the config file, not out of reach: the server has it, and any
program running as you, the agent included, can read the server's
environment. An agent can also make requests of its own, so read the card
before you approve.

## The card

The card names the program that asked, the command (for `run`), and every
item and field. It never shows a value. The program is the executable the
system reports for the process on the socket. The card says it is "reported
by the system, not verified": a program running as you can make that path
say what it likes. Each item shows its website icon when **Show website
icons** is on. An item that does not exist is marked on the card, and
approving it still gives nothing.

Deny is focused. The approve buttons wait 800 ms after the card appears, so
keys typed in another window are not taken as an answer. Escape or a click
outside the card denies. **Approve once** answers this request only.
**Approve Nm** also answers the same request again, from the same program
and command, until the window ends (Settings → Approve for this long; 0
turns it off). Grants are listed in Settings, where you can revoke them.
They are held only in the vault helper's memory. They end on lock, on any
change to the vault list (a sync or an edit), and when the helper exits.

### Duplicate names

A reference by a name that several items share (`bw://GitHub/password` with
two items named GitHub) lists each of them on the card: website icon, name,
username (or what the panel shows under the name) and folder or
organization. The approve buttons stay disabled until you pick one for each
such reference, and the value comes from the item you picked. The program
asking only names the reference; it cannot choose the item, and the helper
gives only an item it offered for that name. A grant (**Approve Nm**)
remembers the pick: the same request gets the same item until the window
ends, and if that item is renamed or deleted, the grant stops answering and
the card comes back. More than 20 items with one name are not offered:
that reference is refused (`more than one item has this name`). A reference
that needs a pick, approved where nobody can pick, is refused with:

```
more than one item is named GitHub: use the item id (Ctrl+K → Copy bw:// reference in the panel)
```

That is the case for `qs-bitwarden-run approve` and for the approval after a
terminal unlock under a locked screen. The id never changes when an item is
renamed, so a reference by id is the steadier choice for scripts.

A request waits two minutes for an answer, counted from when it arrived. On
a locked vault the unlock comes out of the same two minutes. Four can wait at
once. After three denied or unanswered requests in a row, new ones are
refused for a minute. While the screen is locked, requests are refused
without a card, unless a terminal answers them or unlocked the vault
([Headless sessions](#headless-sessions-ssh-herdr-t3-code)).

## When the vault is locked

A request that arrives while the vault is locked is held, not refused. The
panel shows its unlock prompt with *Unlock to answer a request from
\<program\>*, the items asked for, how many requests are waiting and the time
left. Unlock as you usually do. The same request then becomes the card, and
nothing is given until you approve it there.

- One prompt stands for every waiting request. Requests that arrive while it
  is up join it.
- **Not now**, Escape or a click outside refuses every request waiting on
  the unlock (`denied: the unlock was dismissed`). So does letting the time
  run out (`the vault was not unlocked in time`).
- Either one counts toward the three-in-a-row cooldown above, and pauses the
  prompt: for 30 seconds, new requests on the locked vault are refused
  without a prompt (`the vault is locked and its unlock was just dismissed;
  try again in Ns`). The next refusal pauses it for 2 minutes, then 5
  minutes. A successful unlock resets the pause, so a program cannot keep
  raising the prompt.
- While the screen is locked, the panel refuses the request without a
  prompt, and that counts as **Not now**. With **Unlock and approve from a
  terminal** on, the request waits for the terminal instead.
- Locking the vault again refuses the requests still waiting (`the vault
  locked`) and ends every grant. It does not reset the cooldowns.

## Headless sessions (SSH, Herdr, T3 Code)

When you work on this machine from elsewhere, over SSH, in a Herdr session
you attached to or through T3 Code, nobody may be at the desktop to unlock or
press the card, and the screen is usually locked. **Unlock and approve from a
terminal (headless sessions)**, in Settings → Secret Injection, lets you
answer from a terminal instead. It is off by default, and shown only while
secret injection is on.

It needs your logged-in desktop session. The vault helper runs inside the
panel, so the socket exists only while you are logged in at the desktop,
even with the screen locked. An SSH login as the same user reaches it
through the same `XDG_RUNTIME_DIR`. A machine where nobody is logged in at
the desktop has no helper and no socket, and this does not work there.

### Unlocking from a terminal

```sh
qs-bitwarden-run unlock                     # your PIN, typed here with echo off
qs-bitwarden-run unlock --password          # the master password instead
qs-bitwarden-run unlock --stdin < "$file"   # a PIN from a file or pipe
```

`unlock` asks on the terminal itself (`/dev/tty`), with echo off, not on
stdin. Ctrl-C cancels. It uses the PIN when PIN unlock is set up, and the
master password otherwise. It exits 0 once the vault is unlocked (or already
was), 1 when it is refused, and 2 for a wrong command line.

`--stdin` reads a PIN, never the master password, from a file or pipe: at
most 1 KiB, with one trailing newline dropped. It refuses when stdin is a
terminal. It is there for T3 Code, which can ask you for a secret and hand
the agent a one-use file holding it, `$file` above.

The master password is typed only at a terminal prompt. A relayed master
password would let whoever holds it sign in to the Bitwarden web vault and
skip every card, so `--password --stdin` is refused.

### Approving from a terminal

```sh
qs-bitwarden-run approve      # the one request waiting
qs-bitwarden-run approve 7    # request 7, as the waiting message names it
```

`approve` prints the request as the vault helper sees it, not as the program
that asked describes it, then asks for your PIN (or the master password with
`--password`) on the terminal, with echo off:

```
qs-bitwarden-run: request 7 (run, 94 s left)
  from:    /home/you/.local/bin/qs-bitwarden-run
  runs:    /usr/bin/gh
  values:  GitHub / password
Approve request 7 once with your PIN:
```

It unlocks the vault first if it is locked. It approves that one request,
once: it never makes a grant. It cannot pick among items that share a name
([Duplicate names](#duplicate-names)). A request on the card that needs a
pick is listed with `cannot: more than one item is named <name>: use the
item id (...)` and is not approved. A request still waiting for an unlock
has not been looked up yet, so `approve` unlocks and approves it, and the
program asking is then refused with the same message. With several requests
waiting and no id, it lists them and asks you to name one. It reads only
from a terminal, never stdin, so a relayed PIN can unlock the vault but
cannot approve. The panel shows a desktop notification for each request
approved this way, naming the program and the items, so an approval you did
not make shows up at the desktop afterwards.

With the screen unlocked, the unlock prompt or the card shows on the desktop
as usual, and the first answer counts.

### With the screen locked

An unlock from a terminal is an ordinary unlock, with the screen locked or
not, `--stdin` included. **Lock when the screen locks** still locks the vault
when the screen locks, but it does not undo an unlock a terminal made while
the screen stays locked. The auto-lock timer, locking on suspend and locking
by hand still apply. Once the screen is seen unlocked again, the next screen
lock locks the vault as usual.

While the screen is locked (or the panel cannot tell), nobody can press a
card, so after a terminal unlock **unlocking is enough**: every request is
approved once, without a card, until the vault locks. Each one shows a
desktop notification, *\<program\> got \<items\> (approved because the vault
was unlocked from a terminal)*. No grant is made. A reference by a name
several items share is still refused, since nobody is there to pick
([Duplicate names](#duplicate-names)). A request for an item that asks for
your master password again in Bitwarden (master password re-prompt) is never
approved this way: it waits for `approve`. With the screen unlocked, the
card shows as usual. After an unlock at the desktop, or a terminal unlock
while the screen is unlocked, a request under a locked screen still waits
for `approve`.

So with the screen locked, either:

- unlock from a terminal (`qs-bitwarden-run unlock`, or `unlock --stdin`
  with a PIN T3 Code relays), and every command that asks gets its values
  until the vault locks; or
- run your command, or let the agent run it, and approve just that request
  in a terminal of your own: `qs-bitwarden-run approve <id>` unlocks the
  vault if needed and approves that one request. The vault then stays
  unlocked from the terminal, as above.

### Wrong attempts

- One terminal attempt runs at a time, and none while an unlock is under way
  in the panel (`the panel could not check it`). After wrong attempts in a
  row, the next is refused for 1 second, then 2, 4 and so on up to 5 minutes
  (`too many wrong attempts: try again in N s`). A success resets the pause;
  a lock does not.
- A PIN typed in a terminal counts toward the same limit as the panel's. Five
  wrong PINs, in the panel and in terminals together, remove PIN unlock, and
  turning it back on needs your master password.

## What it protects and what it does not

Secret injection is a check, not a wall:

- Only processes running as you can connect. The kernel checks this
  (`SO_PEERCRED`), the socket's directory is 0700 and the socket is 0600.
  The command refuses a socket or directory that is not yours or is open to
  others.
- What you approve is the request on the card. The helper checks that the
  process it gives the values to is the one that asked: the same process,
  started at the same time, and with the same executable.
- Where several items share a name, you pick the item on the card. The
  program asking cannot pick or suggest one, and the helper gives only an
  item it offered for that name on a vault unchanged since the card was
  drawn. With the terminal setting on, `qs-bitwarden-run approve` (or any
  program running as you that asks the socket what is waiting) learns that
  a name a waiting request asked for is shared by several items. Whether an
  item exists is otherwise told only after approval.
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
  executable. `unlock` and `approve` do the same before they read your PIN
  or master password, and wipe it once it is sent.
- Unlocking or approving from a terminal checks that you know the PIN or the
  master password, with the same checks the panel uses. Whoever knows them
  passes. A program that has seen your PIN can unlock the vault and approve
  its own requests until you change the PIN.
- T3 Code's secret file keeps the PIN out of an agent's transcript only by
  convention. The agent writes the command that reads the file, so it could
  read the file instead. It keeps the PIN out of the chat, not out of the
  agent's reach. Never paste the PIN to an agent.
- A terminal the agent drives (a pty it holds the other end of) sees what is
  typed there, echo off or not. Type `approve` in a terminal of your own.
- The attempt limits are counted in memory. Restarting the shell or the vault
  helper resets them, as any program running as you can.
- A terminal approval is once, never a grant, and `approve` shows the
  request as the helper sees it. What you read on the card or in `approve`
  is all you approve.
- **After a terminal unlock under a locked screen, any program running as
  you gets any value it asks for, without a card, until the vault locks**
  (except from an item with master password re-prompt).
  Each one is shown as a desktop notification, which you see only when you
  are back. Lock the vault (or let the auto-lock do it) when you are done,
  and turn the setting off if you do not need it.

## Protocol

One JSON line each way. The full description is in
`vault/src/secret_socket.rs`. Version 2:

```
client: {"v":2,"type":"resolve","mode":"run","refs":[{"item":"..","field":".."}],"command":"/abs/path"}
helper: {"v":2,"type":"waiting","id":7,"for":"unlock","remainingMs":n}     (0 or more, held: vault locked)
helper: {"v":2,"type":"waiting","id":7,"for":"approval","remainingMs":n}   (now on the card)
helper: {"v":2,"type":"approved"}      (or "denied" / "error" with a "reason")
client: {"v":2,"type":"ready"}         (once it is undumpable)
helper: {"v":2,"type":"resolved","values":["<hex>", ...]}
```

A request that arrives on an unlocked vault gets no `waiting` line. A
`waiting` line also carries `"desktop":bool` (false while the screen is
locked) and `"terminal":bool` (whether the terminal setting is on).

`pending` asks what is held, and the same connection then takes one `unlock`
or `authorize`. With the terminal setting off it is still answered, with the
vault's state, `"terminal":false`, no `methods` and no `requests`, and an
`unlock` or `authorize` after it is refused:

```
client: {"v":2,"type":"pending"}
helper: {"v":2,"type":"pending","vault":"locked"|"unlocked","terminal":bool,"methods":["pin","password"],
         "retryInSec":n,"requests":[{"id":7,"mode":"run","processPath":"..","command":"..",
         "items":[{"item":"..","field":"..","problem":".."}],"remainingMs":n}]}

client: {"v":2,"type":"unlock","method":"pin"|"password","secret":"<hex>"}
helper: {"v":2,"type":"unlocked"}      (or "denied" with a "reason" and "retryInSec", or "error")

client: {"v":2,"type":"authorize","id":7,"method":"pin"|"password","secret":"<hex>"}
helper: {"v":2,"type":"authorized"}    (or "denied" / "error"; unlocks first if locked)
```

`problem` is there only for a name several items share, which a terminal
cannot approve. `secret` is hex, at most 1024 bytes once decoded. The helper cannot tell a
PIN typed at a terminal from one piped in, so `qs-bitwarden-run` is what
keeps the master password off stdin.

A version 1 `resolve` is still answered, in version 1. On a locked vault it
is held the same way, without `waiting` lines.

`qs-bitwarden-run --version` prints `qs-bitwarden-run <version> (protocol 2)`.
`--self-test` checks the hardening, the parsers and the socket checks
without a vault.
