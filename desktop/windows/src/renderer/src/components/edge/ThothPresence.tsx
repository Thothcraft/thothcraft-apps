import { useState } from 'react'
import { useThoth, savePersona, thothEnabled, type Persona } from '../../lib/thoth'

export function ThothPresence(): React.JSX.Element | null {
  const state = useThoth()
  if (!thothEnabled) return null
  const presence = state?.presence ?? 'disconnected'
  return (
    <button
      type="button"
      className="tc-btn"
      onClick={() => window.omi.thothTrayOpen()}
      aria-label="Open Thoth quick panel"
    >
      <span aria-hidden="true">◈</span> {state?.persona.name || 'Thoth'} · {presence}
    </button>
  )
}

function Editor({ initial }: { initial: Persona }): React.JSX.Element {
  const [draft, set] = useState(initial)
  const [status, report] = useState('')
  const change = (patch: Partial<Persona>): void => {
    set({ ...draft, ...patch })
    report('')
  }
  const save = async (): Promise<void> => {
    report('Saving…')
    try {
      set(
        await savePersona({
          ...draft,
          interests: draft.interests.map((x) => x.trim()).filter(Boolean),
          preferences: draft.preferences.map((x) => x.trim()).filter(Boolean)
        })
      )
      report('Saved on Edge Brain')
    } catch {
      report('Save failed. Check access and field values.')
    }
  }
  return (
    <details className="tc-panel">
      <summary>Thoth persona and permissions</summary>
      <fieldset className="tc-stack" disabled={status === 'Saving…'}>
        {(['name', 'voice', 'style'] as const).map((key) => (
          <label key={key} className="tc-stack capitalize">
            {key}
            <input
              className="tc-input"
              value={draft[key]}
              onChange={(e) => change({ [key]: e.target.value })}
            />
          </label>
        ))}
        {(['preferences', 'interests'] as const).map((key) => (
          <label key={key} className="tc-stack">
            {key} · One per line
            <textarea
              className="tc-input"
              value={draft[key].join('\n')}
              onChange={(e) => change({ [key]: e.target.value.split('\n') })}
            />
          </label>
        ))}
        <label>
          Proactivity{' '}
          <select
            className="tc-input"
            value={draft.proactivity}
            onChange={(e) => change({ proactivity: e.target.value as Persona['proactivity'] })}
          >
            {['off', 'important', 'regular'].map((m) => (
              <option key={m}>{m}</option>
            ))}
          </select>
        </label>
        <label>
          Notify{' '}
          <select
            className="tc-input"
            value={draft.notify}
            onChange={(e) => change({ notify: e.target.value as Persona['notify'] })}
          >
            {['none', 'active', 'desktop', 'mobile', 'browser'].map((m) => (
              <option key={m}>{m}</option>
            ))}
          </select>
        </label>
        {(['memory_read', 'memory_write', 'interruption'] as const).map((key) => (
          <label key={key}>
            <input
              type="checkbox"
              checked={draft[key]}
              onChange={(e) => change({ [key]: e.target.checked })}
            />{' '}
            {key.replace('_', ' ')}
          </label>
        ))}
        <small>Automatic read-only work</small>
        {['timeline', 'interests', 'files', 'embeddings'].map((name) => (
          <label key={name}>
            <input
              type="checkbox"
              checked={draft.autonomy.includes(name)}
              onChange={(e) =>
                change({
                  autonomy: e.target.checked
                    ? [...draft.autonomy, name]
                    : draft.autonomy.filter((p) => p !== name)
                })
              }
            />{' '}
            {name}
          </label>
        ))}
        <button className="tc-btn primary" onClick={save}>
          Save persona
        </button>
        <small role="status">{status}</small>
      </fieldset>
    </details>
  )
}

export function ThothSettings(): React.JSX.Element {
  const state = useThoth()
  return state ? (
    <Editor key={JSON.stringify(state.persona)} initial={state.persona} />
  ) : (
    <small>Thoth disconnected</small>
  )
}
