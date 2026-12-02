#!/bin/bash
# Writes the PAM service face unlock checks against, /etc/pam.d/qs-bitwarden-face.
#
#   scripts/setup-face-pam.sh [--remove]
#
# The panel's Set up button runs this in a terminal. It picks the face module
# that is installed (pam_glance.so, else pam_howdy.so), shows the exact file
# it will write, and writes it with sudo only after you confirm: owned by
# root, mode 0644. The panel ignores the file unless it is root-owned and
# writable by root alone, since whoever can write it decides what PAM
# accepts. --remove deletes it, after asking, which turns face unlock off.
#
# The service is only ever used by the panel's face unlock. The system's own
# prompts (sudo, the lock screen, login) are not changed.

set -euo pipefail
umask 022

service_file=/etc/pam.d/qs-bitwarden-face
modules=(pam_glance.so pam_howdy.so)
module_dirs=(/usr/lib/security /lib/security)

say() { printf 'setup-face-pam: %s\n' "$*"; }
die() { say "$*" >&2; exit 1; }

confirm() {
  local answer=""
  read -r -p "$1 [y/N] " answer || true
  case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
}

if [ "${1:-}" = "--remove" ]; then
  if [ ! -e "$service_file" ] && [ ! -L "$service_file" ]; then
    say "$service_file does not exist; nothing to remove."
    exit 0
  fi
  confirm "Delete $service_file? Face unlock stops working." || { say "nothing changed."; exit 0; }
  sudo rm -f -- "$service_file"
  say "removed $service_file."
  exit 0
fi
[ -z "${1:-}" ] || die "unknown argument: $1 (only --remove)"

module=""
for name in "${modules[@]}"; do
  for dir in "${module_dirs[@]}"; do
    if [ -f "$dir/$name" ]; then module="$name"; break 2; fi
  done
done
[ -n "$module" ] || die "no face PAM module found (looked for ${modules[*]} in ${module_dirs[*]}). Install glance or howdy first."

content="#%PAM-1.0
# Written by qs-bitwarden-cli's scripts/setup-face-pam.sh. Used only by the
# Bitwarden panel's face unlock; remove with that script's --remove.
auth       required    $module
account    required    pam_permit.so"

say "this will write $service_file (owner root:root, mode 0644):"
echo
printf '%s\n' "$content"
echo
if [ -e "$service_file" ] || [ -L "$service_file" ]; then
  say "it replaces the existing file:"
  echo
  sudo cat -- "$service_file" || true
  echo
fi
confirm "Write it?" || { say "nothing changed."; exit 0; }

tmp="$(mktemp)"
trap 'rm -f -- "$tmp"' EXIT
printf '%s\n' "$content" > "$tmp"
# install(1) replaces a symlink at the target with a regular file.
sudo install -o root -g root -m 0644 -- "$tmp" "$service_file"
say "wrote $service_file. Turn on \"Unlock with face\" in the panel's settings."
