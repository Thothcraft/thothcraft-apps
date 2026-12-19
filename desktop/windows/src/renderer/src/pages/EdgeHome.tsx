import { ThothPresence } from '../components/edge/ThothPresence'
import { useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { cn } from '../lib/utils'
import { useAuth } from '../hooks/useAuth'
import { useAppState } from '../state/appState'
import { navRoutes } from '../routes/manifest'
import { HubChatPanel } from '../components/home/hub/HubChatPanel'

type Observation = { id: string; kind: string; device: string; label: string; detail?: string }
type Minute = { minute: string; status: string; observations: Observation[] }
type Report = { start: string; end: string; status: string; summary?: string }
type Timeline = { minutes: Minute[]; reports: Report[]; truncated: boolean }

const ONE_HOUR = 3_600_000
const displayTime = (date: string): string =>
  new Date(date).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })

export default function EdgeHome(): React.JSX.Element {
  const { chat } = useAppState()
  const { user } = useAuth()
  const navigate = useNavigate()
  const [timeline, setTimeline] = useState<Timeline>()
  const [status, setStatus] = useState('Connecting')
  const [end, setEnd] = useState<number>()
  const [selection, setSelection] = useState<string>()
  const [lane, setLane] = useState('')
  const [chatOpen, setChatOpen] = useState(false)
  const [draft, setDraft] = useState('')

  useEffect(() => {
    const controller = new AbortController()
    let ownerRevision = 0
    let running = false
    async function refresh(): Promise<void> {
      if (!user || running || controller.signal.aborted) return
      const revision = ownerRevision
      running = true
      try {
        const token = await user.getIdToken()
        if (ownerRevision !== revision || controller.signal.aborted) return
        const params = new URLSearchParams({ minutes: '60' })
        if (end) params.set('end', new Date(end).toISOString())
        const response = await fetch(
          `${import.meta.env.VITE_OMI_API_BASE}/v1/local/timeline?${params}`,
          {
            headers: { Authorization: `Bearer ${token}` },
            signal: controller.signal,
            redirect: 'error'
          }
        )
        if (!response.ok) throw new Error('Edge timeline unavailable')
        const next: Timeline = await response.json()
        if (ownerRevision !== revision || controller.signal.aborted) return
        setTimeline(next)
        setStatus('Connected')
      } catch {
        if (ownerRevision === revision && !controller.signal.aborted) setStatus('Edge unavailable')
      } finally {
        running = false
      }
    }
    ++ownerRevision
    // Resetting before refetch on user/window change is the point of this
    // effect — mirrors the previous auth-subscription reset path.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setTimeline(undefined)
    setSelection(undefined)
    setDraft('')
    setStatus(user ? 'Connecting' : 'Sign in to view the timeline')
    void refresh()
    const timer = window.setInterval(() => void refresh(), 10_000)
    return () => {
      controller.abort()
      window.clearInterval(timer)
    }
  }, [end, user])

  const selected = timeline?.minutes.find((item) => item.minute === selection)
  const minutes = [...(timeline?.minutes ?? [])].reverse()
  const modalities = Array.from(
    new Set(minutes.flatMap((item) => item.observations.map((observation) => observation.kind)))
  ).sort()
  const shownLanes = lane && modalities.includes(lane) ? [lane] : modalities
  const selectedTime = selected ? Date.parse(selected.minute) : undefined
  const report =
    selectedTime === undefined
      ? (timeline?.reports.find((item) => item.status === 'completed') ?? timeline?.reports[0])
      : timeline?.reports.find(
          (item) => Date.parse(item.start) <= selectedTime && selectedTime < Date.parse(item.end)
        )
  const controls = 'rounded-md border border-white/15 px-3 py-1.5 text-sm hover:bg-white/10'

  function move(delta: number): void {
    const currentEnd = Math.floor(Date.now() / 60_000) * 60_000 + 60_000
    const next = (end ?? currentEnd) + delta
    setEnd(next < currentEnd ? next : undefined)
  }

  return (
    <div className="flex h-full overflow-hidden text-home-ink">
      <main className="min-w-0 flex-1 space-y-6 overflow-y-auto p-6">
        <ThothPresence />
        <header className="flex flex-wrap items-center justify-between gap-3">
          <div>
            <h1 className="text-2xl font-semibold">Timeline</h1>
            <p className="text-sm text-home-muted" role="status">
              Edge Brain · {status}
            </p>
          </div>
          <button
            className={controls}
            onClick={() => setChatOpen(!chatOpen)}
            aria-expanded={chatOpen}
          >
            Chat
          </button>
        </header>
        {/* Panel navigation — this app has no sidebar; Home is the hub and
            every other panel only carries a "Home" pill back, so the edge
            dashboard needs its own strip to reach them. */}
        <nav aria-label="Panels" className="flex flex-wrap items-center gap-2">
          {navRoutes()
            .filter((entry) => entry.path !== '/home')
            .map((entry) => (
              <button
                key={entry.id}
                className={controls}
                onClick={() => entry.path && navigate(entry.path)}
              >
                {entry.nav?.label}
              </button>
            ))}
        </nav>
        <div className="flex flex-wrap items-center gap-2">
          <button className={controls} onClick={() => move(-ONE_HOUR)}>
            Previous hour
          </button>
          <button className={controls} onClick={() => move(ONE_HOUR)} disabled={!end}>
            Next hour
          </button>
          <button className={controls} onClick={() => setEnd(undefined)} disabled={!end}>
            Live
          </button>
          <select
            aria-label="Modality"
            className={controls}
            value={modalities.includes(lane) ? lane : ''}
            onChange={(event) => setLane(event.target.value)}
          >
            <option value="">All modalities</option>
            {modalities.map((kind) => (
              <option key={kind} value={kind}>
                {kind}
              </option>
            ))}
          </select>
          {minutes[0] && (
            <span className="text-sm">{new Date(minutes[0].minute).toLocaleDateString()}</span>
          )}
        </div>

        {minutes.length > 0 && (
          <section
            aria-label="Timeline lanes"
            className="overflow-x-auto rounded-lg border border-white/15 p-3"
          >
            <div className="min-w-max">
              {['Time', ...shownLanes].map((modality, row) => (
                <div className="flex items-center gap-1 py-1" key={modality}>
                  <span className="sticky left-0 z-10 w-24 shrink-0 bg-[#17191f] px-2 text-xs">
                    {modality}
                  </span>
                  {minutes.map((item) => {
                    const present = item.observations.some(
                      (observation) => observation.kind === modality
                    )
                    const label = `${displayTime(item.minute)}, ${row === 0 ? item.status : modality}`
                    return (
                      <button
                        key={item.minute}
                        aria-label={label}
                        title={label}
                        aria-pressed={selection === item.minute}
                        className={cn(
                          'h-7 w-9 rounded text-[9px] hover:bg-white/20',
                          row === 0 && 'text-home-muted',
                          present && 'bg-sky-500/30',
                          selection === item.minute && 'ring-1 ring-sky-300'
                        )}
                        onClick={() => setSelection(item.minute)}
                      >
                        {row === 0 && new Date(item.minute).getMinutes() % 5 === 0
                          ? displayTime(item.minute).replace(/ [AP]M$/, '')
                          : ''}
                      </button>
                    )
                  })}
                </div>
              ))}
            </div>
          </section>
        )}

        {selected && (
          <section className="space-y-2">
            <h2 className="text-lg font-semibold">{displayTime(selected.minute)}</h2>
            <p className="text-sm text-home-muted">{selected.status}</p>
            <ul className="space-y-2">
              {selected.observations
                .filter((item) => !lane || item.kind === lane)
                .map((item) => (
                  <li
                    key={`${item.device}:${item.id}`}
                    className="rounded-lg border border-white/10 p-3"
                  >
                    <span className="font-medium">{item.label}</span>
                    <span className="ml-2 text-sm text-home-muted">{item.device}</span>
                    {item.detail && <p className="mt-1 break-words text-sm">{item.detail}</p>}
                  </li>
                ))}
            </ul>
            <button className={controls} onClick={() => setSelection(undefined)}>
              Clear selection
            </button>
          </section>
        )}
        <section className="space-y-2 rounded-lg border border-white/15 p-4">
          <h2 className="text-lg font-semibold">Context report</h2>
          <p className="text-sm text-home-muted">
            {report
              ? `${displayTime(report.start)} · ${report.status}`
              : 'No report for this interval'}
          </p>
          {report?.summary && <p>{report.summary}</p>}
          {timeline?.truncated && (
            <p className="text-sm">Observation limit reached. Choose a smaller window.</p>
          )}
        </section>
      </main>
      {chatOpen && (
        <aside
          aria-label="Edge chat"
          className="w-[min(45%,540px)] shrink-0 border-l border-white/10 p-3"
        >
          <HubChatPanel
            messages={chat.history}
            sending={chat.sending}
            onDismiss={() => setChatOpen(false)}
            header={selected && <p className="text-sm">Context · {displayTime(selected.minute)}</p>}
          >
            <form
              className="flex gap-2"
              onSubmit={(event) => {
                event.preventDefault()
                const text = draft.trim()
                if (!text || chat.sending) return
                setDraft('')
                const context = selected && {
                  type: 'timeline' as const,
                  start_date: selected.minute,
                  end_date: new Date(Date.parse(selected.minute) + 60_000).toISOString()
                }
                void chat.send(text, { edge: { context } })
              }}
            >
              <input
                aria-label="Message"
                value={draft}
                onChange={(event) => setDraft(event.target.value)}
                className="min-w-0 flex-1 rounded-md border border-white/15 bg-transparent px-3"
              />
              <button className={controls} disabled={chat.sending || !draft.trim()}>
                Send
              </button>
            </form>
          </HubChatPanel>
        </aside>
      )}
    </div>
  )
}
