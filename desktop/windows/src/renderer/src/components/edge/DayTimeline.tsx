import { useCallback, useMemo, useState } from 'react'
import { ChevronLeft, ChevronRight, Pin, RefreshCw, X } from 'lucide-react'
import { useLocation, useNavigate } from 'react-router-dom'
import { omiApi } from '../../lib/apiClient'
import { listLocalTasks } from '../../lib/localTasks'
import {
  dayBounds,
  dayKey,
  dayRequests,
  detailStats,
  laneFor,
  lanes,
  occupiedOf,
  MINUTE,
  shiftDay,
  type Lane,
  type Observation,
  type TimelineData
} from '../../lib/workspace'
import { Workspace, RequestError } from './Workspace'
import { useResource } from './useResource'

const colors: Record<Lane, string> = {
  Voice: '#91c6fb',
  Digital: '#b9a4ff',
  Physical: '#86dfc0',
  Occupancy: '#86dfc0',
  Activity: '#5eead4',
  Location: '#8dd5de',
  Calendar: '#edc295',
  Tasks: '#e4a8cc',
  Pins: '#ffd776',
  System: '#a3aabd'
}

/// Lanes rendered as one row per connected device (`lane/device`) — matches
/// the phone timeline's per-device expansion.
const expandableLanes: ReadonlySet<Lane> = new Set(['Digital', 'System', 'Location'])

const rowLabel = (row: string) => (row.includes('/') ? row.replace('/', ' · ') : row)
const modes = ['Layers', 'Graph', 'Pins', 'Reports'] as const
const clock = (ms: number): string =>
  new Date(ms).toLocaleTimeString([], {
    hour: '2-digit',
    minute: '2-digit',
    hour12: false
  })

async function loadDay(key: string): Promise<TimelineData> {
  const chunks = await Promise.all(
    dayRequests(key, Date.now()).map(
      async (params) => (await omiApi.get<TimelineData>('/v1/local/timeline', { params })).data
    )
  )
  const reports = chunks.flatMap((chunk) => chunk.reports ?? [])
  return {
    minutes: chunks.flatMap((chunk) => chunk.minutes ?? []),
    reports: [...new Map(reports.map((report) => [report.start, report])).values()],
    truncated: chunks.some((chunk) => chunk.truncated)
  }
}

function DayChart({
  events,
  start,
  end,
  asOf,
  graph,
  focus,
  choose,
  layer,
  setLayer
}: {
  events: Observation[]
  start: number
  end: number
  asOf: number
  graph: boolean
  focus: number | null
  choose: (instant: number) => void
  layer: Lane | null
  setLayer: (lane: Lane | null) => void
}): React.JSX.Element {
  const duration = end - start
  const marker = focus ?? (start <= asOf && asOf < end ? asOf : null)
  const cursor =
    marker === null ? null : (
      <i className="tc-cursor" style={{ left: (100 * (marker - start)) / duration + '%' }} />
    )
  const width = 15 * MINUTE
  const { bins, devices } = useMemo(() => {
    const counts = Array.from({ length: Math.ceil(duration / width) }, () => ({
      count: 0,
      lanes: new Set<Lane>(),
      rows: new Set<string>(),
      first: new Map<string, number>(),
      occupied: null as boolean | null
    }))
    const devices: Partial<Record<Lane, Set<string>>> = {}
    for (const event of events) {
      const t = Date.parse(event.ts)
      const bin = counts[Math.floor((t - start) / width)]
      if (!bin) continue
      const lane = laneFor(event.kind)
      const row =
        expandableLanes.has(lane) && event.device ? `${lane}/${event.device}` : lane
      bin.lanes.add(lane)
      bin.rows.add(row)
      // events arrive newest-first: keep the latest state seen in the bin
      if (bin.occupied === null) bin.occupied = occupiedOf(event)
      bin.first.set(row, t)
      if (expandableLanes.has(lane)) (devices[lane] ??= new Set()).add(event.device)
      if (!layer || lane === layer) bin.count++
    }
    return { bins: counts, devices }
  }, [events, start, width, duration, layer])
  const rows = useMemo(
    () =>
      lanes.flatMap((lane) => {
        if (!expandableLanes.has(lane)) return [lane]
        const devs = [...(devices[lane] ?? [])].sort()
        return devs.length ? devs.map((d) => `${lane}/${d}`) : [lane]
      }),
    [devices]
  )
  const peak = Math.max(0, ...bins.map((b) => b.count))
  return (
    <div className="tc-chart">
      <div className="tc-track">
        <button className="tc-key" onClick={() => setLayer(null)}>
          All layers
        </button>
        <div className="tc-ticks">
          {[0, 1, 2, 3, 4].map((i) => (
            <span key={i}>
              {i === 4
                ? '24:00'
                : clock(Math.floor((start + (duration * i) / 4) / MINUTE) * MINUTE)}
            </span>
          ))}
        </div>
      </div>
      {graph ? (
        <div className="tc-track">
          <span className="tc-sub">
            Peak {peak}
            <br />
            per 15 min
          </span>
          <div className="tc-plot tc-bars">
            {cursor}
            {bins.map((bin, index) => (
              <button
                key={index}
                disabled={!bin.count}
                title={clock(start + index * width) + ' · ' + bin.count + ' events'}
                onClick={() =>
                  choose(layer ? bin.first.get(layer)! : Math.min(...bin.first.values()))
                }
              >
                <span style={{ height: (100 * bin.count) / Math.max(1, peak) + '%' }} />
              </button>
            ))}
          </div>
        </div>
      ) : (
        rows.map((row) => {
          const lane = row.split('/')[0] as Lane
          return (
            <div className="tc-track" key={row}>
              <button
                className="tc-key"
                aria-label={'Filter by ' + lane}
                aria-pressed={layer === lane}
                onClick={() => setLayer(layer === lane ? null : lane)}
              >
                <i style={{ background: colors[lane] }} />
                {rowLabel(row)}
              </button>
              <div className="tc-plot" style={{ opacity: !layer || layer === lane ? 1 : 0.35 }}>
                {cursor}
                {bins.map((bin, index) =>
                  bin.rows.has(row) ? (
                    <button
                      key={index}
                      style={{
                        background: colors[lane],
                        opacity: lane === 'Occupancy' && bin.occupied === false ? 0.3 : undefined
                      }}
                      title={
                        rowLabel(row) +
                        ' · ' +
                        clock(bin.first.get(row)!) +
                        (lane === 'Occupancy' && bin.occupied !== null
                          ? bin.occupied
                            ? ' · occupied'
                            : ' · empty'
                          : '')
                      }
                      onClick={() => {
                        setLayer(lane)
                        choose(bin.first.get(row)!)
                      }}
                    />
                  ) : (
                    <span key={index} />
                  )
                )}
              </div>
            </div>
          )
        })
      )}
      <div className="tc-track">
        <span className="tc-sub">
          {focus !== null ? clock(focus) : marker === null ? 'Full day' : 'Now ' + clock(marker)}
        </span>
        <input
          type="range"
          aria-label="Inspect minute"
          aria-valuetext={focus === null ? 'Full day' : clock(focus)}
          min={0}
          max={duration / MINUTE - 1}
          value={marker === null ? 0 : Math.floor((marker - start) / MINUTE)}
          onChange={(e) => choose(start + Number(e.target.value) * MINUTE)}
        />
      </div>
    </div>
  )
}

function EventDetail({ detail }: { detail: string }): React.JSX.Element {
  const stats = detailStats(detail)
  return (
    <details>
      <summary>{stats ? 'Details · ' + stats.length + ' values' : 'Details'}</summary>
      {stats ? (
        <table className="tc-stats">
          <tbody>
            {stats.map(([key, value]) => (
              <tr key={key}>
                <th scope="row">{key}</th>
                <td>{value}</td>
              </tr>
            ))}
          </tbody>
        </table>
      ) : (
        <p>{detail}</p>
      )}
    </details>
  )
}

function PinEditor({
  timestamp,
  device,
  onSaved,
  onCancel
}: {
  timestamp: number
  device: string
  onSaved: () => void
  onCancel: () => void
}): React.JSX.Element {
  const [pinId] = useState(() => crypto.randomUUID())
  const [text, setText] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const save = async (): Promise<void> => {
    if (busy || !text.trim()) return
    setBusy(true)
    try {
      await omiApi.post('/v1/local/timeline/observations', {
        observations: [
          {
            id: pinId,
            ts: new Date(timestamp).toISOString(),
            kind: 'note.pin',
            device: device || 'Desktop notes',
            label: text.trim(),
            source_id: String(timestamp)
          }
        ]
      })
      onSaved()
    } catch {
      setError('Pin was not saved. Check the connection and timeline write access.')
      setBusy(false)
    }
  }
  return (
    <div className="tc-panel tc-stack">
      <strong>Pin a note · {new Date(timestamp).toLocaleString()}</strong>
      <textarea
        autoFocus
        aria-label="Pin text"
        rows={2}
        maxLength={500}
        className="tc-input"
        value={text}
        onChange={(e) => setText(e.target.value)}
      />
      <div className="tc-row">
        <button className="tc-btn primary" disabled={busy || !text.trim()} onClick={save}>
          Save pin
        </button>
        <button className="tc-btn" disabled={busy} onClick={onCancel}>
          Cancel
        </button>
        <span className="tc-sub">Time stamp · {timestamp}</span>
      </div>
      {error && (
        <p className="tc-alert" role="alert">
          {error}
        </p>
      )}
    </div>
  )
}

export function DayTimeline(): React.JSX.Element {
  const { pathname, search } = useLocation()
  const navigate = useNavigate()
  const active = pathname === '/timeline'
  const device = active ? (new URLSearchParams(search).get('device') ?? '') : ''
  const [selectedDay, setDay] = useState('')
  const [mode, setMode] = useState<(typeof modes)[number]>('Layers')
  const [layer, setLayer] = useState<Lane | null>(null)
  const [selectedMinute, setFocus] = useState<number | null>(null)
  const [pin, setPin] = useState<{ timestamp: number; device: string }>()
  const [limit, setLimit] = useState(50)
  const [asOf, setAsOf] = useState(() => Date.now())
  const today = dayKey(new Date(asOf))
  const date = selectedDay || today
  const { start, end } = dayBounds(date)
  const focus =
    selectedMinute !== null && selectedMinute >= start && selectedMinute < end
      ? selectedMinute
      : null
  const load = useCallback(async () => {
    const now = Date.now()
    setAsOf(now)
    return loadDay(selectedDay || dayKey(new Date(now)))
  }, [selectedDay])
  const day = useResource(date, load, active, selectedDay ? 0 : 30_000)
  const tasks = useResource('runs-' + date, listLocalTasks, active, selectedDay ? 0 : 30_000)
  const reports = mode === 'Reports'
  const events = useMemo(() => {
    const items = (day.data?.minutes ?? []).flatMap((m) => m.observations ?? [])
    for (const task of tasks.data ?? []) {
      const ms = task.created_at * 1000
      if (!(ms >= start && ms < end)) continue
      items.push({
        id: task.task_id,
        ts: new Date(ms).toISOString(),
        device: 'Edge Brain',
        kind: 'task.run',
        label: task.prompt,
        detail: task.state
      })
    }
    return items
      .filter(
        (event) =>
          (!device || event.device.toLowerCase() === device.toLowerCase()) &&
          Date.parse(event.ts) >= start &&
          Date.parse(event.ts) < end
      )
      .sort((a, b) => Date.parse(b.ts) - Date.parse(a.ts))
  }, [day.data, tasks.data, device, start, end])
  const filtered = events.filter((event) => {
    if (mode === 'Pins') return laneFor(event.kind) === 'Pins'
    const t = Date.parse(event.ts)
    return (
      (!layer || laneFor(event.kind) === layer) &&
      (focus === null || (t >= focus && t < focus + MINUTE))
    )
  })
  const switchDay = (key: string): void => {
    if (!key || key > today || pin) return
    setDay(key === today ? '' : key)
    setLimit(50)
    setFocus(null)
  }
  const choose = (ms: number): void => setFocus(Math.floor(ms / MINUTE) * MINUTE)
  const missing = day.data?.minutes.filter((m) => m.status === 'missing').length
  return (
    <Workspace title="Timeline">
      <section className="tc-panel tc-stack">
        <div className="tc-bar">
          <div className="tc-row">
            <button
              className="tc-btn"
              disabled={!!pin}
              aria-label="Previous day"
              onClick={() => switchDay(shiftDay(date, -1))}
            >
              <ChevronLeft size={16} />
            </button>
            <input
              disabled={!!pin}
              aria-label="Day"
              className="tc-input"
              type="date"
              value={date}
              max={today}
              onChange={(e) => switchDay(e.target.value)}
            />
            <button
              className="tc-btn"
              aria-label="Next day"
              disabled={!!pin || date >= today}
              onClick={() => switchDay(shiftDay(date, 1))}
            >
              <ChevronRight size={16} />
            </button>
            <button className="tc-btn" disabled={!!pin} onClick={() => switchDay(today)}>
              Today
            </button>
          </div>
          <div className="tc-segment">
            {modes.map((m) => (
              <button key={m} aria-pressed={m === mode} onClick={() => setMode(m)}>
                {m}
              </button>
            ))}
          </div>
        </div>
        {!reports && mode !== 'Pins' && (
          <DayChart
            events={events}
            asOf={asOf}
            start={start}
            end={end}
            graph={mode === 'Graph'}
            layer={layer}
            setLayer={setLayer}
            focus={focus}
            choose={choose}
          />
        )}
        <div className="tc-bar">
          <div className="tc-row">
            {device && !reports && (
              <button className="tc-btn" onClick={() => navigate('/timeline')}>
                {device}
                <X size={13} />
              </button>
            )}
            {reports ? (
              <span className="tc-sub">Day reports · All devices</span>
            ) : (
              <span className="tc-sub">
                {filtered.length} events{missing ? ' · ' + missing + ' missing minutes' : ''}
              </span>
            )}
            {(focus !== null || layer) && !reports && mode !== 'Pins' && (
              <button
                className="tc-btn"
                onClick={() => {
                  setFocus(null)
                  setLayer(null)
                }}
              >
                Clear filters
              </button>
            )}
          </div>
          <div className="tc-row">
            <button
              className="tc-btn"
              aria-label="Refresh day"
              onClick={() => {
                day.retry()
                tasks.retry()
              }}
            >
              <RefreshCw size={14} />
            </button>
            <button
              className="tc-btn primary"
              disabled={!!pin || (focus !== null && focus > asOf)}
              onClick={() =>
                setPin({
                  timestamp:
                    focus ?? (date === today ? Date.now() : new Date(date + 'T12:00:00').getTime()),
                  device
                })
              }
            >
              <Pin size={14} />
              Pin note
            </button>
          </div>
        </div>
      </section>
      {pin && (
        <PinEditor
          {...pin}
          onCancel={() => setPin(undefined)}
          onSaved={() => {
            setPin(undefined)
            setMode('Pins')
            day.retry()
          }}
        />
      )}
      <RequestError {...day} />
      {tasks.error && !reports && (
        <RequestError error="Task history unavailable" retry={tasks.retry} />
      )}
      {day.data?.truncated && (
        <p className="tc-alert">
          This day exceeds the server limit. Older observations may be missing.
        </p>
      )}
      {!day.data && !day.error && <p className="tc-empty">Loading day…</p>}
      {reports ? (
        <section className="tc-panel">
          {day.data?.reports.length === 0 && <p className="tc-empty">No reports for this day.</p>}
          {day.data?.reports.map((r) => (
            <details key={r.start} className="tc-item">
              <summary>
                {clock(Date.parse(r.start))} – {clock(Date.parse(r.end))} · {r.summary || r.status}
              </summary>
              {Object.entries(r.fields ?? {}).map(([key, value]) => (
                <p key={key}>
                  <b>{key.replaceAll('_', ' ')}</b> · {value}
                </p>
              ))}
              {r.activities?.map((s, i) => (
                <p key={i}>{s}</p>
              ))}
              {r.insights?.map((s, i) => (
                <p key={i}>{s}</p>
              ))}
              {r.uncertainty?.map((s, i) => (
                <p key={i} className="tc-sub">
                  Uncertain · {s}
                </p>
              ))}
            </details>
          ))}
        </section>
      ) : (
        <section className="tc-panel">
          {!filtered.length && day.data && (
            <p className="tc-empty">No {mode === 'Pins' ? 'pins' : 'events'} in this selection.</p>
          )}
          {filtered.slice(0, limit).map((event) => (
            <div key={JSON.stringify([event.device, event.id])} className="tc-entry tc-item">
              <time>{clock(Date.parse(event.ts))}</time>
              <i style={{ background: colors[laneFor(event.kind)] }} />
              <div className="tc-grow">
                <div>{event.label}</div>
                <small>
                  {event.device} · {event.kind}
                  {event.kind === 'note.pin' && ' · ' + event.source_id}
                </small>
                {event.detail && <EventDetail detail={event.detail} />}
              </div>
              {event.kind === 'task.run' && (
                <button
                  className="tc-btn"
                  onClick={() => navigate('/agent-tasks?run=' + encodeURIComponent(event.id))}
                >
                  View run
                </button>
              )}
              {event.kind !== 'note.pin' && (
                <button
                  className="tc-btn"
                  disabled={!!pin}
                  aria-label={'Pin at ' + event.label}
                  onClick={() => setPin({ timestamp: Date.parse(event.ts), device: event.device })}
                >
                  <Pin size={14} />
                </button>
              )}
            </div>
          ))}
          {filtered.length > limit && (
            <button className="tc-btn" onClick={() => setLimit(limit + 50)}>
              Show more
            </button>
          )}
        </section>
      )}
    </Workspace>
  )
}
