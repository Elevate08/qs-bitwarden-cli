#!/usr/bin/env bash
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run with sudo." >&2; exit 1; }
systemctl disable --now qs-bitwarden-fido.socket 2>/dev/null || true
systemctl stop 'qs-bitwarden-fido@*.service' 2>/dev/null || true
rm -f /etc/systemd/system/qs-bitwarden-fido.socket '/etc/systemd/system/qs-bitwarden-fido@.service' \
  /usr/local/lib/qs-bitwarden-cli/qs-bitwarden-fido-broker /run/qs-bitwarden-fido.sock
rmdir /usr/local/lib/qs-bitwarden-cli 2>/dev/null || true
systemctl daemon-reload
echo "Passkey broker removed."
