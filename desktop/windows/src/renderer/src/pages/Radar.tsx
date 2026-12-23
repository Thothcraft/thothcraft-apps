import { useEffect, useState, useRef } from 'react'
import { roomLocation, type Room1Config } from '../lib/room1'
import { omiApi } from '../lib/apiClient'

export function Radar({ cfg }: { cfg: Room1Config }) {
  const [values, setValues] = useState(['Room1', '4', '4', '0', '0', '1.4', '0', '', ''])
  const [data, setData] = useState<Awaited<ReturnType<typeof roomLocation>>>()
  const [error, setError] = useState('')
  const [relay, setRelay] = useState('off')
  const sent = useRef('')
  const active = useRef(false)
  useEffect(() => {
    let closed = false,
      busy = false
    const poll = async () => {
      if (busy) return
      busy = true
      try {
        const snapshot = await roomLocation(cfg, { op: 'live' })
        if (!closed) setData(snapshot)
      } catch (e) {
        if (!closed) setError(String(e))
      } finally {
        busy = false
      }
    }
    const timer = setInterval(poll, 200)
    const off = window.roomRelay.listen(async (signal) => {
      if (signal !== 'wake') {
        setRelay(signal)
        return
      }
      if (!active.current) return
      try {
        const { event } = await roomLocation(cfg, { op: 'live' })
        if (!event || closed || !active.current || event.id === sent.current) return
        await omiApi.post('/v1/local/timeline/observations', { observations: [event] })
        sent.current = event.id
        setRelay('delivered')
      } catch (e) {
        setError(String(e))
      }
    })
    return () => {
      closed = true
      clearInterval(timer)
      off()
      active.current = false
      void window.roomRelay.set(false)
    }
  }, [cfg])
  async function run(op: string) {
    const body =
      op === 'configure'
        ? {
            room_id: values[0],
            dimensions_m: values.slice(1, 3).map(Number),
            pose: [...values.slice(3, 7).map(Number), 0, 0]
          }
        : { point: values.slice(7).map(Number) }
    if (['mark', 'validate'].includes(op) && values.slice(7).some((v) => !v.trim())) {
      setError('Enter both point coordinates')
      return
    }
    try {
      setData(await roomLocation(cfg, { op, ...body }))
      setError('')
    } catch (e) {
      setError(String(e))
    }
  }
  const dims = data?.dimensions_m
  return (
    <div className="rounded-xl border border-white/10 p-4 text-sm text-white">
      <h3>
        Radar position · {data?.status} · {data?.marks ?? 0} points
      </h3>
      {dims && (
        <svg className="my-2 h-48 w-full bg-white/5" viewBox={`0 0 ${dims[0]} ${dims[1]}`}>
          {data?.tracks.map((t) => (
            <circle key={t.id} cx={t.x} cy={dims[1] - t.y} r=".09" fill="#5eead4" />
          ))}
        </svg>
      )}
      <div className="grid grid-cols-3 gap-2">
        {[
          'Room',
          'Width (m)',
          'Depth (m)',
          'Radar X',
          'Radar Y',
          'Height',
          'Yaw °',
          'Point X',
          'Point Y'
        ].map((name, i) => (
          <label key={name}>
            {name}
            <input
              className="block w-full bg-white/10 p-1"
              value={values[i]}
              onChange={(e) => setValues(values.map((v, j) => (i === j ? e.target.value : v)))}
            />
          </label>
        ))}
      </div>
      {Object.entries({
        configure: 'Save and reset',
        background: 'Empty room',
        mark: 'Mark point',
        fit: 'Fit',
        validate: 'Validate stationary point'
      }).map(([op, label]) => (
        <button key={op} className="mr-2 mt-3 rounded bg-white/10 p-2" onClick={() => void run(op)}>
          {label}
        </button>
      ))}
      <button
        className="mt-3 p-2"
        onClick={async () => {
          active.current = !active.current
          const ok = await window.roomRelay.set(active.current)
          setRelay(!ok ? 'Linux only' : active.current ? 'starting' : 'off')
        }}
      >
        Brain relay · {relay}
      </button>
      <p>{error}</p>
      {data?.metrics && <p>{JSON.stringify(data.metrics)}</p>}
    </div>
  )
}
