import { useCallback, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { createThothTask, listThothTasks } from '../../lib/thothTasks'
import { useResource } from './useResource'
import { useThoth, savePersona, thothEnabled, askThoth, type Persona } from '../../lib/thoth'

const tone: Record<string, string> = {
  available: 'bg-emerald-500',
  reasoning: 'bg-violet-500 animate-pulse',
  starting: 'bg-violet-400 animate-pulse',
  degraded: 'bg-amber-500'
}

export function ThothPresence(): React.JSX.Element | null {
  const data = useThoth()
  const [open, setOpen] = useState(false)
  const [text, setText] = useState('')
  const [asTask, setAsTask] = useState(false)
  const [note, setNote] = useState('')
  const navigate = useNavigate()
  const loadTasks = useCallback(() => listThothTasks(), [])
  const graphs = useResource('thoth-dot-tasks', loadTasks, thothEnabled && open, 4000)
  if (!thothEnabled) return null
  const presence = data?.presence ?? 'disconnected'
  const finding = data?.working_context.recent_findings[0]
  const active = (data?.runs ?? []).filter((r) => r.status === 'running' || r.status === 'queued').length
  const pending = data?.turns.some((t) => t.status === 'queued' || t.status === 'streaming')
  const submit = async (): Promise<void> => {
    const value = text.trim()
    if (!value) return
    setText('')
    try {
      if (asTask) {
        setNote('Planning…')
        const task = await createThothTask({ text: value })
        setNote('Started: ' + task.title)
        graphs.retry()
      } else {
        await askThoth(value)
        setNote('')
      }
    } catch {
      setNote('Edge Brain did not accept that. Check the connection.')
      setText(value)
    }
  }
  return (
    <div className="relative mb-2">
      <button
        type="button"
        className="flex items-center gap-2 rounded-full px-1 py-0.5 text-xs text-text-secondary hover:text-text-primary"
        aria-expanded={open}
        aria-label={'Thoth ' + presence}
        onClick={() => setOpen(!open)}
      >
        <span className={'inline-block h-3 w-3 rounded-full ' + (tone[presence] ?? 'bg-zinc-400')} />
        <strong>{data?.persona.name || 'Thoth'}</strong> · {presence} · Edge Brain
        {!!active && ' · ' + active + ' active'}
      </button>
      {!open && finding && <p className="mt-1 line-clamp-2 text-xs text-text-secondary" title={finding}>{finding}</p>}
      {open && (
        <div role="dialog" aria-label="Thoth" className="tc-panel absolute left-0 z-50 mt-2 flex max-h-[70vh] w-[28rem] flex-col gap-2 shadow-xl">
          <div className="flex-1 space-y-3 overflow-y-auto pr-1 text-sm">
            {(data?.turns ?? []).slice(-12).map((t) => (
              <div key={t.turn_id} className="space-y-1">
                {t.question && <p className="ml-auto w-fit max-w-[85%] rounded-2xl bg-bg-tertiary px-3 py-1.5">{t.question}</p>}
                {t.answer
                  ? <p className="max-w-[95%] whitespace-pre-wrap">{t.answer}</p>
                  : t.status !== 'done' && <p className="text-text-tertiary">{t.status === 'error' ? 'Model unavailable' : 'Thinking…'}</p>}
              </div>
            ))}
            {(graphs.data?.length ?? 0) > 0 && (
              <ul className="space-y-1 border-t border-white/10 pt-2 text-xs">
                {graphs.data!.slice(0, 5).map((t) => {
                  const ask = t.steps.find((x) => x.status === 'waiting')
                  const step = t.steps.find((x) => x.status === 'running')
                  return (
                    <li key={t.id}>
                      <button type="button" className="flex w-full justify-between gap-2 text-left hover:underline"
                        onClick={() => { setOpen(false); navigate('/agent-tasks') }}>
                        <span className="truncate">{t.title}</span>
                        <span className={'shrink-0 ' + (ask ? 'text-amber-500' : 'text-text-tertiary')}>
                          {ask ? 'needs you' : t.status} · {t.progress.done}/{t.progress.total}
                        </span>
                      </button>
                      {step?.progress && <small className="block truncate text-text-tertiary">{step.progress}</small>}
                    </li>
                  )
                })}
              </ul>
            )}
          </div>
          <div className="flex items-end gap-2">
            <textarea
              className="tc-input min-h-[2.5rem] flex-1 resize-none"
              placeholder={asTask ? 'Describe a task for Thoth…' : 'Talk to Thoth…'}
              value={text}
              onChange={(e) => setText(e.target.value)}
              onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); void submit() } }}
            />
            <button type="button" className="tc-btn primary" disabled={!text.trim() || (!asTask && pending)} onClick={() => void submit()}>
              Send
            </button>
          </div>
          <label className="flex items-center gap-2 text-xs text-text-secondary">
            <input type="checkbox" checked={asTask} onChange={(e) => setAsTask(e.target.checked)} /> Run as task on Edge Brain
            {note && <span role="status" className="ml-auto">{note}</span>}
          </label>
        </div>
      )}
    </div>
  )
}

function Editor({ initial }: { initial: Persona }): React.JSX.Element {
  const [draft, set] = useState(initial)
  const [status, report] = useState('')
  const change = (patch: Partial<Persona>): void => { set({ ...draft, ...patch }); report('') }
  const save = async (): Promise<void> => {
    report('Saving…')
    try {
      set(await savePersona({ ...draft, interests: draft.interests.map((x) => x.trim()).filter(Boolean),
        preferences: draft.preferences.map((x) => x.trim()).filter(Boolean) }))
      report('Saved on Edge Brain')
    } catch { report('Save failed. Check access and field values.') }
  }
  return <details className="tc-panel">
    <summary>Thoth persona and permissions</summary>
    <fieldset className="tc-stack" disabled={status === 'Saving…'}>
      {(['name','voice','style'] as const).map((key) =>
        <label key={key} className="tc-stack capitalize">{key}
          <input className="tc-input" value={draft[key]} onChange={(e) => change({[key]: e.target.value})}/>
        </label>)}
      {(['preferences','interests'] as const).map((key) =>
        <label key={key} className="tc-stack">{key} · One per line
          <textarea className="tc-input" value={draft[key].join('\n')} onChange={(e) => change({[key]:e.target.value.split('\n')})} />
        </label>)}
      <label>Proactivity <select className="tc-input" value={draft.proactivity} onChange={(e) =>
        change({proactivity:e.target.value as Persona['proactivity']})}>
        {['off','important','regular'].map((m) => <option key={m}>{m}</option>)}
      </select></label>
      <label>Notify <select className="tc-input" value={draft.notify} onChange={(e) =>
        change({notify:e.target.value as Persona['notify']})}>
        {['none','active','desktop','mobile','browser'].map((m) => <option key={m}>{m}</option>)}
      </select></label>
      {(['memory_read','memory_write','interruption'] as const).map((key) =>
        <label key={key}><input type="checkbox" checked={draft[key]} onChange={(e) =>
          change({[key]:e.target.checked})}/> {key.replace('_',' ')}</label>)}
      <small>Automatic read-only work</small>
      {['timeline','interests','files','embeddings'].map((name) =>
        <label key={name}><input type="checkbox" checked={draft.autonomy.includes(name)} onChange={(e) =>
          change({autonomy:e.target.checked ? [...draft.autonomy,name] : draft.autonomy.filter((p)=>p!==name)})}/> {name}</label>)}
      <button className="tc-btn primary" onClick={save}>Save persona</button><small role="status">{status}</small>
    </fieldset>
  </details>
}

export function ThothSettings(): React.JSX.Element {
  const state = useThoth()
  return state ? <Editor key={JSON.stringify(state.persona)} initial={state.persona} /> : <small>Thoth disconnected</small>
}
