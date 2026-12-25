import { useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { ArrowUpRight, Paperclip, Play, RefreshCw, X } from 'lucide-react'
import {
  listFileEndpoints,
  localTaskStatus,
  readLocalTaskBlob,
  readLocalTaskFile,
  runLocalTask,
  type LocalTask,
  type LocalTaskInput
} from '../../lib/localTasks'
import {
  createThothTask,
  listTemplates,
  listThothTasks,
  type TaskTemplate,
  type ThothTask
} from '../../lib/thothTasks'
import { getRoutineRuns, onRoutineRunsChange } from '../../lib/taskRoutines'
import { RoutineLauncher } from '../tasks/RoutineLauncher'
import { TaskGraphs } from './TaskGraphs'
import { Workspace, RequestError } from './Workspace'
import { useResource } from './useResource'
import { pendingFile } from './taskDraft'

function ImageOutput({ id, file }: { id: string; file: string }): React.JSX.Element {
  const [src, setSrc] = useState('')
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    let live = true
    let url = ''
    void readLocalTaskBlob(id, file)
      .then((blob) => {
        if (!live) URL.revokeObjectURL(blob)
        else {
          url = blob
          setSrc(blob)
        }
      })
      .catch(() => {
        if (live) setFailed(true)
      })
    return () => {
      live = false
      if (url) URL.revokeObjectURL(url)
    }
  }, [id, file])
  if (failed) return <p className="tc-alert">Could not open {file}</p>
  return src ? <img src={src} alt={file} /> : <small>Opening {file}…</small>
}

function RunView({ task, close }: { task: LocalTask; close: () => void }): React.JSX.Element {
  const id = task.task_id
  const status = useCallback(() => localTaskStatus(id), [id])
  const live = useResource(id, status, task.state === 'running', 4000)
  const file = task.state === 'failed' ? 'error.txt' : 'result.md'
  const read = useCallback(() => readLocalTaskFile(id, file), [id, file])
  const output = useResource(file, read, task.state === 'done' || task.state === 'failed')
  return (
    <article className="tc-panel tc-stack">
      <div className="tc-bar">
        <span className="tc-badge" data-state={task.state}>
          {task.state}
        </span>
        <button className="tc-btn" onClick={close} aria-label="Close task">
          <X size={15} />
        </button>
      </div>
      <h2>{task.prompt}</h2>
      <small>
        {new Date(task.created_at * 1000).toLocaleString()} · {task.model || 'Edge Brain'}
      </small>
      {task.state === 'running' && (
        <>
          <p role="status">{live.data?.activity || 'Running on Edge Brain…'}</p>
          <RequestError {...live} />
        </>
      )}
      {!!task.inputs?.length && (
        <small>Inputs · {task.inputs.map((input) => input.name).join(', ')}</small>
      )}
      <RequestError {...output} />
      {output.data && <pre>{output.data}</pre>}
      {!!task.files?.length && (
        <details>
          <summary>{task.files.length} output files</summary>
          {task.files.map((name) => (
            <p key={name}>{name}</p>
          ))}
        </details>
      )}
      {task.files
        ?.filter((name) => /\.png$/i.test(name))
        .slice(0, 3)
        .map((name) => (
          <ImageOutput key={name} id={id} file={name} />
        ))}
      <small>Run · {id}</small>
    </article>
  )
}

function TaskComposer({
  active,
  onStarted
}: {
  active: boolean
  onStarted: (id: string, run: boolean) => void
}): React.JSX.Element {
  const [prompt, setPrompt] = useState('')
  const [inputs, setInputs] = useState<LocalTaskInput[]>([])
  const [templates, setTemplates] = useState<TaskTemplate[]>([])
  const [template, setTemplate] = useState('')
  const [params, setParams] = useState<Record<string, string>>({})
  const [name, setName] = useState('')
  const [path, setPath] = useState('')
  const [endpoint, setEndpoint] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const navigate = useNavigate()
  const endpoints = useResource('endpoints', listFileEndpoints, active)
  useEffect(() => {
    void listTemplates()
      .then(setTemplates)
      .catch(() => {})
  }, [])
  const chosen = templates.find((t) => t.id === template)
  const add = useCallback((item: LocalTaskInput) => {
    setInputs((prev) =>
      prev.some(
        (input) =>
          input.name === item.name &&
          input.endpoint === item.endpoint &&
          input.path === item.path &&
          input.text === item.text
      )
        ? prev
        : [...prev, item]
    )
  }, [])
  useEffect(() => {
    if (busy) return
    return pendingFile.subscribe((item) => {
      if (!item) return
      add(item)
      pendingFile.set(null)
    })
  }, [busy, add])
  const run = async (): Promise<void> => {
    // One surface, three shapes: attached files → a single-phase agent run;
    // a picked template → its step graph; bare text → the brain plans it.
    if (busy || (!prompt.trim() && !chosen)) return
    setBusy(true)
    setError('')
    try {
      if (inputs.length) {
        const { task_id: id } = await runLocalTask(
          prompt.trim() || chosen?.title || 'File task',
          inputs
        )
        if (!id) throw new Error('Missing run ID. Check the queue before trying again.')
        onStarted(id, true)
      } else if (chosen) {
        const task = await createThothTask({ template: chosen.id, params })
        onStarted(task.id, false)
      } else {
        const task = await createThothTask({ text: prompt.trim() })
        onStarted(task.id, false)
      }
      setPrompt('')
      setInputs([])
      setParams({})
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Could not start this task.')
    } finally {
      setBusy(false)
    }
  }
  const upload = async (file: File): Promise<void> => {
    if (file.size > 50_000 || !file.size) {
      setError('Choose a nonempty text file up to 50 KB.')
      return
    }
    setBusy(true)
    try {
      add({ name: file.name, text: await file.text() })
      setError('')
    } catch {
      setError('Could not open this file.')
    } finally {
      setBusy(false)
    }
  }
  return (
    <section className="tc-panel tc-stack">
      <div className="tc-bar">
        <h2>Ask Thoth to act</h2>
        <small>Edge Brain</small>
      </div>
      <select
        className="tc-input"
        aria-label="Task template"
        disabled={busy}
        value={template}
        onChange={(e) => {
          setTemplate(e.target.value)
          setParams({})
        }}
      >
        <option value="">Describe it — Thoth picks the steps</option>
        {templates.map((t) => (
          <option key={t.id} value={t.id}>
            {t.title}
          </option>
        ))}
      </select>
      {chosen && (
        <div className="tc-stack">
          <small>{chosen.summary}</small>
          {Object.entries(chosen.params).map(([key, label]) => (
            <input
              key={key}
              className="tc-input"
              aria-label={key}
              placeholder={`${key} — ${label}`}
              value={params[key] ?? ''}
              onChange={(e) => setParams((prev) => ({ ...prev, [key]: e.target.value }))}
            />
          ))}
        </div>
      )}
      {!chosen && (
        <textarea
          className="tc-input"
          rows={4}
          aria-label="Task instructions"
          disabled={busy}
          placeholder="What should Thoth do?"
          value={prompt}
          onChange={(e) => setPrompt(e.target.value)}
        />
      )}
      {inputs.map((input, index) => (
        <div className="tc-row" key={index}>
          <Paperclip size={13} />
          <span className="tc-grow">
            {input.endpoint || (input.text ? 'Upload' : 'Brain')} · {input.path || input.name}
          </span>
          <button
            className="tc-btn"
            aria-label={'Remove ' + input.name}
            disabled={busy}
            onClick={() => setInputs((prev) => prev.filter((_, i) => i !== index))}
          >
            <X size={13} />
          </button>
        </div>
      ))}
      {!chosen && (
        <div className="tc-row">
          <button className="tc-btn" disabled={busy} onClick={() => navigate('/files')}>
            <Paperclip size={14} />
            Browse files
          </button>
          <label className="tc-btn">
            Upload text
            <input
              type="file"
              className="sr-only"
              disabled={busy}
              onChange={(e) => {
                const file = e.target.files?.[0]
                if (file) void upload(file)
                e.target.value = ''
              }}
            />
          </label>
          <details>
            <summary className="tc-btn">Add by name or path</summary>
            <div className="tc-stack">
              <select
                aria-label="Input device"
                className="tc-input"
                value={endpoint}
                onChange={(e) => setEndpoint(e.target.value)}
              >
                <option value="">Edge Brain</option>
                {endpoints.data?.map((ep) => (
                  <option key={ep.name} value={ep.name}>
                    {ep.label || ep.name}
                  </option>
                ))}
              </select>
              <RequestError {...endpoints} />
              <input
                aria-label="File name"
                className="tc-input"
                placeholder="File name"
                value={name}
                onChange={(e) => setName(e.target.value)}
              />
              <input
                aria-label="File path"
                className="tc-input"
                placeholder="Path (optional)"
                value={path}
                onChange={(e) => setPath(e.target.value)}
              />
              <button
                className="tc-btn"
                disabled={!name.trim() || busy}
                onClick={() => {
                  add({
                    name: name.trim(),
                    path: path.trim() || undefined,
                    endpoint: endpoint || undefined
                  })
                  setName('')
                  setPath('')
                }}
              >
                Attach
              </button>
            </div>
          </details>
        </div>
      )}
      <button
        className="tc-btn primary"
        onClick={run}
        disabled={busy || (chosen ? false : !prompt.trim())}
      >
        <Play size={14} />
        {busy
          ? 'Working…'
          : chosen
            ? 'Start ' + chosen.title
            : inputs.length
              ? 'Run on Edge Brain'
              : 'Start task'}
      </button>
      {error && (
        <p className="tc-alert" role="alert">
          {error}
        </p>
      )}
    </section>
  )
}

const filters = ['Mine', 'Minecraft', 'History'] as const
const LIVE = ['queued', 'running', 'waiting', 'paused']

function matchesFilter(task: ThothTask, filter: (typeof filters)[number]): boolean {
  const category =
    task.inbox ??
    (task.source === 'city' || task.template === 'city.policy'
      ? 'city'
      : task.legacy || ['agent-eval', 'verification', 'owner-check'].includes(task.source ?? '')
        ? 'history'
        : 'mine')
  return category === (filter === 'Minecraft' ? 'city' : filter.toLowerCase())
}

function asLocalTask(task: ThothTask): LocalTask {
  return {
    task_id: task.id,
    prompt: task.title,
    created_at: task.created,
    inputs: [],
    state: LIVE.includes(task.status) ? 'running' : task.status === 'done' ? 'done' : 'failed',
    model: task.template,
    files: task.files ?? []
  }
}

export function TaskDesk(): React.JSX.Element {
  const { pathname, search } = useLocation()
  const active = pathname === '/agent-tasks'
  const id = new URLSearchParams(search).get('run')
  const navigate = useNavigate()
  const [filter, setFilter] = useState<(typeof filters)[number]>('Mine')
  const [query, setQuery] = useState('')
  const queue = useResource('thoth-tasks', listThothTasks, active, 10_000)
  const retryRef = useRef(queue.retry)
  useEffect(() => {
    retryRef.current = queue.retry
  }, [queue.retry])
  // Task events on the brain's stream refresh the queue instantly — the
  // 10 s poll is only a fallback for a dropped stream.
  useEffect(() => {
    const bump = (): void => retryRef.current()
    window.addEventListener('thoth:tasks', bump)
    return () => window.removeEventListener('thoth:tasks', bump)
  }, [])
  const routines = useSyncExternalStore(onRoutineRunsChange, getRoutineRuns)
  const waiting = routines.filter((run) => run.state === 'awaiting-approval').length
  const tasks = queue.data ?? []
  const selected = tasks.find((task) => task.id === id)
  const visible = tasks.filter(
    (task) =>
      (query.trim() !== '' || matchesFilter(task, filter)) &&
      (task.title + ' ' + (task.request ?? '') + ' ' + task.id)
        .toLowerCase()
        .includes(query.trim().toLowerCase())
  )
  const open = (run: string): void => {
    navigate('/agent-tasks?run=' + encodeURIComponent(run))
  }
  return (
    <Workspace title="Tasks">
      {!selected && (
        <>
          <div className="tc-bar">
            <div className="tc-segment">
              {filters.map((label) => (
                <button
                  key={label}
                  aria-pressed={filter === label}
                  onClick={() => {
                    setFilter(label)
                    setQuery('')
                    if (id) navigate('/agent-tasks')
                  }}
                >
                  {label} {tasks.filter((task) => matchesFilter(task, label)).length}
                </button>
              ))}
            </div>
            <button className="tc-btn" onClick={() => navigate('/tasks')}>
              Personal tasks <ArrowUpRight size={14} />
            </button>
          </div>
          <TaskComposer
            active={active}
            onStarted={(taskId, isRun) => {
              setFilter('Mine')
              setQuery('')
              if (isRun) open(taskId)
              queue.retry()
            }}
          />
          <details className="tc-panel" open={waiting > 0}>
            <summary>
              Drive routines · {routines.length}{' '}
              {waiting > 0 && <span className="tc-alert">{waiting} awaiting approval</span>}
            </summary>
            {active && <RoutineLauncher />}
          </details>
          <div className="tc-row">
            <input
              className="tc-input tc-grow"
              type="search"
              placeholder="Find a task"
              aria-label="Find a task"
              value={query}
              onChange={(e) => setQuery(e.target.value)}
            />
            <button className="tc-btn" aria-label="Refresh queue" onClick={queue.retry}>
              <RefreshCw size={14} />
            </button>
          </div>
        </>
      )}
      <RequestError {...queue} />
      {active && selected?.legacy && (
        <RunView
          key={selected.id}
          task={asLocalTask(selected)}
          close={() => navigate('/agent-tasks')}
        />
      )}
      {id && !selected && queue.data && (
        <p className="tc-sub">Run {id} is missing from the latest queue.</p>
      )}
      {selected && !selected.legacy && (
        <button className="tc-btn" onClick={() => navigate('/agent-tasks')}>
          Back to all tasks
        </button>
      )}
      {selected && !selected.legacy && (
        <TaskGraphs tasks={[selected]} refresh={queue.retry} onOpenRun={open} />
      )}
      {!selected && (
        <section aria-label="Task conversations" className="tc-stack">
          {!visible.length && queue.data && (
            <p className="tc-empty">{query ? 'No matching tasks.' : 'No tasks yet.'}</p>
          )}
          {visible.map((task) => (
            <button key={task.id} className="tc-btn justify-between" onClick={() => open(task.id)}>
              <span className="text-left">{task.title}</span>
              <span className="tc-sub">
                {task.plan_issue ? 'Review corrected plan' : task.status.replaceAll('_', ' ')} ›
              </span>
            </button>
          ))}
        </section>
      )}
    </Workspace>
  )
}
