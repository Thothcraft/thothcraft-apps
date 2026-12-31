#!/usr/bin/env bash
# Start the Linux desktop and tray using the Edge profile and normal account sign-in.
set -euo pipefail
cd "$(dirname "$0")"
unset ELECTRON_RUN_AS_NODE
export OMI_INSTANCE=edge
if [[ -n "${WAYLAND_DISPLAY:-}" ]]; then
  export ELECTRON_OZONE_PLATFORM_HINT=wayland
else
  export OMI_OZONE=x11
fi
exec node --env-file=config/thothcraft-edge.conf scripts/dev.mjs "$@"
