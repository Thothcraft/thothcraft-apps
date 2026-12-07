import { useEffect, useState } from 'react'
import { useLocation } from 'react-router-dom'
import { omiApi } from '../lib/apiClient'
import { PageHeader } from '../components/layout/PageHeader'

// Room layout — top-down SVG rendering of the node-published `room/v1` doc
// (thothcraft-iot room.py): dims in metres, walls as p+s boxes, zones as
// rect|polygon, devices as dots with sensor FOV wedges, furniture + persons.

interface RoomDoc {
  name?: string
  dims?: { w: number; d: number; h: number }
  walls?: { p: number[]; s: number[] }[]
  furniture?: { id: string; type: string; pos: number[]; rot_y: number; dims: number[] }[]
  zones?: { id: string; name: string; rect?: number[]; polygon?: number[][] }[]
  devices?: {
    device_id: string
    device_name?: string
    pos: number[]
    rot_y: number
    mount: string
    sensors?: { type: string; pos: number[]; rot_y: number; fov_deg: number; range_m: number }[]
  }[]
  persons?: { person_id: string; name: string; pos: number[] }[]
}
interface RoomEntry {
  device_id: string
  device_name: string
  online: boolean
  room: RoomDoc
  updated_at: string | null
}

const ZONE_COLORS = ['#38bdf855', '#a78bfa55', '#34d39955', '#fbbf2455', '#f4726b55']
const ZONE_STROKE = ['#38bdf8', '#a78bfa', '#34d399', '#fbbf24', '#f4726b']

export function Room(): React.JSX.Element {
  const { pathname } = useLocation()
  const active = pathname === '/room'
  const [rooms, setRooms] = useState<RoomEntry[]>([])
  const [selected, setSelected] = useState(0)
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)

  useEffect(() => {
    if (!active) return
    let cancelled = false
    const load = async (): Promise<void> => {
      try {
        const { data } = await omiApi.get<{ rooms: RoomEntry[] }>('/v1/rooms')
        if (cancelled) return
        setRooms(data.rooms ?? [])
        setError(null)
      } catch (e) {
        if (!cancelled) setError(e instanceof Error ? e.message : 'Rooms unavailable')
      } finally {
        if (!cancelled) setLoading(false)
      }
    }
    void load()
    const t = setInterval(() => void load(), 20_000)
    return () => {
      cancelled = true
      clearInterval(t)
    }
  }, [active])

  const entry = rooms[selected]
  const doc = entry?.room
  const w = doc?.dims?.w ?? 6
  const d = doc?.dims?.d ?? 4
  const scale = 64 // px per metre

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <PageHeader
        title="Room"
        subtitle={
          entry
            ? `${entry.device_name || entry.device_id} ${entry.online ? '· online' : '· offline'}`
            : 'Radar room layouts'
        }
        actions={
          rooms.length > 1 ? (
            <div className="flex gap-1">
              {rooms.map((r, i) => (
                <button
                  key={r.device_id}
                  onClick={() => setSelected(i)}
                  className={`rounded-md px-2.5 py-1 text-xs ${i === selected ? 'bg-zinc-700 text-zinc-100' : 'text-zinc-400 hover:bg-zinc-800'}`}
                >
                  {r.device_name || r.device_id}
                </button>
              ))}
            </div>
          ) : undefined
        }
      />
      <div className="min-h-0 flex-1 overflow-y-auto p-4">
        {loading && <div className="pt-10 text-center text-sm text-zinc-500">Loading rooms…</div>}
        {error && (
          <div className="rounded-lg border border-red-900/50 bg-red-950/40 p-4 text-sm text-red-300">
            {error}
          </div>
        )}
        {!loading && !error && rooms.length === 0 && (
          <div className="rounded-lg border border-zinc-800 p-6 text-center text-sm text-zinc-500">
            No room layouts published yet — a room node pushes its layout to the brain once
            calibrated.
          </div>
        )}
        {!loading && !error && doc && (
          <div className="inline-block rounded-xl border border-zinc-800 bg-zinc-950 p-4">
            <svg
              width={w * scale + 40}
              height={d * scale + 40}
              viewBox={`${-20} ${-20} ${w * scale + 40} ${d * scale + 40}`}
            >
              {/* floor */}
              <rect
                x={0}
                y={0}
                width={w * scale}
                height={d * scale}
                fill="#18181b"
                stroke="#3f3f46"
              />
              {/* metre grid */}
              {Array.from({ length: Math.floor(w) + 1 }, (_, i) => (
                <line
                  key={`gx${i}`}
                  x1={i * scale}
                  y1={0}
                  x2={i * scale}
                  y2={d * scale}
                  stroke="#27272a"
                  strokeWidth={0.5}
                />
              ))}
              {Array.from({ length: Math.floor(d) + 1 }, (_, i) => (
                <line
                  key={`gy${i}`}
                  x1={0}
                  y1={i * scale}
                  x2={w * scale}
                  y2={i * scale}
                  stroke="#27272a"
                  strokeWidth={0.5}
                />
              ))}
              {/* walls */}
              {(doc.walls ?? []).map((wall, i) => (
                <rect
                  key={`wall${i}`}
                  x={wall.p[0] * scale}
                  y={wall.p[2] * scale}
                  width={Math.max(wall.s[0], 0.06) * scale}
                  height={Math.max(wall.s[2], 0.06) * scale}
                  fill="#52525b"
                />
              ))}
              {/* zones */}
              {(doc.zones ?? []).map((z, i) => {
                const fill = ZONE_COLORS[i % ZONE_COLORS.length]
                const stroke = ZONE_STROKE[i % ZONE_STROKE.length]
                if (z.rect) {
                  const [cx, cz, zw, zd] = z.rect
                  return (
                    <g key={z.id}>
                      <rect
                        x={(cx - zw / 2) * scale}
                        y={(cz - zd / 2) * scale}
                        width={zw * scale}
                        height={zd * scale}
                        fill={fill}
                        stroke={stroke}
                        strokeWidth={1}
                        strokeDasharray="4 3"
                      />
                      <text
                        x={cx * scale}
                        y={cz * scale}
                        fill={stroke}
                        fontSize={11}
                        textAnchor="middle"
                      >
                        {z.name}
                      </text>
                    </g>
                  )
                }
                if (z.polygon) {
                  const pts = z.polygon.map(([x, y]) => `${x * scale},${y * scale}`).join(' ')
                  return (
                    <g key={z.id}>
                      <polygon
                        points={pts}
                        fill={fill}
                        stroke={stroke}
                        strokeWidth={1}
                        strokeDasharray="4 3"
                      />
                      <text
                        x={z.polygon[0][0] * scale}
                        y={z.polygon[0][1] * scale - 4}
                        fill={stroke}
                        fontSize={11}
                      >
                        {z.name}
                      </text>
                    </g>
                  )
                }
                return null
              })}
              {/* furniture */}
              {(doc.furniture ?? []).map((f) => (
                <rect
                  key={f.id}
                  x={(f.pos[0] - f.dims[0] / 2) * scale}
                  y={(f.pos[2] - f.dims[2] / 2) * scale}
                  width={f.dims[0] * scale}
                  height={f.dims[2] * scale}
                  rx={3}
                  fill="#3f3f46"
                  stroke="#52525b"
                  transform={`rotate(${(-f.rot_y * 180) / Math.PI} ${f.pos[0] * scale} ${f.pos[2] * scale})`}
                />
              ))}
              {/* devices + sensor FOV wedges */}
              {(doc.devices ?? []).flatMap((dev) =>
                (
                  dev.sensors ?? [
                    { type: 'radar', pos: [0, 0, 0], rot_y: dev.rot_y, fov_deg: 60, range_m: 6 }
                  ]
                ).map((s, si) => {
                  const cx = (dev.pos[0] + s.pos[0]) * scale
                  const cz = (dev.pos[2] + s.pos[2]) * scale
                  const heading = ((dev.rot_y + s.rot_y) * 180) / Math.PI
                  const half = s.fov_deg / 2
                  const r = s.range_m * scale
                  const a1 = ((heading - half - 90) * Math.PI) / 180
                  const a2 = ((heading + half - 90) * Math.PI) / 180
                  return (
                    <path
                      key={`${dev.device_id}-fov${si}`}
                      d={`M ${cx} ${cz} L ${cx + r * Math.cos(a1)} ${cz + r * Math.sin(a1)} A ${r} ${r} 0 0 1 ${cx + r * Math.cos(a2)} ${cz + r * Math.sin(a2)} Z`}
                      fill="#38bdf812"
                      stroke="#38bdf830"
                    />
                  )
                })
              )}
              {(doc.devices ?? []).map((dev) => (
                <g key={dev.device_id}>
                  <circle
                    cx={dev.pos[0] * scale}
                    cy={dev.pos[2] * scale}
                    r={6}
                    fill="#38bdf8"
                    stroke="#0c4a6e"
                    strokeWidth={2}
                  />
                  <text
                    x={dev.pos[0] * scale + 9}
                    y={dev.pos[2] * scale + 4}
                    fill="#7dd3fc"
                    fontSize={10}
                  >
                    {dev.device_name || dev.device_id}
                  </text>
                </g>
              ))}
              {/* persons */}
              {(doc.persons ?? []).map((p) => (
                <g key={p.person_id}>
                  <circle
                    cx={p.pos[0] * scale}
                    cy={p.pos[2] * scale}
                    r={5}
                    fill="#34d399"
                    stroke="#065f46"
                    strokeWidth={2}
                  />
                  <text
                    x={p.pos[0] * scale + 8}
                    y={p.pos[2] * scale + 4}
                    fill="#6ee7b7"
                    fontSize={10}
                  >
                    {p.name}
                  </text>
                </g>
              ))}
            </svg>
            <div className="mt-2 text-[11px] text-zinc-500">
              {w}m × {d}m{doc.name ? ` — ${doc.name}` : ''}
              {entry.updated_at ? ` · updated ${new Date(entry.updated_at).toLocaleString()}` : ''}
            </div>
          </div>
        )}
      </div>
    </div>
  )
}
