import { Companion } from '../components/edge/Companion'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Loader2, Plus, RefreshCw, X } from 'lucide-react'
import { PageHeader } from '../components/layout/PageHeader'
import { RoutineLauncher } from '../components/tasks/RoutineLauncher'
import {
  listFileEndpoints,
  listLocalTasks,
  localTaskStatus,
  readLocalTaskBlob,
  readLocalTaskFile,
  runLocalTask,
  type FileEndpoint,
  type LocalTask,
  type LocalTaskInput
} from '../lib/localTasks'

// Agent tasks run on the local brain: prompt + named/host-path/text inputs →
// fire-and-forget task_id → poll /status for a live activity line → the
// completed card shows result.md plus PNG artifacts from the task dir.

const POLL_MS = 4000

function StateChip({ state }: { state: string }): React.JSX.Element {
  const color =
    state === 'done'
      ? '#3fbf5f'
      : state === 'failed'
        ? '#e5534b'
        : state === 'running'
          ? '#e8a33d'
          : '#888'
  return (
    <span
      style={{
        border: `1px solid ${color}`,
        color,
        borderRadius: 10,
        padding: '2px 8px',
        fontSize: 12,
        whiteSpace: 'nowrap'
      }}
    >
      {state}
    </span>
  )
}

function TaskDetail({
  task,
  onClose
}: {
  task: LocalTask
  onClose: () => void
}): React.JSX.Element {
  const [result, setResult] = useState('')
  const [imageUrl, setImageUrl] = useState('')
  const [errorText, setErrorText] = useState('')

  useEffect(() => {
    let alive = true
    readLocalTaskFile(task.task_id, 'result.md')
      .then((t) => alive && setResult(t))
      .catch(() => {})
    readLocalTaskFile(task.task_id, 'error.txt')
      .then((t) => alive && setErrorText(t))
      .catch(() => {})
    const png = (task.files ?? []).find((f) => f.endsWith('.png'))
    if (png) {
      readLocalTaskBlob(task.task_id, png)
        .then((u) => alive && setImageUrl(u))
        .catch(() => {})
    }
    return () => {
      alive = false
    }
  }, [task.task_id, task.files])

  return (
    <div
      style={{
        border: '1px solid var(--border, #333)',
        borderRadius: 8,
        padding: 16,
        marginTop: 12
      }}
    >
      <div style={{ display: 'flex', justifyContent: 'space-between', alignItems: 'center' }}>
        <strong>{task.task_id}</strong>
        <button onClick={onClose} aria-label="close">
          <X size={16} />
        </button>
      </div>
      {imageUrl && (
        <img src={imageUrl} alt="task artifact" style={{ maxWidth: '100%', marginTop: 12 }} />
      )}
      {errorText && (
        <pre style={{ whiteSpace: 'pre-wrap', color: '#e5534b', fontSize: 12, marginTop: 12 }}>
          {errorText}
        </pre>
      )}
      {result && (
        <pre
          style={{
            whiteSpace: 'pre-wrap',
            fontFamily: 'inherit',
            fontSize: 13,
            marginTop: 12,
            userSelect: 'text'
          }}
        >
          {result}
        </pre>
      )}
      <div style={{ marginTop: 12, fontSize: 12, opacity: 0.7 }}>
        {(task.files ?? []).map((f) => (
          <div key={f}>{f}</div>
        ))}
      </div>
    </div>
  )
}

export function AgentTasks(): React.JSX.Element {
  return import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? (
    <Companion initial="tasks" />
  ) : (
    <LegacyAgentTasks />
  )
}

function LegacyAgentTasks(): React.JSX.Element {
  const [prompt, setPrompt] = useState('')
  const [inputs, setInputs] = useState<LocalTaskInput[]>([])
  const [tasks, setTasks] = useState<LocalTask[]>([])
  const [runningId, setRunningId] = useState('')
  const [activity, setActivity] = useState('')
  const [error, setError] = useState('')
  const [openId, setOpenId] = useState('')
  const [brainName, setBrainName] = useState('')
  const [brainPath, setBrainPath] = useState('')
  const [endpoints, setEndpoints] = useState<FileEndpoint[]>([])
  const [endpoint, setEndpoint] = useState('')
  const poll = useRef<ReturnType<typeof setInterval> | null>(null)

  const refresh = useCallback(() => {
    listLocalTasks()
      .then(setTasks)
      .catch(() => {})
  }, [])

  useEffect(() => {
    refresh()
    listFileEndpoints()
      .then(setEndpoints)
      .catch(() => {})
    const listPoll = setInterval(refresh, 8000)
    return () => {
      clearInterval(listPoll)
      if (poll.current) clearInterval(poll.current)
    }
  }, [refresh])

  const pollStatus = useCallback(
    (id: string) => {
      localTaskStatus(id)
        .then((st) => {
          setActivity(st.activity || '')
          if (st.state !== 'running') {
            if (poll.current) clearInterval(poll.current)
            poll.current = null
            setRunningId('')
            refresh()
          }
        })
        .catch(() => {})
    },
    [refresh]
  )

  const run = useCallback(async () => {
    const p = prompt.trim()
    if (!p) {
      setError('Enter a task prompt.')
      return
    }
    setError('')
    setActivity('starting…')
    try {
      const { task_id } = await runLocalTask(p, inputs)
      setRunningId(task_id)
      setInputs([])
      setPrompt('')
      refresh()
      if (poll.current) clearInterval(poll.current)
      poll.current = setInterval(() => pollStatus(task_id), POLL_MS)
    } catch (e) {
      setError(e instanceof Error ? e.message : String(e))
      setActivity('')
    }
  }, [prompt, inputs, refresh, pollStatus])

  const addBrainFile = (): void => {
    const name = brainName.trim()
    if (!name) return
    setInputs((v) => [
      ...v,
      { name, path: brainPath.trim() || undefined, endpoint: endpoint || undefined }
    ])
    setBrainName('')
    setBrainPath('')
    setEndpoint('')
  }

  const addTextFile = (file: File): void => {
    if (file.size > 50000) {
      setError('Choose a text file up to 50 KB.')
      return
    }
    file.text().then((text) => setInputs((v) => [...v, { name: file.name, text }]))
  }

  return (
    <div style={{ padding: 24, maxWidth: 860, overflowY: 'auto', height: '100%' }}>
      <PageHeader title={import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? 'Tasks' : 'Agent tasks'} />
      <RoutineLauncher />
      <textarea
        value={prompt}
        onChange={(e) => setPrompt(e.target.value)}
        disabled={!!runningId}
        rows={3}
        placeholder="e.g. find a figure in the attached paper and reproduce it"
        style={{ width: '100%', resize: 'vertical' }}
      />
      <div
        style={{ display: 'flex', gap: 8, marginTop: 8, alignItems: 'center', flexWrap: 'wrap' }}
      >
        <input
          value={brainName}
          onChange={(e) => setBrainName(e.target.value)}
          placeholder="brain file name (e.g. paper.pdf)"
          style={{ flex: '1 1 200px' }}
        />
        <input
          value={brainPath}
          onChange={(e) => setBrainPath(e.target.value)}
          placeholder="host path (optional)"
          style={{ flex: '1 1 200px' }}
        />
        <select
          value={endpoint}
          onChange={(e) => setEndpoint(e.target.value)}
          title="Device file endpoint"
          style={{ flex: '0 1 160px' }}
        >
          <option value="">brain FS</option>
          {endpoints.map((e) => (
            <option key={e.name} value={e.name}>
              {e.label}
            </option>
          ))}
        </select>
        <button onClick={addBrainFile} disabled={!brainName.trim() || !!runningId}>
          <Plus size={14} /> Brain file
        </button>
        <label style={{ cursor: 'pointer' }}>
          <input
            type="file"
            style={{ display: 'none' }}
            onChange={(e) => e.target.files?.[0] && addTextFile(e.target.files[0])}
          />
          <span className="button-like">Upload file</span>
        </label>
      </div>
      {inputs.map((i, idx) => (
        <div
          key={`${i.name}-${idx}`}
          style={{ display: 'flex', gap: 8, marginTop: 4, fontSize: 13 }}
        >
          <span style={{ flex: 1 }}>
            {i.name}
            {i.endpoint
              ? ` (${i.endpoint}:${i.path || i.name})`
              : i.path
                ? ` (${i.path})`
                : i.text
                  ? ' (uploaded)'
                  : ' (find on brain)'}
          </span>
          <button
            onClick={() => setInputs((v) => v.filter((_, j) => j !== idx))}
            disabled={!!runningId}
          >
            <X size={14} />
          </button>
        </div>
      ))}
      <div style={{ display: 'flex', gap: 8, marginTop: 12, alignItems: 'center' }}>
        <button onClick={run} disabled={!!runningId || !prompt.trim()}>
          {runningId ? 'Running…' : 'Run on edge brain'}
        </button>
        <button onClick={refresh} aria-label="refresh">
          <RefreshCw size={14} />
        </button>
      </div>
      {runningId && (
        <div style={{ display: 'flex', gap: 8, marginTop: 8, alignItems: 'center', fontSize: 13 }}>
          <Loader2 size={14} className="spin" />
          <span>{activity}</span>
        </div>
      )}
      {error && <div style={{ color: '#e5534b', marginTop: 8 }}>{error}</div>}
      <h3 style={{ marginTop: 24 }}>Tasks</h3>
      {tasks.map((t) => (
        <div
          key={t.task_id}
          onClick={() => setOpenId(t.task_id === openId ? '' : t.task_id)}
          style={{
            border: '1px solid var(--border, #333)',
            borderRadius: 8,
            padding: '10px 14px',
            marginTop: 8,
            cursor: 'pointer'
          }}
        >
          <div style={{ display: 'flex', justifyContent: 'space-between', gap: 12 }}>
            <span style={{ overflow: 'hidden', textOverflow: 'ellipsis' }}>{t.prompt}</span>
            <StateChip state={t.state} />
          </div>
          <div style={{ fontSize: 12, opacity: 0.7, marginTop: 4 }}>
            {t.task_id} · {(t.files ?? []).length} files · {t.model || ''}
          </div>
          {t.task_id === runningId && (
            <div
              style={{ display: 'flex', gap: 6, marginTop: 6, fontSize: 12, alignItems: 'center' }}
            >
              <Loader2 size={12} className="spin" />
              <span>{activity}</span>
            </div>
          )}
          {openId === t.task_id && (
            <div onClick={(e) => e.stopPropagation()}>
              <TaskDetail task={t} onClose={() => setOpenId('')} />
            </div>
          )}
        </div>
      ))}
      {tasks.length === 0 && <div style={{ opacity: 0.6, marginTop: 8 }}>No tasks yet.</div>}
    </div>
  )
}
