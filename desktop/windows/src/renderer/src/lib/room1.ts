// Room1 node client for the desktop fleet surface. The desktop doesn't do BLE
// itself — the node is the broker: it scans, enrolls, and holds the wearable
// links, and any linked client (phone, desktop) drives it over the LAN API.
// The phone remains the default connection path; this is a view/controller.
import { auth } from './firebase'
import { omiApi } from './apiClient'

const LS_KEY = 'thoth.room1'

export interface Room1Config {
  host: string
  port: number
  token: string
  deviceId?: string
}

export interface BleSeen {
  subject: string
  address?: string
  enrolled: boolean
  rssi_dbm: number
  last_seen: number
  kind: string
  name?: string
}

export interface BleKnown {
  device_id: string
  address: string
  kind: string
  name?: string
  last_seen?: number
}

export interface BleLink {
  subject: string
  kind: string
  connected: boolean
  [k: string]: unknown
}

export interface BleDevices {
  known: BleKnown[]
  seen_now: BleSeen[]
  links: BleLink[]
}

export function loadRoom1(): Room1Config | undefined {
  try {
    const raw = localStorage.getItem(LS_KEY)
    if (!raw) return undefined
    const cfg = JSON.parse(raw) as Room1Config
    return cfg.host && cfg.token ? cfg : undefined
  } catch {
    return undefined
  }
}

export function saveRoom1(cfg: Room1Config): void {
  localStorage.setItem(LS_KEY, JSON.stringify(cfg))
}

export function clearRoom1(): void {
  localStorage.removeItem(LS_KEY)
}

function base(cfg: Room1Config): string {
  return `http://${cfg.host}:${cfg.port}`
}

async function req<T>(cfg: Room1Config, path: string, init?: RequestInit): Promise<T> {
  const res = await fetch(base(cfg) + path, {
    ...init,
    headers: {
      Authorization: `Bearer ${cfg.token}`,
      'Content-Type': 'application/json',
      ...(init?.headers ?? {})
    }
  })
  if (!res.ok) {
    const body = await res.json().catch(() => ({}))
    throw new Error((body as { error?: string }).error ?? `HTTP ${res.status}`)
  }
  return (await res.json()) as T
}

// Swap the Brain session token for the node's local token. The node verifies
// device ownership via Brain /v1/devices — same flow the phone app uses.
export async function linkRoom1(host: string, port = 5000): Promise<Room1Config> {
  const token = await auth.currentUser?.getIdToken()
  if (!token) throw new Error('not signed in')
  const res = await fetch(`http://${host}:${port}/api/v1/link`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ token })
  })
  if (!res.ok) {
    const body = (await res.json().catch(() => ({}))) as { error?: string }
    throw new Error(body.error ?? `link failed (${res.status})`)
  }
  const data = (await res.json()) as { token: string; device_id?: string }
  const cfg: Room1Config = { host, port, token: data.token, deviceId: data.device_id }
  saveRoom1(cfg)
  return cfg
}

export function health(cfg: Room1Config): Promise<Record<string, unknown>> {
  return req<Record<string, unknown>>(cfg, '/api/v1/health')
}

// Candidate hostnames for zero-config LAN discovery — the node advertises
// 'room1' over BLE for the phone; on the LAN the hostname resolves by mDNS
// on Windows/macOS. First responder identifying as a thoth node wins
// (whoami is the one endpoint that answers before a token exists).
const DISCOVERY_HOSTS = ['room1.local', 'room1', 'raspberrypi.local', 'thoth.local']

export async function findRoom1(
  port = 5000,
  candidates: string[] = DISCOVERY_HOSTS
): Promise<string | undefined> {
  const probe = async (host: string): Promise<string | undefined> => {
    try {
      const res = await fetch(`http://${host}:${port}/api/v1/whoami`, {
        signal: AbortSignal.timeout(2500)
      })
      if (!res.ok) return undefined
      const body = (await res.json().catch(() => ({}))) as {
        service?: string
        device_id?: string
      }
      return body.service === 'thoth' && body.device_id ? host : undefined
    } catch {
      return undefined
    }
  }
  const results = await Promise.all(candidates.map(probe))
  return results.find((h): h is string => h !== undefined)
}

// Cloud-announced path: the node heartbeats its LAN endpoint to Brain;
// /v1/devices flattens it to a top-level local_api = {host, port, token}
// per device. Any signed-in client reads it back — works off-LAN too, and
// beats hostname probing since it needs no mDNS resolver. Same approach
// the phone uses.
export async function findRoom1ViaBrain(): Promise<Room1Config | undefined> {
  try {
    const res = await omiApi.get<{ devices?: Array<{ name?: string; local_api?: { host?: string; port?: number; token?: string } }> }>(
      '/v1/devices'
    )
    const devices = res.data.devices ?? []
    let node: { name?: string; local_api?: { host?: string; port?: number; token?: string } } | undefined
    for (const d of devices) {
      const api = d.local_api
      if (api?.host) {
        node ??= d
        if ((d.name ?? '').toLowerCase().includes('room')) {
          node = d
          break
        }
      }
    }
    const api = node?.local_api
    if (!api?.host || !api.token) return undefined
    const cfg: Room1Config = { host: api.host, port: api.port ?? 5000, token: api.token }
    saveRoom1(cfg)
    return cfg
  } catch {
    return undefined
  }
}

// Zero-touch: Brain-announced LAN endpoint first (no network assumptions),
// then a direct hostname probe, then the token swap if all else fails.
export async function autoLinkRoom1(port = 5000): Promise<Room1Config | undefined> {
  const viaBrain = await findRoom1ViaBrain()
  if (viaBrain) return viaBrain
  const host = await findRoom1(port)
  if (!host) return undefined
  return linkRoom1(host, port)
}

export function bleDevices(cfg: Room1Config): Promise<BleDevices> {
  return req<BleDevices>(cfg, '/api/v1/ble/devices')
}

export function enroll(
  cfg: Room1Config,
  address: string,
  kind: string,
  name?: string
): Promise<{ ok: boolean; device_id?: string; error?: string }> {
  return req(cfg, '/api/v1/ble/enroll', {
    method: 'POST',
    body: JSON.stringify({ address, kind, name })
  })
}

export function unenroll(cfg: Room1Config, address: string): Promise<{ ok: boolean }> {
  return req(cfg, '/api/v1/ble/unenroll', {
    method: 'POST',
    body: JSON.stringify({ address })
  })
}

// Infer the wearable kind from the advertised name so Connect can file the
// device correctly (drives the node's auto-attach for watch/earbuds).
export function inferKind(name?: string): string {
  const n = (name ?? '').toLowerCase()
  if (n.includes('infini') || n.includes('watch') || n.includes('pinetime')) return 'watch'
  if (n.includes('buds') || n.includes('earbud') || n.includes('gadpod')) return 'earbuds'
  if (n.includes('thoth') || n.includes('necklace') || n.includes('pendant') || n === 'omi')
    return 'necklace'
  return 'device'
}

export function roomLocation(cfg: Room1Config, body: Record<string, unknown>) {
  return req<{
    status: string
    marks: number
    dimensions_m: [number, number] | null
    tracks: {id: number; x: number; y: number}[]
    metrics?: Record<string, number>
    event?: {id: string}
  }>(cfg, '/api/v1/localization', {method: 'POST', body: JSON.stringify(body)})
}
