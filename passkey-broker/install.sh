#!/usr/bin/env bash
# Installs the passkey broker for one user: sudo ./install.sh [user]
# What it does and how to remove it: docs/passkeys.md.
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
user="${1:-${SUDO_USER:-}}"
[[ -z $user && -n ${PKEXEC_UID:-} ]] && user="$(id -nu "$PKEXEC_UID")"
[[ $user =~ ^[a-z_][a-z0-9_-]*$ && $user != root ]] && id "$user" >/dev/null ||
  { echo "Name the desktop user: sudo ./install.sh <user>" >&2; exit 1; }
here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

install -D -m 0755 "$here/qs-bitwarden-fido-broker" /usr/local/lib/qs-bitwarden-cli/qs-bitwarden-fido-broker
install -m 0644 "$here/qs-bitwarden-fido@.service" /etc/systemd/system/
sed "s/@USER@/$user/" "$here/qs-bitwarden-fido.socket" >/etc/systemd/system/qs-bitwarden-fido.socket
chmod 0644 /etc/systemd/system/qs-bitwarden-fido.socket
systemctl daemon-reload
systemctl enable qs-bitwarden-fido.socket
systemctl restart qs-bitwarden-fido.socket
echo "Passkey broker installed for $user."
