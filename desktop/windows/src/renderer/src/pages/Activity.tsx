import { useEffect, useMemo, useState } from 'react'
import {
  appHue,
  bucketizeFrames,
  fetchActivityTimeline,
  labelIntervals
} from '../lib/activityTimeline'
import type {
  ActivityTimelineData,
  PredictionRow,
  SnrPoint,
  TimelineEvent
} from '../lib/activityTimeline'
import { cn } from '../lib/utils'

// Unified activity page — the desktop port of the phone's Activity timeline:
// one time axis with the room's radar SNR on top and physical / body / audio /
// digital lanes underneath, then the merged event feed.
//
// Digital detail is richer here than on the phone: the local Rewind DB gives
// per-frame foreground-app (vs the app's uplinked ~1/min brain events), so the
// digital lane renders the dominant app per cell, colored by a stable app hash.

const WINDOWS = [
  { s: 3600, label: '1h' },
  { s: 10800, label: '3h' },
  { s: 21600, label: '6h' },
  { s: 43200, label: '12h' }
]

const CHART_H = 96
const LANE_H = 18
const LANE_GAP = 4
const AXIS_H = 20
const SVG_W = 1000 // viewBox units; the svg stretches to the card width

const POSTURE_COLORS: Record<string, string> = {
  standing: '#4CAF50',
  walking: '#9CCC65',
  running: '#7CB342',
  sitting: '#FFB74D',
  lying: '#9575CD',
  still: '#8A8474'
}

const KIND_COLORS: Record<string, string> = {
  physical: '#4CAF50',
  audio: '#FF7043',
  wireless: '#26A69A',
  digital: '#7C8DB0'
}

const LANE_ORDER = [
  { id: 'room', label: 'room' },
  { id: 'body', label: 'body' },
  { id: 'audio', label: 'audio' },
  { id: 'digital', label: 'digital' }
] as const

function x(tsMs: number, t0: number, t1: number): number {
  return Math.max(0, Math.min(1, (tsMs - t0) / (t1 - t0))) * SVG_W
}

function laneY(i: number): number {
  return CHART_H + LANE_GAP + i * (LANE_H + LANE_GAP)
}

function hourTicks(t0: number, windowS: number, t1: number): number[] {
  const step = windowS <= 3600 ? 900 : windowS <= 10800 ? 3600 : 7200
  const out: number[] = []
  for (let t = Math.ceil(t0 / (step * 1000)) * step * 1000; t <= t1; t += step * 1000) out.push(t)
  return out
}

function RoomLane({
  predictions,
  t0,
  t1
}: {
  predictions: PredictionRow[]
  t0: number
  t1: number
}): React.JSX.Element {
  const intervals = useMemo(
    () => labelIntervals(predictions, 'presence', t1).filter((i) => i.label === 'occupied'),
    [predictions, t1]
  )
  if (intervals.length === 0) {
    return (
      <text x={4} y={laneY(0) + 12} className="fill-home-muted" fontSize={9}>
        no presence data
      </text>
    )
  }
  return (
    <>
      {intervals.map((i, k) => (
        <rect
          key={k}
          x={x(Math.max(i.start, t0), t0, t1)}
          y={laneY(0)}
          width={Math.max(1, x(i.end, t0, t1) - x(Math.max(i.start, t0), t0, t1))}
          height={LANE_H}
          rx={3}
          fill="#4CAF50"
          opacity={0.55}
        >
          <title>Room occupied</title>
        </rect>
      ))}
    </>
  )
}

function BodyLane({
  predictions,
  t0,
  t1
}: {
  predictions: PredictionRow[]
  t0: number
  t1: number
}): React.JSX.Element {
  const intervals = useMemo(
    () =>
      labelIntervals(predictions, 'activity', t1).filter(
        (i) => i.label !== 'other' && i.label !== 'EMPTY'
      ),
    [predictions, t1]
  )
  if (intervals.length === 0) {
    return (
      <text x={4} y={laneY(1) + 12} className="fill-home-muted" fontSize={9}>
        no wearable data
      </text>
    )
  }
  return (
    <>
      {intervals.map((i, k) => (
        <rect
          key={k}
          x={x(Math.max(i.start, t0), t0, t1)}
          y={laneY(1)}
          width={Math.max(1.5, x(i.end, t0, t1) - x(Math.max(i.start, t0), t0, t1))}
          height={LANE_H}
          rx={3}
          fill={POSTURE_COLORS[i.label] ?? '#8A8474'}
          opacity={0.7}
        >
          <title>{i.label}</title>
        </rect>
      ))}
    </>
  )
}

function AudioLane({
  events,
  t0,
  t1
}: {
  events: TimelineEvent[]
  t0: number
  t1: number
}): React.JSX.Element {
  const audio = events.filter((e) => e.kind === 'audio' && e.ts >= t0)
  if (audio.length === 0) {
    return (
      <text x={4} y={laneY(2) + 12} className="fill-home-muted" fontSize={9}>
        no audio
      </text>
    )
  }
  return (
    <>
      {audio.map((e, k) => {
        const w = e.durationS
          ? Math.max(2, x(e.ts + e.durationS * 1000, t0, t1) - x(e.ts, t0, t1))
          : 3
        return (
          <rect
            key={k}
            x={x(e.ts, t0, t1)}
            y={laneY(2)}
            width={w}
            height={LANE_H}
            rx={2}
            fill={KIND_COLORS.audio}
            opacity={0.7}
          >
            <title>{e.label}</title>
          </rect>
        )
      })}
    </>
  )
}

function DigitalLane({
  data,
  t0,
  t1
}: {
  data: ActivityTimelineData
  t0: number
  t1: number
}): React.JSX.Element {
  const cells = useMemo(() => bucketizeFrames(data.frames, t0, t1, 120), [data.frames, t0, t1])
  const hasFrames = cells.some((c) => c.frames > 0)
  const remoteEvents = data.events.filter(
    (e) => e.kind === 'digital' && e.device !== 'desktop' && e.ts >= t0
  )
  if (!hasFrames && remoteEvents.length === 0) {
    return (
      <text x={4} y={laneY(3) + 12} className="fill-home-muted" fontSize={9}>
        no digital activity
      </text>
    )
  }
  const cw = SVG_W / cells.length
  return (
    <>
      {cells.map((c, k) =>
        c.frames === 0 ? null : (
          <rect
            key={k}
            x={c.ts === t0 ? 0 : x(c.ts, t0, t1)}
            y={laneY(3)}
            width={cw + 0.5}
            height={LANE_H}
            fill={`hsl(${appHue(c.app ?? 'x')}, 38%, 55%)`}
            opacity={Math.min(0.9, 0.35 + c.frames / 20)}
          >
            <title>{c.app}</title>
          </rect>
        )
      )}
      {/* Non-desktop digital events (phone sessions etc.) as ticks under the app band. */}
      {remoteEvents.map((e, k) => (
        <line
          key={`e${k}`}
          x1={x(e.ts, t0, t1)}
          x2={x(e.ts, t0, t1)}
          y1={laneY(3)}
          y2={laneY(3) + LANE_H}
          stroke={KIND_COLORS.digital}
          strokeWidth={2}
          opacity={0.9}
        >
          <title>{`${e.device}: ${e.label}`}</title>
        </line>
      ))}
    </>
  )
}

function SnrArea({
  snr,
  threshold,
  t0,
  t1
}: {
  snr: SnrPoint[]
  threshold: number
  t0: number
  t1: number
}): React.JSX.Element {
  if (snr.length < 2) {
    return (
      <text x={8} y={CHART_H / 2} className="fill-home-muted" fontSize={10}>
        no room signal yet — history builds while Room1 runs
      </text>
    )
  }
  const yMax = Math.max(12, threshold * 1.6, ...snr.map((p) => Math.max(p.L, p.M, p.R))) * 1.1
  const y = (db: number): number => CHART_H * (1 - Math.min(db, yMax) / yMax)
  const envelope = snr.map((p) => Math.max(p.L, p.M, p.R))
  const pts = snr.map((p, i) => `${x(p.ts * 1000, t0, t1).toFixed(1)},${y(envelope[i]).toFixed(1)}`)
  const area = `M${x(snr[0].ts * 1000, t0, t1).toFixed(1)},${CHART_H} L${pts.join(' L')} L${x(snr[snr.length - 1].ts * 1000, t0, t1).toFixed(1)},${CHART_H} Z`
  return (
    <>
      <path d={area} fill="#7C8DB0" opacity={0.28} />
      <path d={`M${pts.join(' L')}`} fill="none" stroke="#7C8DB0" strokeWidth={1.2} />
      <line
        x1={0}
        x2={SVG_W}
        y1={y(threshold)}
        y2={y(threshold)}
        stroke="#E57373"
        strokeWidth={1}
        strokeDasharray="4 3"
      >
        <title>{`occupied threshold ${threshold.toFixed(1)} dB`}</title>
      </line>
    </>
  )
}

export function Activity(): React.JSX.Element {
  const [windowS, setWindowS] = useState(10800)
  const [data, setData] = useState<ActivityTimelineData | null>(null)

  useEffect(() => {
    let live = true
    const load = (): void => {
      fetchActivityTimeline(windowS)
        .then((d) => {
          if (live) setData(d)
        })
        .catch(() => {})
    }
    load()
    const t = setInterval(load, 60_000)
    return () => {
      live = false
      clearInterval(t)
    }
  }, [windowS])

  // The timeline's right edge is the fetch stamp (never Date.now() in render).
  const t1 = data?.fetchedAt ?? 0
  const t0 = t1 - windowS * 1000
  const threshold = data ? Math.max(0, ...Object.values(data.thresholds), 6) : 6
  const lanesTotal = LANE_ORDER.length * (LANE_H + LANE_GAP)
  const svgH = CHART_H + LANE_GAP + lanesTotal + AXIS_H

  return (
    <div className="flex h-full min-h-0 flex-col overflow-y-auto">
      <div className="mx-auto w-full max-w-[1100px] px-8 pb-10 pt-6">
        <div className="mb-4 flex items-center gap-3">
          <h1 className="text-[22px] font-semibold text-home-ink">Activity</h1>
          <div className="ml-auto flex gap-1.5">
            {WINDOWS.map((w) => (
              <button
                key={w.s}
                type="button"
                onClick={() => setWindowS(w.s)}
                className={cn(
                  'focus-ring rounded-full border px-3 py-1 text-[11px] font-medium transition-colors',
                  windowS === w.s
                    ? 'border-home-hairline bg-home-tileHover text-home-ink'
                    : 'border-transparent text-home-muted hover:text-home-ink'
                )}
              >
                {w.label}
              </button>
            ))}
          </div>
        </div>

        {data && data.notes.length > 0 && (
          <p className="mb-3 text-[12px] text-home-muted">{data.notes.join(' ')}</p>
        )}

        <div className="rounded-2xl border border-home-hairline/80 bg-home-tile/[0.88] p-4">
          <svg
            viewBox={`0 0 ${SVG_W} ${svgH}`}
            className="block h-auto w-full"
            preserveAspectRatio="none"
            role="img"
            aria-label="Unified activity timeline"
          >
            {/* hour grid */}
            {hourTicks(t0, windowS, t1).map((t) => (
              <g key={t}>
                <line
                  x1={x(t, t0, t1)}
                  x2={x(t, t0, t1)}
                  y1={0}
                  y2={CHART_H + LANE_GAP + lanesTotal}
                  stroke="currentColor"
                  className="text-home-hairline"
                  strokeWidth={0.6}
                />
                <text
                  x={x(t, t0, t1) + 3}
                  y={CHART_H + LANE_GAP + lanesTotal + 12}
                  fontSize={9}
                  className="fill-home-muted"
                >
                  {new Date(t).toTimeString().slice(0, 5)}
                </text>
              </g>
            ))}
            <SnrArea snr={data?.snr ?? []} threshold={threshold} t0={t0} t1={t1} />
            {LANE_ORDER.map((l, i) => (
              <g key={l.id}>
                <rect
                  x={0}
                  y={laneY(i)}
                  width={SVG_W}
                  height={LANE_H}
                  rx={3}
                  fill="currentColor"
                  className="text-home-hairline"
                  opacity={0.35}
                />
                <text x={4} y={laneY(i) - 2} fontSize={8} className="fill-home-muted">
                  {l.label}
                </text>
              </g>
            ))}
            {data && (
              <>
                <RoomLane predictions={data.predictions} t0={t0} t1={t1} />
                <BodyLane predictions={data.predictions} t0={t0} t1={t1} />
                <AudioLane events={data.events} t0={t0} t1={t1} />
                <DigitalLane data={data} t0={t0} t1={t1} />
              </>
            )}
          </svg>
          <div className="mt-2 flex flex-wrap gap-x-5 gap-y-1 text-[11px] text-home-muted">
            <Legend color="#7C8DB0" label="room signal" />
            <Legend color="#4CAF50" label="room occupied / body" />
            <Legend color={KIND_COLORS.audio} label="audio" />
            <Legend color={KIND_COLORS.digital} label="digital" />
          </div>
        </div>

        {/* Event feed */}
        <div className="mt-5">
          {!data ? (
            <div className="py-12 text-center text-[13px] text-home-muted">Loading activity…</div>
          ) : data.events.length === 0 ? (
            <div className="py-12 text-center text-[13px] text-home-muted">
              Nothing yet. Wear your watch, keep the desktop recording, or walk into the room.
            </div>
          ) : (
            data.events.map((e, i) => <EventRow key={i} event={e} />)
          )}
        </div>
      </div>
    </div>
  )
}

function Legend({ color, label }: { color: string; label: string }): React.JSX.Element {
  return (
    <span className="flex items-center gap-1.5">
      <span className="h-2.5 w-2.5 rounded-[3px]" style={{ backgroundColor: color }} />
      {label}
    </span>
  )
}

function EventRow({ event }: { event: TimelineEvent }): React.JSX.Element {
  const d = new Date(event.ts)
  return (
    <div className="flex items-baseline gap-3 border-b border-home-hairline/50 py-2 last:border-0">
      <span className="w-11 shrink-0 text-[11px] tabular-nums text-home-muted">
        {d.toTimeString().slice(0, 5)}
      </span>
      <span
        className="h-2 w-2 shrink-0 translate-y-[-1px] rounded-full"
        style={{ backgroundColor: KIND_COLORS[event.kind] ?? KIND_COLORS.digital }}
      />
      <span className="min-w-0 flex-1 truncate text-[13px] text-home-ink">
        {event.label}
        {event.detail && <span className="text-home-muted"> · {event.detail}</span>}
      </span>
      <span className="shrink-0 text-[11px] text-home-muted">{event.device}</span>
    </div>
  )
}
