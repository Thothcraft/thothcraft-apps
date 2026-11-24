# 08 · Data and file formats

## 1. Room1 filesystem layout

```
/etc/thoth/room1.yaml                 # device configuration (§9.1)
/srv/thoth/                           # LUKS-encrypted NVMe volume
├── db/thoth.sqlite                   # main DB (WAL) – metadata, FTS5, sqlite-vec
├── db/secrets.sqlite                 # SQLCipher – OAuth tokens, API keys, client keys
├── media/audio/YYYY/MM/DD/<conv_id>/<part>.opus
├── media/screens/YYYY/MM/DD/<device_id>/<ts>.webp
├── streams/YYYY/MM/DD/HH/<stream_id>/<minute>.parquet | .jsonl.zst
├── sessions/<session_id>/            # Session Bundle v1 (§2), hard-links into streams/
├── models/<model_id>/<version>/      # model bundles (§8)
├── llm/*.gguf  stt/*  tts/*.onnx     # foundation models (read-only, image-provided)
├── drives/gdrive/  drives/onedrive/  # rclone mounts (VFS cache in cache/rclone)
├── vault/                            # local working copy of Thoth/Notes (bisync with drive)
├── tasks-cache/                      # local mirror of active task folders
├── exports/                          # generated export archives
└── logs/                             # structured JSON logs (PII-redacted)
```

## 2. Session Bundle v1 (`thoth.session/v1`)

```
<session_id>/
├── manifest.json
├── clock.json                     # per-source clock maps
├── streams/
│   ├── radar.views/  000.parquet  001.parquet …    # per minute
│   ├── csi.L/        000.parquet …
│   ├── csi.R/        000.parquet …
│   ├── imu.necklace.<id>/ 000.parquet …
│   ├── imu.watch.<id>/    000.parquet …
│   ├── gps.phone.<id>/    events.jsonl.zst
│   ├── phone.state.<id>/  events.jsonl.zst
│   └── desktop.activity.<id>/ events.jsonl.zst
├── audio/necklace.<id>.opus       # Ogg/Opus 16 kHz mono
├── labels.jsonl                   # label.v1, all revisions
├── predictions.jsonl              # observations emitted during the session
└── checksums.sha256
```

`manifest.json`:
```json
{
  "format": "thoth.session/v1",
  "session_id": "ses_01JDB8Z5Q4K8",
  "mode": "training",
  "room_id": "room_7c1e",
  "calibration_id": "cal_01JD9…",
  "created_by": "uid:abc",
  "started_at_ms": 1732280400123,
  "stopped_at_ms": 1732281000456,
  "reference_clock": "room1",
  "participants": [
    {"device_id": "room1-7c1e", "kind": "room1", "status": "ok", "acked_at_ms": 1732280399900},
    {"device_id": "esp32-L-3a9f", "kind": "esp32", "side": "L", "status": "ok"},
    {"device_id": "CV1-8F2A", "kind": "necklace", "status": "ok", "firmware": "3.0.23-thoth.1"},
    {"device_id": "pinetime-51c0", "kind": "watch", "status": "partial", "gaps": [[1732280700000, 1732280712000]]},
    {"device_id": "desktop-win-01", "kind": "desktop", "status": "missing", "reason": "offline"}
  ],
  "streams": [
    {"stream_id": "csi.L", "schema": "csi.amp.v1", "rate_hz": 150, "samples": 89412, "dropped": 211, "units": "dB"},
    {"stream_id": "imu.necklace.CV1-8F2A", "schema": "imu.raw.v1", "rate_hz": 52, "samples": 31187}
  ],
  "label_set": ["zone", "activity", "posture", "free"],
  "software": {"room1": "2026.12.0", "whispy": "0.9.3", "app": "1.0.0+12"},
  "privacy": {"audio": true, "screens": false}
}
```

## 3. Record schemas

Common fields on every record: `t_src` (source timestamp, source units), `t_ms` (common time estimate, ms), `t_unc_ms`, `seq`, `device_id`.

| Schema | Container | Fields |
|---|---|---|
| `imu.raw.v1` | Parquet | `t_src u64, t_ms f64, seq u32, ax ay az f32 (m/s²), gx gy gz f32 (rad/s, nullable for watch)` |
| `csi.amp.v1` | Parquet | `t_src u64 (µs), t_ms, seq, rssi i8, channel u8, amp f16[52]` (+ `phase f16[52]` optional) |
| `radar.views.v1` | Parquet | `t_ms, frame u32, snr_db f32, r_hat_m f32, theta_hat_deg f32, doppler_e f32, rd f16[576], ra f16[576], re f16[576], xy f16[576]` (24×24 log1p, as `whispy_sensor_mmwhat.dsp`) |
| `gps.fix.v1` | JSONL | `t_ms, lat, lon, acc_m, alt_m?, speed_mps?, bearing?, provider` |
| `phone.state.v1` | JSONL | `t_ms, battery_pct, charging, screen_on, network: wifi|cell|none, ssid_hash?, ringer` |
| `phone.call.v1` | JSONL | `t0_ms, t1_ms, direction: in|out|missed, contact_label?, number_hash?` |
| `media.now_playing.v1` | JSONL | `t_ms, app, title?, artist?, state: playing|paused` |
| `desktop.activity.v1` | JSONL | `t0_ms, t1_ms, app_id, app_name, window_class, title_redacted?, category?, foreground: bool` |
| `desktop.state.v1` | JSONL | `t_ms, idle_s, locked, battery_pct?, on_ac, network, location_coarse?` |
| `wearable.gesture.v1` | JSONL | `t_ms, device_id, gesture: single|double|triple|long, action` |
| `label.v1` | JSONL | `label_id, rev, t0_ms, t1_ms, track: zone|activity|posture|presence|free, value, subject, author_uid, source: live|timeline|calibration, created_at_ms, supersedes?` |

Observations (Room1 outputs, also in `predictions.jsonl` and the DB):

| Schema | `value` |
|---|---|
| `presence.v1` | `{state: empty|occupied|unknown, p_occ}` |
| `zone.v1` | `{zone: L_NEAR|M_NEAR|R_NEAR|L_FAR|M_FAR|R_FAR|EMPTY|UNKNOWN, p:{…}, dir:{L,M,R}, band:{near,far}, count?}` |
| `activity.v1` | `{activity: still|walking|running|stairs|other|unknown, p:{…}, devices:[…]}` |
| `posture.v1` | `{posture: standing|sitting|lying|unknown, p:{…}}` |
| `place.visit.v1` | `{place_id?, name?, lat, lon, t_arrive_ms, t_leave_ms?}` |

Each observation: `{obs_id, schema, subject, value, confidence, t_ms, valid_until_ms, model_version, calibration_id?, evidence:[stream_ids]}` — consistent with `thoth/thoth/observations.py`.

## 4. Notes vault (Obsidian-compatible)

```
<Drive>/Thoth/Notes/
├── Daily/2026-11-22.md
├── Conversations/2026-11-22 1530 Design review with Sam.md
├── People/Sam.md
├── Places/Home.md
├── Projects/…
├── Tasks/  → links to task folders (README notes only)
└── .thoth/index.json      # optional cache; authoritative backlink index lives in thoth.sqlite
```

Conversation note:
```markdown
---
thoth_id: conv_01JDB9…
type: conversation
created: 2026-11-22T15:30:12-05:00
duration_min: 23
place: "[[Home]]"
zone: desk
people: ["[[Sam]]"]
tags: [meeting, thothcraft]
source: necklace
---
# Design review with Sam

## Summary
…

## Action items
- [ ] Draft calibration wizard copy → [[Tasks/2026-11-22-calibration-copy]]

## Transcript
> **Me** 15:30 …
```

Rules: wikilinks `[[Note]]`, `[[Note#Heading]]`, embeds `![[file.png]]`; tags inline or front matter; Room1 never rewrites user-authored sections outside blocks fenced by `<!-- thoth:begin <id> -->` / `<!-- thoth:end <id> -->`. Conflicts produce `Name (conflict 2026-11-22 1544 phone).md`.

Backlink index (SQLite): `note(path PK, title, etag, mtime, fm_json)`, `note_link(src, dst, kind, line)`, `note_fts(path, title, body)`.

## 5. Task folder

```
<Drive>/Thoth/Tasks/2026-11-22-weekly-steps-chart-t7f3/
├── task.yaml
├── inputs/
│   ├── config.yaml          # user-editable parameters
│   ├── sources.yaml         # selected input files (drive paths) + why selected
│   └── <copied or linked input files>
├── code/
│   ├── main.py
│   ├── requirements.txt
│   └── README.md
├── outputs/
│   ├── report.md
│   ├── figures/steps.png
│   └── outputs.json         # manifest for app rendering
└── runs/
    └── 2026-11-22T1612Z-r1/
        ├── run.json         # status, timings, agent, model, exit code, cost
        ├── prompt.md        # rendered template input
        └── log.txt
```

`task.yaml`:
```yaml
format: thoth.task/v1
id: t7f3
title: Weekly steps chart
goal: Plot my daily step counts for the last 7 days and summarise trends.
created_by: uid:abc
created_from: {kind: voice, ref: conv_01JDB9…}
template: data-report@1          # dynamic, editable I/O template (§9.3)
route: codex                     # auto | local | codex
approval: required               # required | auto (low-risk templates only)
inputs:
  config: inputs/config.yaml
  sources: inputs/sources.yaml
outputs:
  expected: [report.md, figures/*.png]
sandbox:
  network: [api.openai.com, pypi.org]
  timeout_min: 20
status: succeeded                # draft | awaiting_approval | running | succeeded | failed | cancelled
last_run: 2026-11-22T1612Z-r1
```

`outputs.json`: `{ "items": [ {"path":"report.md","type":"markdown","title":"Report"}, {"path":"figures/steps.png","type":"image","title":"Steps per day"} ] }` — types: `markdown|image|pdf|html|csv|json|file`.

## 6. Room document `room/v2`

Extends `room/v1` (`architecture/CONTRACT.md` §1.2) with Room1 geometry and zones:

```json
{
  "format": "room/v2",
  "room_id": "room_7c1e", "rev": 14, "name": "Study",
  "place_id": "place_home",
  "dims": {"w": 4.2, "d": 3.8, "h": 2.6},
  "room1": {"device_id": "room1-7c1e", "pos": [2.1, 0.0, 0.9], "yaw_deg": 0,
            "esp32": {"L": {"pos": [1.0, 0.1, 0.9]}, "R": {"pos": [3.2, 0.1, 0.9]}}},
  "zones": [
    {"code": "L_NEAR", "label": "desk", "activity_hint": "working"},
    {"code": "M_NEAR", "label": null}, {"code": "R_NEAR", "label": "door"},
    {"code": "L_FAR", "label": "bed", "activity_hint": "sleeping"},
    {"code": "M_FAR", "label": null}, {"code": "R_FAR", "label": "wardrobe"}
  ],
  "calibration": {"active_id": "cal_01JD9…", "r_th_m": 1.9, "status": "active"},
  "furniture": [], "updated_at_ms": 1732280400123
}
```

## 7. Training dataset export (`thoth.dataset/v1`)

Zip of multiple session bundles plus `dataset.json`:
```json
{ "format": "thoth.dataset/v1", "task": ["presence","zone","har"],
  "sessions": [{"session_id":"ses_…","room_id":"room_7c1e","split_hint":"train"}],
  "label_tracks": ["presence","zone","activity","posture"],
  "radar_repo_layout": "E1-multilink-minutes",        // converter output for gadm21/radar
  "created_at_ms": 1732280400123 }
```
A converter (`tools/export_radar_repo.py`) writes per-second descriptor tables and minute JSONL in the layout consumed by `radar/E1/extract_multilink.py` and `radar/E2/*`.

## 8. Model bundle (`thoth.model/v1`)

```
zone-1.3.0.thothmodel   (zip)
├── model.json
├── artifacts/direction.joblib  artifacts/band.json  (or *.pt TorchScript, *.onnx)
├── evaluation.json
└── signature.ed25519
```
`model.json`: `{format, model_id:"zone", version:"1.3.0", task:"zone", processor:"whispy_model_zone:ZoneProcessor", inputs:[{"schema":"csi.amp.v1","links":["L","R"]},{"schema":"radar.views.v1"}], window_s:1, outputs:["zone.v1"], requires_calibration:true, trained_on:["ses_…"], license, created_at_ms}`.
`evaluation.json`: dataset manifest hash, split (by session), metrics per class, confusion matrices, ECE, thresholds, unknown-rate.

## 9. Configuration files

### 9.1 `/etc/thoth/room1.yaml`
```yaml
room_id: room_7c1e
network:
  upstream: wlan0
  sensing_ap: {iface: wlan1, ssid: thoth-sense-7c1e, channel: 6, subnet: 10.42.7.0/24, forward: false}
sensing:
  radar: {adapter: mmwhat, config: config_3rx_3m, fps: 15}
  csi: {L: {port: /dev/serial/by-id/usb-Espressif_…-L}, R: {port: /dev/serial/by-id/usb-Espressif_…-R}, ping_hz: 150}
ai:
  stt: {live: whisper-base-int8, batch: whisper-small-int8, language: auto}
  llm: {model: qwen2.5-1.5b-instruct-q4_k_m.gguf, ctx: 4096, threads: 3, idle_unload_min: 30}
  tts: {voice: en_US-lessac-medium}
  agent: {api_backend: codex, router: rules+llm, require_approval: true}
retention_days: {audio: 30, transcripts: 3650, screens: 14, streams_raw: 90, observations: 3650}
relay: {enabled: true, firebase_project: thothcraft-prod}
```

### 9.2 Gesture map (phone, synced to Room1 user prefs)
```json
{ "format": "thoth.gestures/v1",
  "bindings": [
    {"device_kind": "necklace", "gesture": "double", "action": "recording.toggle"},
    {"device_kind": "earbuds",  "gesture": "double", "action": "assistant.ask"},
    {"device_kind": "watch",    "gesture": "long",   "action": "label.mark"}
  ],
  "recording_scope": "audio" }
```

### 9.3 Agent I/O template (`thoth.template/v1`, editable in Hub)
```yaml
id: data-report@1
title: Data report
when: "user asks for analysis, charts or summaries over files"
inputs:
  - {name: sources, type: drive_files, required: true}
  - {name: question, type: text}
  - {name: config, type: yaml, default: {period_days: 7, format: png}}
prompt: |
  You are working in a task folder. Read inputs/sources.yaml and inputs/config.yaml.
  Write code in code/, produce outputs listed in outputs/outputs.json. Do not modify inputs/.
outputs:
  - {path: outputs/report.md, type: markdown}
  - {glob: outputs/figures/*.png, type: image}
risk: low
```

## 10. Main SQLite tables (summary)

`account, person, device, device_assoc, place, room(doc_json, rev), zone, calibration, session, participant, stream, label, observation(schema, subject, t_ms, valid_until_ms, value_json, model_version) + index(schema,subject,t_ms), model_version, evaluation, conversation, segment, memory, action_item, task, task_run, note, note_link, note_fts, calendar_event, reminder, integration, timeline_item (materialised projection), outbox_dedup(stream_id, seq), audit_log`. Vectors: `vec_memory`, `vec_segment`, `vec_note` (sqlite-vec, 384-d).
