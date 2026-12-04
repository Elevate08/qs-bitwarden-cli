#!/bin/bash
# Writes the PAM service face unlock checks against, /etc/pam.d/qs-bitwarden-face.
#
#   scripts/setup-face-pam.sh [--module glance|howdy]
#   scripts/setup-face-pam.sh --remove
#   scripts/setup-face-pam.sh -h | --help
#
# The panel's Set up button runs this in a terminal. It picks the face module
# that is installed (pam_glance.so, else pam_howdy.so; override with --module),
# shows the exact file it will write, and writes it atomically as root only
# after you confirm: owned by root:root, mode 0644. The panel ignores the file
# unless it is a root-owned regular file writable by root alone in a root-owned
# directory, since whoever can write it decides what PAM accepts. --remove
# deletes it, after asking.
#
# The service is only ever used by the panel's face unlock. The system's own
# prompts (sudo, the lock screen, login) are not changed.

set -euo pipefail
umask 022

pam_dir=/etc/pam.d
service_file="$pam_dir/qs-bitwarden-face"
modules=(pam_glance.so pam_howdy.so)
module_dirs=(/usr/lib/security /lib/security)
howdy_config=/etc/howdy/config.ini

say() { printf 'setup-face-pam: %s\n' "$*"; }
die() { say "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage:
  scripts/setup-face-pam.sh [--module glance|howdy]
  scripts/setup-face-pam.sh --remove
  scripts/setup-face-pam.sh -h | --help

Options:
  --module <name>  Select PAM module (glance or howdy).
                   Defaults to pam_glance.so when both are installed.
  --remove         Delete $service_file after confirmation.
  -h, --help       Show this message and exit.
EOF
}

confirm() {
  local answer=""
  IFS= read -r -p "$1 [y/N] " answer || [ -n "$answer" ] || return 1
  answer="${answer#"${answer%%[![:space:]]*}"}"
  answer="${answer%"${answer##*[![:space:]]}"}"
  case "${answer,,}" in
    y|yes) return 0 ;;
    *) return 1 ;;
  esac
}

normalize_module() {
  case "$1" in
    glance) printf 'pam_glance.so' ;;
    howdy)  printf 'pam_howdy.so' ;;
    *) die "unknown module: $1 (expected glance or howdy)" ;;
  esac
}

action="install"
requested_module=""

if [ "$#" -gt 0 ]; then
  case "$1" in
    -h|--help)
      [ "$#" -eq 1 ] || die "unexpected extra argument: $2 (see --help)"
      usage
      exit 0
      ;;
    --remove)
      [ "$#" -eq 1 ] || die "unexpected extra argument: $2 (see --help)"
      action="remove"
      ;;
    --module)
      [ "$#" -ge 2 ] || die "--module requires a value (glance or howdy)"
      [ "$#" -eq 2 ] || die "unexpected extra argument: $3 (see --help)"
      requested_module="$(normalize_module "$2")"
      ;;
    *)
      die "unknown argument: $1 (see --help)"
      ;;
  esac
fi

if [ "$action" = "remove" ]; then
  if [ ! -e "$service_file" ] && [ ! -L "$service_file" ]; then
    say "$service_file does not exist; nothing to remove."
    exit 0
  fi
  if [ -d "$service_file" ] && [ ! -L "$service_file" ]; then
    die "$service_file is a directory; refusing to remove."
  fi
  confirm "Delete $service_file? Face unlock stops working." || { say "nothing changed."; exit 0; }
  sudo rm -f -- "$service_file"
  say "removed $service_file. Also turn off \"Unlock with face\" in the panel's settings (to delete the stored password envelope when fingerprint unlock is also off)."
  exit 0
fi

dir_stat="$(stat -L -c '%f:%u:%a' -- "$pam_dir" 2>/dev/null || true)"
if [[ ! "$dir_stat" =~ ^([0-9a-fA-F]+):([0-9]+):([0-7]{3,4})$ ]]; then
  die "$pam_dir is missing or could not be inspected."
fi
dir_fmt="${BASH_REMATCH[1]}"
dir_uid="${BASH_REMATCH[2]}"
dir_mode="${BASH_REMATCH[3]}"
if (( (16#$dir_fmt & 16#f000) != 16#4000 )); then
  die "$pam_dir is not a directory."
fi
if (( 10#$dir_uid != 0 )) || (( (8#$dir_mode & 8#022) != 0 )); then
  die "$pam_dir must be owned by root and writable only by root (found uid $dir_uid, mode $dir_mode)."
fi

found_modules=()
for name in "${modules[@]}"; do
  for dir in "${module_dirs[@]}"; do
    if [ -f "$dir/$name" ] && [ -r "$dir/$name" ]; then
      found_modules+=("$name")
      break
    fi
  done
done

module=""
if [ -n "$requested_module" ]; then
  for name in "${found_modules[@]}"; do
    if [ "$name" = "$requested_module" ]; then
      module="$name"
      break
    fi
  done
  [ -n "$module" ] || die "requested module $requested_module not found (looked in ${module_dirs[*]}). Note: howdy v3 (pam_howdy.so) is supported; howdy v2 uses pam_python.so."
else
  if [ "${#found_modules[@]}" -eq 0 ]; then
    die "no face PAM module found (looked for ${modules[*]} in ${module_dirs[*]}). Install glance or howdy v3 first (pam_howdy.so is supported; howdy v2 uses pam_python.so)."
  fi
  module="${found_modules[0]}"
  if [ "${#found_modules[@]}" -gt 1 ]; then
    other="${found_modules[1]}"
    other_short="${other#pam_}"
    other_short="${other_short%.so}"
    say "both ${found_modules[*]} were found; using $module (pass --module $other_short to use $other instead)."
  fi
fi

content="#%PAM-1.0
# Written by qs-bitwarden-cli's scripts/setup-face-pam.sh. Used only by the
# Bitwarden panel's face unlock; remove with that script's --remove.
auth       [success=done ignore=bad default=die] $module
auth       required    pam_deny.so
account    required    pam_permit.so
password   required    pam_deny.so
session    required    pam_deny.so"

print_proposed() {
  say "this will write $service_file (owner root:root, mode 0644):"
  echo
  printf '%s\n' "$content"
  echo
}

if [ -d "$service_file" ] && [ ! -L "$service_file" ]; then
  die "$service_file is a directory; refusing to overwrite."
elif [ -e "$service_file" ] && [ ! -L "$service_file" ] && [ ! -f "$service_file" ]; then
  die "$service_file is not a regular file; refusing to overwrite."
fi

print_proposed
if [ -L "$service_file" ]; then
  say "it replaces a symlink with a regular file."
elif [ -f "$service_file" ]; then
  say "it replaces the existing file."
  if [ -r "$service_file" ]; then
    echo
    LC_ALL=C cat -v -- "$service_file"
  fi
fi
echo

if [ "$module" = "pam_howdy.so" ]; then
  if [ ! -r "$howdy_config" ] || ! grep -Eq '^[[:space:]]*workaround[[:space:]]*=[[:space:]]*off[[:space:]]*$' -- "$howdy_config" 2>/dev/null; then
    say "warning: howdy asks PAM for a password unless \"workaround = off\" is set in $howdy_config (or the file could not be read to check). The panel aborts on any prompt that asks for input, so face unlock would always fail. Set \"workaround = off\" under [core] there."
    echo
  fi
fi

confirm "Write it?" || { say "nothing changed."; exit 0; }

sudo bash -c '
  set -euo pipefail
  umask 022
  dir="$1"
  dst="$2"
  mod="$3"
  content="$4"
  case "$mod" in
    pam_glance.so|pam_howdy.so) ;;
    *) printf "setup-face-pam: invalid module: %s\n" "$mod" >&2; exit 1 ;;
  esac
  if ! printf "%s\n" "$content" | grep -Fxq -- "auth       [success=done ignore=bad default=die] $mod"; then
    printf "setup-face-pam: content does not name module %s\n" "$mod" >&2
    exit 1
  fi
  dir_stat="$(stat -L -c "%f:%u:%a" -- "$dir" 2>/dev/null || true)"
  if ! [[ "$dir_stat" =~ ^([0-9a-fA-F]+):([0-9]+):([0-7]{3,4})$ ]] \
    || (( (16#${BASH_REMATCH[1]} & 16#f000) != 16#4000 )) \
    || (( 10#${BASH_REMATCH[2]} != 0 )) \
    || (( (8#${BASH_REMATCH[3]} & 8#022) != 0 )); then
    printf "setup-face-pam: unsafe target directory: %s\n" "$dir" >&2
    exit 1
  fi
  if [ "$dst" != "$dir/qs-bitwarden-face" ]; then
    printf "setup-face-pam: unexpected target path: %s\n" "$dst" >&2
    exit 1
  fi
  if [ -d "$dst" ] && [ ! -L "$dst" ]; then
    printf "setup-face-pam: %s is a directory; refusing to overwrite.\n" "$dst" >&2
    exit 1
  fi
  if [ -e "$dst" ] && [ ! -L "$dst" ] && [ ! -f "$dst" ]; then
    printf "setup-face-pam: %s is not a regular file; refusing to overwrite.\n" "$dst" >&2
    exit 1
  fi
  tmp="$(mktemp "$dir/.qs-bitwarden-face.XXXXXX")"
  trap "rm -f -- \"\$tmp\"" EXIT
  printf "%s\n" "$content" > "$tmp"
  chown 0:0 -- "$tmp"
  chmod 0644 -- "$tmp"
  mv -Tf -- "$tmp" "$dst"
  trap - EXIT
' _ "$pam_dir" "$service_file" "$module" "$content"

say "wrote $service_file. Turn on \"Unlock with face\" in the panel's settings."
