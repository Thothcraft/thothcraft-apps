#!/usr/bin/env bash
# Launch the full desktop client in its own bundle against the local Brain.
set -euo pipefail
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export OMI_APP_NAME=omi-thothcraft
export OMI_THOTHCRAFT_EDGE=1
export OMI_SKIP_BACKEND=1
export OMI_SKIP_TUNNEL=1
export OMI_PYTHON_API_URL="${THOTH_BRAIN_URL:-http://127.0.0.1:18000}"
export THOTH_EDGE_URL="${THOTH_EDGE_URL:-$OMI_PYTHON_API_URL}"
export OMI_DESKTOP_API_URL="$OMI_PYTHON_API_URL"
export OMI_AUTH_API_URL="${THOTH_AUTH_URL:-https://api.thothcraft.com}"
exec "$script_dir/run.sh" "$@"
