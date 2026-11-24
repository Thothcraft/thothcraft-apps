# 06 · Sensing, localization, activity and models

## 1. Sensor inventory

| Source | Hardware | Raw stream | Nominal rate | Transport |
|---|---|---|---|---|
| Radar (centre) | Infineon BGT60TR13C (60 GHz FMCW, 1 TX / 3 RX, L-shaped RX array) on MMW-HAT | ADC frames `(3 RX, 64 chirps, 128 samples)` → RD/RA/RE/XY 24×24 views + SNR (`whispy_sensor_mmwhat/dsp.py`) | 10–20 fps | SPI (spidev) |
| CSI link L | ESP32-C6 (left) receiving from Room1 AP | `CSI_DATA` 52 usable subcarriers amplitude/phase, ESP µs timestamp, RSSI | 100–200 Hz | USB serial 921600 |
| CSI link R | ESP32-C6 (right) | same | 100–200 Hz | USB serial |
| Necklace IMU | LSM6DS3TR-C (accel + gyro) on CV1 | 6-axis + 24-bit sensor timestamp (`imu.c`) | 26–52 Hz (ODR), batched ≥ 100 ms | BLE `32403791` → phone |
| Watch IMU | PineTime accelerometer (BMA42x; accel only) | 3-axis + tick | ≥ 25 Hz target (10 Hz today) | BLE (InfiniTime motion svc) → phone |
| Phone | GPS/fused location, activity recognition API, state | lat/lon/acc/speed; battery/screen/network; calls/media | 0.1–1 Hz, event | LAN/relay |
| Desktop | foreground app, idle/lock, battery, network, screenshots/OCR | events + images | event, ≤ 1/10 s screenshots | LAN/relay |

## 2. The six-zone room model

Room1 defines a local frame: origin at the radar, +y along boresight into the room, +x to Room1's right. ESP-L is at −x, ESP-R at +x on (approximately) the same baseline.

- **Direction** `d ∈ {L, M, R}` — which third of the room the motion is in, relative to Room1.
- **Range band** `b ∈ {near, far}` — split by a calibrated radial threshold `r_th` (with hysteresis `h`, default 0.25 m).
- **Zone** `z = (d, b)` → `L_NEAR, M_NEAR, R_NEAR, L_FAR, M_FAR, R_FAR`, plus `EMPTY` and `UNKNOWN`.

Users may label zones ("desk", "bed", "sofa") and attach an activity hint ("working", "sleeping"). Labels are metadata; they never change the geometric definition.

### 2.1 Evidence per output

| Output | Primary evidence | Secondary evidence |
|---|---|---|
| Presence | CSI temporal variance on both links + radar Doppler/SNR (radar-repo `occ-rf-hier` late fusion) | Necklace/watch connected to phone while phone is on Room1's LAN (context only, never sufficient alone; see 01 §1.3 #1) |
| Direction | **Link asymmetry**: `ρ = E_L / (E_L + E_R)` of per-link motion energy (amplitude variance, Doppler fraction, first-PC variance over 1 s), cross-link correlation | Radar azimuth `θ̂` from the RA-map peak of the clutter-removed (MTI) target; RA azimuth resolution is coarse with 2 horizontal RX, so it refines rather than decides |
| Range band | Radar range of strongest moving target `r̂` (MTI range profile / RD peak), median over 1 s | CSI total energy (near motion perturbs both links more) |
| Count | Radar target clustering on XY map | Reported only when evaluated for the room; otherwise `count: null` |

Physical caveat: the CSI links run roughly along Room1's baseline, so their line-of-sight Fresnel zones lie near that wall; motion deeper in the room is sensed through multipath. Direction evidence from CSI is therefore expected to be strongest in the **near** band, and the far-band direction leans more on radar azimuth. Placement guidance: ESP32s 0.8–1.5 m either side of Room1, antennas facing into the room, optionally 0.3–0.5 m forward of the baseline to widen the sensed region. The calibration report (§3) makes the actual per-zone accuracy visible.

### 2.2 Inference graph (1 Hz)

```
radar frames ─▶ MTI + views ─▶ r̂, θ̂, Doppler, SNR ─┐
CSI L ─▶ resample 100 Hz ─▶ link feats L ───────────┼─▶ Presence (15 s window, hier-PCA RF late fusion)
CSI R ─▶ resample 100 Hz ─▶ link feats R ───────────┤
                                                    ├─▶ Direction classifier p(L,M,R)
                                                    ├─▶ Range band p(near,far) = σ((r_th − r̂)/s)
                                                    ▼
                              Zone composer: p(z) = p(occ)·p(d)·p(b);  p(EMPTY) = 1 − p(occ)
                                                    ▼
                         HMM forward filter over 8 states (6 zones, EMPTY, UNKNOWN-sink)
                         transition prior favours staying / adjacent zones
                                                    ▼
                  emit zone.v1 {zone, p, valid_until = t + 3 s} ; UNKNOWN if max p < τ (default 0.55)
```

### 2.3 Attribution to people

A zone observation names a person only when ≥ 2 of these hold within the window: (a) that person's wearable is connected to a phone on Room1's LAN or seen by Room1's BLE scanner at calibrated RSSI; (b) their IMU motion energy is correlated (lagged ≤ 1 s) with radar Doppler energy; (c) only one enrolled person is home (from phone place state) and radar count ≤ 1. Otherwise `subject = "unknown_person"`.

### 2.4 Two models per task (D-10)

Every sensing task registers exactly two models in Room1's **model registry**; one is active per task, switchable at runtime (`PUT /v1/thoth/models/active`), persisted in `~/.thoth/models_active.json`.

| Task | Light model (default) | Heavy model |
|---|---|---|
| Presence | `presence-snr@1` — per-direction radar SNR threshold | `presence-occ-hier@2` — radar-repo `occ-rf-hier` late fusion (radar + CSI), `hier_late.joblib` |
| Zone | `zone-snr@1` — strongest SNR sector → direction; MTI range `r̂` vs `r_th` → band | `zone-clf@1` — direction classifier (CSI link asymmetry + radar azimuth) + fitted band threshold, HMM smoothing |
| Activity / posture | `har-rules@1` — IMU rules | `har-gbm@1` — gradient-boosted trees on window features, trained from activity calibration |

**Presence light model (`presence-snr`)**
1. Per radar frame: clutter removal (MTI: subtract exponential moving average of the complex range–angle map, α = 0.05), range–azimuth map `RA(r, θ)` over the 2 horizontal RX.
2. Split azimuth into sectors `L: θ < −θs`, `M: |θ| ≤ θs`, `R: θ > θs` (θs = 15° default, calibrated) and range bins `r ≤ r_max`.
3. Sector SNR `S_d = 10·log10(max_{r,θ∈d} |RA|² / noise_d)` with `noise_d` the median of the empty-room sector power.
4. Thresholds `T_d = μ_d + k·σ_d` from empty-room calibration (k = 3 default); per-sector fallback `T_d = 6 dB` before calibration.
5. Decision: occupied if any sector has `S_d > T_d` in ≥ 6 of the last 10 frames (≈1 s at 10 fps); direction = argmax `(S_d − T_d)`; `confidence = σ((max_d(S_d − T_d)) / 3 dB)`; `UNKNOWN` if the radar stream is stale > 2 s.

When the radar exposes only the precomputed 24×24 views (current `whispy_sensor_mmwhat.dsp` payload), the light model uses the `ra` view's column groups as sectors and `snr_f` as the global fallback — no raw-frame access needed.

**Zone light model (`zone-snr`)**: direction from the presence light model; band from the range of the strongest moving cell `r̂` vs `r_th` (hysteresis 0.25 m) taken from the `rd`/`ra` view row index × range resolution.

**Activity/posture light model (`har-rules`)**, 2.56 s windows: `still` if accel magnitude std < 0.05 g; `walking` if step-band (1–3 Hz) energy ratio > 0.4 and std in [0.08, 0.6] g; `running` if std > 0.6 g and dominant frequency > 2.2 Hz; posture from necklace gravity inclination vs. calibrated upright: `lying` if inclination > 60°, `standing` vs `sitting` from the transition history and watch/hip pitch (else `unknown`); `sleeping` = lying + still for ≥ 10 min (night hours prior). Thresholds are re-tuned from activity calibration data.

## 3. Calibration

Calibration is a versioned dataset plus an evaluation record (NFR-ACC-04).

| Step | Duration | Captured | Used for |
|---|---|---|---|
| 0 Pose check | — | live link indicator L/R, radar SNR, ESP32 rates | reject bad setup (e.g., swapped sides: walking left must raise `ρ`) |
| 1 Empty room | 60 s ×2 (start and end) | radar + CSI | clutter map, CSI baselines, presence threshold (unsupervised k-means/median per `whispy_model_occ.calibrate()`) |
| 2 Per-zone still | 20 s × 6 | + labels | range band threshold, direction features at rest (micro-motion) |
| 3 Per-zone walk | 20 s × 6 | + labels | direction classifier, `r_th` |
| 4 Transitions (optional) | 2 min scripted path | + labels | HMM transition prior; evaluation of transitions |
| 5 Held-out repeat | 1 zone sweep on a different day | + labels | report true generalisation (required to leave `provisional`) |

Fitting
- `r_th` = argmax balanced accuracy over candidates between near and far labelled `r̂` distributions; default before calibration: half of the user-entered room depth.
- Direction: multinomial logistic regression (or GBM if ≥ 3 sessions) on standardised features `[ρ, E_L, E_R, corr_LR, θ̂, |θ̂|, r̂]`; class weights balanced.
- Evaluation split by **session**, never by overlapping window (radar repo rule). Output: confusion matrices (direction, band, zone), per-zone recall, ECE, coverage of UNKNOWN.

Status gates: `provisional` (any metrics) → `active` (passes NFR-ACC-02 on step 5 data) → `retired`. Moving Room1 or an ESP32 (detected via baseline drift of CSI/clutter map > threshold) downgrades to `provisional` and prompts recalibration.

## 4. Activity and posture

| Output | Classes | Inputs | Model |
|---|---|---|---|
| Activity | still, walking, running, stairs (if evaluated), other, unknown | necklace accel+gyro (chest), watch accel (wrist) | per-device features (2.56 s windows, 50 % overlap: mean/std/energy/jerk/spectral peaks/gravity-removed magnitude) → GBM; optional TorchScript 1D-CNN (~50 k params) |
| Posture | standing, sitting, lying, unknown | necklace gravity vector vs. per-user upright reference; watch orientation; **radar elevation (RE map) when in a calibrated zone** | rules + GBM; lying from chest inclination; sit vs stand disambiguated by transitions, watch, radar elevation |

- Buffers are keyed by `(person_id, device_id)` (fixes 01 §1.3 #2). Late fusion of necklace and watch predictions with availability-aware weights.
- Bootstrap: train on a public dataset with chest + wrist IMUs (e.g., PAMAP2, CC BY 4.0) resampled to the target ODR, then fine-tune on the user's labelled training sessions. Evaluate leave-one-subject-out where more than one subject is available.
- Worn detection: watch (existing `watch.worn.v1` variance heuristic) and necklace (motion + charging state). Not-worn → outputs `unknown`.

### 4.1 Activity calibration (labelled IMU collection, D-13)

A guided session (phone app or local dashboard) records labelled samples of known activities. Default script (each step countdown + live IMU check, retake button):

| Step | Label (`activity` / `posture`) | Duration |
|---|---|---|
| 1 | still / lying ("lie down as if sleeping") | 60 s |
| 2 | still / sitting | 60 s |
| 3 | still / standing | 60 s |
| 4 | walking / standing | 90 s |
| 5 | running / standing (optional) | 45 s |
| 6 | stairs / standing (optional) | 45 s |
| 7 | transitions: sit→stand→sit ×5 | 60 s |
| 8 | free (user-defined activity name) | user |

Recorded as a Session Bundle (`mode: "calibration_activity"`) with one `label.v1` interval per step (`source: "calibration"`) and IMU streams for every connected wearable plus Room1 radar/CSI. Uses: (a) re-tune `har-rules` thresholds per user; (b) train/refresh `har-gbm` on Room1 (sklearn `HistGradientBoostingClassifier`, leave-one-session-out report when ≥ 2 sessions); (c) build a per-user upright reference for posture. Overnight "sleep" labels may also come from the timeline correction UI.

## 5. Absolute localization (GPS)

- Phone `LocationService` records fixes adaptively (significant-change when stationary, 5–15 s when moving).
- Room1 computes stay points (≤ 100 m radius, ≥ 5 min dwell) → visits; clusters visits to places; user names places. Home place is anchored by Room1's location (set at claim).
- When the person is at home **and** Room1 attributes a zone to them, the timeline shows the zone; otherwise the place/visit or outdoor track.

## 6. Time synchronisation

| Source | Method | Stored |
|---|---|---|
| Room1 | chrony (NTP when online; free-running RTC otherwise) — Room1 clock is the session reference | — |
| Phone / desktop | `GET /v1/thoth/time` ping-pong (NTP-style, 8 samples, min-RTT) every 5 min and at session start | offset, RTT, uncertainty |
| Necklace | phone writes time sync `19B10031`; samples carry 24-bit sensor timestamp (25 µs or 6.4 ms tick) → phone fits tick→phone-time linear map (offset + drift) per connection | per-connection map |
| Watch | phone writes CTS `0x2A2B` on subscribe; samples carry `tick_ms` | linear map |
| ESP32 | `CSI_DATA` carries ESP µs timestamp; host receive time on serial → robust linear fit (Theil–Sen) per boot | per-boot map |
| Radar | frame counter × configured frame period anchored at host time; drift checked against host clock | map |

All samples keep original timestamps; the common-time estimate and its uncertainty are separate fields (08 §3).

## 7. Model inventory and 8 GB budget

| Model | Purpose | Artifact | Resident RSS *(estimate)* | Policy |
|---|---|---|---|---|
| Silero VAD | speech gating | ONNX, 2 MB | 50 MB | always |
| Whisper `tiny` int8 (D-11) | all STT (live + offline sync) | CTranslate2 / whisper.cpp | 150 MB | always |
| LLM: smallest instruct GGUF, Q4_K_M — **Qwen2.5-0.5B-Instruct** default (Llama-3.2-1B-Instruct alternative) (D-12) | chat, summaries, router classifier | GGUF | 0.5–1.0 GB (4 k ctx) | resident |
| Codex CLI (D-12) | agentic tasks inside the drive-synced tasks folder | Node | 300 MB while running | on demand |
| Piper voice `x_low`/`low` (D-11) | TTS | ONNX | 60 MB | always |
| Embeddings `bge-small-en-v1.5` int8 | retrieval | ONNX | 120 MB | always |
| Presence light `presence-snr` | presence | thresholds JSON | < 1 MB | always |
| Presence heavy `occ-rf-hier` (`hier_late.joblib`) | presence | joblib | 150 MB | loaded when selected |
| Zone light `zone-snr` / heavy `zone-clf` | zones | JSON / joblib | < 20 MB | active one loaded |
| Activity light `har-rules` / heavy `har-gbm` | activity, posture | JSON / joblib | < 20 MB | active one loaded |

Budget (default configuration): OS + services + SQLite ≈ 1.2 GB; sensing ≈ 0.6 GB; STT tiny ≈ 0.15 GB; LLM 0.5 B ≈ 0.6 GB; TTS + embeddings ≈ 0.2 GB; rclone ≈ 0.2 GB; Codex when running ≈ 0.3 GB → **≈ 3.3 GB**, ample headroom on 8 GB. zram 2 GB as safety net only.

CPU (4 × Cortex-A76): systemd `CPUWeight` — sensing 1000 (never starves), listen 500, tts 400, llm 200, batch jobs 50. LLM threads = 3. Expected (to verify): 0.5 B Q4 ≈ 30+ tok/s, 1 B Q4 ≈ 15–20 tok/s; whisper-tiny int8 several × faster than real time.

## 8. Training and retraining from the radar repository

1. **Import** the pretrained artefacts: `whispy_model_occ/models/hier_late.joblib` (already vendored, built by `tools/build_hier_bundle.py` from radar `E2/outputs/frozen_v3`), `hierarchy.joblib`, and TorchScript DL models produced by `E2/export_models.py` (radar `(B,50,2,24,24)`, CSI `(B,128,52)`).
2. **Adapt to two links**: the radar repo already handles multilink CSI (`E1/extract_multilink.py`); per-link descriptors are computed separately, and late fusion averages links → for presence; the per-link values are kept for direction.
3. **Collect** Room1 data through training sessions (FR-REC-02) and calibrations; labels from quick-label UI and calibration steps.
4. **Export** a training dataset (08 §7) in the radar repo's minute/second layout with session IDs and labels.
5. **Retrain** using the E2 pipeline with session-level splits and frozen thresholds (`NEXT_CAPTURE_PROTOCOL.md`): presence (hier-PCA RF late fusion), direction, band; HAR on the same bundle's IMU streams.
6. **Package** as a whispy model bundle (`model.json` + artefacts + `evaluation.json`, 08 §8), sign, import via the Models page.
7. **Promote / roll back** per model; observations carry `model_version` so timeline history stays interpretable.

Light models (logistic/GBM/RF) retrain **on Room1** in minutes. DL retraining runs on the owner's desktop/GPU (not cloud) from the exported dataset, then is imported back.
