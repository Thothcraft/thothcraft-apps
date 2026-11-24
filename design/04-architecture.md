# 04 · Architecture

## 1. System context

```mermaid
flowchart TB
  subgraph Person1[Person1 package]
    NEC[Necklace1<br/>Omi CV1 nRF5340<br/>audio · IMU · button]
    WAT[Watch1<br/>PineTime / InfiniTime<br/>IMU · alerts]
    BUD[Earbuds1<br/>PineBuds Pro<br/>gestures · mic · audio]
  end
  PHONE[Phone app<br/>omi Flutter fork]
  DESK[Desktop app<br/>omi macOS / Electron fork]
  HUB[Hub<br/>omi web/app fork, static]
  subgraph Home[Home LAN = phone's Wi-Fi network]
    R1[Room1<br/>Pi 5 8 GB · radar · ESP32 L/R<br/>ALL compute + data]
  end
  FB[(Brain on Railway<br/>accounts · Stripe plans · usage counters<br/>device registry · E2E relay · push)]
  FA[Firebase Auth]
  ST[Stripe]
  EXT[Google Drive/Calendar<br/>Microsoft OneDrive/365]
  OAI[OpenAI<br/>Codex for tasks]

  NEC -- BLE --> PHONE
  WAT -- BLE --> PHONE
  BUD -- BLE + A2DP/HFP --> PHONE
  PHONE -- BLE commissioning/control --> R1
  PHONE -- HTTPS/WSS LAN --> R1
  DESK -- HTTPS/WSS LAN --> R1
  HUB -- HTTPS LAN --> R1
  PHONE -. E2E relay .-> FB
  DESK -. E2E relay .-> FB
  HUB -. E2E relay .-> FB
  R1 -. E2E relay + usage counters .-> FB
  PHONE -- sign-in --> FA
  FB -- verify ID token --> FA
  FB -- checkout/webhooks --> ST
  R1 -- REST --> EXT
  R1 -- HTTPS --> OAI
```

Principles
1. **Room1 is authoritative** for all user data, models and outputs (D-01 rev 2). **Brain is thin**: identity linking, plans/payments, usage counters, device registry, push, relay of ciphertext.
2. **Clients are thin omi forks**: they keep omi UX and capture stacks; content routes go to Room1, account/payment routes go to Brain.
3. **Transport ladder** per request: LAN (mDNS + pinned TLS) → Brain relay (E2E, over the existing node WebSocket `/v1/node/ws`) → queue in outbox. BLE is used for commissioning and a small control channel only.
4. **Evidence first**: sensing produces calibrated, expiring observations; LLMs explain and act, they do not replace signal processing.

## 2. Deployment

```mermaid
flowchart LR
  subgraph Pi5[Raspberry Pi 5 · 8 GB · NVMe · active cooler]
    direction TB
    OS[Raspberry Pi OS Lite 64-bit · systemd · LUKS /srv/thoth]
    subgraph Net[Network]
      STA[wlan0 STA → home/phone Wi-Fi]
      AP[wlan1 AP 'thoth-sense-XXXX'<br/>USB Wi-Fi dongle *recommended*<br/>or uap0 on onboard radio]
      BLE[BlueZ hci0]
    end
    subgraph SPI[GPIO/SPI]
      RADAR[BGT60TR13C MMW-HAT<br/>3 RX · centre]
    end
    subgraph USB[USB]
      ESPL[ESP32-C6 LEFT<br/>serial CSI + power]
      ESPR[ESP32-C6 RIGHT<br/>serial CSI + power]
    end
  end
  ESPL -.->|802.11 STA assoc| AP
  ESPR -.->|802.11 STA assoc| AP
```

Room1 physical layout (top view, D-06):

```
            far-L          far-M          far-R
         ┌──────────────┬──────────────┬──────────────┐
         │              │              │              │   ← far band (r > r_th)
         ├──────────────┼──────────────┼──────────────┤
         │    near-L    │    near-M    │    near-R    │   ← near band (r ≤ r_th)
         └──────────────┴──────┬───────┴──────────────┘
   [ESP32-L]────── 0.8–1.5 m ──[Room1: radar + AP]── 0.8–1.5 m ──[ESP32-R]
                                (boresight → room)
```

Network notes
- The CSI links are **AP(centre) → ESP-L** and **AP(centre) → ESP-R**. Each ESP32 pings the AP gateway (existing `ping_traffic.c`) at 100–200 Hz; CSI is computed on the AP's replies. Motion on one side perturbs that side's link more → direction evidence.
- A dedicated USB Wi-Fi dongle for the AP decouples the sensing channel from the upstream network channel (the onboard CYW43455 can do AP+STA only on one shared channel and with reduced throughput). Onboard `uap0` is a supported fallback.
- AP subnet `10.42.7.0/24`; no forwarding to `wlan0` by default (NFR-SEC-07).

### Room1 processes

| Unit (systemd) | Responsibility | Tech | Port |
|---|---|---|---|
| `thoth-core` | API gateway: omi-compatible subset + `/v1/thoth/*`; auth (Firebase JWT verify, device tokens); DB; retrieval; timeline; serves Hub-local and dashboard static | FastAPI/uvicorn, SQLite (WAL) + FTS5 + sqlite-vec | 443 (TLS), 80→443 |
| `thoth-listen` | Streaming STT (VAD + Whisper), diarization-lite (speaker embedding), batch finalisation | faster-whisper (CTranslate2 int8) or whisper.cpp; Silero VAD (ONNX) | unix socket |
| `thoth-llm` | Local LLM inference, OpenAI-compatible | llama.cpp `llama-server` (Q4_K_M, mmap) | 127.0.0.1:8081 |
| `thoth-tts` | Speech synthesis | Piper (ONNX) | unix socket |
| `thoth-embed` | Text embeddings | `bge-small-en-v1.5` / `multilingual-e5-small` ONNX int8 | in-process (core) |
| `thoth-sense` | Whispy runtime: radar sensor, 2× CSI serial, clock mapping, presence/zone/HAR models, observation bus | Python, numpy, scikit-learn, TorchScript (CPU) | unix socket + internal WS |
| `thoth-ble` | BLE commissioning peripheral; node-side wearable central links when phone absent | BlueZ D-Bus (`thoth/bluetooth/*`) | — |
| `thoth-relay` | Outbound WebSocket to Brain (`/v1/node/ws`, existing `brain_ws.py`); opens sealed `relay` frames, executes locally, returns sealed responses; reports usage counters and entitlement refresh | Python websockets, PyNaCl | outbound only |
| `thoth-drives` | rclone mounts (VFS cache) + bisync for vault | rclone | — |
| `thoth-agent` | Router + task runner; Codex CLI sandbox (`codex exec`), local-LLM tool loop | Python + Node (Codex), bubblewrap | — |
| `thoth-sync` | Calendar/notes sync, retention, backups | Python workers (APScheduler) | — |
| `hostapd`, `dnsmasq`, `NetworkManager`, `avahi-daemon` | Networking | OS | — |

## 3. Logical components

```mermaid
flowchart TB
  subgraph Clients
    APP[Phone app]
    DSK[Desktop]
    WEB[Hub]
    LDB[Local dashboard]
  end
  subgraph Core[thoth-core]
    GW[API gateway + auth]
    OMI[omi-compat routers<br/>listen · conversations · memories · messages · action-items · users · tts · sync]
    THO[thoth routers<br/>devices · sessions · streams · timeline · zones · calibration · models · notes · tasks · calendar · drives]
    RET[Retrieval<br/>FTS5 + sqlite-vec]
    TL[Timeline projector]
    CONV[Conversation pipeline<br/>finalise · summarise · memories · action items · note]
    DB[(SQLite thoth.db)]
    FS[(Blob store /srv/thoth/media)]
  end
  subgraph Sense[thoth-sense]
    ING[Stream ingest + clock map]
    RAD[Radar DSP views]
    CSI[CSI link features L/R]
    PRES[Presence model]
    ZONE[Zone model]
    HAR[HAR / posture model]
    FUS[Fusion + attribution]
    BUS[Observation bus]
  end
  subgraph AI[AI services]
    STT[thoth-listen]
    LLM[thoth-llm]
    TTS[thoth-tts]
    ROUT[Agent router]
    CODEX[Codex runner]
  end
  subgraph Data[Data services]
    DRV[Drives / rclone]
    VAULT[Notes vault + backlinks]
    TASKS[Task folders]
    CAL[Calendar sync]
    RELAY[Relay client]
  end
  APP & DSK & WEB & LDB --> GW
  GW --> OMI & THO
  OMI --> STT & LLM & TTS & CONV & RET
  THO --> ING & TL & VAULT & TASKS & CAL & DRV
  ING --> RAD & CSI & HAR
  RAD & CSI --> PRES & ZONE --> FUS
  HAR --> FUS --> BUS --> TL
  CONV --> VAULT
  ROUT --> LLM & CODEX
  CODEX --> TASKS
  TL & CONV & RET --> DB
  GW <--> RELAY
```

## 4. Client architecture

### 4.1 Phone app (omi `app/` fork)

New code lives under `app/lib/thoth/` (NFR-MNT-01); omi files are touched only at seams:

| Seam in omi | Change |
|---|---|
| `lib/env/*` `Env.apiBaseUrl`, `lib/backend/http/shared.dart` | Replace static base URL with `Room1Endpoint.resolve()` returning LAN URL or a relay-backed HTTP client adapter; add pinned-cert `HttpClient`. |
| `lib/services/sockets/*` (`/v4/listen`) | Same resolver; relay mode uses buffered (Transcribe-Later) path instead of live WS. |
| `lib/services/devices/models.dart`, `connectors/` | Add `DeviceType.pinetime`, `DeviceType.pinebuds`, `DeviceType.room1`; new `PineTimeConnection`, `PineBudsConnection`; enable accel stream in `OmiDeviceConnection` for CV1. |
| `lib/providers/device_provider.dart` | Multi-device: list of active connections instead of single pendant; per-device status. |
| Button handling (`omi_connection.dart` button stream) | Route to `GestureRouter` (configurable action map: `recording.toggle`, `assistant.ask`, `label.mark`). |
| Home tabs | Add **Timeline**, **Room** (zones, presence, calibration) and **Tasks/Notes** destinations; hide payments, referrals, wrapped, store. |
| Integrations page | Replace server-side OAuth with PKCE flows + `sealToRoom1()`. |

New Thoth modules: `room1/` (BLE commissioning client, claim, endpoint resolver, health), `uplink/` (SQLite outbox; batches IMU/GPS/state to `/v1/thoth/streams` WS, relay fallback), `wearables/` (ported from thothApp `features/watch`, `features/earbuds`), `location/` (GPS service, geofences), `timeline/`, `room/` (zones UI, calibration wizard), `tasks/`, `notes/`, `assistant/` (voice turn state machine for earbuds), `sessions/` (training session controller, quick labels).

Background execution: Android foreground service (omi already declares 5 FGS types; add `connectedDevice` + `location`); iOS `bluetooth-central`, `location` background modes with state restoration.

### 4.2 Desktop apps

Both forks keep omi capture (Rewind screenshots/OCR, audio, meeting detection) and replace the backend client base URL with the same resolver logic (Swift: `DesktopBackendEnvironment` / `APIClient`; Electron: main-process API client). New collectors: `ActivityCollector` (foreground app/window class, idle/lock, battery, network, coarse location via OS API where permitted) → outbox → `/v1/thoth/streams`. New views: Timeline, Notes, Tasks, Devices.

### 4.3 Hub and local dashboard

- **Hub**: omi `web/app` built as a static bundle (Firebase Hosting). Talks to Room1 directly when the browser can reach `room1-<id>.local` with the pinned cert (user installs Room1 CA once) or otherwise through the Brain relay (`/v1/relay/*`, WebCrypto/libsodium.js sealing).
- **Local dashboard**: `thoth/dashboard` React app served by `thoth-core` at `https://room1-<id>.local/dashboard`, extended with Calibration, Sessions, Models, ESP32 and Health pages.

## 5. Key sequences

### 5.1 Commissioning and claim

```mermaid
sequenceDiagram
  participant P as Phone app
  participant R as Room1 (thoth-ble/core)
  participant F as Brain
  R->>R: boot, no network → advertise commissioning svc
  P->>R: connect, read INFO (proto, room_id, caps)
  P->>R: SPAKE2 msgA (setup code from QR)
  R-->>P: SPAKE2 msgB + key confirm
  Note over P,R: AEAD session (XChaCha20-Poly1305), seq numbers
  P->>R: WIFI_SCAN
  R-->>P: networks[]
  P->>R: WIFI_JOIN {ssid, psk}
  R-->>P: JOINED {ip, tls_fp, mdns}
  P->>R: HTTPS (pinned) POST /v1/thoth/claim {firebase_id_token, client_pubkey}
  R->>R: verify JWT, bind owner, store client key
  R->>F: POST /device/pairing/start (existing pairing flow)
  P->>F: POST /device/pairing/claim {code} (Firebase ID token)
  F-->>R: device token + room public key registered
  R-->>P: 200 {room_id, device_uuid}
  R->>R: start AP, provision ESP32 L/R via USB, disable commissioning
```

### 5.2 Necklace double-click → training session

```mermaid
sequenceDiagram
  participant N as Necklace1
  participant P as Phone app
  participant R as Room1
  participant D as Desktop
  N->>P: button notify (double-tap)
  P->>P: GestureRouter → recording.toggle (scope=all sensors)
  P->>R: POST /v1/thoth/sessions {mode:training, participants:[necklace,watch,phone,room1,desktop]}
  R->>R: prepare sensors, estimate clocks
  R-->>P: {session_id, start_at}
  R-->>D: WS session.prepare
  D-->>R: ack
  P->>N: haptic confirm
  P->>R: WS /v4/listen (opus) + streams (imu, gps) tagged session_id
  N->>P: double-tap again
  P->>R: POST /v1/thoth/sessions/{id}/stop
  R->>R: finalise manifest, conversation, labels
  R-->>P: session summary (participants, coverage, gaps)
```

### 5.3 Earbuds ask → local LLM or Codex

```mermaid
sequenceDiagram
  participant B as Earbuds1
  participant P as Phone app
  participant R as Room1
  participant L as thoth-llm
  participant C as Codex runner
  B->>P: EVENT gesture=double, action=THOTH_VOICE_TOGGLE
  P->>B: CONTROL session_state=listening
  P->>P: capture mic + VAD
  P->>R: POST /v2/voice-message/transcribe (opus)
  R-->>P: text
  P->>B: CONTROL processing
  P->>R: POST /v2/messages (SSE) {text, channel:voice}
  R->>R: Agent router (rules + LLM classifier)
  alt local
    R->>L: chat completion (retrieval context)
    L-->>R: tokens
  else agent
    R->>C: create task + codex exec (async)
    R-->>P: "Started task …" (short)
  end
  R-->>P: SSE answer
  P->>R: POST /v2/tts/synthesize
  R-->>P: audio
  P->>B: CONTROL speaking → play via A2DP → idle
```

### 5.4 Sensing pipeline (1 Hz)

```mermaid
sequenceDiagram
  participant RAD as Radar (SPI)
  participant EL as ESP32-L (USB)
  participant ER as ESP32-R (USB)
  participant S as thoth-sense
  participant T as Timeline
  loop every frame / packet
    RAD->>S: ADC frame (3×64×128) ~10–20 fps
    EL->>S: CSI_DATA (52 sc) ~100–200 Hz
    ER->>S: CSI_DATA ~100–200 Hz
  end
  loop every 1 s
    S->>S: clock map, 1 s descriptors (radar views, per-link CSI variance/doppler)
    S->>S: presence (5/15 s window), direction L/M/R, range near/far
    S->>S: fuse with HAR + wearable proximity → attribution
    S->>T: observations {presence, zone, person?, confidence, valid_until}
  end
```

### 5.5 Relay request (away from home)

```mermaid
sequenceDiagram
  participant A as Client
  participant F as Brain relay
  participant R as Room1 (node WS)
  A->>A: seal(req, room_pub, client_priv) → ciphertext
  A->>F: POST /v1/relay/{device_uuid} {cid, ct} (Firebase ID token)
  F->>R: WS frame {type:relay, id, cid, ct}
  R->>R: open, authorize (owner/member scopes), dispatch to core
  R->>F: WS frame {type:relay_response, id, ct}
  F-->>A: 200 {ct}
  A->>A: open → response
  Note over F: Brain keeps nothing (in-memory forwarding, size + latency metrics only)
```

## 6. Security architecture

| Asset | Protection |
|---|---|
| Firebase identity | Firebase Auth (Google/Apple). Room1 verifies ID tokens offline with cached JWKS (refreshed when online); owner UID bound at claim. |
| Room1 identity | Ed25519 signing key + X25519 box key generated on first boot; TLS cert derived from signing key; fingerprint pinned at claim. Brain device token (existing `DEVICE_SECRET` domain) issued by the pairing flow; Room1 public key stored on the Brain device record. |
| Client identity | Per-client X25519 key pair (secure enclave/keystore where available), enrolled at claim or via an existing client (QR handoff). |
| Relay | Brain authorizes the caller as owner/member of the device, forwards sealed boxes over the node WebSocket, never persists or logs payloads; 1 MiB frame cap, larger bodies chunked. |
| Third-party tokens | Phone/desktop run OAuth (PKCE, public client); refresh tokens sealed to Room1 and stored in `secrets.db` (SQLCipher) under LUKS. |
| Codex / API keys | Owner signs Codex into Room1 via device-login flow on the local dashboard; stored in Room1 secret store only. |
| Agent execution | Per-task bubblewrap sandbox: bind-mount task folder RW, approved inputs RO, no `$HOME`, egress allow-list (OpenAI, package mirrors if allowed); confirmation gates for deletes outside `outputs/`, emails, calendar writes. |
| BLE | Commissioning: SPAKE2 + AEAD; wearables: LE Secure Connections bonding (InfiniTime/PineBuds auth-gated characteristics). |
| ESP32 | Isolated AP subnet; USB serial is the data path; no inbound ports exposed beyond dashboard `:5000` on the AP subnet. |

Notifications: Room1 asks Brain to deliver a push (`POST /v1/notify` with a **sealed** payload plus a generic, content-free title such as "Thothcraft update"); Brain sends FCM/APNs; the app decrypts the payload locally. On LAN, Room1 also pushes over its WebSocket.
