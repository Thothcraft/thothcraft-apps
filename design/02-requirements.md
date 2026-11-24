# 02 · Requirements

Keywords: **shall** = mandatory for v1; **should** = target, may be deferred with an explicit note. Numeric targets marked *(proposed)* are engineering targets to be confirmed on hardware in phase 0; they are not measurements.

## 1. Scope and constraints

- C-1 Room1 runs all data processing (STT, TTS, LLM chat, sensing models) and stores all raw data. Third-party APIs (Google, Microsoft, OpenAI for Codex) are called **from Room1 or a client** on the user's behalf and are optional (D-01 rev 2).
- C-2 Brain (Railway) is the only cloud service besides Firebase Auth and Stripe. It holds accounts, subscriptions, device registry, usage **counters**, and relays opaque ciphertext. It never holds plaintext audio, transcripts, sensor samples or model outputs unless the user opts into encrypted backup.
- C-3 Clients are forks of omi (`app`, `desktop/macos`, `desktop/windows`, `web/app`) and must remain mergeable with upstream for non-Thoth changes (NFR-MNT-01).
- C-4 Room1 hardware: Raspberry Pi 5 8 GB, BGT60TR13C radar HAT centred, two ESP32-C6 at left/right connected by USB, NVMe or ≥128 GB A2 storage *(proposed: NVMe required for vault/recordings)*.

### Actors
Owner (account holder), Household member (secondary person profile, optional account), Participant (sensed person without account), Room1, Necklace1, Watch1, Earbuds1, ESP32 node, Phone app, Desktop app, Hub, Local dashboard, Codex agent, External services (Google, Microsoft, OpenAI), Relay (Firebase).

## 2. Functional requirements

### 2.1 Accounts, identity and devices

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-ACC-01 | Users shall sign in with Google or Apple via Firebase Auth (Thothcraft project) on phone, desktop and Hub using omi's existing auth flows. | Fresh sign-in, sign-out, token refresh and revoked-session handling on all four clients. |
| FR-ACC-02 | Room1 shall be bound to exactly one owner account at claim time and shall verify Firebase ID tokens locally (cached JWKS) so LAN access works without internet once a session exists. | Disconnect WAN; previously signed-in phone continues to use Room1; a second account is denied. |
| FR-ACC-03 | The owner shall invite household members and assign per-resource scopes (view timeline, chat, notes, tasks, admin). | Member without `tasks` scope cannot create tasks; revocation takes effect on next request. |
| FR-ACC-04 | Existing Thothcraft (Supabase) users shall be migrated to Firebase identities without losing device ownership or recordings. | Migrated test account sees its prior devices and sessions. |
| FR-DEV-01 | The phone app shall discover, pair and maintain **simultaneous** connections to Room1, Necklace1, Watch1 and Earbuds1, with per-device status (connected, battery, firmware, last data, signal). | All four connected for 1 h with screen off; status page shows live rates. |
| FR-DEV-02 | Devices shall be associated with a person profile (Person1 package) and Room1 with a place/room; associations are time-bounded and editable. | Re-assign a watch to another person; historical data keeps the old association. |
| FR-DEV-03 | The phone app shall reconnect to known devices automatically (omi `SavedPendantReconnect` semantics) and report degraded states explicitly. | Power-cycle each device; reconnection without user action; UI never shows a stale "connected". |
| FR-DEV-04 | Firmware update shall be offered from Room1-hosted images: Necklace1 (MCUboot/SMP), Watch1 (InfiniTime DFU), ESP32 (USB via Room1). Earbuds remain wired-only. | Update each device from the phone with Room1 offline from WAN. |

### 2.2 Room1 commissioning and networking

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-R1-01 | On first boot (no network) Room1 shall advertise a BLE commissioning service discoverable by the phone app. | Fresh image, Ethernet unplugged: phone lists "Thoth Room1 · XXXX". |
| FR-R1-02 | Commissioning shall use an authenticated encrypted session bootstrapped from a printed setup code/QR (07 §4) and shall transfer the phone's current Wi-Fi network credentials (SSID entered or auto-filled, password entered where the OS cannot share it). | Wrong code rejected; replayed frames rejected; correct code joins the phone's network. |
| FR-R1-03 | After joining, Room1 shall be reachable at `room1-<id>.local` (mDNS) and by the phone through the claimed TLS identity (pinned). | Phone switches from BLE to LAN within 10 s of join *(proposed)*. |
| FR-R1-04 | Room1 shall run a private sensing AP for the ESP32 nodes and provision its credentials to them over USB; ESP32s have no route to the internet unless the owner enables it. | ESP32 associates to Room1-AP; `iptables` shows no forwarding from AP subnet by default. |
| FR-R1-05 | Room1 shall support re-commissioning to a new network and a physical reset action without reflashing. | Move between two networks; hold reset button 10 s restores commissioning mode. |
| FR-R1-06 | Room1 shall remain fully functional on LAN without internet; relay and third-party integrations degrade gracefully with visible status. | WAN cut: chat (local LLM), STT, TTS, sensing, timeline, notes cache continue. |

### 2.3 Capture, streaming and recording

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-CAP-01 | Necklace1 and Watch1 IMU shall stream continuously to the phone whenever connected and be forwarded to Room1 (buffered when Room1 is unreachable). | 24 h soak: ≥ 99 % sample coverage while in range *(proposed)*; gaps flagged. |
| FR-CAP-02 | While running, phone and desktop apps shall stream device state (battery, charging, network, screen on/off), GPS/location (phone; desktop coarse), foreground/background app activity, and relayed accessory readings to Room1. Desktop shall also stream screenshots/OCR per omi Rewind policy. | Timeline shows each stream with freshness; disabling a permission shows "denied". |
| FR-CAP-03 | Audio from Necklace1 shall be compressed on device (Opus, omi codec) and sent to the phone, which forwards it to Room1 `/v4/listen` live or stores it in the WAL for later sync. | Airplane mode recording later syncs and transcribes without duplicates. |
| FR-CAP-04 | Each stream sample shall carry source timestamp, sequence number and the phone/Room1 receive time; Room1 maintains a clock mapping per source (06 §6). | Clock reset on a wearable does not reorder samples. |
| FR-REC-01 | **Double-click on Necklace1 shall start recording; double-click again shall stop.** Haptic/LED feedback confirms each state change. | Ten start/stop cycles produce ten conversations/sessions with correct bounds. |
| FR-REC-02 | A phone setting "Recording scope" shall choose **Audio only** or **All sensors (training session)**. In training mode the double-click starts a synchronized Session on Room1 covering necklace audio + IMU, watch IMU, Room1 radar, both CSI links, phone GPS/state and desktop state. | Session manifest lists every participant with start ack, sample counts and clock offsets. |
| FR-REC-03 | Users shall annotate sessions live (quick labels: zone, activity, posture, free text) and later on the timeline; labels are versioned and distinct from predictions. | Labels exported in the bundle; edits keep revision history. |
| FR-REC-04 | Sessions shall be exportable as Session Bundle v1 (08 §2) and importable into the training pipeline. | Export → import → identical sample counts and checksums. |

### 2.4 Assistant: STT, LLM, TTS

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-AST-01 | Room1 shall transcribe audio locally with the smallest Whisper model (`tiny` int8, with VAD) through the omi `/v4/listen` contract (D-11). | Offline live transcript appears in the omi conversation UI. |
| FR-AST-02 | Room1 shall provide local chat with the smallest practical LLM (llama.cpp, ≈0.5–1 B instruct Q4) through omi `/v2/messages` (SSE), grounded on conversations, memories, notes, calendar, tasks and timeline (D-12). | Chat answers "where was I at 3 pm?" from timeline evidence with citations. |
| FR-AST-03 | Room1 shall synthesise speech locally with the smallest Piper voice (`x_low`/`low`) and serve omi `/v2/tts/synthesize`. | Earbuds hear answer with WAN off. |
| FR-AST-04 | **Double-click on Earbuds1 shall open a voice turn to the local LLM**: phone captures speech (buds HFP mic or phone mic), Room1 transcribes, answers and returns TTS to the buds. Buds receive session state feedback (`thoth.wear/v1` CONTROL `0x01`). | End-to-end voice turn with state tones listening→processing→speaking. |
| FR-AST-05 | The local LLM shall route requests needing filesystem/coding/agentic work to the **API agent (Codex CLI preinstalled on Room1)** using a router policy and editable input/output templates; the user sees the route decision and can override. | "Make a chart of my steps this week into my Tasks folder" → creates a task executed by Codex. |
| FR-AST-06 | Omi memory extraction, conversation summaries and action items shall be produced locally (local LLM for short jobs, API LLM if the owner enables it). | Conversation completes with title, summary, action items offline. |
| FR-AST-07 | Call and media metadata from the phone (call start/end, contact label if permitted, now-playing title/app) shall be recorded as timeline events. | Phone call appears on timeline with duration. |

### 2.5 Sensing and inference

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-SEN-01 | Room1 shall output room **presence** (`empty`/`occupied`/`unknown`) from radar + CSI using the retrained radar-repo model, with confidence and `valid_until`. | Held-out sessions meet NFR-ACC-01. |
| FR-SEN-02 | Room1 shall output **direction** `L`/`M`/`R` of motion using the two CSI links (spatial diversity) fused with radar range-azimuth. | Calibration walk + held-out walk confusion matrix per NFR-ACC-02. |
| FR-SEN-03 | Room1 shall output **range band** `near`/`far` using a calibrated radar range threshold. | Threshold stored in calibration record; held-out accuracy reported. |
| FR-SEN-04 | Direction × range shall map to six zones (`L-near … R-far`) that users can rename (e.g., "desk", "bed") and attach activity semantics to. | Zone renamed on phone appears on all clients. |
| FR-SEN-05 | A guided **calibration** shall be available on phone and local dashboard: empty-room capture, per-zone stand/walk captures, threshold fit, evaluation report, accept/reject. | Calibration record with metrics stored; zones unavailable until accepted. |
| FR-SEN-06 | Room1 shall infer **activity** (still, walking, running, stairs*, other) and **posture** (standing, sitting, lying, unknown) per person from Necklace1 + Watch1 IMU; each device contributes when present. | Per-class metrics on held-out subjects; missing device degrades confidence, not output validity. |
| FR-SEN-07 | Room1 shall maintain **absolute location** from phone GPS: places (home, work, custom), visits and outdoor tracks; indoor zone overrides place when Room1 detects the person. | Leaving home produces visit end + track; returning re-enters zone tracking. |
| FR-SEN-08 | Fusion shall attribute zone presence to a person only with supporting evidence (wearable link to phone in range of Room1, IMU motion correlated with radar motion); otherwise the zone occupant is "unknown person". | Two people: zone events not attributed by default. |
| FR-SEN-09 | Users shall retrain/fine-tune models on Room1 from labeled sessions (light models on Room1; heavier DL retraining offline via the radar repo scripts) and roll back to a previous model version. | New model version appears with evaluation; rollback restores previous outputs. |
| FR-MOD-01 | Each sensing task (presence, zone, activity/posture) shall have exactly two registered models — **light** and **heavy** — and the active one shall be switchable per task at runtime from phone, Hub or local dashboard without restarting services (D-10). | Switch presence light→heavy; next observation carries the new `model_version`; switch persists across reboot. |
| FR-MOD-02 | Presence light model shall threshold the clutter-removed radar SNR **per direction sector (L/M/R)**; thresholds are fitted from empty-room calibration (default `mean + k·std`, k = 3) and the room is occupied when any sector exceeds its threshold for ≥ N of the last M frames. | Empty-room capture yields `empty`; a person in any sector yields `occupied` with that sector as direction. |
| FR-MOD-03 | Presence heavy model shall be the radar-repo `occ-rf-hier` late-fusion model (radar + CSI) with its calibration routine. | Model loads from `whispy_model_occ/models/hier_late.joblib`; outputs probabilities. |
| FR-MOD-04 | Activity/posture light model shall use IMU rules (motion variance, step-frequency band energy, gravity inclination); heavy model shall be a GBM trained from labelled calibration samples. | Both produce `activity.v1`/`posture.v1`; heavy model trains on Room1 from ≥ 1 calibration session. |
| FR-CAL-IMU-01 | A guided **activity calibration** shall record labelled IMU (necklace + watch) and Room1 sensors while the user performs a scripted list of known activities: lie/sleep, sit, stand, walk, (optional) run, stairs, with per-step countdown and quick re-take. | Session Bundle contains one `label.v1` interval per step and IMU streams for each participating device. |

### 2.6 Timeline

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-TL-01 | Room1 shall serve a **timeline API** merging tracks: place/GPS, zone, presence, activity, posture, conversations, calendar events, tasks, desktop activity, phone state/calls/media, recordings, labels. | `GET /v1/thoth/timeline` returns all tracks for a day; live WS pushes updates. |
| FR-TL-02 | Phone, desktop and Hub shall show a new **Timeline** tab: day scrubber, stacked tracks, tap-to-inspect evidence, jump to conversation/note/task, and correction ("I was sitting, not lying"). | Correction becomes a label and is reflected on all clients. |
| FR-TL-03 | Timeline items shall show confidence and stale/unknown states; predictions and user-confirmed facts are visually distinct. | Visual check + API fields `kind: prediction|label|observation`. |

### 2.7 Drives, notes, tasks, calendar

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-DRV-01 | Users shall connect Google Drive and/or OneDrive from phone or Hub (PKCE OAuth); Room1 mounts them (rclone) with a local cache usable offline. | Files visible under `/srv/thoth/drives/<provider>`; offline read of cached files. |
| FR-DRV-02 | Room1 shall expose drive files to the agents (local and Codex) through a scoped tool interface restricted to approved roots. | Agent cannot read outside approved roots (path traversal test). |
| FR-NOTE-01 | Room1 shall create and maintain an Obsidian-compatible Markdown vault on the chosen drive (`Thoth/Notes`), with `[[wikilinks]]`, backlinks index, tags, daily notes, and notes auto-generated from conversations. | Open vault in Obsidian: links/backlinks resolve. |
| FR-NOTE-02 | Notes shall sync bidirectionally with the drive; conflicts are preserved as conflict copies, never silently overwritten. | Edit same note on Obsidian and phone offline → conflict file created. |
| FR-TASK-01 | Users (or the LLM) shall create tasks; each task gets a folder `Thoth/Tasks/<date>-<slug>-<id>/` with `inputs/`, `code/`, `outputs/` and `task.yaml` (08 §5). | Folder created on drive with template files. |
| FR-TASK-02 | Room1 shall plan, code and run tasks with Codex (or local LLM for simple tasks) in a sandbox limited to the task folder and approved inputs; runs are logged and resumable. | Run log, exit status, produced outputs listed. |
| FR-TASK-03 | Users shall view/edit task configuration in `inputs/` and re-run; outputs (reports, files, figures) render in phone/Hub/desktop. | Edit `inputs/config.yaml`, re-run, new run folder and figures displayed. |
| FR-TASK-04 | omi action items shall map onto Thoth tasks (an action item may be promoted to an agentic task). | Promote action item → task folder exists. |
| FR-CAL-01 | Room1 shall sync Google Calendar and Microsoft 365 calendars, display them on the timeline and allow create/edit/delete with conflict handling. | Event created on phone appears in Google Calendar. |
| FR-CAL-02 | Reminders/alarms from calendar and tasks shall be delivered to Watch1 (via phone) and phone notifications. | Reminder vibrates watch at due time. |

### 2.8 Wearable-specific

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-WAT-01 | Watch1 shall stream accelerometer at ≥ 25 Hz *(proposed; today ~10 Hz)* and battery/worn status. | Rate measured on phone status page. |
| FR-WAT-02 | Watch1 shall display notifications and alarms/reminders pushed from the phone, with acknowledge/snooze. | Ack on watch updates task/reminder on Room1. |
| FR-NEC-01 | Necklace1 firmware shall keep omi capture behaviour and add IMU stream (≥ 25 Hz accel+gyro, on-sensor timestamps) with minimal power impact. | Battery-life regression ≤ 15 % vs. audio-only *(proposed)*. |
| FR-BUD-01 | Earbuds1 shall emit gesture events and session feedback per `thoth.wear/v1`, and the phone shall record call/media metadata during use. | Gesture → voice turn; call metadata on timeline. |

### 2.9 Desktop, Hub, local dashboard

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-DSK-01 | Desktop apps (macOS, Windows, Linux) shall keep omi features (chat, conversations, Rewind, tasks, floating bar) against Room1, and add Timeline, Notes, Tasks folder views and device status. | Parity checklist passes on each OS. |
| FR-DSK-02 | Desktop shall record foreground/background activity, system state (idle/lock, battery, network), coarse location, and screenshots/OCR, buffering offline and streaming to Room1. | 8 h workday appears on timeline. |
| FR-HUB-01 | Hub (web) shall provide sign-in, device/room overview, timeline, chat, conversations, notes, tasks, calendar, integrations and drive connection, through LAN when available else relay. | Same account works at home (LAN) and away (relay). |
| FR-LDB-01 | The local dashboard (served by Room1) shall provide engineering views: live radar/CSI, ESP32 status, calibration workflow, sessions, models, logs. | Calibration can be completed from dashboard alone. |

### 2.10 Plans and payments (omi model, D-09)

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-PAY-01 | Brain shall expose a plan catalog with **Free** (`basic`) and **Thothcraft Pro** (`pro`, monthly + annual Stripe prices); retired plans (Home, Research) are shown only to their current subscribers (omi audience rule). | `GET /v1/payments/available-plans` returns Pro (+ current legacy plan if any). |
| FR-PAY-02 | Allocations: Free — transcription 18 000 s/month, chat 30 questions/month (hard cap); Pro — transcription unlimited, chat 1 000 questions/month (hard cap). Periods reset at the start of each UTC month. | Usage beyond cap returns `allowed=false`; Pro sees unlimited transcription. |
| FR-PAY-03 | Checkout via Stripe Checkout (`POST /v1/payments/checkout-session {price_id}`), management via Billing Portal, cancel-at-period-end via `DELETE /v1/payments/subscription`; entitlement changes only from verified Stripe webhooks or explicit sync. | Test-mode checkout upgrades the account after webhook; cancel keeps Pro until period end. |
| FR-PAY-04 | Room1 shall meter local usage (transcribed seconds, chat questions) and report **counters only** to Brain (`POST /v1/usage/report`, idempotent per period/device); Room1 caches the entitlement and enforces caps offline using the last known allowance. | Offline Room1 continues within the cached allowance; counters reconcile on reconnect without double counting. |
| FR-PAY-05 | `GET /v1/users/me/subscription` and `GET /v1/users/me/usage` shall follow omi's response shapes so the forked apps' plan/usage screens work unchanged. | omi app paywall/usage screens render against Brain. |

### 2.11 Privacy and data control

| ID | Requirement | Acceptance evidence |
|---|---|---|
| FR-PRV-01 | Users shall pause any stream per device, delete time ranges, and export all data (bundle + vault + DB dump). | Deleted range absent from timeline, search and exports. |
| FR-PRV-02 | Each data category (audio, transcripts, screenshots, location, IMU, sensing) shall have a retention setting enforced on Room1. | Retention job removes expired items; audit log entry. |

## 3. Nonfunctional requirements

### 3.1 Privacy and security

| ID | Requirement |
|---|---|
| NFR-SEC-01 | All user data at rest on Room1 is stored on an encrypted volume (LUKS, key sealed to device + owner recovery key). |
| NFR-SEC-02 | Relay payloads are end-to-end encrypted (X25519 + XChaCha20-Poly1305, per-client keys enrolled during claim); Brain sees only routing metadata (account, Room1 ID, size, time) and never stores relay payloads. |
| NFR-PRV-01 | **Privacy by default**: Brain rejects raw-content ingestion (audio, transcripts, raw sensor minutes, screenshots) for users who have not opted into encrypted backup (`privacy.cloud_backup=false`, the default for new accounts); such data stays on Room1. |
| NFR-PRV-02 | Brain logs and analytics contain no content, only bounded metadata (route, status, latency, counts); existing payload redaction stays enforced. |
| NFR-PRV-03 | Users can export and delete everything Brain holds about them (`GET /v1/privacy/export`, `DELETE /v1/privacy/data`); Room1 data is exported/deleted locally. |
| NFR-SEC-03 | LAN API uses TLS with a Room1 self-signed certificate pinned at claim; every request carries a Firebase ID token or a scoped device token. |
| NFR-SEC-04 | BLE commissioning uses SPAKE2/ECDH bound to the setup code with replay protection; commissioning service is disabled after claim except in recovery mode. |
| NFR-SEC-05 | OAuth refresh tokens and API keys (OpenAI/Codex) are stored only on Room1 in an encrypted secret store; never logged, never relayed in plaintext. |
| NFR-SEC-06 | Agent tools (local LLM and Codex) run with least privilege: sandboxed per task, approved roots only, network egress allow-list, human confirmation for destructive or external actions. Transcripts, file contents and notes are treated as untrusted input (prompt-injection boundary). |
| NFR-SEC-07 | ESP32 AP subnet is isolated (no forwarding to LAN/WAN by default). |

### 3.2 Availability and offline

| ID | Requirement |
|---|---|
| NFR-OFF-01 | Without internet, all local functions work: capture, STT, local LLM chat, TTS, sensing, timeline, notes (cached), tasks with local LLM. Only Codex/API-LLM, third-party sync and relay are unavailable. |
| NFR-OFF-02 | Clients buffer data offline (omi WAL for audio; SQLite outbox for sensors/state) for ≥ 72 h *(proposed)* and sync idempotently. |
| NFR-AVL-01 | Room1 services restart automatically (systemd watchdog); a single service crash does not stop capture. |
| NFR-AVL-02 | Power loss does not corrupt the database (SQLite WAL, fsync on commit) or more than the last 5 s of streams. |

### 3.3 Performance (Pi 5, 8 GB) *(proposed, to verify in phase 0)*

| ID | Metric | Target |
|---|---|---|
| NFR-PRF-01 | Live transcript latency (speech end → text on phone, LAN) | ≤ 2 s p50, ≤ 4 s p95 with whisper-tiny int8 |
| NFR-PRF-02 | Voice turn (end of speech → first TTS audio, smallest local LLM) | ≤ 4 s p50 |
| NFR-PRF-03 | Local LLM throughput | ≥ 15 tok/s (≈0.5–1 B Q4) |
| NFR-PRF-08 | Model switch (light ↔ heavy) takes effect | ≤ 5 s, no service restart |
| NFR-PRF-04 | Zone/presence update rate and latency | 1 Hz output, ≤ 2 s from motion to zone event |
| NFR-PRF-05 | Phone discovers and connects all known devices after app start | ≤ 10 s for all four in range |
| NFR-PRF-06 | Memory | Peak RSS ≤ 7.0 GB; no swap thrash (zram allowed); residency policy 06 §7 |
| NFR-PRF-07 | Thermal | Sustained operation with active cooler, no throttling below 2.4 GHz at 25 °C ambient |

### 3.4 Accuracy and evaluation

| ID | Requirement |
|---|---|
| NFR-ACC-01 | Presence: balanced accuracy ≥ 0.90 on held-out sessions that include both classes and transitions, evaluated per `NEXT_CAPTURE_PROTOCOL.md` (session-level splits, frozen thresholds). |
| NFR-ACC-02 | Direction L/M/R: macro-F1 ≥ 0.75 single person *(proposed)*; near/far: balanced accuracy ≥ 0.85 *(proposed)*. Multi-person scenes report `unknown` rather than a wrong zone where confidence < threshold. |
| NFR-ACC-03 | HAR/posture: macro-F1 reported on leave-one-subject-out; release gate ≥ 0.80 for still/walk and ≥ 0.75 for sit/stand/lie *(proposed)*. |
| NFR-ACC-04 | Every model version ships an evaluation record (data, splits, metrics, calibration) and is reproducible from versioned scripts. |

### 3.5 Power and bandwidth

| ID | Requirement |
|---|---|
| NFR-PWR-01 | Necklace1 IMU streaming uses batched notifications (≥ 100 ms batches) and ODR ≤ 52 Hz. |
| NFR-PWR-02 | Phone background operation (BLE ×3 + GPS + uplink) ≤ 8 %/h battery drain *(proposed)* on reference devices. |
| NFR-BW-01 | Relay traffic is bounded: live streams are not relayed by default; off-LAN clients sync summaries/timeline and on-demand media. |

### 3.6 Maintainability, compatibility, licensing

| ID | Requirement |
|---|---|
| NFR-MNT-01 | Omi forks keep Thoth changes in isolated modules/directories and a documented patch list so upstream merges stay feasible; upstream is merged at least monthly. |
| NFR-MNT-02 | Room1's omi-compatible API is validated by contract tests generated from omi `backend/models` and the app's request fixtures. |
| NFR-MNT-03 | Room1 OS image is reproducible (pi-gen/rpi-image-gen) with pinned package and model versions; A/B or snapshot-based OTA with rollback. |
| NFR-LIC-01 | Licences respected: omi MIT (attribution), InfiniTime GPL-3 (source published), BES SDK (no binary redistribution), model licences (Whisper MIT, Piper voices per-voice licence, Llama community licence / Qwen Apache-2.0). |

### 3.7 Usability and accessibility

| ID | Requirement |
|---|---|
| NFR-USE-01 | First-time setup (unbox → Room1 online → Person1 package paired) ≤ 15 min for a non-technical user *(proposed)*. |
| NFR-USE-02 | All new UI strings go through omi l10n tooling; new screens meet WCAG 2.1 AA contrast and screen-reader labels. |
| NFR-OBS-01 | Room1 exposes a health page (services, CPU/RAM/temp, stream rates, model versions, relay status) and a downloadable diagnostics bundle with PII redacted. |
