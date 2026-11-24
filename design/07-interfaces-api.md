# 07 · Interfaces and APIs

## 1. Conventions

- Base URL (LAN): `https://room1-<id>.local` (mDNS) or `https://<ip>`; TLS certificate pinned at claim. Relay carries the same requests (§5).
- Auth: `Authorization: Bearer <Firebase ID token>` (identical to omi `getAuthHeader()`); device tokens `Authorization: Device <token>` for ESP32/desktop collectors; scopes checked per route.
- JSON UTF-8; times are epoch milliseconds (`*_ms`) or RFC 3339 where omi models already use them (omi compatibility wins on omi routes).
- Idempotency: mutating requests accept `Idempotency-Key`; stream batches carry `(stream_id, seq)` and are de-duplicated.
- Errors: `{ "error": { "code": "string", "message": "string", "retryable": bool } }`.

## 2. Omi-compatible API subset (served by `thoth-core`)

Room1 implements the omi routes the forked clients call, reusing omi's Pydantic models from `backend/models/` for wire compatibility (NFR-MNT-02). Tiers:

### 2.1 Tier A — implemented with local semantics

| Route | Omi purpose | Room1 implementation |
|---|---|---|
| `WS /v4/listen?codec=opus&sample_rate=16000&language=…` | live audio → transcript segments | `thoth-listen` (VAD + whisper-base); same event frames as omi (segments, conversation lifecycle) |
| `POST /v2/sync-local-files`, `POST /v2/sync-capture-manifest`, `/v1/sync/audio/*` | WAL / SD-card offline audio sync | stored in media store; batch whisper-small; dedupe by omi file ids |
| `/v1/conversations/*`, `/v3/conversations*` (list, get, patch, delete, search, merge, photos, action items) | conversations | SQLite + FTS5; summaries/memories by local LLM |
| `/v3/memories*` | memories | SQLite + sqlite-vec |
| `POST /v2/messages` (SSE), `/v2/initial-message`, `/v2/voice-message/transcribe`, `/v2/voice-messages` | chat | `ChatService` + router (local LLM / Codex) |
| `POST /v2/tts/synthesize` | TTS | Piper |
| `/v1/action-items*` | tasks list | SQLite; promotable to Thoth tasks |
| `/v1/folders*`, `/v1/goals*`, `/v1/users/people*`, `/v1/episodes*`, `/v1/entities/*` | organisation | SQLite |
| `/v3/speech-profile*`, `/v4/speech-profile` | own-voice enrolment | local speaker embedding |
| `/v1/users/profile`, `/language`, `/time-zone`, `/transcription-preferences`, `/preferences/app`, `/onboarding`, `/geolocation`, `/client-state` | user settings | SQLite |
| `/v1/users/export`, `/v1/users/delete-account` | data rights | export bundle; local wipe + relay/Firestore cleanup |
| `/v1/integrations*`, `/v1/task-integrations*` | 3rd-party integrations | local adapters (Google/Microsoft); tokens supplied via §3.10 |
| `GET /v2/firmware/latest`, `/v2/firmware/stable` | device firmware | Room1-hosted images for Necklace1 (and Watch1 via Thoth endpoint) |
| `GET /v1/flags` | remote flags | static Thoth flag set (disables tier C UI) |

### 2.2 Tier B — local stubs with reduced function
`/v1/apps*`, `/v2/apps*` (only locally installed "apps" = Thoth agent templates and MCP servers), `/v1/users/daily-summaries*` (local LLM daily note), `/v1/users/me/usage` (local resource usage), `/v1/messaging/*` (disabled unless configured), `/v1/mcp*` (Room1 MCP server).

### 2.3 Routed to Brain (not Room1)
Account, plan and payment routes (`/v1/payments/*`, `/v1/users/me/subscription`, `/v1/users/me/usage`, `/v1/stripe/webhook`) are served by **Brain** (§5a); the app's endpoint resolver sends them there regardless of LAN state.

### 2.4 Tier C — not served (flag off in clients)
PayPal, retention offers, referrals, wrapped, dream runs, announcements/changelogs, developer webhooks, account migration/data-protection-level, fair-use admin, storefront, review/CSAT. Clients receive `404 {"error":{"code":"not_supported"}}` and the fork hides entry points.

## 3. Thoth extension API (`/v1/thoth/*`)

### 3.1 Claim, identity, time, health

| Method & path | Body / query | Response |
|---|---|---|
| `POST /v1/thoth/claim` | `{firebase_id_token, client_pubkey, client_name, platform}` | `{room_id, device_uid, room_pubkey, tls_fp}` — first call binds owner; later calls require owner token (adds client) |
| `POST /v1/thoth/clients` | `{client_pubkey, name, platform}` | enrol another client (owner/member) |
| `GET /v1/thoth/time` | — | `{server_ms, mono_ns}` for NTP-style sync |
| `GET /v1/thoth/health` | — | services, CPU/RAM/temp, stream rates, model versions, relay/WAN status |
| `POST /v1/thoth/members` / `DELETE …/{uid}` | `{email, scopes[]}` | invite / revoke |

### 3.2 Devices and associations

| Method & path | Notes |
|---|---|
| `GET /v1/thoth/devices` | all devices with status, battery, firmware, last_seen, rates |
| `PUT /v1/thoth/devices/{device_id}` | `{name, kind, model, person_id?, room_id?}` creates/updates association (time-bounded) |
| `POST /v1/thoth/devices/{device_id}/commands` | `{op: notify|alarm|session_state|firmware_update, args}` → routed to phone gateway or node central |
| `GET /v1/thoth/esp32` | side, channel, CSI rate, AP association, serial health |

### 3.3 Streams (sensor uplink)

`WS /v1/thoth/streams` — client → Room1 batches; Room1 → client acks.

```json
{ "type": "batch",
  "stream_id": "imu:necklace:CV1-8F2A",
  "schema": "imu.raw.v1",
  "device_id": "CV1-8F2A",
  "session_id": "ses_01JD…",          // optional
  "seq0": 18230, "n": 52,
  "clock": { "src": "sensor_tick_25us", "map": {"a": 2.5e-5, "b": 1732280000123.4, "unc_ms": 3.1} },
  "encoding": "cbor+zstd",             // or "json"
  "payload_b64": "…" }
```
Ack: `{ "type":"ack", "stream_id":"…", "upto_seq": 18281 }`. HTTP fallback: `POST /v1/thoth/streams/{stream_id}/batches`.

Schemas accepted: `imu.raw.v1`, `gps.fix.v1`, `phone.state.v1`, `phone.call.v1`, `media.now_playing.v1`, `desktop.activity.v1`, `desktop.state.v1`, `screen.frame.v1` (metadata; image via blob upload), `wearable.status.v1`, `wearable.gesture.v1`, `label.v1` (08 §3).

### 3.4 Sessions

| Method & path | Body | Response |
|---|---|---|
| `POST /v1/thoth/sessions` | `{mode: audio|training, participants:[device_id…], label_set?, notes?}` | `{session_id, start_at_ms, participants:[{device_id, status:"pending"}]}` |
| `POST /v1/thoth/sessions/{id}/ack` | `{device_id, ready: bool, clock}` | — |
| `POST /v1/thoth/sessions/{id}/labels` | `label.v1` | `{label_id, rev}` |
| `POST /v1/thoth/sessions/{id}/stop` | — | session summary (coverage, gaps, participants) |
| `GET /v1/thoth/sessions?from&to` / `GET …/{id}` / `GET …/{id}/bundle` | — | list / manifest / zip stream |

### 3.5 Timeline

| Method & path | Notes |
|---|---|
| `GET /v1/thoth/timeline?from_ms&to_ms&tracks=place,zone,presence,activity,posture,conversation,calendar,task,desktop,phone,session,label&person_id&resolution_s` | returns `{tracks: {<track>: [TimelineItem]}}` |
| `WS /v1/thoth/timeline/live?tracks=…` | pushes new/updated items |
| `POST /v1/thoth/timeline/corrections` | `{item_id, value, t0_ms?, t1_ms?, note?}` → creates `label.v1`, returns updated item |

`TimelineItem`:
```json
{ "item_id": "obs_01JD…", "track": "zone", "kind": "prediction",
  "t0_ms": 1732280400000, "t1_ms": 1732280520000,
  "value": {"zone": "L_NEAR", "label": "desk"}, "subject": "person:me",
  "confidence": 0.82, "model_version": "zone@1.3.0", "evidence": ["csi:L", "radar"],
  "stale": false, "ref": null }
```

### 3.6 Room, zones, calibration, models

| Method & path | Notes |
|---|---|
| `GET/PUT /v1/thoth/rooms/{room_id}` | `room/v2` document (08 §6), revision-checked (`If-Match`) |
| `GET /v1/thoth/rooms/{room_id}/live` (WS) | 2–5 Hz radar target dot, link energies, current zone (for calibration UI) |
| `POST /v1/thoth/calibrations` | `{room_id}` → wizard state machine; `POST …/{cal_id}/steps/{step}` start/stop; `GET …/{cal_id}/report`; `POST …/{cal_id}/accept` |
| `GET /v1/thoth/models` / `POST /v1/thoth/models/import` / `POST …/{model_id}/train` / `POST …/{model_id}/versions/{v}/activate` | inventory, import signed bundle, light retrain, promote/rollback |
| `GET /v1/thoth/models/active` | `{presence: "presence-snr@1", zone: "zone-snr@1", activity: "har-rules@1", options: {presence: ["presence-snr@1","presence-occ-hier@2"], …}}` |
| `PUT /v1/thoth/models/active` | `{task: presence|zone|activity, model: "<id>"}` → switches within ≤ 5 s, persisted (FR-MOD-01) |
| `POST /v1/thoth/calibrations/activity` | starts an activity calibration session (06 §4.1) → `{session_id, steps:[{label, duration_s}]}`; `POST …/{id}/steps/{n}/start|stop|retake`; `POST …/{id}/finish` trains/refreshes `har-gbm` and re-tunes `har-rules` |

### 3.7 Notes

| Method & path | Notes |
|---|---|
| `GET /v1/thoth/notes/tree` | vault tree |
| `GET/PUT/DELETE /v1/thoth/notes/{path}` | Markdown body; `If-Match: <etag>`; conflict → 409 with both versions |
| `GET /v1/thoth/notes/{path}/backlinks` | backlinks + unlinked mentions |
| `GET /v1/thoth/notes/search?q=` | FTS + semantic |

### 3.8 Tasks

| Method & path | Notes |
|---|---|
| `POST /v1/thoth/tasks` | `{title, goal, template?, inputs:[drive paths], route?: auto|local|codex, auto_approve?: bool}` → folder created |
| `GET /v1/thoth/tasks` / `GET …/{id}` | status, plan, runs |
| `POST /v1/thoth/tasks/{id}/approve` / `run` / `cancel` | lifecycle |
| `GET/PUT /v1/thoth/tasks/{id}/inputs/{file}` | edit configs (YAML/JSON/MD) |
| `GET /v1/thoth/tasks/{id}/outputs` / `…/outputs/{path}` | list / fetch (images, PDF, HTML, CSV preview) |
| `GET /v1/thoth/tasks/{id}/runs/{run_id}/log` (SSE) | live log |

### 3.9 Calendar and reminders

`GET /v1/thoth/calendar/events?from&to`, `POST/PATCH/DELETE /v1/thoth/calendar/events/{id}` (`{provider, calendar_id, title, start, end, attendees?, reminders?}`), `GET /v1/thoth/reminders`, `POST /v1/thoth/reminders/{id}/ack|snooze`.

### 3.10 Integrations and drives

| Method & path | Notes |
|---|---|
| `GET /v1/thoth/integrations` | providers, scopes, status, last sync |
| `POST /v1/thoth/integrations/{provider}/token` | **sealed box** `{ct}` containing `{client_id, refresh_token, access_token, expiry, scopes}` encrypted to Room1 key; plaintext never sent even over TLS |
| `DELETE /v1/thoth/integrations/{provider}` | revoke + unmount |
| `GET /v1/thoth/drives` / `POST /v1/thoth/drives/{provider}/roots` | mount status; approved agent roots |
| `POST /v1/thoth/agent/codex/login` | starts Codex device-login; returns verification URL + code for the owner |

## 4. BLE interfaces

### 4.1 Room1 commissioning service (`thoth.commission/v2`)

Vendor base kept from `thoth/thoth/bluetooth/gatt.py`: `a06301xx-01c4-4d1e-9b2f-0011778899aa`.

| Char | UUID | Props | Content |
|---|---|---|---|
| INFO | `a0630101` | read | CBOR `{proto:2, room_id, fw, caps:[radar,csi2,ap], state: unclaimed|claimed|recovery}` |
| RX | `a0630110` | write w/o response | framed messages client→Room1 |
| TX | `a0630111` | notify | framed messages Room1→client |

Framing: `hdr(1: ver|flags) seq(u16) frag(u8) nfrag(u8) payload…` with ATT-MTU sized fragments; reassembly timeout 5 s; acks by `seq`.
Handshake: `PAKE1 {X}` → `PAKE2 {Y, confirm_R}` → `PAKE3 {confirm_C}` (SPAKE2 over P-256, password = 8-digit setup code from QR, identities = `room_id` / `client_pubkey`). Subsequent payloads AEAD (XChaCha20-Poly1305), nonce = direction‖seq; replayed or out-of-window seq rejected.
Messages (CBOR): `CAPS?`, `WIFI_SCAN`, `WIFI_LIST{[ssid,rssi,sec]}`, `WIFI_JOIN{ssid,psk,hidden}`, `WIFI_STATUS{state, ip?, err?}`, `TLS_INFO{fp, mdns}`, `CTRL{op}` (post-claim small control: `reboot`, `status`, `pair_mode`), `ERROR{code}`.
After claim the service exposes only INFO (`state:claimed`) and authenticated `CTRL` for bonded owner phones; recovery mode (button 10 s) re-enables commissioning.

### 4.2 Necklace1 (Omi CV1, existing GATT, see `omi/firmware/docs/gatt-map.md`)

| Service | Use in Thothcraft |
|---|---|
| Audio `19B10000` (data `…01`, codec `…02`) | unchanged (Opus) |
| Button `23BA7924` / `23BA7925` | double-tap → `GestureRouter` (`recording.toggle` default) |
| Haptic `CAB1AB95` | feedback on start/stop/session states |
| Accel `32403790` / `32403791` | **enabled** (`CONFIG_OMI_ENABLE_ACCELEROMETER=y`); Thoth fork payload v2: `ver u8, n u8, t0_tick u24, dt_tick u16, n × (ax,ay,az,gx,gy,gz) i16` batched ≥ 100 ms; ODR via settings char |
| Time sync `19B10030` | phone writes epoch at connect (clock map anchor) |
| Storage `30295780` | offline audio sync unchanged |
| Features `19B10020` | new feature bit (next free) `IMU_V2` so the app detects the Thoth payload |

### 4.3 Watch1 (InfiniTime fork) and Earbuds1

- Watch: existing InfiniTime services (CTS `0x1805`, ANS/notifications, motion `00030000-…`, Thoth scan service `00040000-…`) + new **Thoth alarm char** (write `{id u16, epoch_s u32, kind u8, text utf8≤64}`; notify ack/snooze) and motion v2 (25–50 Hz batched).
- Earbuds: `thoth.wear/v1` unchanged (INFO `a0630201`, STATUS `…02`, EVENT `…03`, CONTROL `…04`; see `architecture/wearables-integration.md` §3).

## 5. Relay protocol (Brain node WebSocket)

Brain forwards sealed envelopes; it never stores or logs payloads.

- Client → Brain: `POST /v1/relay/{device_uuid}` with `Authorization: Bearer <Firebase ID token | Brain JWT>`, body `{cid, ct}` (base64 sealed box, ≤ 1 MiB). Brain checks the caller owns (or is a member of) the device, then sends `{"type":"relay","id":"<uuid>","cid":"…","ct":"…"}` on the node's `/v1/node/ws` socket and waits ≤ 30 s for `{"type":"relay_response","id":"…","ct":"…"}` → `200 {ct}`; `504` on timeout, `409` if the node is offline.
- Envelope plaintext (inside `ct`): `{v:1, id, method, path, headers{subset}, body, ts}`; sealed with `crypto_box` (X25519 + XSalsa20-Poly1305 via libsodium/PyNaCl) from client key to Room1 key; responses sealed back to `cid`.
- Client keys are enrolled on Room1 at claim (`POST /v1/thoth/clients`); Room1's public key is published on the Brain device record (`hardware_info.relay_pubkey`) so clients can fetch it with `GET /device/{uuid}`.
- Bodies > 1 MiB are chunked by the client (`chunk i/n` inside the envelope); live audio switches to Transcribe-Later in relay mode.
- Legacy plaintext `api_request` frames (CONTRACT.md §2) stay available for the local dashboard's portal mode until clients migrate; `PRIVACY_STRICT_RELAY=1` disables them.

## 5a. Brain API (thin backend)

All under `https://api.thothcraft.com`. Auth: Brain JWT (existing) **or** Firebase ID token (`Authorization: Bearer <id_token>`; verified against Google JWKS for `FIREBASE_PROJECT_ID`, user auto-linked by `firebase_uid`/verified email).

| Method & path | Purpose |
|---|---|
| `POST /v1/auth/firebase` | exchange a Firebase ID token for a Brain session (links or creates `user_account`); returns `{access_token, user}` |
| `GET /v1/payments/available-plans` | omi-shaped plan list: Free + Thothcraft Pro (monthly/annual price ids) + caller's current legacy plan |
| `POST /v1/payments/checkout-session` | `{price_id}` → `{url}` Stripe Checkout (subscription mode) |
| `POST /v1/payments/billing-portal` | → `{url}` Stripe Billing Portal |
| `DELETE /v1/payments/subscription` | cancel at period end |
| `POST /v1/stripe/webhook` | Stripe events (alias of existing `/api/stripe/webhook`) |
| `GET /v1/users/me/subscription` | omi `UserSubscriptionResponse` shape: subscription, transcription used/limit, chat quota, available plans |
| `GET /v1/users/me/usage?period=monthly` | usage counters (transcription seconds, chat questions, words, memories) |
| `POST /v1/usage/report` | Room1 (device token) reports counters `{period:"2026-11", transcription_seconds, chat_questions, words, memories, seq}` — idempotent by `(device, period, seq)` |
| `GET /v1/entitlements/me` | caps + remaining for Room1 cache (`{plan, allocations:{transcription:{limit,used}, chat:{limit,used}}, reset_at}`) |
| `GET/PUT /v1/privacy/settings` | `{cloud_backup: false, raw_upload: false, analytics: false}` (defaults for new users) |
| `GET /v1/privacy/export` / `DELETE /v1/privacy/data` | export / delete everything Brain holds |
| `POST /v1/relay/{device_uuid}` | E2E relay (§5) |
| `POST /v1/notify` | Room1 (device token) requests a push `{to:"owner", title_generic, ct}` |

## 6. ESP32 serial protocol additions (thothESP)

Console commands (921600 baud) added to the existing set (`role=`, `wifi=`, `name=`…):

| Command | Effect |
|---|---|
| `side=L` / `side=R` | persist side label (NVS `thoth/side`); echoed in `SELF_DATA` |
| `ap=<ssid>,<psk>` | alias of `wifi=` for the Room1 sensing AP |
| `ping=<hz>` | ping-traffic rate to gateway (CSI source), default 150 |
| `csi?` | rate, channel, last RSSI |

`CSI_DATA` line format unchanged (consumed by `whispy-sensor-csi`); `SELF_DATA` gains `side`.

## 7. Node local API — task models, AI services, tasks (implemented)

Bearer-token routes on Room1's local API (`thoth/local_api/server.py`):

| Method & path | Notes |
|---|---|
| `GET /api/v1/task-models` | per-task active model + registered options + trained/calibrated flags + latest predictions |
| `PUT /api/v1/task-models/active` | `{task: presence\|zone\|activity, model}` — runtime switch, persisted |
| `GET /api/v1/task-models/calibration` | session state (steps, current, sample counts) + saved calibration summary |
| `POST /api/v1/task-models/calibration/start` | `{kind: room\|activity, steps?}` |
| `POST /api/v1/task-models/calibration/step` | `{label, action: start\|stop\|retake}` |
| `POST /api/v1/task-models/calibration/finish` | fit thresholds/models, return the report |
| `GET /api/v1/ai/status` | STT/TTS/LLM install + load state |
| `POST /api/v1/ai/stt` | `{audio_b64 (wav), language?}` → local faster-whisper transcript |
| `POST /api/v1/ai/tts` | `{text}` → `{audio_b64 (wav)}` via piper |
| `POST /api/v1/ai/chat` | `{messages, max_tokens?, temperature?}` — auto-starts llama-server, idle unload |
| `POST /api/v1/ai/llm/stop` | unload the LLM |
| `GET /api/v1/tasks` / `POST /api/v1/tasks` | list / create `{title, goal, route: auto\|codex\|local}` |
| `GET /api/v1/tasks/{id}` | manifest + run records |
| `POST /api/v1/tasks/{id}/run` / `cancel` | lifecycle |
| `POST /api/v1/tasks/{id}/inputs` | `{name, data_b64}` upload an input file |
| `GET /api/v1/tasks/{id}/files?sub=outputs` / `…/file?path=` | list / fetch outputs (base64) |

Predictions are emitted as `zone.presence.v1`, `zone.zone.v1` and
`activity.har.v1` observations (edge-triggered) plus `prediction`
events, so the existing uplink and timeline surfaces pick them up
without new plumbing.
