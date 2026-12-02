# Agent plan — thothcraft-apps (edge-first clients + hub)

You are one of three agents working **in parallel** on the thothcraft
architecture migration. You own **only** `Thothcraft/thothcraft-apps`.
The Brain agent owns `thothcraft-brain`, the IoT agent owns `thothcraft-iot`
(+ `whispy`). A fourth agent updates the website afterwards. Integrate only
through the contracts below.

Read first: root `AGENTS.md` and the per-area guide you touch
(`app/AGENTS.md`, `desktop/windows/AGENTS.md`, `desktop/macos/AGENTS.md`),
`design/apps-requirements.md`, `design/apps-design.md`, and
https://docs.thothcraft.com/#/project/design.

## Context (current state)

- Branches: `main` = thothcraft (default); `upstream-main` = BasedHardware/omi
  mirror. Remote `upstream` = BasedHardware/omi.
- Clients: `app/` (Flutter Android/iOS), `desktop/windows/` (Electron, pnpm 10,
  Node 22), `desktop/macos/` (Swift), `web/hub/` (Next.js 15, npm,
  `Dockerfile` + `railway.json` for Railway), `legacy/thothApp` (read-only).
- Sign-in is Google-only through the cloud brain broker. Desktop uses
  `/v1/auth/authorize` → `/v1/auth/token`; hub uses
  `/v1/auth/authorize` (redirect `<hub origin>/auth/google-callback`) →
  `POST /v1/auth/google` (code + PKCE verifier). Don't reintroduce passwords.
- Thoth-specific Flutter code lives in `app/lib/thoth/` (room client, files,
  necklace, timeline graph). Room client today talks to room1 directly.
- Hub proxy: `web/hub/app/api/proxy/[...path]/route.ts` (`BACKEND_BASE_URL`).
- Windows installer: oneClick NSIS, `thothcraft-windows-setup-<ver>.exe`,
  appId `com.thothcraft.app`, published to this repo's releases
  (`desktop-v<ver>`); mobile builds as `mobile-v<ver>`.

## Shared integration contract (binding)

| Item | Contract |
|---|---|
| Health / discovery | `GET <base>/health` → `{"ok":true,"profile":"edge"|"cloud","version"}`; edge advertises mDNS `_thoth-edge._tcp`, hostname `thoth-edge.local`, port 8080 (HTTPS 8443 later) |
| Resolution order | 1) user-pinned edge URL (settings) 2) mDNS / `http://thoth-edge.local:8080` 3) cloud relay `https://api.thothcraft.com/v1/relay` 4) cloud direct `https://api.thothcraft.com` for cloud-profile routes (auth, billing, registry) |
| Auth | cloud-issued JWT (RS256, JWKS `/v1/auth/jwks.json`) is valid at edge and cloud; send `Authorization: Bearer` everywhere |
| Relay | any edge route reachable at `https://api.thothcraft.com/v1/relay/<path>` when off-LAN; 503 = edge offline |
| Node list | `GET https://api.thothcraft.com/v1/edge/nodes` → `[{node_id,kind,name,hostname,last_seen,online}]` |
| BLE | `thothcraft-iot/docs/ble-contract.md` (names, UUIDs, commissioning `a0630100/a0630101`) |
| Push | ntfy topic `thoth-<user_id>` on the edge (LAN) |

## Tasks

1. **Flutter BrainClient** — `app/lib/thoth/brain_client.dart`:
   `Future<BrainEndpoint> resolve()` implementing the resolution order with a
   1.5 s health timeout per candidate, 30 s cache, `invalidate()` on network
   change; `BrainEndpoint {Uri base; bool isEdge; bool viaRelay}`. Route
   `room_client.dart` and thoth pages through it. Add an "Edge brain" row in
   settings (pinned URL, current mode indicator).
2. **Desktop edge discovery** — `desktop/windows/src/main/edgeDiscovery.ts`
   (main process; `bonjour-service` or `multicast-dns` if already in the
   lockfile, else health-probe `thoth-edge.local` only) + IPC
   `brain:resolve` → renderer. Use it for the LAN file-server publish and
   brain calls that target edge routes.
3. **Hub** — `web/hub/app/api/proxy/[...path]/route.ts`: prefer `EDGE_URL`
   when set (edge-hosted hub), else `BACKEND_BASE_URL`; add
   `web/hub/app/api/health/route.ts` for Railway healthcheck and point
   `railway.json` `healthcheckPath` at it. Verify the Docker image builds
   (`docker build web/hub`) if Docker is available.
4. **Navigation parity** — ensure each client exposes Home / Timeline /
   Tasks / Files / Devices / Context entry points (stubs acceptable where
   the backend isn't ready; label them). Don't redesign screens.
5. **Branding leftovers** — user-visible "Omi" strings → "thothcraft"
   (necklace keeps "omi"). Flutter: use `scripts/l10n.py` for ARB changes
   (never hand-edit ARB). Leave bundle IDs (`com.friend.ios`, macOS
   `com.omi.*`) untouched — owner decision pending.
6. **Release workflow** — `.github/workflows/desktop_windows_release.yml`
   already targets `thothcraft-windows-setup-*.exe`; make sure it publishes
   tag `desktop-v<ver>` on this repo. Add a manual `mobile_release.yml` that
   builds the APK and uploads it as `thothcraft-<ver>.apk` to `mobile-v<ver>`.
7. **Docs** — update `design/apps-design.md` (BrainClient implemented) and add
   `design/edge-discovery.md` (internal; `docs/` is the public Mintlify site — never add orphan pages there).

## Tests

- Flutter `app/test/unit/brain_client_test.dart` — mock HTTP: edge healthy →
  edge; edge down + relay up → relay; cache hit within 30 s; pinned URL wins.
  Run `bash test.sh` (hermetic) or `flutter test test/unit/brain_client_test.dart`.
- Desktop vitest `src/main/edgeDiscovery.test.ts` — healthy → edge; timeout
  → cloud; never blocks > 2 s. Run `npx pnpm@10 test`, plus
  `npx pnpm@10 typecheck` and `npx pnpm@10 lint`.
- Hub: `npx tsc --noEmit` and `npm run build` in `web/hub`; unit test for the
  proxy base selection if a test runner exists (else keep logic in a pure
  function `resolveBackend(env)` and test with node's `node:test`).

## Integration checks

1. Run brain locally with `BRAIN_PROFILE=edge` on :8080 (from the Brain
   agent's branch, read-only checkout) → Flutter/desktop resolve "edge".
2. Stop it → clients fall back to cloud/relay without errors.
3. Hub container: `docker run -e BACKEND_BASE_URL=https://api.thothcraft.com -p 3000:3000 <img>` → `/auth` renders, `/api/health` 200.

## Rules

- Branch `agent/apps-edge-first`; PR to `main` with merge commit. Follow
  `AGENTS.md` (pnpm 10 for desktop, no npm in `desktop/windows`).
- Never touch Railway/Vercel/store settings; list required changes in the PR.
- Keep released-client compatibility (`contracts/client-compat/`).
- No secrets in git.
