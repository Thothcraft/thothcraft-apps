# thothcraft

Room-scale ambient computing. A room node (Raspberry Pi) watches the space
with radar + CSI, links your wearables over BLE, runs local AI, and stays
reachable from your phone whether you're next to it or across the internet.

## System

| Piece | Repo | Runs on | Role |
|---|---|---|---|
| App | `thothcraft-omi` | Android / desktop | Fleet view, room layout, tasks, integrations |
| Node | `thothNode` | Raspberry Pi (`room1`) | Radar/CSI occupancy, BLE hub, local LLM + memory, provisioning |
| Buds firmware | `thothBuds` | PineBuds Pro | `thothBuds` adverts, BLE data link to node |
| Watch firmware | `thothWatch` | PineTime (InfiniTime) | thoth watchface, node-linked telemetry |
| Brain | `Brain` | Cloud | Accounts, device registry, discovery, billing |

## Connectivity model

- **Wi-Fi is the primary path.** Once room1 is provisioned, the app reaches it
  over LAN/Brain-announced endpoints — out-of-BLE-range doesn't matter.
- **BLE is bootstrap-only**: first-run provisioning (Wi-Fi creds over GATT),
  then falls back only when no network path exists.
- Wearables auto-enroll and auto-attach to the node — no manual pairing;
  whichever host (phone or room) is active owns the link.

## App screens

| Tab | What it shows |
|---|---|
| Home | Fleet pill (devices + live link state), conversations, activity |
| Tasks | Codex-backed tasks executing on room1 |
| Room | Floor-plan layout, live per-zone occupancy, radar compass with per-sector SNR |

Settings → Integrations: Google Drive (in-app OAuth → rclone mount on the node).
The node assistant carries omi-style memory (facts, people, preferences, goals).
