# thothcraft-apps — design

## Architecture

```
            ┌──────────── thothcraft-apps ────────────┐
            │ app/ (Flutter)  desktop/windows (Electron)│
            │ desktop/macos (Swift)  web/hub (Next.js)  │
            └───────┬───────────────────────┬───────────┘
        BLE (fleet) │                       │ HTTPS/WSS (BrainClient)
   watch/buds/necklace/room-node      edge brain (LAN)  ──or──  cloud brain relay
```

## Cross-client components

- **BrainClient** (per platform): resolves base URL edge-first; health check
  `GET /health`; 30 s cache; exposes `baseUrl`, `isEdge`. All API calls go
  through it. Auth header = cloud-issued JWT (valid at edge via JWKS).
- **Auth**: system-browser OAuth (desktop/mobile) against the cloud broker with
  PKCE; web hub uses the same broker with a web redirect
  (`/auth/google-callback`) allowlisted in `GOOGLE_WEB_REDIRECT_URIS`.
- **Device layer** (mobile, desktop where BLE is available): scan by service
  UUID; per-device adapters (watch IMU → `imu.window.v1`, necklace audio
  capture, room-node provisioning `a0630101`).
- **Vaults**: notes = markdown dir; passwords = `.kdbx` via kdbx.dart (Flutter),
  kdbxweb (Electron/web), KeePassXC-compatible on macOS.

## Per-client notes

| Client | Notes |
|---|---|
| `app/` | Flutter, Firebase Auth kept only as a token carrier during migration to brain JWT; `lib/thoth/` holds thoth-specific pages (necklace, rooms, files, timeline graph). |
| `desktop/windows/` | electron-builder NSIS oneClick; appId `com.thothcraft.app`; auto-update via brain `/v2/desktop/update-feed/windows`; LAN file server. |
| `desktop/macos/` | upstream omi Swift app; bundle-ID rename pending (signing/store identities). |
| `web/hub/` | Next.js standalone; `/api/proxy/*` forwards to the brain (`BACKEND_BASE_URL`, later `EDGE_URL` first); deployed by `Dockerfile` (Railway service, root `web/hub`). |

## Releases

| Artifact | Where |
|---|---|
| Windows installer | GitHub releases on this repo (`desktop-v<ver>`) |
| Android APK | GitHub releases on this repo (`android-v<ver>`), later Play |
| iOS | TestFlight |
| Web hub | Railway auto-deploy from `main` (`web/hub/**`) |

## Key decisions

- Keep upstream stacks (Flutter, Electron, Swift) — rewrites carry no user value.
- Branch model: `main` = thothcraft; `upstream-main` = BasedHardware/omi mirror
  for cherry-picks/merges.
- Hub moved from Vercel to Railway to sit beside the brain and to be
  containerized for edge self-hosting.
