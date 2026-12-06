import { useEffect, useMemo, useState } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { fetchActivityTimeline, labelIntervals } from '../../lib/activityTimeline'
import type { ActivityTimelineData } from '../../lib/activityTimeline'

// The resting Hub's unified-activity strip — one compact line (per the
// home-widgets contract) showing the last 3h as four hairline lanes
// (room / body / audio / digital) plus a label of what's happening now.
// Click opens the full /activity page.
//
// It renders NOTHING until data lands (no skeleton claims we can't back) and
// keeps to a fixed 30px row so the hub cluster never reflows when it appears.

const WINDOW_S = 3 * 3600
const W = 980
const LANE_H = 4
const LANE_GAP = 3

const POSTURE_COLORS: Record<string, string> = {
  standing: '#4CAF50',
  walking: '#9CCC65',
  running: '#7CB342',
  sitting: '#FFB74D',
  lying: '#9575CD'
}

function laneY(i: number): number {
  return 6 + i * (LANE_H + LANE_GAP)
}

export function HomeActivityStrip(): React.JSX.Element | null {
  const [data, setData] = useState<ActivityTimelineData | null>(null)
  const navigate = useNavigate()
  const { pathname } = useLocation()

  // Fetch on mount + when Home becomes visible again; refresh each minute.
  useEffect(() => {
    let live = true
    const load = (): void => {
      fetchActivityTimeline(WINDOW_S)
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
    // pathname in deps re-fetches on return-to-home (mounted-but-hidden panels).
  }, [pathname])

  const now = data?.fetchedAt ?? 0
  const t0 = now - WINDOW_S * 1000
  const x = (ms: number): number => Math.max(0, Math.min(1, (ms - t0) / (WINDOW_S * 1000))) * W

  const current = useMemo(() => {
    if (!data) return null
    const room = labelIntervals(data.predictions, 'presence', now).filter(
      (i) => i.label === 'occupied'
    )
    const body = labelIntervals(data.predictions, 'activity', now)
    const nowRoom = room.length && room[room.length - 1].end >= now
    const nowBody = body.length ? body[body.length - 1].label : null
    const app = [...data.frames].reverse().find((f) => f.ts >= now - 90_000)?.app ?? null
    const parts: string[] = []
    if (nowRoom) parts.push('room occupied')
    if (nowBody && nowBody !== 'other' && nowBody !== 'EMPTY') parts.push(nowBody)
    if (app) parts.push(`on ${app}`)
    return parts.length ? parts.join(' · ') : 'quiet now'
  }, [data, now])

  if (!data) return null
  const occupied = labelIntervals(data.predictions, 'presence', now).filter(
    (i) => i.label === 'occupied'
  )
  const body = labelIntervals(data.predictions, 'activity', now).filter(
    (i) => i.label !== 'other' && i.label !== 'EMPTY'
  )
  const audio = data.events.filter((e) => e.kind === 'audio' && e.ts >= t0)
  const digital = data.frames
  const svgH = 6 + 4 * LANE_H + 3 * LANE_GAP

  return (
    <button
      type="button"
      onClick={() => navigate('/activity')}
      className="focus-ring flex h-[30px] w-full shrink-0 items-center gap-3 rounded-full border border-home-hairline/70 bg-home-tile/[0.5] px-3 transition-colors duration-150 hover:bg-home-tileHover"
      data-testid="home-activity-strip"
      title="Unified activity — screenshots, apps, audio, watch, room"
    >
      <svg
        viewBox={`0 0 ${W} ${svgH}`}
        preserveAspectRatio="none"
        className="h-[22px] min-w-0 flex-1"
      >
        {/* lane guides */}
        {[0, 1, 2, 3].map((i) => (
          <rect
            key={i}
            x={0}
            y={laneY(i)}
            width={W}
            height={LANE_H}
            rx={2}
            fill="currentColor"
            className="text-home-hairline"
            opacity={0.4}
          />
        ))}
        {/* room occupied */}
        {occupied.map((i, k) => (
          <rect
            key={`r${k}`}
            x={x(Math.max(i.start, t0))}
            y={laneY(0)}
            width={Math.max(1, x(i.end) - x(Math.max(i.start, t0)))}
            height={LANE_H}
            rx={2}
            fill="#4CAF50"
            opacity={0.8}
          />
        ))}
        {/* body posture */}
        {body.map((i, k) => (
          <rect
            key={`b${k}`}
            x={x(Math.max(i.start, t0))}
            y={laneY(1)}
            width={Math.max(1, x(i.end) - x(Math.max(i.start, t0)))}
            height={LANE_H}
            rx={2}
            fill={POSTURE_COLORS[i.label] ?? '#8A8474'}
            opacity={0.8}
          />
        ))}
        {/* audio */}
        {audio.map((e, k) => (
          <rect
            key={`a${k}`}
            x={x(e.ts)}
            y={laneY(2)}
            width={Math.max(2, e.durationS ? x(e.ts + e.durationS * 1000) - x(e.ts) : 2)}
            height={LANE_H}
            rx={2}
            fill="#FF7043"
            opacity={0.85}
          />
        ))}
        {/* digital (screenshots density) */}
        {digital.map((f, k) => (
          <rect
            key={`d${k}`}
            x={x(f.ts)}
            y={laneY(3)}
            width={2}
            height={LANE_H}
            rx={1}
            fill="#7C8DB0"
            opacity={0.7}
          />
        ))}
      </svg>
      <span className="shrink-0 truncate text-[11px] font-medium text-home-secondary">
        {current ?? '—'}
      </span>
    </button>
  )
}
