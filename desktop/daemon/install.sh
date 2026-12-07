#!/usr/bin/env bash
# Install thothd + thoth-nm for the current user:
#   * binaries     -> ~/.local/lib/thothcraft/
#   * NM manifest  -> Chrome + Chromium + Edge native-messaging dirs
#   * systemd unit -> thothd.service (enabled + started)
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
LIB="$HOME/.local/lib/thothcraft"
EXT_ID="${THOTHCRAFT_EXTENSION_ID:-thothcraft-edge@thothcraft.com}"

mkdir -p "$LIB"
install -m 0755 "$SRC/thothd" "$LIB/thothd"
install -m 0755 "$SRC/thoth-nm" "$LIB/thoth-nm"

manifest() {
  cat <<JSON
{
  "name": "com.thothcraft.daemon",
  "description": "Thothcraft desktop daemon native messaging shim",
  "path": "$LIB/thoth-nm",
  "type": "stdio",
  "allowed_origins": ["chrome-extension://$EXT_ID/"]
}
JSON
}

for dir in \
  "$HOME/.config/google-chrome/NativeMessagingHosts" \
  "$HOME/.config/chromium/NativeMessagingHosts" \
  "$HOME/.config/microsoft-edge/NativeMessagingHosts" \
  "$HOME/.var/app/com.google.Chrome/config/google-chrome/NativeMessagingHosts"; do
  mkdir -p "$dir"
  manifest > "$dir/com.thothcraft.daemon.json"
done

mkdir -p "$HOME/.config/systemd/user"
install -m 0644 "$SRC/thothd.service" "$HOME/.config/systemd/user/thothd.service"
systemctl --user daemon-reload
systemctl --user enable --now thothd.service

echo "thothd installed. Socket: \${XDG_RUNTIME_DIR:-~/.local/share/thothcraft}/thothd/thothd.sock"
echo "Credentials (0600): ~/.config/thothcraft/credentials.json"
echo "  {\"api_key\": \"<edge automation key>\", \"timeline_key\": \"<ingest key>\"}"
