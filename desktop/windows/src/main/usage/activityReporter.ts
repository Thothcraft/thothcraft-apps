// Digital-activity uplink for the cross-device timeline (Thothcraft).
//
// The usage monitor already banks foreground seconds locally; this reporter
// turns SWITCHES into timeline events on Brain `POST {apiBase}/v1/activity`
// (shape: {ts, device:'desktop', kind:'digital', label, detail}) so the phone
// app's Activity timeline can show "physical (room/watch) + digital (here)"
// side by side. Tracked signals:
//   - foreground app change → "Using <app>" (+ window title as detail)
//   - clipboard text change → "Copied to clipboard" (truncated preview)
//
// Same enable gate as the usage monitor, same never-throw contract: auth is
// best-effort (the session may not be relayed yet), events buffer up to a cap
// and drop on repeated failure rather than growing memory forever.
import { randomUUID } from 'node:crypto'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { clipboard } from 'electron'
import { basename } from 'path'
import {
  getForegroundExePath,
  getForegroundWindowTitle,
  subscribeForegroundChange
} from './nativeForeground'
import { getUsageSettings } from './usageSettings'
import { listLinuxWindowApplications } from './linuxForeground'
import {
  getAbortSignal,
  getBackendSession,
  onSessionChange,
  tokenUid
} from '../assistants/core/session'

const localBrain = import.meta.env.VITE_THOTHCRAFT_EDGE === '1'
const BACKGROUND_POLL_MS = 30_000
const POLL_MS = 5_000
const CLIPBOARD_POLL_MS = 3_000
const FLUSH_MS = 60_000
const FLUSH_AT = 25
const BATCH_SIZE = 100
const QUEUE_CAP = 500
const DETAIL_CAP = 200

type ActivityEvent = {
  id: string
  ts: string
  device: 'desktop'
  kind: 'digital'
  label: string
  detail?: string
}

const queue: ActivityEvent[] = []
let pollTimer: NodeJS.Timeout | null = null
let clipboardTimer: NodeJS.Timeout | null = null
let backgroundTimer: NodeJS.Timeout | null = null
let lastBackground = new Set<string>()
let flushTimer: NodeJS.Timeout | null = null
let unsubscribeForeground: (() => void) | null = null
let lastExe: string | null = null
let lastClipboard = ''
let flushing = false
let queueOwner: string | null = null

function refreshQueueOwner(): string | null {
  const session = getBackendSession()
  const uid = session && tokenUid(session.token)
  const owner = session && uid ? JSON.stringify([session.apiBase, uid]) : null
  if (owner !== queueOwner) {
    queue.length = 0
    lastExe = null
    lastClipboard = ''
    queueOwner = owner
  }
  return owner
}

onSessionChange(refreshQueueOwner)

function appName(exePath: string): string {
  const file = basename(exePath)
  return file.replace(/\.(exe|appimage|AppRun)$/i, '')
}

const execFileAsync = promisify(execFile)

// Cheap resource snapshot for timeline detail: comm → {cpu, memMB} aggregated
// across processes. `ps` comm truncates at 15 chars — fine for grouping.
async function processStats(): Promise<Map<string, { cpu: number; memMB: number }>> {
  const stats = new Map<string, { cpu: number; memMB: number }>()
  try {
    const { stdout } = await execFileAsync('ps', ['-eo', 'comm=,%cpu=,rss='], {
      timeout: 5000
    })
    for (const line of stdout.split('\n')) {
      const parts = line.trim().split(/\s+/)
      if (parts.length < 3) continue
      const rss = Number(parts[parts.length - 1])
      const cpu = Number(parts[parts.length - 2])
      const name = parts.slice(0, -2).join(' ')
      if (!name || !Number.isFinite(rss) || !Number.isFinite(cpu)) continue
      const cur = stats.get(name) ?? { cpu: 0, memMB: 0 }
      cur.cpu += cpu
      cur.memMB += rss / 1024
      stats.set(name, cur)
    }
  } catch {
    /* ps is best-effort — detail is optional */
  }
  return stats
}

function statDetail(
  stats: Map<string, { cpu: number; memMB: number }>,
  exePath: string
): string | undefined {
  const name = appName(exePath)
  const hit =
    stats.get(name) ??
    stats.get(basename(exePath)) ??
    [...stats.entries()].find(([k]) => name.startsWith(k) || k.startsWith(name))?.[1]
  if (!hit) return undefined
  return `cpu ${hit.cpu.toFixed(1)}% · ${Math.round(hit.memMB)} MB`
}

function push(ev: Omit<ActivityEvent, 'id'>): void {
  queue.push({ id: randomUUID(), ...ev })
  if (queue.length > QUEUE_CAP) queue.splice(0, queue.length - QUEUE_CAP)
  if (queue.length >= FLUSH_AT) void flush()
}

function sampleForeground(): void {
  if (!refreshQueueOwner()) return
  const exe = getForegroundExePath()
  if (!exe || exe === lastExe) return
  lastExe = exe
  const title = localBrain ? null : getForegroundWindowTitle()
  if (localBrain) {
    void processStats().then((stats) =>
      push({
        ts: new Date().toISOString(),
        device: 'desktop',
        kind: 'digital',
        label: `Using ${appName(exe)}`,
        detail: statDetail(stats, exe)
      })
    )
    return
  }
  push({
    ts: new Date().toISOString(),
    device: 'desktop',
    kind: 'digital',
    label: `Using ${appName(exe)}`,
    detail: title ? `${title.slice(0, DETAIL_CAP)} · ${exe}` : exe
  })
}

async function sampleBackground(): Promise<void> {
  const owner = refreshQueueOwner()
  if (!owner) return
  const running = await listLinuxWindowApplications()
  if (!running || owner !== refreshQueueOwner() || !pollTimer) return
  const stats = await processStats()
  running.delete(getForegroundExePath() ?? '')
  for (const path of running) {
    if (!lastBackground.has(path)) {
      push({
        ts: new Date().toISOString(),
        device: 'desktop',
        kind: 'digital',
        label: `Open in background: ${appName(path)}`,
        detail: statDetail(stats, path)
      })
    }
  }
  lastBackground = running
}

function sampleClipboard(): void {
  if (!refreshQueueOwner()) return
  try {
    const text = clipboard.readText().trim()
    if (!text || text === lastClipboard) return
    lastClipboard = text
    push({
      ts: new Date().toISOString(),
      device: 'desktop',
      kind: 'digital',
      label: 'Copied to clipboard',
      detail: text.length > DETAIL_CAP ? `${text.slice(0, DETAIL_CAP)}…` : text
    })
  } catch {
    /* clipboard read can throw transiently — skip this tick */
  }
}

async function flush(): Promise<void> {
  if (flushing || queue.length === 0) return
  const owner = refreshQueueOwner()
  const session = getBackendSession()
  if (!owner || !session?.apiBase || !session.token) return
  flushing = true
  const batch = queue.splice(0, BATCH_SIZE)
  try {
    const res = await fetch(`${session.apiBase.replace(/\/+$/, '')}/v1/activity`, {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${session.token}`
      },
      body: JSON.stringify({ events: batch }),
      signal: getAbortSignal()
    })
    if (!res.ok && refreshQueueOwner() === owner) {
      // Keep a bounded tail for retry; 4xx auth failures will just retry with
      // the next token refresh — never unbounded growth.
      const keep = batch.slice(-QUEUE_CAP / 2)
      queue.unshift(...keep)
      if (queue.length > QUEUE_CAP) queue.length = QUEUE_CAP
    }
  } catch {
    if (refreshQueueOwner() === owner) {
      queue.unshift(...batch.slice(-QUEUE_CAP / 2))
      if (queue.length > QUEUE_CAP) queue.length = QUEUE_CAP
    }
  } finally {
    flushing = false
  }
}

export function startActivityReporter(): void {
  if (pollTimer) return
  if (!getUsageSettings().enabled) return
  unsubscribeForeground = subscribeForegroundChange(sampleForeground)
  pollTimer = setInterval(sampleForeground, POLL_MS)
  if (!localBrain) clipboardTimer = setInterval(sampleClipboard, CLIPBOARD_POLL_MS)
  if (localBrain && process.platform === 'linux') {
    backgroundTimer = setInterval(() => void sampleBackground(), BACKGROUND_POLL_MS)
    void sampleBackground()
  }
  flushTimer = setInterval(() => void flush(), FLUSH_MS)
  console.log('[activity] reporter started')
}

export function stopActivityReporter(): void {
  if (pollTimer) clearInterval(pollTimer)
  if (clipboardTimer) clearInterval(clipboardTimer)
  if (backgroundTimer) clearInterval(backgroundTimer)
  if (flushTimer) clearInterval(flushTimer)
  if (unsubscribeForeground) unsubscribeForeground()
  pollTimer = null
  clipboardTimer = null
  backgroundTimer = null
  flushTimer = null
  unsubscribeForeground = null
  void flush()
}

/** Test seam. */
export function __resetActivityReporterForTests(): void {
  queue.length = 0
  lastExe = null
  lastClipboard = ''
  lastBackground.clear()
  flushing = false
  queueOwner = null
}
