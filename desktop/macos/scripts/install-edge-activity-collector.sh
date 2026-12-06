#!/bin/bash
# Run as the logged-in Mac user after creating the private collector config.
set -euo pipefail
umask 077
root="$HOME/.thoth/edge-activity"
label=com.thothcraft.edge-activity
agents="$HOME/Library/LaunchAgents"
plist="$agents/$label.plist"
domain="gui/$(id -u)"

if [[ ${1:-} == --disable ]]; then
  if launchctl print "$domain/$label" >/dev/null 2>&1; then
    launchctl bootout "$domain/$label"
  fi
  rm -f "$plist"
  exit 0
fi

if [[ $# != 0 || ! -f "$root/config.json" ]]; then
  printf 'Create %s/config.json before enabling the collector.\n' "$root" >&2
  exit 2
fi

script_dir=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$agents"
xcrun swiftc -swift-version 6 -parse-as-library \
  "$script_dir/edge-activity-collector.swift" -o "$root/collector.next"
mv "$root/collector.next" "$root/collector"
if launchctl print "$domain/$label" >/dev/null 2>&1; then
  launchctl bootout "$domain/$label"
fi
/usr/bin/python3 - "$plist" "$label" "$root" <<'PY'
import pathlib
import plistlib
import sys

plist, label, root = sys.argv[1:]
with pathlib.Path(plist).open("wb") as stream:
    plistlib.dump({
        "Label": label,
        "ProgramArguments": [f"{root}/collector", f"{root}/config.json"],
        "RunAtLoad": True,
        "StartInterval": 60,
        "StandardErrorPath": f"{root}/collector.log",
    }, stream)
PY
launchctl bootstrap "$domain" "$plist"
