import { useCallback, useEffect, useState, useSyncExternalStore } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { ArrowUpRight, Paperclip, Play, RefreshCw, X } from 'lucide-react'
import {
  listFileEndpoints,
  listLocalTasks,
  localTaskStatus,
  readLocalTaskBlob,
  readLocalTaskFile,
  runLocalTask,
  type LocalTask,
  type LocalTaskInput
} from '../../lib/localTasks'
import { getRoutineRuns, onRoutineRunsChange } from '../../lib/taskRoutines'
import { RoutineLauncher } from '../tasks/RoutineLauncher'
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
  onStarted: (id: string) => void
}): React.JSX.Element {
  const [prompt, setPrompt] = useState('')
  const [inputs, setInputs] = useState<LocalTaskInput[]>([])
  const [name, setName] = useState('')
  const [path, setPath] = useState('')
  const [endpoint, setEndpoint] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const navigate = useNavigate()
  const endpoints = useResource('endpoints', listFileEndpoints, active)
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
    if (busy || !prompt.trim()) return
    setBusy(true)
    setError('')
    try {
      const { task_id: id } = await runLocalTask(prompt.trim(), inputs)
      if (!id) throw new Error('Missing run ID. Check the queue before trying again.')
      setPrompt('')
      setInputs([])
      onStarted(id)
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
      <textarea
        className="tc-input"
        rows={4}
        aria-label="Task instructions"
        disabled={busy}
        placeholder="What should Thoth do?"
        value={prompt}
        onChange={(e) => setPrompt(e.target.value)}
      />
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
      </div>
      <details>
        <summary>Add by name or path</summary>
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
      <button className="tc-btn primary" onClick={run} disabled={busy || !prompt.trim()}>
        <Play size={14} />
        {busy ? 'Working…' : 'Run on Edge Brain'}
      </button>
      {error && (
        <p className="tc-alert" role="alert">
          {error}
        </p>
      )}
    </section>
  )
}

const filters = ['All', 'Running', 'Done', 'Failed'] as const

export function TaskDesk(): React.JSX.Element {
  const { pathname, search } = useLocation()
  const active = pathname === '/agent-tasks'
  const id = new URLSearchParams(search).get('run')
  const navigate = useNavigate()
  const [filter, setFilter] = useState<(typeof filters)[number]>('All')
  const [query, setQuery] = useState('')
  const queue = useResource('tasks', listLocalTasks, active, 8000)
  const routines = useSyncExternalStore(onRoutineRunsChange, getRoutineRuns)
  const waiting = routines.filter((run) => run.state === 'awaiting-approval').length
  const tasks = queue.data ?? []
  const selected = tasks.find((task) => task.task_id === id)
  const visible = tasks.filter(
    (task) =>
      (filter === 'All' || task.state === filter.toLowerCase()) &&
      (task.prompt + ' ' + task.task_id).toLowerCase().includes(query.toLowerCase())
  )
  const open = (run: string): void => {
    navigate('/agent-tasks?run=' + encodeURIComponent(run))
  }
  return (
    <Workspace title="Tasks">
      <div className="tc-bar">
        <div className="tc-segment">
          {filters.map((label) => (
            <button key={label} aria-pressed={filter === label} onClick={() => setFilter(label)}>
              {label}{' '}
              {label === 'All'
                ? tasks.length
                : tasks.filter((task) => task.state === label.toLowerCase()).length}
            </button>
          ))}
        </div>
        <button className="tc-btn" onClick={() => navigate('/tasks')}>
          Personal tasks <ArrowUpRight size={14} />
        </button>
      </div>
      <details className="tc-panel" open={waiting > 0}>
        <summary>
          Drive routines · {routines.length}{' '}
          {waiting > 0 && <span className="tc-alert">{waiting} awaiting approval</span>}
        </summary>
        {active && <RoutineLauncher />}
      </details>
      <div className="tc-split">
        <TaskComposer
          active={active}
          onStarted={(runId) => {
            setFilter('All')
            setQuery('')
            open(runId)
            queue.retry()
          }}
        />
        <section className="tc-stack">
          {active && selected && (
            <RunView
              key={selected.task_id}
              task={selected}
              close={() => navigate('/agent-tasks')}
            />
          )}
          {id && !selected && queue.data && (
            <p className="tc-sub">Run {id} is missing from the latest queue.</p>
          )}
          <div className="tc-panel">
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
            <RequestError {...queue} />
            {!visible.length && !queue.error && (
              <p className="tc-empty">{queue.data ? 'No tasks in this view.' : 'Loading tasks…'}</p>
            )}
            {visible.map((task) => (
              <button
                key={task.task_id}
                className="tc-line"
                onClick={() => open(task.task_id)}
                aria-pressed={task.task_id === id}
              >
                <span className="tc-grow">
                  {task.prompt}
                  <small style={{ display: 'block' }}>
                    {new Date(task.created_at * 1000).toLocaleString()} · {task.files?.length ?? 0}{' '}
                    files
                  </small>
                </span>
                <span className="tc-badge" data-state={task.state}>
                  {task.state}
                </span>
              </button>
            ))}
          </div>
        </section>
      </div>
    </Workspace>
  )
}
