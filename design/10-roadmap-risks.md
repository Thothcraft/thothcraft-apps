# 10 · Repository strategy, roadmap, risks, open questions

## 1. Repository layout (`thothcraft-omi` monorepo)

Create the monorepo as a **fork of `BasedHardware/omi` with full history** (remote `upstream`), so upstream fixes can be merged. Thoth code is added in new top-level directories; omi directories are modified only at documented seams (patch list in `docs/omi-patches.md`).

```
thothcraft-omi/
├── app/                 # omi Flutter app  → Thothcraft phone app (new code in app/lib/thoth/)
├── desktop/macos/       # omi Swift desktop → Thothcraft macOS
├── desktop/windows/     # omi Electron      → Thothcraft Windows/Linux
├── web/app/             # omi web app       → Hub (static build)
├── omi/firmware/        # omi CV1 firmware  → Necklace1 (Kconfig/feature-bit changes)
├── backend/             # omi backend – NOT deployed; source of wire models + contract fixtures
├── room1/               # NEW · Room1 services (from thoth/thothNode): core, listen, llm, tts, sense, ble, relay, agent, drives, sync
│   ├── dashboard/       # from thoth/dashboard (local engineering dashboard)
│   └── contracts/       # omi-compat contract tests generated from backend/models
├── whispy/              # NEW · git subtree of gadm21/whispy (+ whispy-model-zone, whispy-model-har)
├── firmware/esp32/      # NEW · git subtree of Thothcraft/thothESP
├── firmware/watch/      # submodule Thothcraft/thothWatch (GPL-3, published)
├── firmware/buds/       # submodule thothBuds (private; BES SDK licence)
├── image/               # NEW · rpi-image-gen/pi-gen recipe for the Room1 OS image (models, codex, rclone)
├── brain/               # Thothcraft/Brain (Railway): accounts, Firebase verification, plans/payments, usage, relay, push
├── tools/               # dataset export (radar repo converter), signing, benchmarks
└── docs/                # this documentation
```

Branching: `main` (Thoth), `upstream-sync/<date>` branches for monthly merges; CI runs omi's own app/desktop/web checks plus Room1 tests and contract tests.

## 2. Phased roadmap

| Phase | Goal | Main work | Exit criteria |
|---|---|---|---|
| **P0 Feasibility & measurements** | De-risk the hardware/model assumptions | Pi 5 8 GB benchmarks (whisper base/small int8, 1–3 B GGUF, Piper, concurrent sensing); AP+STA (onboard vs USB dongle); CSI L/R topology pilot (direction separability on 3 sessions); radar range config for far band; CV1 IMU enable + power test; watch IMU 25–50 Hz; Firebase project + rules skeleton | Benchmark report replacing *(proposed)* targets in 02 §3.3; go/no-go on zone design; chosen LLM default |
| **P0.5 Brain thin backend (rev 2)** | Accounts/payments/privacy in the cloud | Firebase ID-token verification; omi plan catalog + Stripe checkout/portal/webhook + usage ledger; privacy settings + raw-upload gate; E2E relay route; deploy to Railway | Firebase-token request succeeds; test-mode checkout upgrades; raw upload refused without consent |
| **P1 Room1 core + phone re-point (LAN)** | omi app works against Room1 at home | `room1/core` with tier-A omi routes (listen, conversations, memories, messages, tts, action items, users basics, sync-local-files); Firebase JWT verify; commissioning v2 + claim; endpoint resolver + pinned TLS in app; flags hide tier C | Fresh Pi → commissioned → necklace conversation transcribed, summarised and chatted about with WAN unplugged |
| **P2 Multi-device phone + sessions** | Person1 package streams continuously | Device manager (multi-connection), PineTime/PineBuds connectors (port from thothApp), necklace IMU v2, gesture router, sensor uplink + outbox, GPS/state collectors, training sessions + quick labels, earbuds voice turn | 1 h four-device soak; necklace double-click training session yields complete bundle; earbuds voice turn offline |
| **P3 Sensing + timeline** | Six zones, presence, timeline UI | ESP32 `side`/AP profile; thoth-sense pipeline; presence retrain (radar repo); direction/band models; calibration wizard (phone + dashboard); timeline service + Timeline tab (phone) | Calibration report meets NFR-ACC-02 on held-out session in two rooms; timeline shows zone/presence/place |
| **P4 Drives, notes, tasks, calendar** | Productivity layer | PKCE OAuth + sealed tokens; rclone mounts + bisync; vault + backlinks; conversation→note; task folders + Codex runner + sandbox + templates; calendar sync + reminders → watch | Task "weekly steps chart" end-to-end from voice; Obsidian opens vault with working backlinks; reminder vibrates watch |
| **P5 Relay, Hub, desktop** | Away-from-home + all platforms | Relay client/server + Firestore rules + TTL; Hub static build (LAN + relay); desktop forks re-pointed + activity collector + Timeline/Notes/Tasks views | Same account works at home (LAN) and on cellular (relay) on phone, Hub, both desktops |
| **P6 HAR/posture, retraining, hardening** | Quality + release | HAR/posture models + bootstrap dataset; Models page (train/promote/rollback); OTA image with rollback; retention/export/delete; security review (commissioning, relay, sandbox); l10n; docs | Release checklist: NFR-SEC, NFR-OFF, NFR-ACC-03 met; external security review findings closed |

Dependencies: P1 → P2 → P3; P4 can start after P1; P5 after P1 (relay) and P3 (timeline UI parity).

## 3. Risks

| ID | Risk | Likelihood / impact | Mitigation |
|---|---|---|---|
| R-01 | Pi 5 8 GB cannot meet voice latency with RAG context while sensing runs | M / H | 1–1.5 B default, context cap, CPU weights, whisper-base live + small batch, P0 benchmark gate; optional external accelerator later |
| R-02 | Upstream omi changes very fast (≈130 backend routers, frequent app refactors); forks drift | H / M | Thin seams under `lib/thoth/`, patch list, monthly merges, contract tests catch API drift |
| R-03 | omi app assumes a single pendant (`device_provider`), multi-device refactor is invasive | M / M | Keep omi's pendant path for Necklace1; add a parallel `DeviceManager` for watch/buds/Room1 rather than rewriting omi's |
| R-04 | Google OAuth verification: full Drive and Calendar scopes are restricted/sensitive (security assessment) | H / M | Use `drive.file` + Picker for user-chosen folders, Calendar sensitive scope with verification; "testing" mode (≤ 100 users) during development; Microsoft Graph public client |
| R-05 | iOS background limits (3 BLE links + GPS + relay listener) and no FCM without cloud compute | H / M | BLE state restoration, significant-location updates, LAN push; document limitation; Q-1 |
| R-06 | CSI direction separability with ESP32s on the radar baseline is weaker in the far band | M / H | P0 pilot; forward/elevated ESP placement; radar azimuth fusion; UNKNOWN output; report per-zone accuracy honestly |
| R-07 | Radar config `config_3rx_3m` range too short for far band in larger rooms | M / M | Select/derive a ≥ 5 m config in P0; per-room `r_th` |
| R-08 | Onboard Wi-Fi AP+STA instability / forced shared channel | M / M | USB Wi-Fi dongle for sensing AP (recommended BOM item) |
| R-09 | Watch accelerometer-only and low rate limits HAR/posture | M / M | Necklace as primary posture source; raise watch ODR; radar elevation fusion in-room |
| R-10 | Agentic execution misuse / prompt injection from transcripts, files, notes | M / H | Sandbox per task, approved roots, egress allow-list, confirmation gates, untrusted-content tagging, audit log |
| R-11 | CV1 IMU streaming shortens battery or competes with audio bandwidth | M / M | ODR ≤ 52 Hz, batching, IMU pause when phone absent, P0 power test |
| R-12 | Licensing (BES SDK, Llama licence, Piper voice licences, InfiniTime GPL) | L / M | Licence register; ship Apache/MIT models by default (Qwen2.5, Whisper); no BES binaries |
| R-13 | Small, single-class pretrained radar dataset → poor transfer to new rooms | H / M | Treat as prior; mandatory per-room calibration; collect multi-class sessions with transitions (P3) |
| R-14 | Data loss on power failure / SD wear | M / H | NVMe required, SQLite WAL, LUKS, nightly encrypted backup to the user's drive |

## 4. Open questions

| ID | Question | Default assumed in these docs |
|---|---|---|
| Q-1 | ~~Off-LAN push on iOS~~ — **resolved (rev 2)**: Brain sends FCM/APNs with sealed payloads. | — |
| Q-2 | You named three task subfolders but listed two (inputs, outputs). | Third = `code/` (plus `runs/` for logs) |
| Q-3 | Multi-person households in v1 (several Person packages, member accounts)? | Data model supports it; v1 UX targets one person + guests as "unknown person" |
| Q-4 | Languages for STT/TTS/LLM? | English first; multilingual Whisper model selectable |
| Q-5 | Should Room1 record room audio itself (it has no mic today)? | No |
| Q-6 | Scope of migrating existing Brain/Supabase data (recordings, entities)? | Accounts + devices + captures metadata; raw files on request |
| Q-7 | Keep PineTime as Watch1, or also support omi's wristband designs? | PineTime only |
| Q-8 | Hub domain/hosting (Firebase Hosting vs existing Vercel)? | Firebase Hosting (static only) |
| Q-9 | Which API LLM besides Codex (e.g., OpenAI API for summaries when local quality is insufficient)? | Optional OpenAI API key; off by default |

## 5. Immediate next steps

1. Review and approve these documents; answer Q-1…Q-9.
2. Create `thothcraft-omi` as a fork of `BasedHardware/omi`, add `upstream`, import `thoth/` → `room1/`, `whispy/` and `thothESP/` as subtrees.
3. Create the Thothcraft Firebase project (Auth: Google + Apple; Firestore; Storage; Hosting); commit rules skeleton.
4. Run P0 benchmarks and the CSI L/R topology pilot; replace *(proposed)* targets with measured values.

## 6. Deployed state (2026-11-23)

**Brain (Railway, `api.thothcraft.com`)** — deployed and probed:
`/health` 200; `/v1/payments/*`, `/v1/users/me/*`, `/v1/privacy/*`
return 401 unauthenticated (routes live). Implemented: Firebase
ID-token verification (needs `FIREBASE_PROJECT_ID` once the project
exists), omi-style plan catalog (Free 18 000 s transcription + 30
questions/month; Pro unlimited + 1 000 questions), Stripe checkout/
portal/webhook, device usage counters, privacy consent gates on raw
upload and cloud processing, export/delete, sealed relay frames on
the node WS, push fan-out. 12 new tests pass; 4 pre-existing
`test_context_builder` failures unrelated.

**room1 (10.0.0.24, `room1.local`)** — `thothNode@main` deployed via
systemd, verified live against real hardware:

- Task-model hub: `presence-snr@1` scoring real radar frames
  (per-sector SNR, uncalibrated thresholds until EMPTY step),
  `zone-snr@1` gating on presence; heavy models selectable
  (`presence-occ-hier@2`, `zone-clf@1`, `har-gbm@1`) with honest
  "untrained" fallbacks. Runtime switching via `PUT` works.
- Calibration wizard endpoints live (`room` EMPTY + 6 zones,
  `activity` labelled IMU steps → thresholds, r_th, zone classifier,
  HAR GBM, upright posture reference).
- AI services installed and verified end-to-end: piper TTS
  (en_US-lessac-low, RTF ≈ 0.2), faster-whisper `base.en` STT
  (TTS→STT loop transcribed correctly), llama.cpp `llama-server` +
  Llama-3.2-1B Q4_K_M chat (auto-start ≈ 5 s cold, idle unload).
- Task folders `/home/gad/ThothTasks/<id>/{inputs,outputs,code,runs}`
  — created, run via local LLM → `outputs/report.md`; `codex` CLI
  0.171.0 installed and authenticated (`codex exec` verified).

**thothcraft-omi fork (branch `thoth`)** — client images:

- **Android APK** — `flutter build apk --flavor dev
  --dart-define=OMI_APP_PROFILE=thoth` (JDK 21). Room tab wired in
  home switcher; Room1 local-API client + calibration wizard in
  `app/lib/thoth/`; `thoth` env profile → Brain.
- **Windows desktop** — `Omi-for-Windows-Setup-1.0.35.exe` (274 MB,
  signed, packaged-runtime verification PASS). OCR/audio/automation
  helper .exes skipped (no .NET SDK — degrades gracefully).
- **Web Hub** — `bun run build` → 31 routes in `.moonshine/` + `dist/`
  (static, ready to host).
- **CV1 firmware** — source delta committed (LSM6DSL accel @ 20 Hz);
  compiling via `build-cv1.sh` in the Zephyr CI container.
- **ESP32-C6 / PineTime / earbuds** — prebuilt images already exist in
  the sibling `thothESP`, `thothWatch`, `thothBuds` repos.

Env config landed: `FIREBASE_PROJECT_ID=thothcraft`, Stripe test-mode
prices + webhook secret on Railway; Codex OpenAI key on the Pi.

Not yet done: Firebase Auth providers + app registrations (real
`google-services.json`/SHA-1 then), Google OAuth client, Stripe
live-vs-test mode check on `STRIPE_SECRET_KEY`, drive mounts/bisync,
notes/calendar, release-signed APK, iOS/macOS builds (need a Mac),
CV1 OTA flash to a pendant, and per-room calibration on real captures
(accuracy numbers remain unevaluated until then).
