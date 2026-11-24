# 01 · Current-state review

Scope: source review on 22 Nov 2026 of the Thothcraft workspace (`C:\Users\ggad\Desktop\thothcraft`), a shallow clone of `BasedHardware/omi@main`, and `gadm21/radar`. "Exists" means source was found; it does not mean hardware-verified.

## 1. Thothcraft today

### 1.1 Repositories

| Dir | Remote | Role today | Fate in merged system |
|---|---|---|---|
| `thoth/` | `Thothcraft/thothNode` | Python node daemon: BLE subsystem, Wi-Fi provisioning, capture manager, estimators, local API (`:80`, `:5001`), React dashboard, Brain WS uplink | **Becomes the core of Room1** (`room1/` service host). Brain WS uplink kept and extended with sealed relay frames + usage reporting. |
| `whispy/` | `gadm21/whispy` | Sensor/model/actuator plugin SDK. Sensors: `csi`, `mmwhat` (BGT60TR13C via spidev), `dreamhat` (ifxradarsdk), `radio`, `zigbee`, `microphone`, `opencv-camera`, `sensehat`. Models: `occ` (`occ-rf-moe` 5 s, `occ-rf-hier` 15 s), `whisper-stt`, `face`, `opencv-person`. Processor: TorchScript. | **Kept** as the sensing/processing library inside Room1. New packages: `whispy-model-zone`, `whispy-model-har`. |
| `thothESP/` | `Thothcraft/thothESP` | ESP32-C6 unified CSI image (`send`/`recv`/`zb` roles), optional STA + HTTP dashboard `:5000` + mDNS, inbound sink `:5003`, ping traffic generator, ~140 Hz CSI | **Kept**; new `side=L|R` identity and "Room1-AP STA" default profile. |
| `thothApp/` | `Thothcraft/thothApp` | Flutter (Riverpod, go_router, flutter_blue_plus) gateway app: watch relay, earbuds voice session, node commissioning, GPS trace, timeline, chat, map | **Retired as a product**; its watch/earbuds/commissioning/GPS/timeline modules are **ported into the omi app fork**. |
| `thothWatch/` | `Thothcraft/thothWatch` | InfiniTime 1.16.99 fork (GPL-3): motion (accelerometer, ~10 Hz windows), BLE scan service, notifications, legacy DFU | **Kept**; raise IMU rate, add alarm/reminder sync (02 FR-WAT). |
| `thothBuds/` | (local, not pushed) | EriksPineBuds BES2300 fork with `thoth.wear/v1` GATT (`a06302xx-…`), gesture events, wired-only flashing | **Kept**; double-click → assistant gesture already modelled. Licence constraint stays (BES SDK not OSI). |
| `Brain/` | `Thothcraft/Brain` | FastAPI cloud backend on Railway; Postgres/Supabase; OpenAI transcription/chat/TTS; entitlements/Stripe; context builder; node WS relay | **Kept, slimmed (rev 2)**: accounts (+ Firebase token verification), omi-style plans/Stripe, usage counters, device registry, E2E relay, push. Content processing (OpenAI transcription/chat/TTS, context building) moves to Room1. |
| `ResearchPortal/` | Vercel | Next.js research/fleet portal | **Retired**; replaced by Hub (omi `web/app` fork). Room 3-D view components may be salvaged. |
| `website/` | Vercel | Vite marketing site | Kept (content update only). |
| `thoth-app/` | — | stale copy | Delete after confirmation. |
| `architecture/`, `audit/`, `acceptance/` | — | Previous specs and evidence | Superseded by this folder; kept as history. |

### 1.2 Reusable Thothcraft capabilities

| Capability | Location | Notes |
|---|---|---|
| BLE commissioning peripheral | `thoth/thoth/bluetooth/gatt.py` (UUID base `a06301xx-01c4-4d1e-9b2f-0011778899aa`) | **Security gap**: credentials characteristic is plain `write` with no authenticated session (see Oct-09 audit). Must be replaced by the authenticated protocol in 07 §4. |
| Wi-Fi provisioning | `thoth/thoth/provisioning/manager.py`, `wifi.py` (NetworkManager) | Reuse for STA side; add AP (`uap0`/USB dongle) management. |
| Wearable links | `thoth/thoth/bluetooth/pinetime.py`, `pinebuds.py`, `known.py` (HMAC-hashed addresses) | Node-side central links still useful when the phone is away. |
| Capture sessions | `thoth/thoth/capture/manager.py` → `~/.thoth/captures/<id>/` JSONL + manifest | Extended into the Session Bundle v1 (08 §2). |
| Observation envelope | `thoth/thoth/observations.py` (`schema, source_id, subject, value, units, confidence, sequence, timestamp, provenance`) | Kept as the internal event schema; becomes timeline input. |
| Room document | `thoth/thoth/room.py` (`room/v1`) | Extended with Room1 pose, zone geometry and calibration reference (08 §6). |
| ESP32 provisioning chain | `/api/v1/esp32`, `/api/v1/esp32/net` (credential push over serial) | Reused to push Room1-AP credentials and side label. |
| Radar DSP | `whispy_sensor_mmwhat/dsp.py` → RD/RA/RE/XY 24×24 view maps + clutter-masked SNR | Direct input to zone model (06). |
| Occupancy models | `whispy_model_occ/` (`icc_moe_5s.joblib`, `hier_late.joblib`) with unsupervised k-means/median recalibration | Baseline presence model; retrained per 06 §5. |
| Phone gateway logic | `thothApp/lib/features/watch/*`, `features/earbuds/*`, `data/trace_service.dart` | Ported to omi app as new device connectors and a GPS service. |

### 1.3 Known defects carried forward (from 2026-10-09 audit)

1. Any recent BLE sighting establishes occupancy (`thoth/thoth/estimators.py:160`). → Presence must come from radar/CSI evidence only.
2. IMU windows mix subjects (`estimators.py:178`). → HAR buffers are keyed per device/person.
3. Zone estimates stay confident when stale (`estimators.py:210`). → Every zone/presence output carries `valid_until`; expiry yields `unknown`.
4. Timestamp grouping ≠ clock sync (`capture/manager.py:154`). → Clock mapping per source (06 §6).
5. Unauthenticated commissioning write (`bluetooth/gatt.py:202,256`). → 07 §4.

## 2. Omi today (BasedHardware/omi, MIT)

| Component | Path | Technology | Cloud coupling | Fate |
|---|---|---|---|---|
| Mobile app | `app/` | Flutter, `provider` state, Firebase Auth, native BLE transport (Pigeon), WAL offline audio, phone-mic capture, l10n | `Env.apiBaseUrl` → omi backend; Firebase; PostHog; FCM | **Fork = Thothcraft phone app.** Base URL becomes a dynamic Room1 endpoint resolver; non-applicable features flagged off. |
| Backend | `backend/` | FastAPI (Py 3.11), ~130 routers; Firestore, Redis, Pinecone, Typesense, Neo4j, GCS, Cloud Tasks; STT Parakeet/Soniox/Modulate; LLM via OpenAI/gateway | Entirely cloud-native | **Not deployed.** Its Pydantic models and route contracts are the wire spec for Room1's *omi-compatible API subset* (07 §2). Reimplemented over SQLite + local models. |
| Firmware | `omi/firmware/omi` (CV1, nRF5340, Zephyr) | Opus audio GATT `19B10000`, button `23BA7924` (double-tap detected in `lib/core/button.c`), haptic, settings, time sync `19B10030`, SD storage `30295780`, diagnostics, MCUboot/SMP DFU; accel service `32403790` (`lib/core/accel.c`) | none | **Fork** with `CONFIG_OMI_ENABLE_ACCELEROMETER=y`, IMU timestamping, button → Thoth action mapping in app. |
| macOS desktop | `desktop/macos` | SwiftUI SPM; Rewind (screen capture + OCR), meeting detector, local transcription, floating bar, tasks, MCP/skills, local agent API | omi backend + Firebase | **Fork**; backend → Room1. |
| Windows/Linux desktop | `desktop/windows` | Electron + React + TS, better-sqlite3; rewind, OCR (.NET helper), audio, tasks, MCP, codingAgent, fileIndex | omi backend + Firebase | **Fork**; backend → Room1. |
| Web app | `web/app` | React 19 on `@tschk/moonshine`, served by Bun; `/home`, `/conversations`, `/connectors` | omi backend + Firebase | **Fork = Hub**; rebuilt as static bundle + relay/LAN client. |
| Plugins / integrations | `plugins/` (google-calendar, ms365, notion, dropbox, slack, …), `backend/routers/integrations.py`, `task_integrations.py`, `google_calendar.py` | Server-side OAuth callbacks with omi client secrets | **Adapted**: OAuth runs as PKCE public-client flows on phone/desktop; tokens sealed to Room1 (04 §6). |
| MCP server / SDKs | `mcp/`, `sdks/` | Python MCP + client SDKs | omi API | MCP server re-pointed at Room1 (local agent access). |

Key observation: the omi app calls **≈110 distinct backend paths** (grep of `app/lib` on `Env.apiBaseUrl`), dominated by `v1/conversations`, `v1/apps`, `v3/memories`, `v2/messages`, `v1/users/*`, `v1/action-items`, `v4/listen` (WS). Payments, referrals, wrapped, dream, announcements, developer webhooks and account migration are not meaningful on a self-hosted device and are hidden behind flags (07 §2.3).

## 3. Radar repository (`gadm21/radar`)

| Area | Content | Use |
|---|---|---|
| `E1/` | Multilink CSI extraction (`extract_multilink.py`), physical features, PCA studies | Feature code for per-link CSI descriptors (left/right link energy). |
| `E2/` | Model comparison; frozen v1–v3 evaluations; hierarchical PCA (1 s/5 s/15 s); RF/GBM/MLP; DL `RadarOnlyModel`/`FusionOccupancyModel` exported as TorchScript (`export_models.py`, input radar `(B,50,2,24,24)`, CSI `(B,128,52)`); LLM evaluation harnesses | Source of the pretrained occupancy models (`outputs/frozen_v3/models`, `hierarchy.joblib`) and training scripts to **retrain** with Room1 data. |
| `newtest/` | Whispy-format captures (empty/occupied), ESP32 sync report | Format reference; extra training data. |
| `paper/` | ICC paper + `NEXT_CAPTURE_PROTOCOL.md` | Defines the evaluation discipline adopted in 06 §5. |

Limits stated by the repo itself: validation and multilink test sessions are **single-class per capture**, four held-out test captures total; transitions and placement transfer are not yet demonstrated. Therefore the pretrained model is treated as a **presence prior**, and zone/direction models must be trained from new Room1 calibration sessions.

## 4. Gap summary

| Need (from request) | Exists | Gap |
|---|---|---|
| Omi UX + accounts + integrations | omi app/desktop/web + Firebase | Re-point to Room1, own Firebase project, PKCE OAuth, relay transport |
| No cloud compute | Brain + Supabase today; omi backend cloud-native | Room1 API (omi subset) + local STT/LLM/TTS/embeddings/search |
| Necklace IMU + double-click recording | CV1 IMU hardware + disabled accel service; double-tap in firmware | Enable/timestamp IMU; app gesture mapping; multimodal training sessions |
| Six-zone localization | Radar DSP views, CSI pipeline, occupancy models | Centre-radar + L/R CSI topology, zone model, calibration UX |
| HAR/posture (watch + necklace) | Watch motion stream; omi accel decoder | Higher IMU rates, per-subject HAR/posture models |
| GPS outdoor tracking | thothApp trace service | Port into omi app; place model |
| Notes, tasks, calendar on drives | omi action items/calendar (cloud) | rclone mounts, Markdown vault + backlinks, task folders + Codex runner, calendar sync on Room1 |
| Timeline of model outputs | thothApp timeline (Brain-backed) | Room1 timeline service + new Timeline tab on phone/desktop/Hub |
