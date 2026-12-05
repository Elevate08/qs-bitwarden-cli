#!/usr/bin/env bash
# Capture README screenshots against a fixture vault.
#
# Stops the Omarchy shell and starts one with demo/bin ahead of it on PATH, so
# the plugin resolves `bw` to the shim and shows made-up data. Your real vault
# is never read, and the real shell is restored on the way out -- including if
# this script is interrupted.
#
#   ./demo/capture.sh [output-dir]     (default: docs/screenshots)
#
# How the real shell is kept off screen
# -------------------------------------
# The real shell must be stopped with `quickshell kill` (a clean exit), never a
# signal: Omarchy's launcher (omarchy-launch-shell) relaunches a shell that
# dies of a signal within about a second, the fixture shell then exits as a
# duplicate, and every keystroke and shot after that lands on the REAL vault.
# That happened once, with pkill, and the clips had to be shredded.
#
# So nothing is typed and nothing is captured until gate() has passed, and it
# is checked again before every keystroke and both before and after every
# shot: exactly one Omarchy shell instance, and it is the process this script
# started (by pid), its environment carries this run's nonce, the demo PATH and
# the expected QSBW_DEMO_STATUS, no launcher is alive to relaunch the real one,
# the fixture `bw` has logged a call, and the panel itself reports the fixture
# account. Any doubt aborts the run and deletes every shot it took. Shots are
# taken into the run's private directory and only moved into the output
# directory once the whole run has passed.
#
# Other Quickshell instances (voxtype's overlay, an offscreen e2e test shell
# with its own config and runtime dir) are not Omarchy shells and are left
# alone; only a config at /usr/share/omarchy/shell/shell.qml counts.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="${1:-$REPO/docs/screenshots}"
SHELL_DIR=/usr/share/omarchy/shell
SHELL_QML="$SHELL_DIR/shell.qml"
IPC=(qs -p "$SHELL_QML" ipc call io.github.elevate08.qs-bitwarden-cli)
FIXTURE_EMAIL=demo@example.com

for tool in grim magick wtype hyprctl quickshell jq ssh-keygen /usr/bin/python3; do
  command -v "$tool" >/dev/null || { echo "missing required tool: $tool" >&2; exit 1; }
done

mkdir -p "$OUT"

# The fixture vault's SSH key, made fresh for this run and deleted with it,
# so no private key is ever committed. demo/bin/bw reads it from here.
DEMO_KEY_DIR="$(mktemp -d)"
ssh-keygen -q -t ed25519 -N '' -C demo@example.com -f "$DEMO_KEY_DIR/id_ed25519"
export QSBW_DEMO_SSH_KEY="$DEMO_KEY_DIR/id_ed25519"

# The fixture shell's own data, state and cache. The plugin keeps its account
# list, learned suggestions and projected SSH keys under these, and the
# fixture shell must not read or rewrite yours; the keyring is already a shim
# (demo/bin/secret-tool). Your config (shell.json) and runtime dir are shared,
# since the shell needs them to draw at all -- which is also why nothing here
# toggles a setting: it would be written to your real shell.json.
DEMO_DIRS="$(mktemp -d)"
FIND_PANEL_ERR="$DEMO_DIRS/find-panel.err"
DEMO_DATA="$DEMO_DIRS/data"
DEMO_STATE="$DEMO_DIRS/state"
DEMO_CACHE="$DEMO_DIRS/cache"
STAGE="$DEMO_DIRS/shots"
(umask 077 && mkdir -p "$DEMO_DATA/qs-bitwarden-cli/accounts" "$DEMO_STATE" "$DEMO_CACHE" "$STAGE")
# demo/bin/bw appends a line per call here; gate() wants to see one.
export QSBW_DEMO_LOG="$DEMO_DIRS/bw.log"
# Marks the fixture shell's environment as this run's, so a fixture shell left
# by an earlier run cannot pass for this one.
RUN_NONCE="$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')"

FIXTURE_PID=""
FIXTURE_STATUS=""
# Set once the real shell has been stopped: only then does restore() restart it.
SHELL_STOPPED=0
RETURN_WS=""

# A second, made-up account beside the fixture's, so the account list has
# something to list. Never signed in: only its row is ever drawn.
seed_second_account() {
  cat > "$DEMO_DATA/qs-bitwarden-cli/accounts/registry.json" <<'JSON'
{"version":1,"active":"default","accounts":[{"slot":"0123456789abcdef","email":"work@example.com","userId":"11111111-1111-1111-1111-111111111111","server":"https://vault.bitwarden.eu","lastUsed":1}]}
JSON
}

# --- which shell is on screen ------------------------------------------------

# Every running Omarchy shell instance, by pid: from Quickshell's own instance
# list and from /proc, so an instance either one misses is still counted.
omarchy_shell_pids() {
  {
    quickshell list -a -j 2>/dev/null |
      jq -r --arg qml "$SHELL_QML" '.[] | select(.config_path == $qml) | .pid' 2>/dev/null || true
    local pid args
    for pid in $(pgrep -x quickshell 2>/dev/null || true); do
      args="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)"
      if [[ " $args " =~ \ -p\ ($SHELL_DIR|$SHELL_QML)/?\  ]]; then echo "$pid"; fi
    done
  } | sort -u | sed '/^$/d'
}

session_locked() { omarchy-hyprland-session-locked >/dev/null 2>&1; }

launcher_alive() { pgrep -f "omarchy-launch-shell" >/dev/null 2>&1; }

environ_has() { # environ_has <pid> <exact NAME=value line>
  tr '\0' '\n' < "/proc/$1/environ" 2>/dev/null | grep -Fxq -- "$2"
}

# Stops the shell in the Omarchy-approved way, and waits until it, and the
# launcher that would relaunch it, are both gone.
stop_omarchy_shell() {
  local i
  while timeout 30 quickshell kill -p "$SHELL_DIR" --any-display >/dev/null 2>&1; do :; done
  for i in $(seq 1 100); do
    if [ -z "$(omarchy_shell_pids)" ] && ! launcher_alive; then return 0; fi
    sleep 0.1
  done
  return 1
}

# Deletes everything this run captured and stops. restore() still runs.
abort() {
  echo "ABORT: $*" >&2
  echo "  deleting every shot this run took; nothing was written to $OUT" >&2
  rm -rf -- "$STAGE"
  exit 1
}

# gate: fail closed unless the fixture shell, and only it, is the one on screen.
gate() {
  [ -n "$FIXTURE_PID" ] || abort "no fixture shell was started"
  session_locked && abort "the session locked: the lock screen is up and the vault locks with it"
  launcher_alive && abort "omarchy-launch-shell is running and could relaunch the real shell"
  local pids
  pids="$(omarchy_shell_pids)"
  [ "$pids" = "$FIXTURE_PID" ] ||
    abort "expected exactly the fixture shell ($FIXTURE_PID), found: ${pids:-none}"
  kill -0 "$FIXTURE_PID" 2>/dev/null || abort "the fixture shell is gone"
  environ_has "$FIXTURE_PID" "QSBW_DEMO_RUN=$RUN_NONCE" || abort "the shell lacks this run's nonce"
  environ_has "$FIXTURE_PID" "QSBW_DEMO_STATUS=$FIXTURE_STATUS" || abort "the shell lacks QSBW_DEMO_STATUS=$FIXTURE_STATUS"
  tr '\0' '\n' < "/proc/$FIXTURE_PID/environ" | grep -q "^PATH=$REPO/demo/bin:" ||
    abort "the shell's PATH does not start with the fixture bin"
  [ -s "$QSBW_DEMO_LOG" ] || abort "the fixture bw has not been called"
  local status accounts
  status="$("${IPC[@]}" status 2>/dev/null || true)"
  [ "$status" = "$FIXTURE_STATUS" ] || abort "the panel reports status '$status', not '$FIXTURE_STATUS'"
  accounts="$("${IPC[@]}" accounts 2>/dev/null || true)"
  [ "$(jq -r '[.accounts[] | select(.active) | .email] | join(",")' <<<"$accounts" 2>/dev/null)" = "$FIXTURE_EMAIL" ] ||
    abort "the panel's active account is not $FIXTURE_EMAIL"
}

# Every keystroke goes through the gate first.
key() { gate; wtype "$@" 2>/dev/null || true; }
ipc() { gate; "${IPC[@]}" "$@" >/dev/null 2>&1 || true; }

restore() {
  local rc=$?
  rm -f "${XDG_DATA_HOME:-$HOME/.local/share}/qs-bitwarden-cli/ssh/Demo Deploy Key.pub"
  if [ "$SHELL_STOPPED" = 1 ]; then
    echo "restoring the real shell..."
    # The fixture shell goes first, with the same clean kill. Were it left for
    # omarchy-restart-shell, a fixture shell holding the screen lock (the
    # session locked mid-run) would make the restart refuse and leave it up;
    # with no locker running, the restart instead relaunches the real shell
    # and has it take the lock again.
    stop_omarchy_shell || true
    # Launched from Hyprland, so the real shell gets the session's
    # environment rather than this script's.
    omarchy restart shell >/dev/null 2>&1 || echo "  'omarchy restart shell' failed; run it yourself" >&2
  fi
  if [ -n "$RETURN_WS" ]; then
    hyprctl dispatch "hl.dsp.focus({ workspace = \"$RETURN_WS\" })" >/dev/null 2>&1 || true
  fi
  rm -rf -- "$DEMO_KEY_DIR" "$DEMO_DIRS"
  exit "$rc"
}
trap restore EXIT
trap 'exit 130' INT TERM

# start_shell <vault-state>
#
# The fixture shell is restarted per vault state rather than driven between
# them: the panel reads `bw status` once on open, so the logged-out screen
# cannot be reached from a running unlocked instance.
start_shell() {
  echo "starting shell with the fixture vault ($1)..."
  session_locked && abort "the session is locked"
  SHELL_STOPPED=1
  stop_omarchy_shell || abort "could not stop the Omarchy shell cleanly"
  : > "$QSBW_DEMO_LOG"
  FIXTURE_STATUS="$1"
  PATH="$REPO/demo/bin:$PATH" QSBW_DEMO_STATUS="$1" QSBW_DEMO_RUN="$RUN_NONCE" \
    XDG_DATA_HOME="$DEMO_DATA" XDG_STATE_HOME="$DEMO_STATE" XDG_CACHE_HOME="$DEMO_CACHE" \
    setsid quickshell -n -p "$SHELL_DIR" >/dev/null 2>&1 < /dev/null &
  FIXTURE_PID=$!
  # Wait for the panel to answer and the shim to be called, then gate.
  local i
  for i in $(seq 1 30); do
    sleep 1
    if [ -s "$QSBW_DEMO_LOG" ] && [ "$("${IPC[@]}" status 2>/dev/null || true)" = "$1" ]; then break; fi
  done
  sleep 2
  gate
  # Park the pointer so hover states and tooltips stay out of the shots.
  hyprctl dispatch 'hl.dsp.cursor.move({ x = 100, y = 100 })' >/dev/null 2>&1 || true
}

# Crop to the panel itself rather than a fixed box. The panel resizes with its
# content, and -- more importantly -- a loose crop would put whatever is behind
# it (windows, filenames, terminal scrollback) into the published image.
shot() { # shot <name>
  sleep 1
  gate
  local raw="$DEMO_DIRS/raw.png"
  grim "$raw"
  # And after: a shell swapped in during the grab must not leave its shot.
  gate
  local box err
  if box="$(/usr/bin/python3 "$REPO/demo/find_panel.py" "$raw" 2>"$FIND_PANEL_ERR")"; then
    magick "$raw" -crop "$box" +repage "$STAGE/$1.png"
    echo "  took $1.png  ($box)"
  else
    err="$(cat "$FIND_PANEL_ERR")"
    echo "  SKIPPED $1: ${err:-could not locate the panel border}" >&2
  fi
  : > "$FIND_PANEL_ERR"
  rm -f "$raw"
}

# open_detail <search text>
#
# Narrows the list to one item and opens it. Typing the name is steadier than
# counting Down presses: the list is sorted favourites-first and then by name,
# so an added fixture would silently shift every offset.
open_detail() {
  key "/"; sleep 1
  key "$1"; sleep 2
  key -k Down; sleep 1
  key "e"; sleep 2
}

# Back to an empty list from wherever open_detail left us.
clear_search() {
  key -k Escape; sleep 1
  key "/"; sleep 1
  key -M ctrl -k a -m ctrl
  key -k BackSpace; sleep 1
  key -k Down; sleep 1
}

# --- SSH signing approval ---------------------------------------------------
#
# Raised by a real signing request against the fixture shell's own agent with
# the throwaway key, and denied, so no signature is ever made. Needs "Act as
# your SSH agent" on in shell.json; this script does not turn it on.
capture_ssh_approval() {
  local sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/qs-bitwarden-cli/ssh-agent.sock"
  local pub="$DEMO_DATA/qs-bitwarden-cli/ssh/Demo Deploy Key.pub"
  local waited=0
  while [ ! -S "$sock" ] || [ ! -f "$pub" ]; do
    sleep 1; waited=$((waited + 1))
    if [ "$waited" -ge 10 ]; then
      echo "  skipped 13-ssh-approval: no agent socket or projected key (is 'Act as your SSH agent' on?)" >&2
      return 0
    fi
  done
  ipc close; sleep 2
  printf 'demo commit\n' > "$DEMO_DIRS/commit.txt"
  gate
  SSH_AUTH_SOCK="$sock" ssh-keygen -Y sign -n git -f "$pub" "$DEMO_DIRS/commit.txt" >/dev/null 2>&1 &
  local asker=$!
  sleep "${QSBW_SSH_SETTLE:-4}"
  shot 13-ssh-approval
  key -k Escape; sleep 1
  wait "$asker" 2>/dev/null || true
  ipc close
}

# --- secret injection approval ----------------------------------------------
#
# The card a `qs-bitwarden-run` request raises, here for a name two fixture
# items share ("GitHub"), so it shows the 2.0 picker with both items' website
# icons. Needs "Answer qs-bitwarden-run in terminals" on in shell.json. The
# request is denied with Escape; were it ever approved, `gh` would get the
# fixture's placeholder, not a real token.
capture_secret_approval() {
  local sock="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/qs-bitwarden-cli/secret-inject.sock"
  local cli="$REPO/bin/$(uname -m)-linux/qs-bitwarden-run"
  [ -x "$cli" ] || { echo "  skipped 17-secret-approval: no $cli" >&2; return 0; }
  local waited=0
  while [ ! -S "$sock" ]; do
    sleep 1; waited=$((waited + 1))
    if [ "$waited" -ge 10 ]; then
      echo "  skipped 17-secret-approval: no secret socket (is secret injection on?)" >&2
      return 0
    fi
  done
  ipc close; sleep 2
  gate
  GH_TOKEN="bw://GitHub/password" "$cli" run -- gh auth status </dev/null >/dev/null 2>&1 &
  local asker=$!
  # Long enough for both website icons to arrive.
  sleep "${QSBW_SECRET_SETTLE:-5}"
  shot 17-secret-approval
  key -k Escape; sleep 1
  kill "$asker" 2>/dev/null || true
  wait "$asker" 2>/dev/null || true
  ipc close
}

# --- park on an empty workspace ------------------------------------------------
#
# wtype types into whatever has focus. An empty workspace means a keystroke
# that misses the panel lands on nothing of yours, and nothing of yours is
# behind the panel when the desktop is grabbed.
park_workspace() {
  RETURN_WS="$(hyprctl activeworkspace -j | jq -r .id)"
  local ws
  for ws in $(seq 9 -1 4); do
    if [ "$(hyprctl workspaces -j | jq --argjson w "$ws" '[.[] | select(.id == $w and .windows > 0)] | length')" = 0 ]; then
      hyprctl dispatch "hl.dsp.focus({ workspace = \"$ws\" })" >/dev/null
      return 0
    fi
  done
  echo "no empty workspace between 4 and 9 to capture on" >&2
  exit 1
}

# A locked session cannot be captured -- the lock screen covers the panel and
# the vault locks with the screen -- and stopping the shell then takes the lock
# screen away with it, leaving Hyprland's failsafe up until a restart relocks.
if session_locked; then
  echo "the session is locked; unlock it and run this again" >&2
  exit 1
fi

park_workspace

# QSBW_ONLY_SSH=1 captures the approval shot alone.
if [ -n "${QSBW_ONLY_SSH:-}" ]; then
  seed_second_account
  start_shell unlocked
  capture_ssh_approval
else
  # --- logged out and locked ------------------------------------------------
  #
  # Each needs a shell of its own. QSBW_SKIP_SIGNED_OUT=1 leaves them out,
  # which keeps the real shell away for one restart instead of three.
  if [ -z "${QSBW_SKIP_SIGNED_OUT:-}" ]; then
    start_shell unauthenticated
    ipc open; sleep 4
    shot 12-login
    ipc close
    seed_second_account
    start_shell locked
    ipc open; sleep 4
    shot 11-locked
    ipc close
  else
    seed_second_account
  fi

  # --- unlocked, populated vault --------------------------------------------

  start_shell unlocked
  ipc open; sleep 5
  shot 01-vault-list

  open_detail "GitHub"
  shot 02-login-detail
  key "e"; sleep 2
  shot 03-edit-item
  key -k Escape; sleep 1
  clear_search

  open_detail "Demo Card"
  shot 04-card-detail
  clear_search

  open_detail "Dana Demo"
  shot 05-identity-detail
  clear_search

  key "f"; sleep 2
  shot 06-folder-drawer
  key -k Escape; sleep 1

  key "t"; sleep 2
  shot 07-type-filter
  key -k Escape; sleep 1

  key "g"; sleep 5
  shot 08-generator
  key -k Escape; sleep 1

  key -M alt -k s -m alt; sleep 3
  shot 09-sends
  key -k Escape; sleep 1

  # The settings categories (2.0): the list itself, not a page of one, since
  # some pages read your real shell.json and CLI tool bindings.
  key -M alt -k comma -m alt; sleep 3
  shot 10-settings
  key -k Escape; sleep 1

  key -M alt -k a -m alt; sleep 2
  shot 14-accounts
  key -k Escape; sleep 1

  # Watchtower: reused, weak and exposed passwords from the fixture's own.
  key -M alt -k h -m alt; sleep 4
  shot 15-watchtower
  key -k Escape; sleep 1

  ipc close; sleep 1

  # Quick Access, narrowed to the two items named GitHub.
  ipc quickAccess; sleep 3
  key "git"; sleep 3
  shot 16-quick-access
  ipc closeQuickAccess; sleep 1

  capture_secret_approval
  capture_ssh_approval
fi

# The run passed every gate: publish what it took.
gate
shopt -s nullglob
taken=("$STAGE"/*.png)
[ ${#taken[@]} -gt 0 ] || abort "no shots were taken"
mv -f -- "${taken[@]}" "$OUT/"
echo "done -> $OUT (${#taken[@]} shots)"
