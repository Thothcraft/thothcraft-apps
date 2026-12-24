// Device presence for the edge build: which of the user's machines and IoT
// devices are reachable right now. Four sources merge into one list —
//
//   /v1/devices              registered IoT devices + the brain itself (has a
//                            real online flag and last_seen)
//   /v2/files/endpoints      devices that publish a file server (app instances on
//                            mac/linux/phone). We probe each URL — a live /roots
//                            reply is a stronger online signal than updated_at.
//   /v1/local/compute-link   brainlink's BLE observer: thoth devices seen
//                            advertising (room nodes, wearables) + the linked
//                            sense node — surfaces hardware before it registers
//   /v1/local/timeline       device names seen producing observations recently;
//                            catches things that are active but not reachable via
//                            either API (e.g. a BLE wearable relayed through a host)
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

interface ComputeLinkResponse {
  state?: string
  sense?: { device_id?: string; name?: string; ip?: string; port?: number; linked?: boolean }
  seen?: { addr?: string; name?: string; rssi?: number; age_s?: number; last_seen?: number }[]
}

const EXTENSION_HINTS = /extension|extension-|browser-companion/i
// CSI boards are infrastructure, not a wearable/node the user interacts with —
// they never get a presence row.
const INFRA_HINTS = /esp32|esp-|csi/i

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
  const [devicesRes, endpointsRes, timelineRes, linkRes] = await Promise.allSettled([
    omiApi.get<DevicesResponse>('/v1/devices'),
    omiApi.get<EndpointsResponse>('/v2/files/endpoints'),
    omiApi.get<TimelineResponse>('/v1/local/timeline', { params: { minutes: 15 } }),
    omiApi.get<ComputeLinkResponse>('/v1/local/compute-link')
  ])

  if ([devicesRes, endpointsRes, timelineRes, linkRes].every((r) => r.status === 'rejected')) {
    throw new Error('Device inventory unavailable')
  }
  const devices = devicesRes.status === 'fulfilled' ? (devicesRes.value.data?.devices ?? []) : []
  const endpoints =
    endpointsRes.status === 'fulfilled' ? (endpointsRes.value.data?.endpoints ?? []) : []
  const minutes = timelineRes.status === 'fulfilled' ? (timelineRes.value.data?.minutes ?? []) : []
  const link = linkRes.status === 'fulfilled' ? linkRes.value.data : undefined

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
    if (INFRA_HINTS.test(name)) continue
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

  // brainlink's BLE observer — the room node's own row plus every thoth
  // device advertising nearby. A fresh advert (low age) counts as online;
  // these are the "defined" IoT nodes even before they register over HTTP.
  const sense = link?.sense
  if (sense?.linked && sense.name) {
    push({
      name: sense.name,
      id: sense.device_id,
      kind: 'iot',
      online: true,
      activity: recentActivity.get(sense.name),
      via: 'brainlink'
    })
  }
  for (const s of link?.seen ?? []) {
    const name = s.name
    if (!name || INFRA_HINTS.test(name)) continue
    const fresh = (s.age_s ?? 9e9) < 120
    push({
      name,
      kind: 'iot',
      online: fresh,
      observedOnly: !fresh,
      activity: recentActivity.get(name) ?? (fresh ? `BLE nearby ${s.rssi ?? '?'}dBm` : undefined),
      lastSeen: s.last_seen ? new Date(s.last_seen * 1000).toISOString() : undefined,
      via: 'brainlink'
    })
  }

  // Timeline devices not claimed by either API (wearables relayed through a
  // host, phones posting activity, browser extensions, etc.). A fresh
  // observation is itself an online signal; 'Edge Brain' is additionally the
  // box serving this response, so its row must not sit permanently offline.
  const nowMs = Date.now()
  for (const [name, activity] of recentActivity) {
    if (seen.has(name.toLowerCase()) || INFRA_HINTS.test(name)) continue
    const ts = Date.parse(lastEvent.get(name) ?? '')
    const fresh = Number.isFinite(ts) && nowMs - ts < 20 * 60 * 1000
    const brainOnline = /brain/i.test(name) && minutes.length > 0
    push({
      name,
      kind: EXTENSION_HINTS.test(name) ? 'extension' : 'iot',
      online: fresh || brainOnline,
      observedOnly: !(fresh || brainOnline),
      lastSeen: lastEvent.get(name),
      activity
    })
  }

  return out
}
