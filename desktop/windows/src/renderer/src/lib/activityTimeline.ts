// Unified activity timeline model — the desktop port of the phone app's
// ActivityTimelinePage: one feed of physical (room presence/zones, wearable
// IMU posture) + digital (desktop fg/bg apps, screenshots, phone sessions) +
// audio (recordings) + wireless events on a shared time axis.
//
// Sources:
//   Brain  GET /v1/activity       — cross-device events (the desktop's own
//                                   activityReporter posts here too), plus
//                                   server-folded audio recordings and any
//                                   ActivityWatch/Kismet collectors.
//   Room1  /api/v1/predictions    — presence/zone/activity label stream
//          /api/v1/task-models/sensing/history — decimated per-sector SNR
//          /api/v1/room                     — user-named zones
//   Local  rewind:framesSampled   — screenshot captures w/ foreground app,
//                                   denser than the uplinked brain events.
import { omiApi } from './apiClient'
import { autoLinkRoom1, loadRoom1 } from './room1'
import type { Room1Config } from './room1'
import { conversationsCache } from './pageCache'

export interface TimelineEvent {
  /** epoch ms */
  ts: number
  device: string
  kind: 'physical' | 'digital' | 'audio' | 'wireless'
  label: string
  detail?: string
  durationS?: number
}

export interface PredictionRow {
  /** epoch s */
  ts: number
  task: string
  label: string
  confidence: number
  subject?: string
  meta?: Record<string, unknown>
}

export interface SnrPoint {
  /** epoch s */
  ts: number
  L: number
  M: number
  R: number
}

export interface FramePoint {
  /** epoch ms */
  ts: number
  app: string
}

export interface ActivityTimelineData {
  /** epoch ms when this snapshot was taken — the timeline's right edge, so
   *  render code never calls Date.now() itself (purity rule). */
  fetchedAt: number
  events: TimelineEvent[]
  predictions: PredictionRow[]
  snr: SnrPoint[]
  thresholds: Record<string, number>
  frames: FramePoint[]
  zoneNames: Record<string, string>
  /** Per-source failure notes ("Room1 unreachable"), empty when all healthy. */
  notes: string[]
}

// --- pure transforms (unit-tested) -------------------------------------------

const ACTIVITY_LABELS: Record<string, string> = {
  lying: 'Sleeping / lying down',
  sitting: 'Sitting',
  standing: 'Standing',
  walking: 'Walking',
  running: 'Running',
  still: 'Still'
}

/** Collapse Room1's per-tick predictions to label changes per task —
 *  same logic as the phone's roomPredictionEvents. */
export function roomPredictionEvents(
  predictions: PredictionRow[],
  zoneNames: Record<string, string>
): TimelineEvent[] {
  const rows = [...predictions].sort((a, b) => a.ts - b.ts)
  const last: Record<string, string> = {}
  const out: TimelineEvent[] = []
  for (const p of rows) {
    const task = p.task ?? ''
    let label = p.label ?? ''
    const ts = p.ts
    if (!task || !label || label.toLowerCase() === 'unknown' || typeof ts !== 'number') continue
    if (last[task] === label) continue
    last[task] = label
    let device = 'room1'
    switch (task) {
      case 'zone':
        if (label.toUpperCase() === 'EMPTY') continue
        label = `In ${zoneNames[label] ?? label}`
        break
      case 'presence':
        label = label === 'occupied' ? 'Room occupied' : 'Room empty'
        break
      case 'activity':
        device = p.subject ?? ((p.meta?.source as string) || 'watch')
        label = ACTIVITY_LABELS[label] ?? label
        break
    }
    out.push({
      ts: Math.round(ts * 1000),
      device,
      kind: 'physical',
      label,
      detail: p.confidence ? `${Math.round(p.confidence * 100)}%` : undefined
    })
  }
  return out
}

/** State intervals from a per-task label stream, e.g. presence → occupied
 *  spans. Each entry [startMs, endMs, label]; the last interval is open-ended
 *  (endMs = t1). */
export function labelIntervals(
  predictions: PredictionRow[],
  task: string,
  t1: number
): Array<{ start: number; end: number; label: string }> {
  const rows = predictions
    .filter((p) => p.task === task && p.label && p.label.toLowerCase() !== 'unknown')
    .sort((a, b) => a.ts - b.ts)
  const out: Array<{ start: number; end: number; label: string }> = []
  for (let i = 0; i < rows.length; i++) {
    const start = rows[i].ts * 1000
    const end = i + 1 < rows.length ? rows[i + 1].ts * 1000 : t1
    if (out.length && out[out.length - 1].label === rows[i].label) {
      out[out.length - 1].end = end
    } else {
      out.push({ start, end, label: rows[i].label })
    }
  }
  return out
}

export interface AppBucket {
  /** bucket start, epoch ms */
  ts: number
  frames: number
  /** most-frequent foreground app in the bucket, null when empty */
  app: string | null
}

/** Bucket rewind frames into fixed-width cells: screenshot density + the
 *  dominant foreground app per cell (the digital lane's segments). */
export function bucketizeFrames(
  frames: FramePoint[],
  t0: number,
  t1: number,
  buckets: number
): AppBucket[] {
  const width = (t1 - t0) / buckets
  const out: AppBucket[] = Array.from({ length: buckets }, (_, i) => ({
    ts: t0 + i * width,
    frames: 0,
    app: null
  }))
  const counts = out.map(() => new Map<string, number>())
  for (const f of frames) {
    const i = Math.min(buckets - 1, Math.max(0, Math.floor((f.ts - t0) / width)))
    out[i].frames++
    const app = f.app || 'unknown'
    counts[i].set(app, (counts[i].get(app) ?? 0) + 1)
  }
  for (let i = 0; i < buckets; i++) {
    let best: string | null = null
    let bestN = 0
    for (const [app, n] of counts[i]) {
      if (n > bestN) {
        bestN = n
        best = app
      }
    }
    out[i].app = best
  }
  return out
}

/** Deterministic app→hue mapping for the digital lane. */
export function appHue(app: string): number {
  let h = 0
  for (let i = 0; i < app.length; i++) h = (h * 31 + app.charCodeAt(i)) | 0
  return ((h % 360) + 360) % 360
}

// --- fetch --------------------------------------------------------------------

async function roomReq<T>(cfg: Room1Config, path: string): Promise<T> {
  const res = await fetch(`http://${cfg.host}:${cfg.port}${path}`, {
    headers: { Authorization: `Bearer ${cfg.token}` }
  })
  if (!res.ok) throw new Error(`room ${path}: HTTP ${res.status}`)
  return (await res.json()) as T
}

export async function fetchActivityTimeline(windowS: number): Promise<ActivityTimelineData> {
  const nowMs = Date.now()
  const nowS = nowMs / 1000
  const t0S = nowS - windowS
  const notes: string[] = []
  const events: TimelineEvent[] = []
  let predictions: PredictionRow[] = []
  let snr: SnrPoint[] = []
  let thresholds: Record<string, number> = {}
  const zoneNames: Record<string, string> = {}
  let frames: FramePoint[] = []

  // Room1 physical feed — best-effort: a missing node never blocks the rest.
  const cfg = loadRoom1() ?? (await autoLinkRoom1().catch(() => undefined))
  if (cfg) {
    const calls = await Promise.allSettled([
      roomReq<{ predictions?: unknown[] }>(cfg, '/api/v1/predictions?limit=500'),
      roomReq<{ points?: unknown[]; thresholds?: Record<string, number> }>(
        cfg,
        `/api/v1/task-models/sensing/history?window_s=${Math.round(windowS)}`
      ),
      roomReq<{ zones?: Array<{ id?: string; name?: string }> }>(cfg, '/api/v1/room')
    ])
    if (calls[0].status === 'fulfilled') {
      predictions = (calls[0].value.predictions ?? [])
        .filter((p): p is Record<string, unknown> => p !== null && typeof p === 'object')
        .map((p) => ({
          ts: typeof p.ts === 'number' ? p.ts : 0,
          task: String(p.task ?? ''),
          label: String(p.label ?? ''),
          confidence: typeof p.confidence === 'number' ? p.confidence : 0,
          subject: typeof p.subject === 'string' ? p.subject : undefined,
          meta: (p.meta as Record<string, unknown>) ?? undefined
        }))
        .filter((p) => p.ts >= t0S)
    }
    if (calls[1].status === 'fulfilled') {
      snr = (calls[1].value.points ?? [])
        .filter((p): p is Record<string, unknown> => p !== null && typeof p === 'object')
        .map((p) => ({
          ts: typeof p.ts === 'number' ? p.ts : 0,
          L: Number(p.L ?? 0),
          M: Number(p.M ?? 0),
          R: Number(p.R ?? 0)
        }))
        .filter((p) => p.ts >= t0S)
      thresholds = calls[1].value.thresholds ?? {}
    } else {
      notes.push('Room signal history unavailable.')
    }
    if (calls[2].status === 'fulfilled') {
      for (const z of calls[2].value.zones ?? []) {
        if (z.id && z.name) zoneNames[z.id] = z.name
      }
    }
    if (calls.every((c) => c.status === 'rejected')) {
      notes.push('Room1 not reachable — physical activity hidden.')
    }
  } else {
    notes.push('Room1 not linked — physical activity hidden.')
  }

  // Brain unified feed — desktop/phone audio+digital+wireless events.
  try {
    const res = await omiApi.get<{ events?: unknown[] }>('/v1/activity', {
      params: { limit: 400 }
    })
    for (const e of res.data.events ?? []) {
      if (e === null || typeof e !== 'object') continue
      const ev = e as Record<string, unknown>
      const ts = Date.parse(String(ev.ts ?? ''))
      if (!Number.isFinite(ts)) continue
      const kind = ['physical', 'digital', 'audio', 'wireless'].includes(String(ev.kind))
        ? (ev.kind as TimelineEvent['kind'])
        : 'digital'
      events.push({
        ts,
        device: String(ev.device ?? 'device'),
        kind,
        label: String(ev.label ?? ''),
        detail: typeof ev.detail === 'string' ? ev.detail : undefined,
        durationS: typeof ev.duration_s === 'number' ? ev.duration_s : undefined
      })
    }
  } catch {
    notes.push('Activity feed unavailable.')
  }

  // Local screenshots + foreground-app stream (denser than the uplink).
  try {
    const raw = (await window.omi?.rewindFramesSampled?.(Math.round(t0S * 1000), nowMs)) as
      | Array<{ ts: number; app?: string }>
      | undefined
    frames = (raw ?? []).map((f) => ({ ts: f.ts, app: f.app || 'unknown' }))
    // Screenshot density also feeds the event list sparsely — one marker per
    // capture burst so the list isn't a frame-per-second flood.
  } catch {
    /* capture host unavailable — digital lane just loses local detail */
  }

  // Local recordings the brain hasn't folded in (pending/failed outbox rows
  // are still real captured audio).
  for (const row of conversationsCache.rows ?? []) {
    if (row.source !== 'local' || row.localKind !== 'recording') continue
    events.push({
      ts: row.sortAt,
      device: 'desktop',
      kind: 'audio',
      label: row.title || 'Recording'
    })
  }

  events.push(...roomPredictionEvents(predictions, zoneNames))
  events.sort((a, b) => b.ts - a.ts)
  // Dedupe identical beats (brain + node can double-report the same beat).
  const seen = new Set<string>()
  const unique = events.filter((e) => {
    const key = `${e.ts}:${e.kind}:${e.device}:${e.label}`
    if (seen.has(key)) return false
    seen.add(key)
    return true
  })

  return {
    fetchedAt: nowMs,
    events: unique,
    predictions,
    snr,
    thresholds,
    frames,
    zoneNames,
    notes
  }
}
