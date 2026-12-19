// Device presence for the edge build: which of the user's machines and IoT
// devices are reachable right now. Three sources merge into one list —
//
//   /v1/devices           registered IoT devices + the brain itself (has a real
//                         online flag and last_seen)
//   /v2/files/endpoints   devices that publish a file server (app instances on
//                         mac/linux/phone). We probe each URL — a live /roots
//                         reply is a stronger online signal than updated_at.
//   /v1/local/timeline    device names seen producing observations recently;
//                         catches things that are active but not reachable via
//                         either API (e.g. a BLE wearable relayed through a host)
import axios from 'axios'
import { omiApi } from './apiClient'

export type PresenceKind = 'app' | 'iot' | 'extension'

export interface RegisteredHardware {
  id?: string
  platform?: string
  software_version?: string
  capabilities?: string[]
  sensors?: { id: string; type: string; online?: boolean; sample_rate?: number }[]
}

export interface PresenceDevice extends RegisteredHardware {
  endpoint?: string
  observedOnly?: boolean
  name: string
  kind: PresenceKind
  online: boolean
  /** Host device this one is attached to (e.g. a necklace relayed through the
   *  MacBook), when the source knows it. */
  via?: string
  /** What it's doing, from the freshest timeline observation. */
  activity?: string
  lastSeen?: string
}

interface DevicesResponse {
  devices?: (RegisteredHardware & {
    name?: string
    online?: boolean
    last_seen?: string
  })[]
}

interface EndpointsResponse {
  endpoints?: { label?: string; name?: string; url?: string; token?: string; updated_at?: string }[]
}

interface TimelineObservation {
  ts?: string
  kind?: string
  device?: string
  label?: string
}

interface TimelineResponse {
  minutes?: { observations?: TimelineObservation[] }[]
}

const EXTENSION_HINTS = /extension|extension-|browser-companion/i

async function probeEndpoint(url: string, token?: string): Promise<boolean> {
  // Any HTTP response (even 404/401) means the file server is reachable —
  // endpoint implementations differ in which routes they expose. Route through
  // the main-process proxy when present: remote bridges don't send CORS/PNA
  // headers, so renderer fetch can't reach them at all.
  if (typeof window !== 'undefined' && window.omi?.filesFetch) {
    try {
      await window.omi.filesFetch({ url, token, path: '/' })
      return true
    } catch {
      return false
    }
  }
  try {
    await axios.get(`${url.replace(/\/+$/, '')}/`, {
      headers: token ? { Authorization: `Bearer ${token}` } : undefined,
      timeout: 4_000,
      validateStatus: () => true
    })
    return true
  } catch {
    return false
  }
}

export async function getPresence(): Promise<PresenceDevice[]> {
  const [devicesRes, endpointsRes, timelineRes] = await Promise.allSettled([
    omiApi.get<DevicesResponse>('/v1/devices'),
    omiApi.get<EndpointsResponse>('/v2/files/endpoints'),
    omiApi.get<TimelineResponse>('/v1/local/timeline', { params: { minutes: 15 } })
  ])

  if ([devicesRes, endpointsRes, timelineRes].every((r) => r.status === 'rejected')) {
    throw new Error('Device inventory unavailable')
  }
  const devices = devicesRes.status === 'fulfilled' ? (devicesRes.value.data?.devices ?? []) : []
  const endpoints =
    endpointsRes.status === 'fulfilled' ? (endpointsRes.value.data?.endpoints ?? []) : []
  const minutes = timelineRes.status === 'fulfilled' ? (timelineRes.value.data?.minutes ?? []) : []

  // Last-seen activity + freshest label per device name from the timeline.
  const lastEvent = new Map<string, string>()
  const recentActivity = new Map<string, string>()
  for (const minute of minutes) {
    for (const obs of minute.observations ?? []) {
      if (obs.kind === 'note.pin') continue
      if (
        obs.device &&
        (!recentActivity.has(obs.device) ||
          Date.parse(obs.ts ?? '') > Date.parse(lastEvent.get(obs.device) ?? ''))
      ) {
        if (obs.ts) lastEvent.set(obs.device, obs.ts)
        recentActivity.set(obs.device, obs.label ?? 'active')
      }
    }
  }

  const seen = new Set<string>()
  const out: PresenceDevice[] = []

  const push = (d: PresenceDevice): void => {
    const key = d.name.toLowerCase()
    const prev = out.find((x) => x.name.toLowerCase() === key && (!d.id || x.id === d.id))
    if (prev) {
      prev.endpoint ??= d.endpoint
      prev.online ||= d.online
      prev.activity ??= d.activity
      prev.lastSeen ??= d.lastSeen
      return
    }
    seen.add(key)
    out.push(d)
  }

  // Registered devices (brain + IoT). Their online flag is authoritative.
  for (const d of devices) {
    const name = d.name ?? 'unknown'
    push({
      name,
      id: d.id,
      platform: d.platform,
      software_version: d.software_version,
      capabilities: d.capabilities,
      sensors: d.sensors,
      kind: EXTENSION_HINTS.test(name) ? 'extension' : 'iot',
      online: !!d.online,
      activity: recentActivity.get(name),
      lastSeen: d.last_seen
    })
  }

  // File-server endpoints — each is an app instance on a machine. Probe live.
  const probes = endpoints.map((e) =>
    typeof e.url === 'string' ? probeEndpoint(e.url, e.token) : Promise.resolve(false)
  )
  const probeResults = await Promise.all(probes)
  endpoints.forEach((e, i) => {
    const name = e.label ?? e.name ?? 'device'
    push({
      name,
      kind: 'app',
      endpoint: e.name,
      online: probeResults[i] ?? false,
      activity: recentActivity.get(name),
      lastSeen: e.updated_at
    })
  })

  // Timeline devices not claimed by either API (wearables relayed through a
  // host, browser extensions, etc.).
  for (const [name, activity] of recentActivity) {
    if (seen.has(name.toLowerCase())) continue
    push({
      name,
      kind: EXTENSION_HINTS.test(name) ? 'extension' : 'iot',
      online: false,
      observedOnly: true,
      lastSeen: lastEvent.get(name),
      activity
    })
  }

  return out
}
