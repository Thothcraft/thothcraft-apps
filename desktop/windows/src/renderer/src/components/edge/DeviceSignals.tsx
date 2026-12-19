import { useNavigate } from 'react-router-dom'
import { listLocalTasks } from '../../lib/localTasks'
import type { Observation } from '../../lib/workspace'
import { useResource } from './useResource'
import { RequestError } from './Workspace'

const signals: Record<string, [string, RegExp][]> = {
  Phone: [
    ['Location', /location|gps/],
    ['Voice', /voice|audio/],
    ['Apps', /digital|app/]
  ],
  Computer: [
    ['Window activity', /digital|screen|app/],
    ['Browser', /browser|page/],
    ['File activity', /file/]
  ],
  Room1: [
    ['Presence', /room|presence|occupancy/],
    ['Radar', /radar/],
    ['Nearby devices', /wireless|bluetooth|ble\b/]
  ],
  Watch: [
    ['Movement', /motion|step|accel/],
    ['Heart rate', /heart|pulse/],
    ['Gestures', /touch|gesture/]
  ],
  PineBuds: [
    ['Gestures', /gesture|touch/],
    ['Speech', /audio|speech|voice/],
    ['Playback', /playback|output/]
  ],
  Necklace: [
    ['Recordings', /audio|mic|recording/],
    ['Transcripts', /speech|transcript/],
    ['Buttons', /button|touch/]
  ],
  Browser: [
    ['Page activity', /browser|page|tab/],
    ['Selections', /selection/],
    ['Actions', /automation|action/]
  ]
}

function BrainQueue(): React.JSX.Element {
  const tasks = useResource('queue', listLocalTasks, true, 15_000)
  const navigate = useNavigate()
  return (
    <section className="tc-panel">
      <h2>Latest runs</h2>
      <RequestError {...tasks} />
      {tasks.data?.length === 0 && <p className="tc-empty">No tasks yet.</p>}
      {tasks.data?.slice(0, 3).map((run) => (
        <button
          key={run.task_id}
          className="tc-line"
          onClick={() => navigate('/agent-tasks?run=' + encodeURIComponent(run.task_id))}
        >
          <span className="tc-grow">{run.prompt}</span>
          <span className="tc-badge" data-state={run.state}>
            {run.state}
          </span>
        </button>
      ))}
    </section>
  )
}

export function DeviceSignals({
  role,
  events
}: {
  role: string
  events: Observation[]
}): React.JSX.Element | null {
  if (role === 'Edge Brain') return <BrainQueue />
  const groups = signals[role]
  if (!groups || !events.length) return null
  const counts = groups.map(([label, pattern]) => {
    const matches = events.filter((e) => pattern.test(e.kind.toLowerCase()))
    return { label, count: matches.length, latest: matches[0] }
  })
  if (counts.every((group) => !group.count)) return null
  return (
    <div className="tc-panel tc-stack">
      <div className="tc-bar">
        <h2>Observations</h2>
        <small>Last hour</small>
      </div>
      <div className="tc-fields">
        {counts.map(({ label, count, latest }) => (
          <div key={label} className="tc-signal" title={latest?.label}>
            <small>{label}</small>
            <strong>{count || '—'}</strong>
            <small>{latest ? new Date(latest.ts).toLocaleTimeString() : 'No events'}</small>
          </div>
        ))}
      </div>
    </div>
  )
}
