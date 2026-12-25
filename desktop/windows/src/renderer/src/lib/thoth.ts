import { useSyncExternalStore } from 'react'
import { auth } from './firebase'
import { omiApi } from './apiClient'
import { getPreferences } from './preferences'

export const thothEnabled = import.meta.env.VITE_THOTHCRAFT_EDGE === '1'
const base = String(import.meta.env.VITE_OMI_API_BASE).replace(/\/$/, '') + '/v1/thoth'

export type Persona = {
  name: string
  style: string
  voice: string
  interests: string[]
  preferences: string[]
  memory_read: boolean
  memory_write: boolean
  interruption: boolean
  proactivity: 'off' | 'regular' | 'important'
  notify: 'none' | 'active' | 'desktop' | 'mobile' | 'browser'
  autonomy: string[]
}
type Turn = { turn_id: string; task_id?: string | null; question: string; answer: string; status: string }
type Snapshot = {
  seq: number
  presence: string
  persona: Persona
  turns: Turn[]
  working_context: { revision: number; recent_findings: string[] }
  runs: { id: string; status: string; prompt: string }[]
}
type Event = { seq: number; type: string; turn_id: string; data: { text?: string; target?: string } }
let state: Snapshot | null = null
let stateOwner: string | null = null
const listeners = new Set<() => void>()
let watch: AbortController | undefined
let unbind: (() => void) | undefined

function publish(value: Snapshot | null): void {
  state = value
  stateOwner = value ? auth.currentUser?.uid ?? null : null
  listeners.forEach((fn) => fn())
}

async function* frames(response: Response): AsyncGenerator<Event> {
  if (!response.ok || !response.body) throw new Error('Thoth event stream unavailable')
  const reader = response.body.getReader()
  const decoder = new TextDecoder()
  let buffer = ''
  try {
    while (true) {
      const part = await reader.read()
      if (part.done) return
      buffer += decoder.decode(part.value, { stream: true })
      const lines = buffer.split('\n')
      buffer = lines.pop() ?? ''
      for (const line of lines) {
        if (line.startsWith('data: ')) yield JSON.parse(line.slice(6)) as Event
      }
    }
  } finally {
    await reader.cancel().catch(() => {})
  }
}

type NotifyData = { title?: string; body?: string; level?: string; targets?: string[] }

// Central persona fan-out: every client receives `notify`; desktop shows the
// ones targeted at it. "action" items (approvals, questions, sign-ins) always
// surface, routine ones only when the window is not in front.
function notifyDesktop(event: Event): void {
  const data = event.data as NotifyData
  if (!data.targets?.includes('desktop') || typeof Notification === 'undefined') return
  if (data.level !== 'action' && (!document.hidden || getPreferences().thothQuiet)) return
  const show = (): void => {
    const note = new Notification(data.title ?? 'Thoth', { body: data.body ?? '', tag: 'thoth-' + event.seq })
    note.onclick = () => {
      window.focus()
      location.hash = '#/agent-tasks'
    }
  }
  if (Notification.permission === 'granted') show()
  else if (Notification.permission !== 'denied') void Notification.requestPermission().then((p) => p === 'granted' && show())
}

async function follow(signal: AbortSignal): Promise<void> {
  while (!signal.aborted) {
    try {
      const user = auth.currentUser
      const token = await user?.getIdToken()
      if (!token || signal.aborted || auth.currentUser?.uid !== user?.uid) return
      const headers = { Authorization: 'Bearer ' + token }
      const snapshot = async (): Promise<Snapshot> => {
        const response = await fetch(base + '/state', { headers, signal, redirect: 'error', cache: 'no-store' })
        if (!response.ok) throw new Error('Thoth offline')
        return response.json()
      }
      const initial = await snapshot()
      if (signal.aborted || auth.currentUser?.uid !== user?.uid) return
      publish(initial)
      const events = await fetch(base + '/events?after=' + initial.seq, { headers, signal, redirect: 'error' })
      for await (const event of frames(events)) {
        if (signal.aborted || auth.currentUser?.uid !== user?.uid) return
        if (event.type === 'turn.delta' || event.type === 'turn.reasoning') continue
        if (event.type === 'notify') {
          notifyDesktop(event)
          continue
        }
        if (event.type?.startsWith('task.')) {
          window.dispatchEvent(new CustomEvent('thoth:tasks', { detail: event }))
        }
        if (event.type === 'task.step' || event.type === 'task.updated') continue
        if (event.type === 'proactive' && event.data.target === 'desktop' &&
            !getPreferences().thothQuiet && document.hidden && typeof Notification !== 'undefined' && Notification.permission === 'granted') {
          new Notification(state?.persona.name ?? 'Thoth', { body: 'New finding on Edge Brain', tag: event.turn_id })
        }
        const next = await snapshot()
        if (!signal.aborted && auth.currentUser?.uid === user?.uid) publish(next)
      }
    } catch {
      // Reconnect with a fresh authoritative snapshot.
    }
    if (!signal.aborted) publish(null)
    if (!signal.aborted) await new Promise((resolve) => setTimeout(resolve, 3500))
  }
}

function subscribe(fn: () => void): () => void {
  if (!thothEnabled) return () => {}
  listeners.add(fn)
  if (!unbind) {
    unbind = auth.onAuthStateChanged((signedIn) => {
      const user = signedIn ?? auth.currentUser
      watch?.abort()
      publish(null)
      if (user) {
        watch = new AbortController()
        void follow(watch.signal)
      }
    })
    if (!watch && auth.currentUser) {
      watch = new AbortController()
      void follow(watch.signal)
    }
  }
  return () => {
    listeners.delete(fn)
    if (!listeners.size) {
      unbind?.()
      unbind = undefined
      watch?.abort()
      watch = undefined
      state = null
      stateOwner = null
    }
  }
}

export function useThoth(): Snapshot | null {
  return useSyncExternalStore(subscribe, () => stateOwner === auth.currentUser?.uid ? state : null)
}

export async function savePersona(value: Persona): Promise<Persona> {
  return (await omiApi.put<Persona>('/v1/thoth/persona', value)).data
}

// Translate the event protocol to the existing composer's streaming reader.
// The main thread is selected server-side. A transport retry reuses the ID.
export async function sendThoth(token: string, id: string, text: string, signal: AbortSignal): Promise<Response> {
  const headers = { 'Content-Type': 'application/json', Authorization: 'Bearer ' + token }
  const response = await fetch(base + '/chat', {
    method: 'POST', signal, headers, redirect: 'error',
    body: JSON.stringify({ turn_id: id, source: 'desktop', text })
  })
  if (!response.ok) return response
  const interrupt = (): void => {
    void fetch(base + '/interrupt', { method: 'POST', redirect: 'error', headers,
      body: JSON.stringify({turn_id: id}) }).catch(() => {})
  }
  if (signal.aborted) interrupt()
  signal.addEventListener('abort', interrupt, { once: true })
  const encoder = new TextEncoder()
  return new Response(new ReadableStream<Uint8Array>({
    async start(controller) {
      let after = 0
      try {
        for (let retry = 0; retry < 3; retry++) {
          try {
            const stream = await fetch(base + '/events?turn_id=' + encodeURIComponent(id) + '&after=' + after,
              { headers, signal, redirect: 'error' })
            for await (const event of frames(stream)) {
              if (event.seq <= after) continue
              after = event.seq
              const content = event.data.text ?? ''
              if (event.type === 'turn.delta') {
                controller.enqueue(encoder.encode('data: ' + content.replace(/\r?\n/g, '__CRLF__') + '\n\n'))
              } else if (event.type === 'turn.done') {
                const bytes = encoder.encode(JSON.stringify({ id: id + '-a', text: content,
                  sender: 'ai', type: 'text', created_at: new Date().toISOString() }))
                let binary = ''
                for (const byte of bytes) binary += String.fromCharCode(byte)
                controller.enqueue(encoder.encode('done: ' + btoa(binary) + '\n\n'))
                controller.close()
                return
              } else if (event.type === 'turn.error' || event.type === 'turn.interrupted') {
                controller.error(new Error(event.type))
                return
              }
            }
          } catch (error) {
            if (signal.aborted || retry === 2) throw error
          }
        }
        throw new Error('Thoth disconnected')
      } catch (error) {
        controller.error(error)
      } finally {
        signal.removeEventListener('abort', interrupt)
      }
    }
  }))
}

export async function delegateThoth(prompt: string): Promise<{ task_id: string; state: string }> {
  return (await omiApi.post('/v1/thoth/runs', { prompt, plugin: 'coding', source: 'desktop' })).data
}

export async function askThoth(text: string, turnId = crypto.randomUUID(), canSend?: () => boolean): Promise<void> {
  await omiApi.post('/v1/thoth/chat', { turn_id: turnId, source: 'desktop', text }, { __canSend: canSend } as Parameters<typeof omiApi.post>[2])
}
