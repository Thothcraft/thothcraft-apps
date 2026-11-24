# 03 · Use cases

Mermaid has no native UML use-case diagram; actors are drawn as stadium nodes, use cases as rounded nodes, system boundaries as subgraphs.

## 1. System-level use-case diagram

```mermaid
flowchart LR
  Owner([Owner])
  Member([Household member])
  Participant([Participant<br/>no account])
  Codex([Codex agent])
  Ext([Google / Microsoft])
  Relay([Firebase relay])

  subgraph Thothcraft
    direction TB
    UC01(UC-01 Commission Room1)
    UC02(UC-02 Pair Person1 package)
    UC03(UC-03 Record with necklace double-click)
    UC04(UC-04 Ask assistant via earbuds)
    UC05(UC-05 Calibrate room zones)
    UC06(UC-06 Review & correct timeline)
    UC07(UC-07 Create & run agentic task)
    UC08(UC-08 Connect drive & keep notes)
    UC09(UC-09 Manage calendar & reminders)
    UC10(UC-10 Use system away from home)
    UC11(UC-11 Retrain / roll back models)
    UC12(UC-12 Stream desktop activity)
    UC13(UC-13 Chat with local LLM)
    UC14(UC-14 Export / delete data)
  end

  Owner --> UC01 & UC02 & UC03 & UC04 & UC05 & UC06 & UC07 & UC08 & UC09 & UC10 & UC11 & UC12 & UC13 & UC14
  Member --> UC04 & UC06 & UC13
  Participant -. sensed by .-> UC05
  UC07 --> Codex
  UC08 --> Ext
  UC09 --> Ext
  UC10 --> Relay
```

## 2. Device-level use cases

```mermaid
flowchart LR
  N([Necklace1])
  W([Watch1])
  B([Earbuds1])
  P([Phone app])
  D([Desktop app])
  R([Room1])
  E([ESP32 L/R])

  subgraph Phone_app[Phone app]
    P1(Discover & connect all devices)
    P2(Relay IMU / audio / gestures)
    P3(Stream GPS, state, calls, media)
    P4(Commission Room1 over BLE)
    P5(Deliver notifications to watch)
  end
  subgraph Room1_sys[Room1]
    R1(Run STT / LLM / TTS)
    R2(Fuse radar + CSI to zones)
    R3(Infer activity & posture)
    R4(Serve API + timeline)
    R5(Mount drives, run tasks)
    R6(Run sensing AP for ESP32)
  end

  N --> P1 & P2
  W --> P1 & P2
  B --> P1 & P2
  W -. alarms .-> P5
  P --> P3 & P4
  P2 --> R4
  P3 --> R4
  D --> R4
  E --> R6 --> R2
  R4 --> R1 & R3 & R5
```

## 3. Use-case specifications

### UC-01 Commission Room1
- **Actor**: Owner (phone app). **Pre**: Room1 freshly imaged or in recovery mode; phone signed in.
- **Main flow**
  1. Owner powers Room1; it advertises `Thoth Room1 · <last4>` (commissioning service, 07 §4).
  2. App → *Devices › Add › Room1*; owner scans the QR on the base (setup code).
  3. App and Room1 run SPAKE2 over BLE; derive session key.
  4. Room1 returns capabilities + Wi-Fi scan; app pre-selects the network the phone is on; owner enters password if the OS cannot provide it.
  5. Room1 joins Wi-Fi, reports IP + TLS cert fingerprint over BLE; app pins it.
  6. App calls `POST /v1/thoth/claim` over LAN with Firebase ID token; Room1 binds owner UID, registers itself in Firestore `rooms/{roomId}` (public key only), enrolls the phone's relay key.
  7. Room1 starts the sensing AP, pushes AP credentials + side labels to ESP32-L/R over USB, starts sensing.
  8. App opens *Place Room1* (room name, orientation photo, zone names) → UC-05 offered.
- **Alternatives**: 3a wrong code → retry ≤ 5 then 60 s lockout. 5a join fails → error code returned (auth, no DHCP, no internet) and owner retries. 6a WAN down → claim stored locally; Firestore registration deferred.
- **Post**: Room1 owned, reachable on LAN, sensing running, commissioning service disabled.

### UC-02 Pair Person1 package
- **Actor**: Owner. **Pre**: Room1 claimed.
- **Flow**: App scans; lists Necklace1 (omi service `19B10000`), Watch1 (InfiniTime), Earbuds1 (`thoth.wear/v1`). Owner taps each → bond → assign to person profile (default "me"). App stores bonds, starts IMU subscriptions, posts associations to Room1 (`PUT /v1/thoth/devices/{id}`).
- **Post**: four links live; device status page green; associations time-stamped.

### UC-03 Record with necklace double-click
- **Actor**: Owner wearing Necklace1. **Pre**: necklace connected (or offline storage enabled).
- **Main flow (Audio only)**: double-click → firmware notifies button `23BA7925` (double-tap) → app's *Gesture router* maps to `recording.toggle` → app starts omi capture (live `/v4/listen` to Room1) → haptic confirm. Double-click again → stop → conversation finalised on Room1 (summary, action items, note).
- **Main flow (All sensors)**: on start, app also calls `POST /v1/thoth/sessions` with `mode=training`; Room1 runs prepare → ack from Room1 sensors, phone (necklace IMU, watch IMU, GPS), desktop (if online) → `start_at` (now + 1 s) → each participant confirms. Quick-label sheet on phone/watch available. Stop closes the session and writes the bundle manifest.
- **Alternatives**: phone unreachable → necklace stores audio on SD (omi storage service) and syncs later; training session is marked `partial` with missing participants listed.

### UC-04 Ask assistant via earbuds
- **Actor**: Owner wearing Earbuds1.
- **Flow**: double-click → EVENT `a0630203` gesture=2 action=`THOTH_VOICE_TOGGLE` → app opens voice turn, sends CONTROL `session_state=listening` → captures audio (HFP mic or phone mic) with VAD end-pointing → `POST /v2/voice-message/transcribe` (or streamed) → Room1 router decides `local` vs `agent` → local LLM answers (SSE) → `POST /v2/tts/synthesize` → app plays to buds, CONTROL `speaking` → `idle`.
- **Alternative (agent route)**: router selects Codex → Room1 creates a task (UC-07), speaks a short acknowledgement, notifies on completion.

### UC-05 Calibrate room zones
- **Actor**: Owner (phone or local dashboard). **Pre**: Room1 placed; ESP32 L/R reporting CSI.
- **Flow**: 1) Pose: confirm Room1 faces room centre, ESP-L/ESP-R left/right (live link indicator). 2) Empty room 60 s. 3) For each of six zones: stand still 20 s, walk within zone 20 s (app shows countdown and live radar dot). 4) Room1 fits near/far threshold and direction model; shows confusion matrix, per-zone confidence. 5) Owner accepts → calibration record activated; zones appear on timeline. 6) Optional: name zones and assign activities ("desk → working").
- **Alternatives**: metrics below gate → app proposes repeating weak zones; owner may accept as "provisional" (outputs flagged).

### UC-06 Review & correct timeline
- **Flow**: open Timeline → day view with tracks → tap block → evidence panel (model, confidence, sources) → *Correct* → choose label → Room1 stores label (revision) and uses it for retraining set.

### UC-07 Create & run agentic task
- **Actors**: Owner, local LLM, Codex. **Pre**: drive connected; Codex authenticated on Room1.
- **Flow**: owner (chat/voice/Tasks tab) describes goal → Room1 creates folder with `task.yaml`, `inputs/` (selected files, `config.yaml`), `code/`, `outputs/` → planner proposes plan + inputs → owner approves (or auto-approve policy for low-risk templates) → Codex runs `codex exec` sandboxed in the folder → outputs written, run log saved → notification → outputs rendered in app.
- **Alternatives**: run fails → log + retry with edited inputs; destructive/external actions require confirmation.

### UC-08 Connect drive & keep notes
- **Flow**: Settings › Integrations › Google Drive/OneDrive → PKCE OAuth in system browser → app receives code → exchanges for tokens → seals tokens to Room1 (`POST /v1/thoth/integrations/{provider}/token`, E2E) → Room1 configures rclone remote, mounts, creates `Thoth/Notes`, `Thoth/Tasks` → conversations produce notes with backlinks.

### UC-09 Manage calendar & reminders
- **Flow**: connect Google/Microsoft calendar (same OAuth path) → Room1 syncs events (incremental sync tokens / delta queries) → timeline shows events → create/edit from app → Room1 writes to provider → reminder fires → phone notification + watch alert; ack from watch marks reminder done.

### UC-10 Use the system away from home
- **Flow**: app detects Room1 not on LAN → transport switches to relay: requests encrypted to Room1 key → Firestore `relay/{roomId}/inbox` → Room1 listener decrypts, executes, writes encrypted response to `outbox` → app decrypts. Bulk (audio/WAL, IMU batches, outputs) goes as encrypted chunks via Storage with TTL. Phone continues buffering IMU/GPS; syncs summaries.

### UC-11 Retrain / roll back models
- **Flow**: Models page → choose model (zone, presence, HAR) → select labeled sessions → Room1 trains light model (RF/GBM/logistic/small CNN) → evaluation report vs current → promote or discard; heavy DL retraining exported as a dataset bundle for the radar repo pipeline and re-imported as a TorchScript artifact.

### UC-12 Stream desktop activity
- **Flow**: desktop app signed in, Room1 discovered via mDNS or relay → streams activity (app, window class, idle/lock, battery, network), coarse location, screenshots/OCR per omi Rewind settings → Room1 stores and projects into timeline and chat context.

### UC-13 Chat with local LLM
- **Flow**: phone/desktop/Hub chat → `/v2/messages` → Room1 retrieval (sqlite-vec + FTS over conversations, memories, notes, timeline) → local LLM streams answer with citations; route-to-agent offered when tools are needed.

### UC-14 Export / delete data
- **Flow**: Settings › Data → select range/categories → export bundle (zip) to drive or download over LAN; or delete → Room1 purges DB rows, files, vectors, caches, and relay remnants; shows completion report.
