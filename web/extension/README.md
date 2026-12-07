# Thothcraft Companion — browser extension

Chrome/Edge (Manifest V3) companion that connects the browser to a local
**Edge Brain** (`thothcraft-brain`, `BRAIN_PROFILE=edge`), with a
**Cloud Brain** (`BRAIN_PROFILE=cloud`) for shared sign-in, device
registration and off-LAN relay. It is a digital sensor and an assistant
surface at once: it watches what you browse the way Whispy nodes watch
rooms, and it puts Thoth one click away on every page.

## Connectivity

```text
Chrome Extension
    │
    ├── Desktop daemon ── (native messaging) ──► Edge Brain
    ├── Direct LAN     ── (https / loopback) ──► Edge Brain
    └── Cloud Brain    ── (REST→WS relay) ─────► Edge Brain
```

| Priority | Route          | When used                                          |
| -------- | -------------- | -------------------------------------------------- |
| 1        | Desktop daemon | Thothcraft Desktop installed (`com.thothcraft.daemon`) |
| 2        | Direct LAN     | Edge Brain reachable locally                       |
| 3        | Cloud relay    | Off-LAN; tunneled via `POST /v1/nodes/{id}/api`    |
| 4        | Offline        | Nothing reachable — sensing keeps spooling         |

The router (`src/lib/conn.js`) probes in order, caches the winning route
for 45 s, and hands a route-agnostic `EdgeBrainClient` to every feature —
chat, memory, tasks, rooms and voice all work over whichever route is live.
Every transport is an injected `fetchImpl`, so the whole API surface runs
verbatim through the daemon or the cloud relay.

Personal browsing data is never persisted to Cloud Brain — the relay only
forwards requests. (True E2E `POST /v1/relay/{id}` sealed envelopes exist
server-side but have no cipher contract yet; the plain relay is used.)

## Sign-in

The extension shares the Thothcraft account system — no separate extension
account. Sign-in is Google OAuth brokered by Cloud Brain
(`GET /v1/auth/authorize` → `chrome.identity.launchWebAuthFlow` →
`POST /v1/auth/token`), and the resulting Firebase ID token authenticates
to **both** brains. First-run flow in settings: sign in → discover
registered Edge Brains (`/api/device/list`) → pick a default → the browser
registers itself as a `browser` device (`/api/device/register`) → choose
sensing permissions.

Credential-less setups still work: an Edge `accessKey` mints a session at
`POST /v1/edge/session`, or a `timelineKey` alone turns the extension into
a write-only collector (`X-Timeline-Key`), exactly like the macOS
`edge-activity-collector`.

## Interface surfaces

- **Toolbar popup** (340×380) — connection pill, sensing toggle, current
  page/activity, Ask / Save / New Task / Dashboard, task + notification
  counts. Badge: ● connected · amber paused · count of unread notices.
- **Sidebar** — four tabs (Chat, Timeline, Memory, Tasks), collapsible
  current-context card, per-turn attach toggles (page / tabs / memory),
  model picker, voice input, automation approval cards.
- **Settings** — account, connectivity diagnostics, digital sensing,
  privacy (blocklist, incognito, local purge), AI defaults, automation
  approvals, notifications, device registration + revocation.
- **Context menu** — ask / explain selection, save to memory, note,
  delegate, summarize, send file, watch for changes.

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
`POST /v1/local/timeline/observations`.

Granularity is opt-in per collection type: domains, titles, durations and
full-page content each have their own switch; a domain **allowlist**
restricts sensing to chosen sites, a **blocklist** suppresses chosen sites,
and incognito windows are never recorded.

## Automation modes

| Mode            | Behaviour                                                        |
| --------------- | ---------------------------------------------------------------- |
| Assist          | Reads authorized content and recommends — nothing executes.      |
| Interactive     | Runs `thoth-automation` workflows after an approval card.        |
| Autonomous      | Delegates the plan to a persistent agent on the Edge Brain.      |

Purchases, submissions and sensitive communications always need explicit
approval, regardless of mode.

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
src/background.js          service worker — sensing, spool, polling, routing, automation, message API
src/content.js             passive content script (page extract / selection)
src/popup/                 toolbar popup (status, quick actions)
src/sidepanel/             sidebar UI (Chat / Timeline / Memory / Tasks tabs)
src/options/               settings + first-run onboarding
src/lib/conn.js            connection router (daemon → direct → relay → offline)
src/lib/cloud.js           Cloud Brain client (auth broker, device registry, relay)
src/lib/auth.js            sign-in session manager (identity.launchWebAuthFlow)
src/lib/pkce.js            PKCE verifier/challenge for the OAuth broker
src/lib/edge-client.js     Edge Brain API client (mirrors EdgeTimelineClient.swift)
src/lib/tracker.js         digital sensor (focus segments → observations)
src/lib/categorize.js      domain → activity category
src/lib/automation.js      workflow DSL parse/validate/describe
src/lib/store.js           settings, account, session cache, spool, analytics
test/                      node:test units + chrome-stub/mock-brain e2e
```

## Test

```sh
npm test        # node --test test/*.test.mjs — 41 tests incl. router + mock-Brain e2e
npm run check   # syntax-checks every entry point
```

Privacy: sensing stays inside the allowlist you choose; observations go
only to the Edge Brain you configure. Automation never runs without an
explicit per-workflow approval in the sidebar.
