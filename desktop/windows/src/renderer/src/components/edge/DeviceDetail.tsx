import { useNavigate } from 'react-router-dom'
import {
  ArrowUpRight,
  AudioLines,
  Bluetooth,
  Brain,
  Cable,
  Headphones,
  Monitor,
  Puzzle,
  Radar,
  RefreshCw,
  Smartphone,
  Watch,
  type LucideIcon
} from 'lucide-react'
import { getPresence } from '../../lib/presence'
import { omiApi } from '../../lib/apiClient'
import { requestSettingsTab } from '../../lib/settingsNav'
import type { SettingsTabId } from '../settings/tabs'
import { deviceRole, laneFor, type TimelineData } from '../../lib/workspace'
import { Workspace, RequestError } from './Workspace'
import { DeviceSignals } from './DeviceSignals'
import { useResource } from './useResource'

const profiles: Record<string, { Icon: LucideIcon; heading: string; filter: RegExp }> = {
  'Edge Brain': { Icon: Brain, heading: 'Inference and jobs', filter: /task|agent|system|report/ },
  Room1: { Icon: Radar, heading: 'Room activity', filter: /room|physical|radar|motion|presence/ },
  PineBuds: {
    Icon: Headphones,
    heading: 'Voice and gestures',
    filter: /touch|gesture|audio|voice|speech/
  },
  Watch: { Icon: Watch, heading: 'Motion and samples', filter: /watch|sensor|motion|heart|step/ },
  Necklace: {
    Icon: AudioLines,
    heading: 'Audio and transcripts',
    filter: /mic|audio|voice|speech|transcript/
  },
  Browser: { Icon: Puzzle, heading: 'Page activity', filter: /browser|page|tab|digital/ },
  Phone: {
    Icon: Smartphone,
    heading: 'Location and voice',
    filter: /location|gps|audio|voice|mobile/
  },
  Computer: { Icon: Monitor, heading: 'Apps and files', filter: /file|app|digital|screen|browser/ },
  Sensor: { Icon: Cable, heading: 'Sensor events', filter: /./ }
}

async function recentActivity(): Promise<TimelineData> {
  const result = await omiApi.get<TimelineData>('/v1/local/timeline', { params: { minutes: 60 } })
  return result.data
}

export function DeviceDetail({ name, id }: { name: string; id: string | null }): React.JSX.Element {
  const navigate = useNavigate()
  const fleet = useResource('fleet', getPresence, true, 30_000)
  const recent = useResource('observations', recentActivity, true, 30_000)
  const device = fleet.data?.find((d) => (id ? d.id === id : d.name === name))
  const role = deviceRole(name, device?.platform, device?.kind)
  const profile = profiles[role]
  const events = (recent.data?.minutes ?? [])
    .flatMap((minute) => minute.observations ?? [])
    .filter(
      (event) => event.device.toLowerCase() === name.toLowerCase() && event.kind !== 'note.pin'
    )
    .sort((a, b) => Date.parse(b.ts) - Date.parse(a.ts))
  const relevant = events.filter((event) => profile.filter.test(event.kind.toLowerCase()))
  const settings = (tab: SettingsTabId): void => {
    requestSettingsTab(tab)
    navigate('/settings')
  }
  return (
    <Workspace title={name}>
      <RequestError {...fleet} />
      {!fleet.data && !fleet.error && <p className="tc-empty">Checking device…</p>}
      {fleet.data && !device && (
        <p className="tc-alert">This device is no longer in the inventory.</p>
      )}
      <div className="tc-split">
        <section className="tc-stack">
          <div className="tc-panel tc-stack">
            <div className="tc-row">
              <div className="tc-emblem">
                <profile.Icon size={34} strokeWidth={1.6} />
              </div>
              <div className="tc-grow">
                <h2>{role === name ? 'Connection' : role}</h2>
                <span className={device?.online ? 'tc-ok' : 'tc-sub'}>
                  {!device
                    ? 'Status unknown'
                    : device.observedOnly
                      ? 'Recently seen · reachability unknown'
                      : device.online
                        ? 'Online'
                        : 'Offline'}
                </span>
              </div>
              <button
                className="tc-btn"
                aria-label="Refresh device"
                onClick={() => {
                  fleet.retry()
                  recent.retry()
                }}
              >
                <RefreshCw size={15} />
              </button>
            </div>
            {device?.activity && <p>{device.activity}</p>}
            {device?.lastSeen && (
              <small>Last seen · {new Date(device.lastSeen).toLocaleString()}</small>
            )}
            {device?.platform && (
              <small>
                {device.platform} {device.software_version}
              </small>
            )}
            {device?.via && <small>Gateway · {device.via}</small>}
            {!!device?.capabilities?.length && (
              <div className="tc-row">
                {device.capabilities.map((cap) => (
                  <span className="tc-badge" key={cap}>
                    {cap}
                  </span>
                ))}
              </div>
            )}
          </div>
          <div className="tc-panel tc-stack">
            <h2>Actions</h2>
            {device?.endpoint && (
              <button
                className="tc-btn primary"
                onClick={() => navigate('/files?endpoint=' + encodeURIComponent(device.endpoint!))}
              >
                Browse shared files <ArrowUpRight size={14} />
              </button>
            )}
            {role === 'Edge Brain' && (
              <>
                <button className="tc-btn primary" onClick={() => navigate('/agent-tasks')}>
                  Manage agent runs
                </button>
                <button className="tc-btn" onClick={() => settings('memories')}>
                  Review memory
                </button>
              </>
            )}
            {role === 'Room1' && (
              <button className="tc-btn primary" onClick={() => navigate('/room')}>
                Open room map
              </button>
            )}
            {['PineBuds', 'Phone', 'Necklace'].includes(role) && (
              <button className="tc-btn" onClick={() => settings('transcription')}>
                Voice and transcription
              </button>
            )}
            {['Computer', 'Browser', 'Phone'].includes(role) && (
              <button className="tc-btn" onClick={() => settings('privacy')}>
                Review capture privacy
              </button>
            )}
            <button className="tc-btn" onClick={() => navigate('/devices')}>
              <Bluetooth size={14} />
              Room1 and pairing
            </button>
            <button
              className="tc-btn"
              onClick={() => navigate('/timeline?device=' + encodeURIComponent(name))}
            >
              Open device timeline
            </button>
          </div>
        </section>
        <section className="tc-stack">
          {device && <DeviceSignals role={role} events={events} />}
          {!!device?.sensors?.length && (
            <div className="tc-panel">
              <h2>Reported sensors</h2>
              {device.sensors.map((s) => (
                <div className="tc-bar tc-item" key={s.id}>
                  <div>
                    {s.type} <small>{s.id}</small>
                  </div>
                  <small>
                    {s.sample_rate ? s.sample_rate + ' Hz · ' : ''}
                    {s.online === undefined ? 'Unknown' : s.online ? 'Online' : 'Offline'}
                  </small>
                </div>
              ))}
            </div>
          )}
          <div className="tc-panel">
            <div className="tc-bar">
              <h2>{relevant.length ? profile.heading : 'Recent activity'}</h2>
              <small>Last hour</small>
            </div>
            <RequestError {...recent} />
            {!recent.data && !recent.error && <p className="tc-empty">Loading activity…</p>}
            {recent.data && !events.length && (
              <p className="tc-empty">No observations in the last hour.</p>
            )}
            {(relevant.length ? relevant : events).slice(0, 12).map((event) => (
              <div className="tc-item" key={event.id}>
                <small>
                  {new Date(event.ts).toLocaleTimeString()} · {laneFor(event.kind)} · {event.kind}
                </small>
                <div>{event.label}</div>
                {event.detail && (
                  <details>
                    <summary>Details</summary>
                    <p>{event.detail}</p>
                  </details>
                )}
              </div>
            ))}
            {recent.data?.truncated && (
              <small>Only the most recent observations are available.</small>
            )}
          </div>
        </section>
      </div>
    </Workspace>
  )
}
