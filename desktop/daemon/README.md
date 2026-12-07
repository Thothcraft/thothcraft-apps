# thothd — Thothcraft desktop daemon

Three parts, one installer:

| Component | Role |
|---|---|
| `thothd` | Headless service: desktop sensing, observation spool/ingest, credential custody, scoped API proxy, file aggregation, local control socket. |
| `thoth-nm` | Tiny Chrome native-messaging shim — bridges Chrome's stdio framing to the daemon's unix socket. Nothing else. |
| Desktop app | UI + lifecycle: installs/updates both, owns settings. |

The daemon is deliberately a separate process from the Electron app: sensing
and agent-adjacent duties must survive the UI closing or crashing, and the
restart cadence differs.

## Frame contract

One JSON object per connection on `$XDG_RUNTIME_DIR/thothd/thothd.sock`
(falls back to `~/.local/share/thothcraft/thothd/thothd.sock`):

```json
{"type": "ping"}
→ {"ok": true, "version": "0.1.0", "uptime_s": 12}

{"type": "status"}
→ {"ok": true, "edge_url": ..., "edge_reachable": true,
   "queued_observations": 3, "sensing": {...}}

{"type": "api_request", "method": "GET", "path": "/v1/local/timeline?minutes=60"}
→ {"ok": true, "status": 200, "body": "..."}   // or "bodyB64" for binary

{"type": "observe", "observations": [{"label": "Chrome: github.com", ...}]}
→ {"ok": true, "queued": 1}
```

`api_request` is scoped: paths must start with `/` and target `/health` or a
`/vN/` route, and auth/session/key-minting paths are denied. The daemon
injects `X-Api-Key` itself — client-supplied auth headers are stripped.
It's a local trust boundary, not a transport.

## Configuration

`~/.config/thothcraft/daemon.json` (all keys optional):

```json
{
  "edge_url": "http://127.0.0.1:18000",
  "sense_interval_s": 15,
  "flush_interval_s": 60,
  "collect_active_window": true,
  "collect_processes": true,
  "collect_idle": true,
  "watch_dirs": ["~/Downloads"]
}
```

`~/.config/thothcraft/credentials.json` (mode 0600, never leaves the host):

```json
{
  "api_key": "<automation key minted via POST /v1/automation/keys>",
  "timeline_key": "<THOTH_TIMELINE_INGEST_KEY on the brain>"
}
```

## Sensing

* Active window/title — `xdotool` or `xprop` (X11; Wayland degrades quietly).
* Idle time — `xprintidle` or `xssstate`.
* Top processes — `psutil` when installed, else a two-sample `/proc` scan.
* New files in `watch_dirs` — polling (no inotify dependency).

Observations flush to `POST /v1/local/timeline/observations` on the Edge
Brain; when the brain is unreachable they spool to
`~/.local/share/thothcraft/observations.spool.jsonl` (capped) and drain on
reconnect.

## Install

```sh
./install.sh                      # binaries + NM manifests + systemd --user
THOTHCRAFT_EXTENSION_ID=abc… ./install.sh   # pin the real extension id
```

The NM manifest is written for Chrome, Chromium, Edge, and flatpak Chrome.
Update `allowed_origins` (or set `THOTHCRAFT_EXTENSION_ID`) once the
extension's real ID is known — loaded/unpacked extensions get an ID from
their key field; the store assigns one on publish. The extension lives at
`web/extension/` — its daemon route (`src/lib/conn.js`) speaks the frame
contract above.
