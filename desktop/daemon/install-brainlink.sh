#!/usr/bin/env bash
# Install thoth-brainlink as a system service (root) — the headless
# brain box's BLE commissioning surface. Usage: sudo ./install-brainlink.sh
set -euo pipefail
SRC="$(cd "$(dirname "$0")" && pwd)"
install -m 0755 "$SRC/thoth-brainlink" /usr/local/lib/thothcraft/thoth-brainlink
install -m 0644 "$SRC/org.thoth.brainlink.conf" /etc/dbus-1/system.d/org.thoth.brainlink.conf
install -m 0644 "$SRC/thoth-brainlink.service" /etc/systemd/system/thoth-brainlink.service
systemctl daemon-reload
systemctl enable --now thoth-brainlink.service
