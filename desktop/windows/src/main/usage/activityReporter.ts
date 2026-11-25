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
import {
  getAbortSignal,
  getBackendSession
} from '../assistants/core/session'

const POLL_MS = 5_000
const CLIPBOARD_POLL_MS = 3_000
const FLUSH_MS = 60_000
const FLUSH_AT = 25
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
let flushTimer: NodeJS.Timeout | null = null
let unsubscribeForeground: (() => void) | null = null
let lastExe: string | null = null
let lastClipboard = ''
let flushing = false

function appName(exePath: string): string {
  const file = basename(exePath)
  return file.replace(/\.(exe|appimage|AppRun)$/i, '')
}

function push(ev: ActivityEvent): void {
  queue.push(ev)
  if (queue.length > QUEUE_CAP) queue.splice(0, queue.length - QUEUE_CAP)
  if (queue.length >= FLUSH_AT) void flush()
}

function sampleForeground(): void {
  const exe = getForegroundExePath()
  if (!exe || exe === lastExe) return
  lastExe = exe
  const title = getForegroundWindowTitle()
  push({
    ts: new Date().toISOString(),
    device: 'desktop',
    kind: 'digital',
    label: `Using ${appName(exe)}`,
    detail: title ? `${title.slice(0, DETAIL_CAP)} · ${exe}` : exe
  })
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
  if (flushing || queue.length === 0) return
  const session = getBackendSession()
  if (!session?.apiBase || !session.token) return
  flushing = true
  const batch = queue.splice(0, queue.length)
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
    if (!res.ok) {
      // Keep a bounded tail for retry; 4xx auth failures will just retry with
      // the next token refresh — never unbounded growth.
      const keep = batch.slice(-QUEUE_CAP / 2)
      queue.unshift(...keep)
      if (queue.length > QUEUE_CAP) queue.length = QUEUE_CAP
    }
  } catch {
    queue.unshift(...batch.slice(-QUEUE_CAP / 2))
    if (queue.length > QUEUE_CAP) queue.length = QUEUE_CAP
  } finally {
    flushing = false
  }
}

export function startActivityReporter(): void {
  if (pollTimer) return
  if (!getUsageSettings().enabled) return
  unsubscribeForeground = subscribeForegroundChange(sampleForeground)
  pollTimer = setInterval(sampleForeground, POLL_MS)
  clipboardTimer = setInterval(sampleClipboard, CLIPBOARD_POLL_MS)
  flushTimer = setInterval(() => void flush(), FLUSH_MS)
  console.log('[activity] reporter started')
}

export function stopActivityReporter(): void {
  if (pollTimer) clearInterval(pollTimer)
  if (clipboardTimer) clearInterval(clipboardTimer)
  if (flushTimer) clearInterval(flushTimer)
  if (unsubscribeForeground) unsubscribeForeground()
  pollTimer = null
  clipboardTimer = null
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
