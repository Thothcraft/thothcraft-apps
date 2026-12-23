// Local civil time on the client, UTC instants on the wire. The brain caps
// each response at 1,440 minutes, even on a 25-hour day.
export const MINUTE = 60_000

export function dayKey(date: Date): string {
  const pad = (v: number): string => String(v).padStart(2, '0')
  return [date.getFullYear(), pad(date.getMonth() + 1), pad(date.getDate())].join('-')
}

export function shiftDay(key: string, days: number): string {
  const date = new Date(key + 'T12:00:00')
  date.setDate(date.getDate() + days)
  return dayKey(date)
}

export function dayBounds(key: string): { start: number; end: number } {
  return {
    start: Date.parse(key + 'T00:00:00'),
    end: Date.parse(shiftDay(key, 1) + 'T00:00:00')
  }
}

export function dayRequests(key: string, now: number): { end: string; minutes: number }[] {
  const range = dayBounds(key)
  const requests: { end: string; minutes: number }[] = []
  let end = Math.min(range.end, (Math.floor(now / MINUTE) + 1) * MINUTE)
  while (end > range.start) {
    const minutes = Math.min(1440, (end - range.start) / MINUTE)
    requests.push({ minutes, end: new Date(end).toISOString() })
    end -= minutes * MINUTE
  }
  return requests
}

export const lanes = [
  'Voice',
  'Digital',
  'Physical',
  'Occupancy',
  'Activity',
  'Location',
  'Calendar',
  'Tasks',
  'Pins',
  'System'
] as const
export type Lane = (typeof lanes)[number]

export function laneFor(kind: string): Lane {
  if (/pin|note/i.test(kind)) return 'Pins'
  if (/calendar|meeting/i.test(kind)) return 'Calendar'
  if (/agent|task|routine/i.test(kind)) return 'Tasks'
  if (/audio|speech|transcript|voice/i.test(kind)) return 'Voice'
  if (/gps|location/i.test(kind)) return 'Location'
  if (/occupancy/i.test(kind)) return 'Occupancy'
  if (/activity/i.test(kind)) return 'Activity'
  if (/room|sensor|radar|motion|presence|wearable|physical|wireless|imu|ble\b/i.test(kind))
    return 'Physical'
  if (/browser|digital|screen|file|window|app/i.test(kind)) return 'Digital'
  return 'System'
}

/** Occupancy state carried by an Occupancy-lane label ("Room occupied"/"Room empty"). */
export function occupiedOf(event: Pick<Observation, 'kind' | 'label'>): boolean | null {
  if (laneFor(event.kind) !== 'Occupancy') return null
  if (/empty/i.test(event.label)) return false
  if (/occupied/i.test(event.label)) return true
  return null
}

/** Flattened statistics from a JSON `detail` (`snr_db.R` → `7.9`); null for plain text. */
export function detailStats(detail?: string): [string, string][] | null {
  if (!detail) return null
  let value: unknown
  try {
    value = JSON.parse(detail)
  } catch {
    return null
  }
  if (!value || typeof value !== 'object' || Array.isArray(value)) return null
  const rows: [string, string][] = []
  const fmt = (v: unknown): string =>
    typeof v === 'number' && !Number.isInteger(v)
      ? v.toFixed(Math.abs(v) >= 100 ? 0 : Math.abs(v) >= 10 ? 1 : 3)
      : Array.isArray(v) && v.every((x) => typeof x === 'number')
        ? v.map(fmt).join(', ')
        : typeof v === 'object'
          ? JSON.stringify(v)
          : String(v)
  const walk = (prefix: string, v: unknown, depth: number): void => {
    if (v && typeof v === 'object' && !Array.isArray(v) && depth < 3) {
      for (const [k, x] of Object.entries(v)) walk(prefix ? prefix + '.' + k : k, x, depth + 1)
    } else if (v !== null && v !== undefined) rows.push([prefix.replaceAll('_', ' '), fmt(v)])
  }
  walk('', value, 0)
  return rows
}

export interface Observation {
  id: string
  ts: string
  kind: string
  device: string
  label: string
  detail?: string
  source_id?: string
}

export interface Report {
  start: string
  end: string
  status: string
  summary?: string
  fields?: Record<string, string>
  activities?: string[]
  insights?: string[]
  uncertainty?: string[]
}

export interface TimelineData {
  minutes: {
    minute: string
    status: 'observed' | 'untracked' | 'missing'
    observation_count: number
    observations: Observation[]
  }[]
  reports: Report[]
  truncated: boolean
}

export function deviceRole(name: string, platform = '', kind = ''): string {
  const source = name + ' ' + platform
  if (/brain|edge[-_ ]?hub/i.test(source)) return 'Edge Brain'
  if (/room[-_ ]?1|radar|dreamhat/i.test(source)) return 'Room1'
  if (/pine[-_ ]?buds|earbud/i.test(source)) return 'PineBuds'
  if (/watch|wrist/i.test(source)) return 'Watch'
  if (/necklace|pendant|omi\b|whispy/i.test(source)) return 'Necklace'
  if (kind === 'extension' || /extension|browser-companion/i.test(source)) return 'Browser'
  if (/phone|mobile|android|ios\b|pixel/i.test(source)) return 'Phone'
  if (kind === 'app' || /windows|linux|mac|book|desktop|laptop|\bpc\b/i.test(source))
    return 'Computer'
  return 'Sensor'
}

export function taskAttachment(
  endpoint: string,
  path: string,
  name: string
): {
  name: string
  path: string
  endpoint: string
} | null {
  if (!endpoint || !name || /[/\\]/.test(name) || path.split('/').some((v) => v === '..'))
    return null
  if (path.split('/').pop() !== name) return null
  return { name, endpoint, path }
}

export function readableSize(bytes: number): string {
  if (!Number.isFinite(bytes) || bytes < 0) return 'Unknown size'
  const units = ['B', 'KB', 'MB', 'GB', 'TB']
  let unit = 0
  while (bytes >= 1024 && unit < units.length - 1) {
    bytes /= 1024
    unit++
  }
  return bytes.toFixed(unit ? 1 : 0) + ' ' + units[unit]
}
