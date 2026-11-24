# Thothcraft × Omi — requirements and design

Version 0.1 (draft for review) · 22 November 2026

This folder specifies the **target** system that results from merging Thothcraft with the open-source
[Omi](https://github.com/BasedHardware/omi) platform (MIT). It does not describe shipped functionality.
Reference clones used for this review live in `../../_omi_ref/` (`omi/` shallow clone of `main`,
`radar/` = `gadm21/radar`).

| # | Document | Contents |
|---|---|---|
| 01 | [Current-state review](01-current-state-review.md) | What exists today in Thothcraft, Omi and the radar repo; reuse / adapt / retire map |
| 02 | [Requirements](02-requirements.md) | Functional (FR) and nonfunctional (NFR) requirements with IDs and acceptance evidence |
| 03 | [Use cases](03-use-cases.md) | Actors, use-case diagrams, key use-case specifications |
| 04 | [Architecture](04-architecture.md) | Context, deployment, components, transports, sequence diagrams, security |
| 05 | [Class diagrams](05-class-diagrams.md) | Domain model, Room1 services, client modules, sensing pipeline |
| 06 | [Sensing and models](06-sensing-and-models.md) | Six-zone room model, calibration, fusion, HAR/posture, retraining, model inventory and 8 GB budget |
| 07 | [Interfaces and APIs](07-interfaces-api.md) | Room1 HTTP/WS API (omi-compatible subset + Thoth extensions), relay protocol, BLE GATT tables |
| 08 | [File formats](08-file-formats.md) | Session bundles, streams, notes vault, task folders, configs, model artifacts |
| 09 | [User interfaces](09-ui-wireframes.md) | Wireframes for phone, desktop, Hub, local dashboard, watch, earbuds/necklace feedback |
| 10 | [Roadmap and risks](10-roadmap-risks.md) | Repository/fork strategy, phases, risks, open questions |

Diagrams are Mermaid, embedded in the documents. Pre-rendered SVGs (rendered with mermaid-cli 11) are in [`diagrams/`](diagrams/), numbered in document order.

## Decisions recorded

Revision 2 (23 Nov 2026) supersedes D-01/D-02 of revision 1 and adds D-09…D-13.

| ID | Decision | Consequence |
|---|---|---|
| D-01 (rev 2) | **Privacy first, Brain kept thin.** Brain (FastAPI on Railway, `api.thothcraft.com`, code in `Brain/`) stays as the backend for accounts, payments, device registry, entitlement/usage ledger, and an end-to-end-encrypted relay. **All audio/IMU/radar/CSI processing and raw data stay on Room1.** | Brain never receives raw audio, transcripts or sensor samples unless the user explicitly opts into encrypted backup; relay frames between clients and Room1 are opaque ciphertext. Firestore/Firebase Storage relay of rev 1 is dropped (Brain's existing node WebSocket is the relay). |
| D-02 (rev 2) | **Identity = Firebase Auth (omi apps), verified by Brain.** | Brain verifies Firebase ID tokens (Google JWKS, configurable `FIREBASE_PROJECT_ID`) and links them to `user_account` rows; existing Brain JWT/Supabase logins keep working until the Thothcraft Firebase project exists and users migrate. |
| D-03 | **Desktop = both omi codebases** (`desktop/macos` Swift, `desktop/windows` Electron for Windows+Linux). | Two clients share one Room1 API contract and parity checklist. |
| D-04 | **Necklace1 = Omi CV1 consumer pendant (nRF5340).** | CV1 board already carries an LSM6DS3TR-C; omi firmware has `imu.c` + accel GATT service `32403790-…` but ships `CONFIG_OMI_ENABLE_ACCELEROMETER=n`. Thoth fork enables and timestamps it. |
| D-05 | **Room1 = Raspberry Pi 5, 8 GB.** | Model residency policy is mandatory (see 06 §7). Default local chat LLM is 1–1.5 B; 3 B is opt-in. |
| D-06 | **ESP32-C6 side nodes connect by USB to Room1** (power + CSI serial) **and associate to Room1's own AP** so CSI is measured on Room1→ESP-L and Room1→ESP-R traffic. | Two independent links give left/right spatial diversity. Room1 runs STA (upstream) + AP (sensing) concurrently. |
| D-07 | **Hub = fork of omi `web/app`; local dashboard = existing `thoth/dashboard`** extended. | Hub is a static, signed-in web client that reaches Room1 over LAN or relay; dashboard is the engineering/calibration console served by Room1. |
| D-08 | Docs live in a new top-level `thothcraft-omi/` directory intended to become the merged monorepo. | See 10 §1 for repository layout. |
| D-09 | **Payment model = omi's**: one paid plan (**Thothcraft Pro**, monthly/annual, Stripe Checkout + Billing Portal + webhooks) over a **Free** plan with omi's monthly caps (transcription 5 h = 18 000 s, chat 30 questions, hard cap); Pro = unlimited transcription, 1 000 chat questions/month. | Implemented in Brain on its existing Stripe integration with omi-compatible routes (`/v1/payments/*`, `/v1/users/me/subscription`, `/v1/users/me/usage`). Room1 meters local usage and reports counters (not content) to Brain; legacy Home/Research subscribers are grandfathered as Pro-equivalent. |
| D-10 | **Two models per sensing task, switchable at runtime**: a light model and a heavy model for presence, zone and activity/posture. | Presence light = per-direction radar SNR threshold; heavy = radar-repo `occ-rf-hier` fusion. Zone light = SNR sector + range threshold; heavy = trained direction/band classifier. Activity/posture light = IMU rules; heavy = GBM trained on calibration samples. Switch via Room1 API/UI per task. |
| D-11 | **STT and TTS: single, smallest models** (Whisper `tiny` int8; Piper `x_low`/`low` voice). | Lowest RAM/CPU on the Pi 5 8 GB; no model switching for speech. |
| D-12 | **LLM: smallest local model for chat; Codex for tasks.** Codex is installed on Room1 next to the mounted drive and works only inside a dedicated drive-synced tasks folder. | Default chat model ≈ 0.5–1 B Q4 (e.g., Qwen2.5-0.5B/1.5B-Instruct or Llama-3.2-1B-Instruct); agentic tasks always go to Codex. |
| D-13 | **Labelled IMU data comes from guided calibration sessions** where the user performs known activities (sleep/lie, sit, stand, walk, …) while necklace and watch IMUs (and Room1 sensors) are recorded. | Same Session Bundle format; feeds the heavy activity/posture model and threshold tuning of the light model. |

## Terminology

- **Room1** (canonical name; the Pi host runs `hostname=room1`, mDNS `room1.local` + `thoth-room1.local`; formerly Thoth One / thoth1 / thoth-chen): Pi 5 + BGT60TR13C radar (centre) + 2 × ESP32-C6 (`room1-esp-l` left, `room1-esp-r` right). Replaces the cloud backend.
- **Necklace1**: Omi CV1 pendant (audio, IMU, button). **Watch1**: PineTime (InfiniTime fork `thothWatch`). **Earbuds1**: PineBuds Pro (`thothBuds`).
- **Person1 package**: Room1 + Necklace1 + Watch1 + Earbuds1 — the complete kit for one person and their room.
- **Zone**: one of six room regions `{L,M,R} × {near,far}` defined relative to Room1's pose (06 §2).
- **Relay**: sealed frames on Brain's node WebSocket carrying only ciphertext between an authenticated client and its Room1.
- **Session**: a synchronized multi-device recording with one manifest (08 §2).
- **Task**: an agentic job executed on Room1 in its own folder on the mounted drive (08 §5).
