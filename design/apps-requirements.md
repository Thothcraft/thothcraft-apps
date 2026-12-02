# thothcraft-apps — requirements

Scope: every user-facing client. Clients hold no long-term user data of their
own beyond caches; the edge brain is the system of record, the cloud brain
handles identity and off-LAN reach.

| Client | Path | Stack |
|---|---|---|
| Android + iOS | `app/` | Flutter (omi app lineage) |
| Windows + Linux desktop | `desktop/windows/` | Electron + React + TS (pnpm 10) |
| macOS desktop | `desktop/macos/` | Swift (SwiftPM) |
| Web hub | `web/hub/` | Next.js 15 (Railway / edge-hosted) |
| Legacy | `legacy/thothApp/` | original thoth Flutter app — reference only |

## Functional requirements

| ID | Requirement |
|---|---|
| APP-F1 | Sign-in is **Google only**, via the cloud brain OAuth broker (`/v1/auth/authorize` → `/v1/auth/token` or `/v1/auth/google`). No username/password, no independent account management. |
| APP-F2 | Every client resolves the brain **edge-first**: edge on LAN (`thoth-edge.local` / mDNS `_thoth-edge._tcp`) → cloud relay → cached/offline mode. |
| APP-F3 | Common navigation across platforms: **Home** (chat + live transcription), **Timeline** (physical + digital lanes), **Tasks** (action items, email/calendar/meetings), **Files** (notes vault, cloud drives, remote device storage), **Devices** (fleet, provisioning), **Context** (occupancy, localization, wireless environment). |
| APP-F4 | Mobile pairs and manages fleet devices over BLE per `thothcraft-iot/docs/ble-contract.md` (watch IMU, necklace record-only, buds, room-node Wi-Fi provisioning). |
| APP-F5 | Chat supports voice in (whisper on edge) and voice out (Piper/Kokoro on edge). |
| APP-F6 | Notes are a plain-markdown vault (Obsidian-compatible) synced via Syncthing. |
| APP-F7 | Passwords are a KeePass `.kdbx` vault, **decrypted only on the client**, unlocked by a master key held in the platform secure store; never sent to any brain in plaintext. |
| APP-F8 | Desktop exposes its LAN file server and digital-activity capture to the edge brain (timeline digital lane). |
| APP-F9 | Push notifications from the initiator: ntfy (self-hosted on edge) on LAN; store push channels later. |
| APP-F10 | Web hub offers device admin, captures/minutes, datasets, and the same Home/Timeline/Files views. |

## Non-functional requirements

| ID | Requirement |
|---|---|
| APP-N1 | Product name everywhere is **thothcraft**; "omi" refers only to the necklace hardware. |
| APP-N2 | Windows installer is one-click (no wizard, no UAC); artifact `thothcraft-windows-setup-<ver>.exe`, canonical `thothcraft-setup.exe`. |
| APP-N3 | Clients degrade gracefully offline: cached timeline/tasks readable, captures queued. |
| APP-N4 | Released-client compatibility: brain endpoints used by shipped clients stay backward compatible (see `contracts/client-compat/`). |
| APP-N5 | Secrets never in repos; per-platform secure storage for tokens. |
| APP-N6 | Open source; upstream omi license obligations preserved (`LICENSE`). |
