import { Connections } from './Connections'
import { ThothSettings } from './ThothPresence'
import { useState, useSyncExternalStore } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { CalendarDays, FolderOpen, MonitorSmartphone, Moon, Radar } from 'lucide-react'
import { getTheme, setTheme } from '../../lib/theme'
import { onPreferencesChange } from '../../lib/preferences'
import { omiApi } from '../../lib/apiClient'
import { SettingRow } from '../settings/SettingRow'
import { RequestError } from './Workspace'
import { useResource } from './useResource'

interface ReportConfig {
  interval_minutes: number
  fields: string[]
  catalog: Record<string, string>
}

const configPath = '/v1/local/timeline/report-config'

async function fetchConfig(): Promise<ReportConfig> {
  return (await omiApi.get<ReportConfig>(configPath)).data
}

function ReportEditor({ initial }: { initial: ReportConfig }): React.JSX.Element {
  const [draft, setDraft] = useState(initial)
  const [saving, setSaving] = useState(false)
  const [message, setMessage] = useState('')
  const change = (patch: Partial<ReportConfig>): void => {
    setDraft({ ...draft, ...patch })
    setMessage('')
  }
  const save = async (): Promise<void> => {
    setSaving(true)
    setMessage('')
    try {
      const { data } = await omiApi.put<ReportConfig>(configPath, {
        interval_minutes: draft.interval_minutes,
        fields: draft.fields
      })
      setDraft(data)
      setMessage('Saved on Edge Brain.')
    } catch {
      setMessage('Save failed. Check timeline write access and try again.')
    } finally {
      setSaving(false)
    }
  }
  const fields = { ...draft.catalog, insights: 'Connections between context sources' }
  return (
    <fieldset className="tc-stack" disabled={saving}>
      <label className="tc-row">
        Generate a report every
        <select
          className="tc-input"
          value={draft.interval_minutes}
          onChange={(e) => change({ interval_minutes: Number(e.target.value) })}
        >
          {[10, 15, 30, 60, 360, 720, 1440].map((minutes) => (
            <option key={minutes} value={minutes}>
              {minutes < 60 ? minutes + ' min' : minutes / 60 + ' h'}
            </option>
          ))}
        </select>
      </label>
      <div className="tc-fields">
        {Object.entries(fields).map(([key, label]) => (
          <label key={key} title={label} className="tc-row capitalize">
            <input
              type="checkbox"
              checked={draft.fields.includes(key)}
              onChange={(e) =>
                change({
                  fields: e.target.checked
                    ? [...draft.fields, key]
                    : draft.fields.filter((f) => f !== key)
                })
              }
            />
            {key.replaceAll('_', ' ')}
          </label>
        ))}
      </div>
      <div className="tc-row">
        <button className="tc-btn primary" disabled={!draft.fields.length} onClick={save}>
          {saving ? 'Saving…' : 'Save report settings'}
        </button>
        <span className="tc-sub" role="status">
          {draft.fields.length ? message : 'Choose at least one field.'}
        </span>
      </div>
    </fieldset>
  )
}

export function EdgeSettings(): React.JSX.Element {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const theme = useSyncExternalStore(onPreferencesChange, getTheme)
  const config = useResource('report', fetchConfig, pathname === '/settings')
  return (
    <div className="tc-settings">
      <SettingRow
        title="Integrations"
        keywords="google microsoft github overleaf obsidian accounts"
      >
        <Connections />
      </SettingRow>
      <SettingRow
        title="Thoth"
        keywords="persona preferences memory autonomy interests voice proactivity"
      >
        <ThothSettings />
      </SettingRow>
      <SettingRow
        icon={Moon}
        title="Desktop appearance"
        keywords="light dark night day theme"
        subtitle="Apply the same theme to the desktop and floating bar."
        control={
          <div className="tc-segment">
            <button aria-pressed={theme === 'day'} onClick={() => setTheme('day')}>
              Day
            </button>
            <button aria-pressed={theme === 'night'} onClick={() => setTheme('night')}>
              Night
            </button>
          </div>
        }
      />
      <SettingRow
        icon={CalendarDays}
        title="Edge Brain reports"
        keywords="timeline interval summary location system insights physical audio wireless digital files"
        subtitle="Choose what Thoth summarizes on the timeline. Recording and capture permissions are separate."
      >
        <RequestError error={config.error} retry={config.retry} />
        {config.data ? (
          <ReportEditor key={JSON.stringify(config.data)} initial={config.data} />
        ) : (
          !config.error && <p className="tc-sub">Loading report settings…</p>
        )}
      </SettingRow>
      <SettingRow
        icon={MonitorSmartphone}
        title="Devices and wearables"
        keywords="PineBuds watch necklace phone Bluetooth gateway"
        subtitle="Link Room1 and manage paired wearables."
        control={
          <button className="tc-btn" onClick={() => navigate('/devices')}>
            Manage
          </button>
        }
      />
      <SettingRow
        icon={Radar}
        title="Room1"
        subtitle="Open the room map and review sensor context."
        control={
          <button className="tc-btn" onClick={() => navigate('/room')}>
            Room map
          </button>
        }
      />
      <SettingRow
        icon={FolderOpen}
        title="Shared devices"
        subtitle="Browse folders published to Edge Brain."
        control={
          <button className="tc-btn" onClick={() => navigate('/files')}>
            Files
          </button>
        }
      />
    </div>
  )
}
