import { Companion } from '../components/edge/Companion'
import { useEffect, useMemo, useRef, useState } from 'react'
import ReactECharts from 'echarts-for-react'
import type { EChartsOption, SeriesOption } from 'echarts'
import { useLocation } from 'react-router-dom'
import { omiApi } from '../lib/apiClient'
import { PageHeader } from '../components/layout/PageHeader'

// Edge Brain timeline: /v1/local/timeline returns per-minute buckets of
// observations plus generated reports. Minutes render as a status strip;
// observations as colored points on per-kind lanes; reports as a summary list.

interface Observation {
  id: string
  ts: string
  kind: string
  device: string
  label: string
  detail?: string
}

interface Minute {
  minute: string
  status: 'observed' | 'missing' | 'untracked'
  observation_count: number
  observations: Observation[]
}

interface Report {
  start: string
  end: string
  status: string
  summary?: string
  activities?: string[]
  uncertainty?: string[]
}

interface TimelineResponse {
  minutes: Minute[]
  reports: Report[]
  truncated: boolean
}

const KIND_ORDER = ['system', 'digital', 'browser', 'audio', 'file', 'room', 'other']
const KIND_COLOR: Record<string, string> = {
  system: '#52525b',
  digital: '#38bdf8',
  browser: '#a78bfa',
  audio: '#f472b6',
  file: '#fbbf24',
  room: '#34d399',
  other: '#9ca3af'
}
const STATUS_COLOR: Record<Minute['status'], string> = {
  observed: '#34d399',
  missing: '#f59e0b',
  untracked: '#3f3f46'
}

function kindOf(obs: Observation): string {
  return KIND_ORDER.includes(obs.kind) ? obs.kind : 'other'
}

const RANGE_OPTIONS = [
  { label: '1h', minutes: 60 },
  { label: '6h', minutes: 360 },
  { label: '24h', minutes: 1440 }
]

export function Timeline(): React.JSX.Element {
  return import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? (
    <Companion initial="timeline" />
  ) : (
    <LegacyTimeline />
  )
}

function LegacyTimeline(): React.JSX.Element {
  const { pathname } = useLocation()
  const active = pathname === '/timeline'
  const [minutes, setMinutes] = useState<Minute[]>([])
  const [reports, setReports] = useState<Report[]>([])
  const [range, setRange] = useState(60)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [selected, setSelected] = useState<Minute | null>(null)
  const timer = useRef<ReturnType<typeof setInterval> | null>(null)

  useEffect(() => {
    if (!active) return
    let cancelled = false
    const load = async (initial = false): Promise<void> => {
      if (initial) setLoading(true)
      try {
        const { data } = await omiApi.get<TimelineResponse>('/v1/local/timeline', {
          params: { minutes: range }
        })
        if (cancelled) return
        setMinutes(data.minutes ?? [])
        setReports(data.reports ?? [])
        setError(null)
      } catch (e) {
        if (!cancelled) setError(e instanceof Error ? e.message : 'Timeline unavailable')
      } finally {
        if (!cancelled) setLoading(false)
      }
    }
    void load(true)
    timer.current = setInterval(() => void load(), 30_000)
    return () => {
      cancelled = true
      if (timer.current) clearInterval(timer.current)
    }
  }, [active, range])

  const option = useMemo<EChartsOption>(() => {
    const lanes = KIND_ORDER
    const events: Array<[number, number, string]> = []
    const counts: Array<[number, number]> = []
    for (const m of minutes) {
      const t = new Date(m.minute).getTime()
      if (Number.isNaN(t)) continue
      counts.push([t, m.observation_count])
      m.observations?.forEach((obs, i) => {
        const lane = lanes.indexOf(kindOf(obs))
        // Spread same-minute events across their lane for readability.
        events.push([t + i * 7000, lane, obs.label])
      })
    }
    const series: SeriesOption[] = [
      {
        name: 'coverage',
        type: 'bar',
        stack: 'cov',
        barWidth: '60%',
        data: minutes.map((m) => ({
          value: [new Date(m.minute).getTime(), 1],
          itemStyle: { color: STATUS_COLOR[m.status] ?? STATUS_COLOR.untracked },
          minute: m
        })),
        xAxisIndex: 0,
        yAxisIndex: 0,
        tooltip: {
          formatter: (p: unknown) => {
            const m = (p as { data: { minute?: Minute } }).data.minute
            return m ? `${m.minute}<br/>${m.status} — ${m.observation_count} events` : ''
          }
        }
      },
      {
        name: 'events',
        type: 'scatter',
        symbolSize: 7,
        data: events.map(([t, lane, label]) => ({ value: [t, lane], obsLabel: label })),
        xAxisIndex: 1,
        yAxisIndex: 1,
        itemStyle: {
          color: (p: unknown) => {
            const lane = (p as { data: { value: number[] } }).data.value[1]
            return KIND_COLOR[KIND_ORDER[lane] ?? 'other'] ?? KIND_COLOR.other
          }
        },
        tooltip: {
          formatter: (p: unknown) => {
            const d = (p as { data: { obsLabel?: string; value: number[] } }).data
            return `${new Date(d.value[0]).toLocaleTimeString()} — ${KIND_ORDER[d.value[1]]}<br/>${d.obsLabel ?? ''}`
          }
        }
      },
      {
        name: 'count',
        type: 'line',
        smooth: true,
        showSymbol: false,
        data: counts,
        xAxisIndex: 2,
        yAxisIndex: 2,
        lineStyle: { color: '#38bdf8' },
        areaStyle: { color: 'rgba(56,189,248,0.15)' }
      }
    ]
    return {
      backgroundColor: 'transparent',
      animation: false,
      grid: [
        { left: 56, right: 16, top: 8, height: 30 },
        { left: 56, right: 16, top: 48, height: 110 },
        { left: 56, right: 16, top: 168, height: 60 }
      ],
      xAxis: [
        {
          type: 'time',
          gridIndex: 0,
          axisLabel: { show: false },
          axisTick: { show: false },
          axisLine: { show: false }
        },
        {
          type: 'time',
          gridIndex: 1,
          axisLabel: { show: false },
          axisTick: { show: false },
          axisLine: { show: false }
        },
        {
          type: 'time',
          gridIndex: 2,
          axisLabel: { color: '#71717a', fontSize: 10 },
          axisLine: { lineStyle: { color: '#3f3f46' } }
        }
      ],
      yAxis: [
        { type: 'value', gridIndex: 0, show: false, min: 0, max: 1 },
        {
          type: 'category',
          gridIndex: 1,
          data: lanes,
          axisLabel: { color: '#a1a1aa', fontSize: 10 },
          axisTick: { show: false },
          axisLine: { show: false },
          splitLine: { show: false }
        },
        {
          type: 'value',
          gridIndex: 2,
          axisLabel: { color: '#71717a', fontSize: 10 },
          splitLine: { lineStyle: { color: '#27272a' } }
        }
      ],
      dataZoom: [
        { type: 'inside', xAxisIndex: [0, 1, 2] },
        {
          type: 'slider',
          xAxisIndex: [0, 1, 2],
          height: 16,
          bottom: 4,
          borderColor: '#3f3f46',
          backgroundColor: 'transparent',
          textStyle: { color: '#71717a' }
        }
      ],
      series
    }
  }, [minutes])

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <PageHeader
        title="Timeline"
        subtitle="Activity observed by your Edge Brain"
        actions={
          <div className="flex gap-1">
            {RANGE_OPTIONS.map((r) => (
              <button
                key={r.minutes}
                onClick={() => setRange(r.minutes)}
                className={`rounded-md px-2.5 py-1 text-xs ${
                  range === r.minutes
                    ? 'bg-zinc-700 text-zinc-100'
                    : 'text-zinc-400 hover:bg-zinc-800'
                }`}
              >
                {r.label}
              </button>
            ))}
          </div>
        }
      />
      <div className="min-h-0 flex-1 overflow-y-auto px-4 pb-4">
        {loading && (
          <div className="pt-10 text-center text-sm text-zinc-500">Loading timeline…</div>
        )}
        {error && (
          <div className="mt-4 rounded-lg border border-red-900/50 bg-red-950/40 p-4 text-sm text-red-300">
            {error}
          </div>
        )}
        {!loading && !error && (
          <>
            <div className="rounded-xl border border-zinc-800 bg-zinc-900/60 p-2">
              <ReactECharts option={option} style={{ height: 290 }} notMerge />
              <div className="flex gap-4 px-2 pb-1 text-[10px] text-zinc-500">
                <span>
                  <i
                    className="mr-1 inline-block h-2 w-2 rounded-sm"
                    style={{ background: STATUS_COLOR.observed }}
                  />{' '}
                  observed
                </span>
                <span>
                  <i
                    className="mr-1 inline-block h-2 w-2 rounded-sm"
                    style={{ background: STATUS_COLOR.missing }}
                  />{' '}
                  missing
                </span>
                <span>
                  <i
                    className="mr-1 inline-block h-2 w-2 rounded-sm"
                    style={{ background: STATUS_COLOR.untracked }}
                  />{' '}
                  untracked
                </span>
              </div>
            </div>
            <div className="mt-4 space-y-2">
              <h3 className="text-xs font-medium uppercase tracking-wide text-zinc-500">Reports</h3>
              {reports.length === 0 && (
                <div className="rounded-lg border border-zinc-800 p-4 text-sm text-zinc-500">
                  No reports yet — the brain writes one per 10-minute interval as it observes.
                </div>
              )}
              {reports.map((r) => (
                <button
                  key={r.start}
                  onClick={() =>
                    setSelected(
                      minutes.find((m) => m.minute.startsWith(r.start.slice(0, 16))) ?? null
                    )
                  }
                  className="block w-full rounded-lg border border-zinc-800 bg-zinc-900/60 p-3 text-left hover:border-zinc-700"
                >
                  <div className="mb-1 flex items-center gap-2 text-[11px] text-zinc-500">
                    <span>
                      {new Date(r.start).toLocaleTimeString([], {
                        hour: '2-digit',
                        minute: '2-digit'
                      })}
                    </span>
                    <span
                      className={`rounded px-1.5 py-0.5 ${
                        r.status === 'completed'
                          ? 'bg-emerald-950 text-emerald-300'
                          : r.status === 'failed'
                            ? 'bg-red-950 text-red-300'
                            : 'bg-zinc-800 text-zinc-400'
                      }`}
                    >
                      {r.status}
                    </span>
                  </div>
                  <p className="text-sm text-zinc-200">{r.summary ?? '…'}</p>
                  {(r.activities?.length || r.uncertainty?.length) && (
                    <div className="mt-1 text-[11px] text-zinc-500">
                      {r.activities?.join(' · ')}
                      {r.uncertainty?.length ? ` — uncertain: ${r.uncertainty.join(' · ')}` : ''}
                    </div>
                  )}
                </button>
              ))}
            </div>
            {selected && (
              <div className="mt-4 rounded-lg border border-zinc-800 p-4">
                <h4 className="mb-2 text-xs font-medium text-zinc-400">
                  {new Date(selected.minute).toLocaleTimeString()} — {selected.observations.length}{' '}
                  observations
                </h4>
                <ul className="space-y-1 text-sm text-zinc-300">
                  {selected.observations.map((o) => (
                    <li key={o.id}>
                      <span
                        className="mr-2 inline-block h-2 w-2 rounded-full"
                        style={{ background: KIND_COLOR[kindOf(o)] }}
                      />
                      {o.label}
                      {o.detail ? <span className="text-zinc-500"> — {o.detail}</span> : null}
                    </li>
                  ))}
                </ul>
              </div>
            )}
          </>
        )}
      </div>
    </div>
  )
}
