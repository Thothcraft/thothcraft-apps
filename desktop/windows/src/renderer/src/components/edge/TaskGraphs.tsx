import { useEffect, useState } from 'react'
import { ArrowUpRight, Check, Pause, Play, RotateCcw, Send, Square, X } from 'lucide-react'
import {
  connectGoogleDrive,
  controlThothTask,
  googleStatus,
  layers,
  type ControlAction,
  type TaskStep,
  type ThothTask
} from '../../lib/thothTasks'

const tone: Record<string, string> = {
  done: 'border-emerald-500/60 bg-emerald-500/10',
  running: 'border-violet-500/70 bg-violet-500/10 animate-pulse',
  waiting: 'border-amber-500/70 bg-amber-500/10',
  failed: 'border-red-500/70 bg-red-500/10',
  cancelled: 'border-zinc-500/40 opacity-60',
  pending: 'border-zinc-500/30'
}

function useGoogle(): { account: string | null; connect: () => Promise<void>; busy: boolean; error: string } {
  const [account, setAccount] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => {
    void googleStatus().then((g) => setAccount(g.account)).catch(() => {})
  }, [])
  const connect = async (): Promise<void> => {
    setBusy(true)
    setError('')
    try {
      setAccount(await connectGoogleDrive())
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Google sign-in failed')
    } finally {
      setBusy(false)
    }
  }
  return { account, connect, busy, error }
}

function StepNode({ step }: { step: TaskStep }): React.JSX.Element {
  return (
    <div className={'min-w-[11rem] max-w-[16rem] rounded-xl border px-3 py-2 text-xs ' + (tone[step.status] ?? '')} title={step.output || step.title}>
      <div className="flex items-center justify-between gap-2">
        <strong className="truncate">{step.title}</strong>
        <span className="tc-badge" data-state={step.status}>{step.status}</span>
      </div>
      <small className="block opacity-70">{step.grp ? step.grp + ' · ' : ''}{step.kind}</small>
      {step.status === 'running' && step.progress && <small className="block truncate">{step.progress}</small>}
      {step.verified && <small className="block text-emerald-600 line-clamp-2">✓ {step.verified}</small>}
      {step.status === 'failed' && step.output && <small className="block text-red-500 line-clamp-3">{step.output.split('\n').slice(-2).join(' ')}</small>}
    </div>
  )
}

function Waiting({ task, step, act, google }: {
  task: ThothTask
  step: TaskStep
  act: (a: ControlAction, extra?: { text?: string; step?: string; approve?: boolean }) => Promise<void>
  google: ReturnType<typeof useGoogle>
}): React.JSX.Element {
  const [text, setText] = useState('')
  const gate = step.kind === 'approve'
  return (
    <div className="rounded-xl border border-amber-500/60 bg-amber-500/10 p-3 text-sm" role="alert">
      <p className="whitespace-pre-wrap"><strong>{task.title} needs you:</strong> {step.ask}</p>
      {step.kind === 'integration' ? (
        <div className="tc-row mt-2">
          <button className="tc-btn primary" disabled={google.busy} onClick={() => void google.connect()}>
            {google.busy ? 'Waiting for Google…' : 'Connect Google Drive'}
          </button>
          {google.error && <small className="tc-alert">{google.error}</small>}
        </div>
      ) : (
        <div className="tc-row mt-2">
          <input className="tc-input tc-grow" value={text} onChange={(e) => setText(e.target.value)}
            placeholder={gate ? 'Optional note' : 'Your answer, key or instruction'} />
          {gate ? (
            <>
              <button className="tc-btn primary" onClick={() => void act('approve', { step: step.id, text, approve: true })}><Check size={14} /> Approve</button>
              <button className="tc-btn" onClick={() => void act('approve', { step: step.id, text, approve: false })}><X size={14} /> Reject</button>
            </>
          ) : (
            <button className="tc-btn primary" disabled={!text.trim()} onClick={() => void act('answer', { step: step.id, text })}><Send size={14} /> Answer</button>
          )}
        </div>
      )}
    </div>
  )
}

function TaskCard({ task, refresh, google, onOpenRun }: {
  task: ThothTask
  refresh: () => void
  google: ReturnType<typeof useGoogle>
  onOpenRun: (id: string) => void
}): React.JSX.Element {
  const [note, setNote] = useState('')
  const [error, setError] = useState('')
  const act = async (action: ControlAction, extra: { text?: string; step?: string; approve?: boolean } = {}): Promise<void> => {
    setError('')
    try {
      await controlThothTask(task.id, action, extra)
      refresh()
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Brain refused that')
    }
  }
  const live = !['done', 'failed', 'cancelled'].includes(task.status)
  const running = task.steps.find((s) => s.status === 'running')
  const waiting = task.steps.filter((s) => s.status === 'waiting')
  const pct = task.progress.total ? Math.round((task.progress.done / task.progress.total) * 100) : 0
  if (task.legacy) {
    return (
      <article className="tc-panel tc-stack" aria-label={'Task ' + task.title}>
        <div className="tc-bar">
          <div className="min-w-0">
            <strong>{task.title}</strong>{' '}
            <span className="tc-badge" data-state={task.status}>{task.status}</span>
            <small className="block">agent run · {task.files?.length ?? 0} files</small>
          </div>
          <button className="tc-btn primary" onClick={() => onOpenRun(task.id)}>
            Open <ArrowUpRight size={14} />
          </button>
        </div>
      </article>
    )
  }
  return (
    <article className="tc-panel tc-stack" aria-label={'Task ' + task.title}>
      <div className="tc-bar">
        <div className="min-w-0">
          <strong>{task.title}</strong>{' '}
          <span className="tc-badge" data-state={task.status === 'waiting' ? 'running' : task.status}>{task.status}</span>
          <small className="block">{task.progress.done}/{task.progress.total} steps{running?.progress ? ' · ' + running.progress : ''}</small>
        </div>
        <div className="tc-row">
          {task.plan_issue && <button className="tc-btn" onClick={()=>void act('replan')}>Review corrected plan</button>}
          {!task.plan_issue && task.status === 'pending_approval' && <button className="tc-btn primary" onClick={() => void act('launch')}>Approve and run</button>}
          {live && task.status !== 'paused' && task.status !== 'pending_approval' && <button className="tc-btn" onClick={() => void act('pause')} aria-label="Pause task"><Pause size={14} /> Pause</button>}
          {task.status === 'paused' && <button className="tc-btn primary" onClick={() => void act('resume')} aria-label="Resume task"><Play size={14} /> Resume</button>}
          {task.status === 'failed' && <button className="tc-btn" onClick={() => void act('retry')} aria-label="Retry task"><RotateCcw size={14} /> Retry</button>}
          {live && <button className="tc-btn" onClick={() => void act('stop')} aria-label="Stop task"><Square size={14} /> Stop</button>}
        </div>
      </div>
      {task.request && <p>{task.request}</p>}
      {task.plan_issue && <p role="alert">{task.plan_issue}</p>}
      <div className="h-1.5 overflow-hidden rounded-full bg-zinc-500/20"><div className="h-full bg-violet-500 transition-all" style={{ width: pct + '%' }} /></div>
      {task.error && <small className="tc-alert">{task.error}</small>}
      {waiting.map((s) => <Waiting key={s.id} task={task} step={s} act={act} google={google} />)}
      {!task.plan_issue && task.steps.length>1 && <details><summary>Step dependencies</summary>
      <div className="flex items-stretch gap-2 overflow-x-auto pb-1" aria-label="Task graph">
        {layers(task.steps).map((layer, i) => (
          <div key={i} className="flex items-center gap-2">
            {i > 0 && <span aria-hidden className="text-text-tertiary">→</span>}
            <div className="flex flex-col gap-2">{layer.map((s) => <StepNode key={s.id} step={s} />)}</div>
          </div>
        ))}
      </div>
      </details>}
      {!task.plan_issue && task.steps.map(s => <details key={s.id} open={s.status === 'waiting'}>
        <summary>{s.title} · {s.status}</summary>
        {s.output && <pre>{s.output}</pre>}
        {s.verified && <small>{s.verified}</small>}
        {Object.entries(s.spec ?? {}).filter(([key,value])=>!key.startsWith('_') && typeof value==='string').map(([key,value])=>
          <div key={key}>{key}
          {s.status === 'pending' && ['pending_approval','paused','waiting'].includes(task.status)
            ? <form key={String(value)} className="tc-row" onSubmit={e=>{e.preventDefault(); const field=new FormData(e.currentTarget).get('value'); void act('modify',{text:JSON.stringify({steps:{[s.id]:{[key]:field}}})})}}>
              <textarea name="value" className="tc-input tc-grow" aria-label={'Edit '+key} defaultValue={String(value)}/>
              <button className="tc-btn">Save step</button></form>
            : <pre>{String(value)}</pre>}</div>)}
      </details>)}
      {task.notes.length > 0 && (
        <ul className="text-xs text-text-secondary">{task.notes.map((n, i) => <li key={i} className="whitespace-pre-wrap">• {n.text}</li>)}</ul>
      )}
      {live && (
        <div className="tc-row">
          <input className="tc-input tc-grow" value={note} onChange={(e) => setNote(e.target.value)}
            placeholder="Add a note or prompt for the running task…" aria-label="Augment task" />
          <button className="tc-btn" disabled={!note.trim()} onClick={() => { void act('augment', { text: note }); setNote('') }}>Add</button>
          <button className="tc-btn" disabled={!note.trim() || !running} title="Interrupt the current step and redo it with this note"
            onClick={() => { void act('augment', { text: note, step: 'now' }); setNote('') }}>Add &amp; redo step</button>
        </div>
      )}
      {error && <small className="tc-alert" role="alert">{error}</small>}
    </article>
  )
}

export function TaskGraphs({ tasks, refresh, onOpenRun }: {
  tasks: ThothTask[] | undefined
  refresh: () => void
  onOpenRun: (id: string) => void
}): React.JSX.Element {
  const google = useGoogle()
  const list = tasks ?? []
  return (
    <section className="tc-stack" aria-label="Task graphs">
      {!list.length && <p className="tc-empty">No tasks yet.</p>}
      {list.map((t) => <TaskCard key={t.id} task={t} refresh={refresh} google={google} onOpenRun={onOpenRun} />)}
    </section>
  )
}
