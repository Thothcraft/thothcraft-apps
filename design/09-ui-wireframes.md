# 09 · User interfaces (wireframes)

Low-fidelity wireframes. Visual language, components and motion follow omi's existing UX contracts (`app/docs/ux-contract.md`, `desktop/macos/docs/ux-contract.md`, web `web-app-destinations.md`); Thoth screens reuse omi widgets (cards, chips, bottom sheets, list rows). New strings go through omi l10n (`scripts/l10n.py`).

## 1. Information architecture

| Platform | Destinations (omi kept · **new**) | Hidden from omi |
|---|---|---|
| Phone | Home (conversations) · Chat · Memories · Tasks · **Timeline** · **Room** · **Notes** · Devices · Settings/Integrations | Store/apps marketplace, paywall, payments, referral, wrapped, announcements |
| Desktop (macOS/Win/Linux) | Home · Chat · Rewind · Tasks · **Timeline** · **Notes** · **Devices** · Settings | Billing, upgrade prompts |
| Hub (web) | `/home` (hub + chat) · `/conversations` · `/connectors` · **`/timeline`** · **`/room`** · **`/notes`** · **`/tasks`** · **`/calendar`** · **`/devices`** | removed routes stay removed |
| Local dashboard | Status · **Live (radar/CSI)** · **ESP32** · **Calibration** · Captures → **Sessions** · **Models** · Automations · Metadata(room) · **Health** | — |

Phone bottom bar (5 slots): `Home · Timeline · [● capture] · Room · More`; More → Chat, Tasks, Notes, Memories, Devices, Settings.

## 2. Phone app

### 2.1 Home with multi-device strip
```
┌──────────────────────────────────────┐
│ Thothcraft            ⚙   🔍         │
│ ┌──────┬──────┬──────┬──────┐        │
│ │Room1 │Neckl.│Watch │Buds  │ ← swipe│
│ │● LAN │● 82% │● 64% │○ off │        │
│ │zone: │IMU52 │IMU25 │      │        │
│ │desk  │Hz    │Hz    │      │        │
│ └──────┴──────┴──────┴──────┘        │
│ NOW  At home · Study · desk · sitting│
│ ──────────────────────────────────── │
│ Today                                │
│ ▸ 15:30 Design review with Sam  23m  │
│   3 action items · note ✓            │
│ ▸ 11:02 Voice: "make steps chart"    │
│   task t7f3 · succeeded              │
│ ▸ 09:15 Standup (calendar)           │
├──────────────────────────────────────┤
│ Home  Timeline  [ ● ]  Room   More   │
└──────────────────────────────────────┘
```

### 2.2 Devices
```
┌──────────────────────────────────────┐
│ ← Devices                    + Add   │
│ PERSON: Me (Person1 package)         │
│ ┌──────────────────────────────────┐ │
│ │ Necklace1  Omi CV1   ● connected │ │
│ │ fw 3.0.23-thoth.1 · 82% · -61dBm │ │
│ │ audio ✓  IMU 52 Hz ✓  SD 12 MB   │ │
│ │ [Gestures] [Update] [Forget]     │ │
│ ├──────────────────────────────────┤ │
│ │ Watch1  PineTime     ● connected │ │
│ │ IMU 25 Hz · worn · 64%           │ │
│ ├──────────────────────────────────┤ │
│ │ Earbuds1 PineBuds Pro ○ in case  │ │
│ └──────────────────────────────────┘ │
│ PLACE: Home › Study                  │
│ ┌──────────────────────────────────┐ │
│ │ Room1  room1-7c1e    ● LAN       │ │
│ │ radar 15 fps · CSI L 148 Hz      │ │
│ │ CSI R 151 Hz · calib: active     │ │
│ │ WAN ✓ relay ✓ · 54 °C · RAM 4.6G │ │
│ └──────────────────────────────────┘ │
└──────────────────────────────────────┘
```

### 2.3 Commission Room1 (3 steps)
```
┌────────────────────┐ ┌────────────────────┐ ┌────────────────────┐
│ Add Room1      1/3 │ │ Wi-Fi          2/3 │ │ Place Room1    3/3 │
│                    │ │                    │ │                    │
│  ┌──────────────┐  │ │ Room1 sees:        │ │ Room name          │
│  │   [camera]   │  │ │ ◉ HomeNet  ▂▄▆ 🔒  │ │ [ Study          ] │
│  │  scan QR on  │  │ │   (your phone)     │ │                    │
│  │  Room1 base  │  │ │ ○ Neighbor ▂▄  🔒  │ │ Point Room1 at the │
│  └──────────────┘  │ │                    │ │ room centre; ESP-L │
│ Found:             │ │ Password           │ │ left, ESP-R right  │
│ Thoth Room1 · 7C1E │ │ [ •••••••••     ]  │ │  L ●──[R1]──● R    │
│ or enter code      │ │                    │ │  link L ▆ link R ▆ │
│ [ 1234 5678 ]      │ │ [ Join ]           │ │ [Calibrate zones →]│
│ [ Connect ]        │ │ ✓ joined 10.0.0.42 │ │ [Later]            │
└────────────────────┘ └────────────────────┘ └────────────────────┘
```

### 2.4 Timeline (new)
```
┌──────────────────────────────────────┐
│ Timeline        ◀ Sat 22 Nov ▶  Me ▾ │
│ Tracks ▾  [Place][Zone][Activity]    │
│          [Posture][Talk][Cal][Tasks] │
│ 08  09  10  11  12  13  14  15  16   │
│ ─┼───┼───┼───┼───┼───┼───┼───┼───┼─  │
│ Place  ███Home███▒▒drive▒▒███Office  │
│ Zone   ▓desk▓░bed░  ·unknown·        │
│ Presence ███████████░░░░░░███████    │
│ Activity ▁▁▁▃▃▅▅▃▁▁▁▁▁▃▁▁            │
│ Posture  sit sit stand walk sit      │
│ Talk        ▮    ▮▮      ▮           │
│ Calendar   [Standup]   [1:1 Sam]     │
│ Tasks            ◆t7f3               │
│ Desktop  ▒VS Code▒▒Chrome▒▒Zoom▒     │
│               ▲ 15:30                │
│ ──────────────────────────────────── │
│ 15:30–15:53 · Study · desk · sitting │
│ Talking with Sam (necklace)          │
│ [Open conversation] [Correct…]       │
└──────────────────────────────────────┘
Legend: █ observation/high conf  ▓ prediction  ░ low conf  · unknown  ◆ event
Confirmed (user-labelled) blocks get a solid outline ▣.
```

### 2.5 Evidence and correction sheet
```
┌──────────────────────────────────────┐
│ ▔▔▔▔                                 │
│ Zone · desk (L_NEAR)    conf 0.82    │
│ 15:30:04 – 15:52:47 · model zone@1.3 │
│ Evidence: CSI-L ↑ (ρ=0.71) · radar   │
│ r̂=1.4 m (< r_th 1.9) θ̂=−28°          │
│ Attributed to Me: necklace motion ↔  │
│ radar doppler corr 0.64              │
│ ──────────────────────────────────── │
│ Correct to:                          │
│ (desk) (bed) (door) (M near) (other) │
│ Range: [15:30] – [15:53]  ✎          │
│ Note: [                         ]    │
│ [Cancel]                 [Save label]│
└──────────────────────────────────────┘
```

### 2.6 Room (live zones)
```
┌──────────────────────────────────────┐
│ Room · Study       ● occupied 0.94   │
│ ┌──────────┬──────────┬──────────┐   │
│ │  L_FAR   │  M_FAR   │  R_FAR   │   │
│ │  bed     │          │ wardrobe │   │
│ ├──────────┼──────────┼──────────┤   │
│ │ L_NEAR ● │  M_NEAR  │  R_NEAR  │   │
│ │  desk Me │          │  door    │   │
│ └──────────┴────┬─────┴──────────┘   │
│   [ESP-L]────[Room1]────[ESP-R]      │
│ Calibration: active (17 Nov) · F1 .81│
│ [Recalibrate] [Edit zone labels]     │
│ Last 1 h: desk 48m · bed 6m · out 6m │
└──────────────────────────────────────┘
```

### 2.7 Calibration wizard step
```
┌──────────────────────────────────────┐
│ Calibrate · step 3 of 8              │
│ Stand still in  LEFT · NEAR (desk)   │
│ ┌──────────┬──────────┬──────────┐   │
│ │          │          │          │   │
│ ├──────────┼──────────┼──────────┤   │
│ │ ◎ here   │   ·dot   │          │   │
│ └──────────┴──────────┴──────────┘   │
│        ◯ 14 s                        │
│ Live: link L ▆▆▆▃  link R ▂▂▁        │
│       radar r̂ 1.3 m  θ̂ −25°          │
│ [Pause]                    [Redo]    │
│ ─ After all steps ─                  │
│ Report: dir F1 .81 · band BA .88     │
│ weak: M_FAR (0.62)  [Repeat M_FAR]   │
│ [Accept as provisional] [Accept]     │
└──────────────────────────────────────┘
```

### 2.8 Recording / training session
```
┌──────────────────────────────────────┐
│ ● REC 03:42   Training session       │
│ Participants                         │
│ ✓ Room1 radar  ✓ CSI L  ✓ CSI R      │
│ ✓ Necklace audio+IMU  ✓ Watch IMU    │
│ ✓ Phone GPS/state  ✕ Desktop offline │
│ Quick labels (tap = mark now)        │
│ Zone:    [desk][bed][door][M][other] │
│ Activity:[still][walk][run][stairs]  │
│ Posture: [stand][sit][lie]           │
│ [+ free note]                        │
│ ──────────────────────────────────── │
│ Live transcript…                     │
│ "okay let's start the walk…"         │
│ Double-click necklace to stop  [Stop]│
└──────────────────────────────────────┘
```

### 2.9 Voice turn overlay (earbuds double-click)
```
┌──────────────────────────────────────┐
│            ( ◉ listening )           │
│   "what's on my calendar after 3?"   │
│   ───────────────  processing ⋯      │
│   Route: local LLM  [use agent ⇄]    │
│   "You have a 1:1 with Sam at 3:30   │
│    and nothing after 5."  🔊 speaking│
│   [Stop]                [Open chat]  │
└──────────────────────────────────────┘
```

### 2.10 Tasks list and detail
```
┌──────────────────────────────────────┐ ┌──────────────────────────────────────┐
│ Tasks                       + New    │ │ ← Weekly steps chart      ✓ success  │
│ [All][Running][Needs approval][Done] │ │ Route: Codex · template data-report@1│
│ ◆ Weekly steps chart   ✓  16:12      │ │ Folder: Drive/Thoth/Tasks/…-t7f3  ↗  │
│ ◆ Summarise lab PDFs   ⏳ running    │ │ ─ Inputs ─────────────────────────── │
│ ◆ Rename photos 2025   ! approve     │ │ config.yaml   period_days: 7   [Edit]│
│ ◇ Draft calib copy     draft         │ │ sources.yaml  2 files          [Edit]│
│ ─ Action items (from conversations)  │ │ ─ Outputs ────────────────────────── │
│ □ Send Sam the deck   [→ make task]  │ │ ┌──────────────────────────────────┐ │
└──────────────────────────────────────┘ │ │  ▁▃▅▇▅▃▆   steps.png             │ │
                                         │ └──────────────────────────────────┘ │
                                         │ report.md  "Average 7,412 steps…"    │
                                         │ ─ Runs ── r1 16:12 4m12s ✓ [log]     │
                                         │ [Re-run]  [Open in Drive]  [Delete]  │
                                         └──────────────────────────────────────┘
```

### 2.11 Notes
```
┌──────────────────────────────────────┐
│ Notes  🔍                 + New      │
│ ▾ Daily        ▾ Conversations       │
│   2026-11-22     Design review w/ Sam│
│ ▸ People ▸ Places ▸ Projects         │
│ ──────────────────────────────────── │
│ # Design review with Sam             │
│ place: [[Home]] · zone: desk         │
│ ## Summary …                         │
│ - [ ] Draft calibration copy →       │
│   [[Tasks/2026-11-22-calib-copy]]    │
│ ── Backlinks (3) ─────────────────── │
│ [[Sam]] · [[2026-11-22]] · [[Thoth]] │
│ Synced ✓ Google Drive · 15:55        │
└──────────────────────────────────────┘
```

### 2.12 Settings: gestures, recording scope, integrations, data
```
┌──────────────────────────────────────┐
│ ← Gestures & recording               │
│ Necklace double-click  [Start/stop ▾]│
│ Earbuds double-click   [Ask assist ▾]│
│ Watch long-press       [Mark label ▾]│
│ Recording scope                      │
│  ○ Audio only                        │
│  ◉ All sensors (training session)    │
│ ──────────────────────────────────── │
│ Integrations                         │
│ Google Drive   ● connected  [Roots]  │
│ OneDrive       ○ [Connect]           │
│ Google Cal     ● 3 calendars         │
│ Microsoft 365  ○ [Connect]           │
│ Codex on Room1 ● signed in           │
│ ──────────────────────────────────── │
│ Data & privacy                       │
│ Retention: audio 30d · screens 14d ▸ │
│ Pause streams ▸  Export ▸  Delete ▸  │
└──────────────────────────────────────┘
```

## 3. Desktop app (macOS / Windows / Linux)

```
┌───────────────────────────────────────────────────────────────────────────────┐
│ ● ● ●  Thothcraft                              Room1 ● LAN   Me ▾   ─ □ ×    │
├──────────────┬────────────────────────────────────────────────────────────────┤
│ ⌂ Home       │ Timeline · Sat 22 Nov                        [Day ▾] [Tracks ▾]│
│ 💬 Chat      │ 08    10    12    14    16    18                                │
│ ⏪ Rewind    │ Place   ███████ Home ███████▒▒▒ Office ▒▒▒                       │
│ ☰ Tasks      │ Zone    ▓▓desk▓▓ ░bed░        ·                                 │
│ ⏱ Timeline ◀ │ Activity▁▁▃▅▃▁▁▁▃                                               │
│ 🗒 Notes     │ Desktop ▒VS Code▒▒Chrome▒▒Zoom▒▒VS Code▒                         │
│ ⌁ Devices    │ Talk       ▮      ▮▮     ▮                                      │
│ ⚙ Settings   │ Calendar   [Standup]   [1:1 Sam]                                │
│              │──────────────────────────────────────────────────────────────── │
│ Capture      │ Selected 15:30–15:53 ▸ Zoom (foreground) · desk · sitting       │
│ ◉ Screen     │ Screenshot ▢▢▢  OCR: "Calibration wizard…"   [Open in Rewind]   │
│ ◉ Activity   │ Conversation: Design review with Sam  [Open]                    │
│ ◉ Audio      │                                                                 │
│ ○ Location   │                                                                 │
└──────────────┴────────────────────────────────────────────────────────────────┘
Floating bar (omi):  [ ◉ Thoth · desk · ⏺ 03:42 | Ask… ⌥Space ]
```

## 4. Hub (web)

```
┌───────────────────────────────────────────────────────────────────────────────┐
│ Thothcraft Hub   Home  Timeline  Room  Conversations  Notes  Tasks  Calendar  │
│                  Connectors  Devices                     Room1: relay 🔒  Me ▾│
├───────────────────────────────────────────┬───────────────────────────────────┤
│ Ask anything about your day…          [↵] │ Now                               │
│ ───────────────────────────────────────── │ Me · Office (GPS) · walking       │
│ You: what did I agree with Sam?           │ Room1 Study: empty (0.91)         │
│ Thoth: You agreed to draft the calibration│ ───────────────────────────────── │
│ copy by Monday [conv 15:30] [[Note]] …    │ Devices                           │
│                                           │ Room1 ● relay  Necklace ● phone   │
│ ───────────────────────────────────────── │ Watch ● phone  Buds ○             │
│ Today                                     │ ───────────────────────────────── │
│ ▸ 15:30 Design review with Sam            │ Tasks                             │
│ ▸ 11:02 Task t7f3 succeeded               │ ⏳ Summarise lab PDFs             │
│ ▸ 09:15 Standup                           │ ! Rename photos (approve)         │
└───────────────────────────────────────────┴───────────────────────────────────┘
Connection badge: "LAN" (direct, pinned cert) or "relay 🔒" (end-to-end encrypted).
```

## 5. Local dashboard (served by Room1)

```
┌───────────────────────────────────────────────────────────────────────────────┐
│ room1-7c1e  Status  Live  ESP32  Calibration  Sessions  Models  Health        │
├──────────────────────────────┬──────────────────────────────┬─────────────────┤
│ Radar RA map (24×24)         │ CSI link L amplitude (52 sc) │ Zone            │
│ ░░░▒▒▓█▓▒░░                  │ ▁▂▃▅▇▅▃▂ waterfall           │ L_NEAR 0.82     │
│ ░░▒▓██▓▒░░    target r̂ 1.4 m │ var 0.71  doppler 0.33       │ presence .94    │
│ ░░░▒▒▒░░░     θ̂ −28°         ├──────────────────────────────┤ r_th 1.9 m      │
│ RD map  ▒▓█▓▒   SNR 18 dB     │ CSI link R amplitude         │ ρ = 0.71        │
│                              │ ▁▁▂▂▁▁ var 0.21              │                 │
├──────────────────────────────┴──────────────────────────────┴─────────────────┤
│ ESP32-L 148 Hz ch6 −41 dBm ✓ USB ttyACM0 │ ESP32-R 151 Hz ch6 −44 dBm ✓ ttyACM1│
│ Models: presence hier_late@2.0 · zone@1.3.0 · har@0.4.1   [Models ▸]          │
└───────────────────────────────────────────────────────────────────────────────┘
```

## 6. Watch1 (PineTime, 240×240)

```
┌──────────────┐  ┌──────────────┐  ┌──────────────┐
│   15:25      │  │  ● REC 03:42 │  │  Label now   │
│ ⏰ 1:1 Sam   │  │  training    │  │ [sit] [stand]│
│  in 5 min    │  │  session     │  │ [walk][lie]  │
│ [Snooze][OK] │  │  long-press: │  │              │
│              │  │  label       │  │  ✓ saved     │
└──────────────┘  └──────────────┘  └──────────────┘
```

## 7. Non-visual feedback

| Device | Event | Feedback |
|---|---|---|
| Necklace1 | recording start / stop | haptic 1 short / 2 short; LED per omi pattern |
| Necklace1 | training session partial start | haptic long |
| Earbuds1 | listening / processing / speaking / error | rising tone / soft tick loop / none (TTS) / low double tone (`CONTROL 0x01` states) |
| Watch1 | reminder / alarm | vibration pattern + screen; ack via button |
| Phone | Room1 unreachable > 2 min | persistent notification chip "Room1 offline — buffering" |
