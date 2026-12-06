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
import { clipboard } from 'electron'
import { basename } from 'path'
import {
  getForegroundExePath,
  getForegroundWindowTitle,
  subscribeForegroundChange
} from './nativeForeground'
import { getUsageSettings } from './usageSettings'
import { listLinuxWindowApplications } from './linuxForeground'
import { decodeUidFromIdToken } from '../auth/omiAuth'
import { getAbortSignal, getBackendSession } from '../assistants/core/session'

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
let ownerId: string | null = null
let flushTimer: NodeJS.Timeout | null = null
let unsubscribeForeground: (() => void) | null = null
let lastExe: string | null = null
let lastClipboard = ''
let flushing = false

function appName(exePath: string): string {
  const file = basename(exePath)
  return file.replace(/\.(exe|appimage|AppRun)$/i, '')
}

function syncOwner(): string | null {
  const token = getBackendSession()?.token
  const uid = token ? decodeUidFromIdToken(token) || null : null
  if (uid !== ownerId) {
    ownerId = uid
    queue.length = 0
    lastExe = null
    lastClipboard = ''
    lastBackground.clear()
  }
  return uid
}

function push(ev: ActivityEvent): void {
  if (!syncOwner()) return
  queue.push(ev)
  if (queue.length > QUEUE_CAP) queue.splice(0, queue.length - QUEUE_CAP)
  if (queue.length >= FLUSH_AT) void flush()
}

function sampleForeground(): void {
  if (!syncOwner()) return
  const exe = getForegroundExePath()
  if (!exe || exe === lastExe) return
  lastExe = exe
  const title = localBrain ? null : getForegroundWindowTitle()
  push({
    ts: new Date().toISOString(),
    device: 'desktop',
    kind: 'digital',
    label: `Using ${appName(exe)}`,
    detail: localBrain ? undefined : title ? `${title.slice(0, DETAIL_CAP)} · ${exe}` : exe
  })
}

async function sampleBackground(): Promise<void> {
  const uid = syncOwner()
  if (!uid) return
  const running = await listLinuxWindowApplications()
  if (!running || uid !== syncOwner() || !pollTimer) return
  running.delete(getForegroundExePath() ?? '')
  for (const path of running) {
    if (!lastBackground.has(path)) {
      push({
        ts: new Date().toISOString(),
        device: 'desktop',
        kind: 'digital',
        label: `Open in background: ${appName(path)}`
      })
    }
  }
  lastBackground = running
}

function sampleClipboard(): void {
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
  const uid = syncOwner()
  if (!uid || flushing || queue.length === 0) return
  const session = getBackendSession()
  if (!session?.apiBase || !session.token) return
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
    if (!res.ok && uid === syncOwner()) {
      // Keep a bounded tail for retry; 4xx auth failures will just retry with
      // the next token refresh — never unbounded growth.
      const keep = batch.slice(-QUEUE_CAP / 2)
      queue.unshift(...keep)
      if (queue.length > QUEUE_CAP) queue.length = QUEUE_CAP
    }
  } catch {
    if (uid === syncOwner()) {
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
  flushing = false
}
