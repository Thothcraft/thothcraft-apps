# Thothcraft fork of Omi

This repo is a fork of [`open-source-omi/omi`](https://github.com/open-source-omi/omi)
(upstream pinned at `a6bdef5b`). Branch `thoth` carries the Thothcraft deltas;
`main` tracks upstream for rebasing.

Thothcraft is a privacy-first wearable + room-sensing system. Upstream omi
provides the client shells (phone app, desktop, web, CV1 firmware); Thothcraft
repoints them at the self-hosted **Brain** backend (`https://api.thothcraft.com`,
code in the sibling `Brain` repo) and adds a **Room** module that talks to the
Room1 node's local API (Raspberry Pi 5 + radar/CSI, code in sibling `thoth` repo).

Design docs for the whole system live in `design/` (committed, `8eb06f18`).

## Naming

| Name | What it is |
|---|---|
| **room1** | Room node: Raspberry Pi 5 (`hostname=room1`, `room1.local` + `thoth-room1.local` on mDNS) + BGT60TR13C radar + 2× ESP32-C6. Formerly "Thoth One" / `thoth-chen`. |
| **room1-esp-l / room1-esp-r** | The two ESP32-C6 CSI boards (left/right links), named via the firmware `name=` serial command. |
| **Necklace1 / Watch1 / Earbuds1** | Omi CV1 pendant, PineTime (`thothWatch`), PineBuds Pro (`thothBuds`). |
| **person1** | The full kit: room1 + Necklace1 + Watch1 + Earbuds1 for one person. |
| **Brain** | Self-hosted backend on Railway (`api.thothcraft.com`), repo `Thothcraft/Brain`. |

## Deltas vs upstream

| Area | Change |
|---|---|
| `design/` | New: 10-doc requirements/architecture set (state review, requirements, use cases, architecture, class diagrams, sensing models, API, file formats, wireframes, roadmap). |
| `app/` | New `lib/thoth/` module: Room1 local-API client (`room_client.dart`), `RoomProvider`, Room tab page + calibration wizard. Third "Room" tab in home switcher (`HomeProvider.roomTab`, `OmiKeys.homeTabRoom`, `room` l10n key in all 49 locales). New `thoth` env profile → `api.thothcraft.com`; `firebase_options_thoth.dart` (+ `_prod` alias) with placeholder API key until Firebase apps are registered. Build: `flutter build apk --flavor dev --dart-define=OMI_APP_PROFILE=thoth` (JDK 21). |
| `desktop/windows` | `.env` repointed to Brain (`API_BASE_URL=https://api.thothcraft.com`, `OPENAI_BASE_URL=https://api.thothcraft.com/v1`). Helper .exes (OCR/audio/automation) skipped — need .NET SDK; features degrade gracefully. Build: `pnpm install && npm run build && npm run build:win` → `dist/Omi-for-Windows-Setup-*.exe`. |
| `web/app` | `.env` repointed to Brain. Build: `bun install && bun run build` → 31 routes in `.moonshine/` + `dist/`. **Windows build-tool patch** (local only, not committed): `node_modules/@tschk/moonshine-compiler/src/manifest.ts:33` — strip leading `/` before drive letter in `new URL().pathname` (upstream Windows path bug). |
| `omi/firmware/omi` | `omi.conf`: I2C + LSM6DSL accelerometer enabled (deferred-init `lsm6ds3tr_c` node in `app.overlay`). `accel.c`: refresh 1000→50 ms (20 Hz) for activity/posture features. See `omi/firmware/THOTH_FORK.md`. Firmware compile not yet run (needs Zephyr toolchain). |

## Pending owner registrations (placeholders in use until then)

- Firebase Auth providers (Email/Password + Google) on project `thothcraft`,
  then register Android/iOS/Web apps → real `firebase_options_*.dart` +
  `google-services.json`.
- Google OAuth client (Drive/Calendar scopes) for integrations.
- Stripe live-mode keys if moving off test mode.

## Device deployment status

- **room1 (10.0.0.24)**: renamed from `thoth-chen` — `device_name=room1`,
  hostname `room1`, mDNS `room1.local`; daemon live and uplinked to Brain.
- **room1-esp-l (ttyACM0 on the Pi)**: ESP32-C6 detected but the CH343 USB
  link corrupts mid-flash on the Pi (stub upload + flash writes die ~2 kB in,
  board left needing a reflash). Flash on a PC instead — see
  `docs/doc/thothcraft/firmware-devices.md`. Second ESP32 not yet attached.
- **CV1 compile**: `docker run` of `scripts/ci/build-cv1.sh` →
  `omi/firmware/v2.9.0/build/dfu_application.zip` (log: `omi/firmware/build-log.txt`).

## Deferred builds

- **Android release APK / iOS**: debug APK builds; release needs signing keys +
  SHA-1 for Firebase; iOS needs a Mac.
- **macOS desktop / Linux desktop**: need respective hosts.
- **CV1 firmware compile**: running in container `cv1build` (see above).
- **Hub deploy**: `web/app` static output ready; host behind `hub.thothcraft.com`.
