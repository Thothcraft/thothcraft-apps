#!/usr/bin/env bash
# Launch the thothcraft edge app against the local edge brain.
cd "$(dirname "$0")"
exec env -u ELECTRON_RUN_AS_NODE \
  ELECTRON_OZONE_PLATFORM_HINT=wayland \
  OMI_OZONE=wayland \
  OMI_INSTANCE=edge \
  OMI_E2E_FAKE_AUTH=1 \
  OMI_E2E_TOKEN="$(cat /tmp/omi-token 2>/dev/null)" \
  ./node_modules/electron/dist/electron . --no-sandbox --remote-debugging-port=9222 "$@"
