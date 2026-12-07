# Thothcraft Companion — browser extension

Chrome/Edge (Manifest V3) companion that connects the browser to a local
**Edge Brain** (`thothcraft-brain`, `BRAIN_PROFILE=edge`). It is a digital
sensor and an assistant surface at once: it watches what you browse the way
Whispy nodes watch rooms, and it puts Thoth one click away on every page.

## Features

| Area                     | What it does                                                                                                      |
| ------------------------ | ----------------------------------------------------------------------------------------------------------------- |
| Context-aware sidebar    | Chat with Edge Brain; the current page (title, URL, excerpt, selection) is attached to every turn.                |
| Digital activity sensing | Records the active domain, tab title, duration and activity category to the unified timeline.                     |
| Unified timeline         | Sidebar shows per-minute observations alongside 10-minute Edge context reports.                                   |
| Web memory               | Save the page or a selection to `/v3/memories`; semantically retrievable by every client.                         |
| Task delegation          | Send the page/selection to the Edge's local model via `/v1/local-tasks/run`.                                      |
| Browser automation       | Agents can propose `thoth-automation` workflows; the panel shows every step and runs them only after you approve. |
| Cross-tab intelligence   | Compare and summarize all open tabs in one turn.                                                                  |
| File aggregation         | Completed text downloads (≤ 50 KB) are forwarded to the knowledge base (`/v2/files`).                             |
| Contextual notifications | New timeline reports, room occupancy transitions and finished tasks surface as notifications.                     |
| Smart home               | Rooms + occupancy from `/v1/rooms`; device actuators via `/v1/devices/.../actions`.                               |
| Voice                    | Mic → `/v1/edge/transcribe`; replies → `/v1/edge/speak` (double-click a reply).                                   |
| Productivity analytics   | Local per-day rollup of seconds per activity category (research, development, entertainment, …).                  |

## Install (dev)

1. `chrome://extensions` → **Developer mode** → **Load unpacked** → select this folder.
2. Options → set the **Edge Brain address** and **access key**:
   - Address: `https://…` anywhere, `http://localhost`/`127.0.0.1` for loopback (same rule as the macOS companion).
   - `accessKey` = `THOTH_EDGE_ACCESS_KEY` → exchanged for a 12 h token at `POST /v1/edge/session`.
   - `timelineKey` (optional) = `THOTH_TIMELINE_INGEST_KEY` → observations ship as a write-only collector via `X-Timeline-Key`, exactly like the macOS `edge-activity-collector`.
3. Click the toolbar icon to open the sidebar.

## How sensing works

The service worker follows `tabs.onActivated` / `onUpdated` /
`windows.onFocusChanged` / `idle.onStateChanged`. Each closed focus segment
becomes one timeline observation in the collector shape:

```json
{
  "id": "chrome:<device>:<minute>:<domain>",
  "ts": "…",
  "kind": "digital",
  "device": "chrome",
  "label": "github.com — repo",
  "detail": "https://…",
  "duration_s": 65,
  "source_id": "chrome.active_tab"
}
```

Observations spool in `chrome.storage.local` (offline-tolerant, like the
macOS `pending/` queue) and flush in batches to
`POST /v1/local/timeline/observations`. Set a **domain allowlist** in
options to restrict sensing to specific sites; turn off **record titles**
to log domains only.

## Automation DSL

A reply may contain a fenced block — the panel renders it as an approval
card before anything runs:

````markdown
```thoth-automation
{"name": "Search", "steps": [
  {"op": "goto", "url": "https://example.com"},
  {"op": "type", "selector": "#q", "value": "thoth"},
  {"op": "press", "key": "Enter"},
  {"op": "extract", "selector": ".result"}
]}
```
````

Ops: `goto`, `click`, `type`, `press`, `scroll`, `extract`, `wait`, `shot`.
Plans are capped at 24 steps and run in a dedicated background tab.

## Layout

```
src/background.js          service worker — sensing, spool, polling, downloads, automation, message API
src/content.js             passive content script (page extract / selection)
src/sidepanel/             sidebar UI (chat, timeline, rooms, tabs, actions)
src/options/               connection + sensing + behavior settings
src/lib/edge-client.js     Edge Brain API client (mirrors EdgeTimelineClient.swift)
src/lib/tracker.js         digital sensor (focus segments → observations)
src/lib/categorize.js      domain → activity category
src/lib/automation.js      workflow DSL parse/validate/describe
src/lib/store.js           settings, session cache, observation spool, analytics
test/                      node:test units + chrome-stub/mock-brain e2e
```

## Test

```sh
npm test        # node --test test/*.test.mjs — 33 tests incl. a mock-Brain e2e
npm run check   # syntax-checks every entry point
```

Privacy: sensing stays inside the allowlist you choose; observations go
only to the Edge Brain you configure. Automation never runs without an
explicit per-workflow approval in the sidebar.
