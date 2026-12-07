# Browser extension — Developer Guide

## Overview

Thothcraft Companion — a Manifest V3 Chrome/Edge extension (`web/extension/`)
that connects the browser to Edge Brain. No build step: plain ES modules load
unpacked. `package.json` exists only for tests/scripts — never add bundler
config; the manifest references source files directly.

## Conventions

- Edge Brain API calls live only in `src/lib/edge-client.js`. Endpoints and
  auth mirror `desktop/macos/Desktop/Sources/Services/EdgeTimelineClient.swift`
  — change them together when the Brain contract moves (`server/edge.py`,
  `server/v1/` in thothcraft-brain). Cloud Brain calls (auth broker, device
  registry, `POST /v1/nodes/{id}/api` relay) live in `src/lib/cloud.js`.
- Route selection lives in `src/lib/conn.js` (daemon → direct → relay →
  offline). Transports are injected `fetchImpl`s into `EdgeBrainClient`, so
  feature code never branches on the route.
- Keep chrome.\* API usage inside `src/background.js` and `src/content.js`.
  Everything in `src/lib/` must stay importable in Node — tests run there.
  `auth.js` reaches `chrome.identity`/`chrome.storage` only inside
  functions; `conn.js` takes `nativeSend` as an injected dependency.
- Observations use the collector shape `{id, ts, kind:"digital", device,
label, detail?, duration_s?, source_id}`; `device` defaults to `chrome`,
  `source_id` names the sensor (`chrome.active_tab`, `chrome.download`,
  `chrome.memory`). IDs must be stable enough to dedupe server-side.
- Automation plans are user-approved only. `extractAutomation`/`validatePlan`
  are the trust boundary — never execute unvalidated steps.

## Verify

```sh
cd web/extension
npm test        # node:test — unit + e2e (chrome stub + mock Brain)
npm run check   # syntax-check all entry points
```

Manual: `chrome://extensions` → Developer mode → Load unpacked → point options
at a `BRAIN_PROFILE=edge` server (see `thothcraft-brain/deploy/edge/`).
