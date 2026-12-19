import { useEffect, useRef, useState } from 'react'
import {
  Check,
  CheckCircle2,
  CircleDashed,
  Loader2,
  MinusCircle,
  Send,
  XCircle
} from 'lucide-react'
import {
  cancelRoutine,
  dismissRoutine,
  respondToApproval,
  sendRoutineMessage,
  type RoutineMessage,
  type RoutineRun,
  type RoutineStep
} from '../../lib/taskRoutines'
import type { DriveFileInfo } from '../../../../shared/types'

function StepIcon({ status }: { status: RoutineStep['status'] }): React.JSX.Element {
  switch (status) {
    case 'done':
      return <CheckCircle2 size={14} className="text-success" />
    case 'failed':
      return <XCircle size={14} className="text-error" />
    case 'skipped':
      return <MinusCircle size={14} className="text-text-quaternary" />
    case 'awaiting':
      return <CircleDashed size={14} className="text-warning" />
    case 'running':
      return <Loader2 size={14} className="animate-spin text-info" />
    default:
      return <CircleDashed size={14} className="text-text-quaternary" />
  }
}

function Stepper({ steps }: { steps: RoutineStep[] }): React.JSX.Element {
  return (
    <ol className="flex flex-wrap items-center gap-x-4 gap-y-1 px-1 pb-2">
      {steps.map((s, i) => (
        <li key={s.id} className="flex items-center gap-1.5 text-xs">
          <StepIcon status={s.status} />
          <span
            className={
              s.status === 'running' || s.status === 'awaiting'
                ? 'text-text-primary'
                : 'text-text-tertiary'
            }
          >
            {i + 1}. {s.label}
          </span>
          {s.detail && <span className="text-text-quaternary">· {s.detail}</span>}
        </li>
      ))}
    </ol>
  )
}

function ApprovalCard({
  msg,
  runId
}: {
  msg: RoutineMessage
  runId: string
}): React.JSX.Element {
  const [checked, setChecked] = useState<Set<string>>(
    () => new Set((msg.files ?? []).map((f) => f.id))
  )
  const toggle = (f: DriveFileInfo): void =>
    setChecked((prev) => {
      const next = new Set(prev)
      if (next.has(f.id)) next.delete(f.id)
      else next.add(f.id)
      return next
    })

  return (
    <div className="mt-2 flex flex-col gap-1">
      <div className="max-h-48 overflow-y-auto rounded-lg border border-[var(--border)]">
        {(msg.files ?? []).map((f) => (
          <label
            key={f.id}
            className="flex cursor-pointer items-center gap-2 border-b border-[var(--border)] px-3 py-1.5 text-xs last:border-b-0 hover:bg-white/5"
          >
            <input
              type="checkbox"
              checked={checked.has(f.id)}
              onChange={() => toggle(f)}
              className="accent-[var(--accent)]"
            />
            <span className="min-w-0 flex-1 truncate">{f.name}</span>
            {f.mimeType && (
              <span className="shrink-0 text-[10px] text-text-quaternary">
                {f.mimeType.replace('application/vnd.google-apps.', 'g-')}
              </span>
            )}
          </label>
        ))}
      </div>
      <div className="flex flex-wrap gap-2 pt-1">
        {(msg.actions ?? []).map((a) => (
          <button
            key={a.id}
            onClick={() => respondToApproval(runId, a.id, [...checked])}
            className={
              a.kind === 'primary'
                ? 'btn-primary px-3 py-1.5 text-xs'
                : a.kind === 'danger'
                  ? 'btn-ghost px-3 py-1.5 text-xs text-error'
                  : 'btn-ghost px-3 py-1.5 text-xs'
            }
          >
            {a.id === 'approve' ? `Approve ${checked.size} checked` : a.label}
          </button>
        ))}
      </div>
    </div>
  )
}

function MessageBubble({ msg, runId }: { msg: RoutineMessage; runId: string }): React.JSX.Element {
  const isUser = msg.role === 'user'
  const isSystem = msg.role === 'system'
  return (
    <div className={`flex ${isUser ? 'justify-end' : 'justify-start'}`}>
      <div
        className={
          'max-w-[85%] rounded-2xl px-3.5 py-2 text-[13px] leading-relaxed ' +
          (isUser
            ? 'bg-userBubble text-white'
            : isSystem
              ? 'border border-dashed border-[var(--border)] text-text-tertiary italic'
              : 'glass-subtle text-text-primary')
        }
      >
        <div className="whitespace-pre-wrap">{msg.text}</div>
        {msg.files && msg.files.length > 0 && <ApprovalCard msg={msg} runId={runId} />}
      </div>
    </div>
  )
}

export function RoutineRunCard({ run }: { run: RoutineRun }): React.JSX.Element {
  const [draft, setDraft] = useState('')
  const bottom = useRef<HTMLDivElement | null>(null)

  useEffect(() => {
    bottom.current?.scrollIntoView({ block: 'end' })
  }, [run.messages.length])

  const send = (): void => {
    const t = draft.trim()
    if (!t) return
    sendRoutineMessage(run.id, t)
    setDraft('')
  }

  return (
    <div className="glass-subtle rounded-xl p-4">
      <div className="mb-2 flex items-center justify-between gap-3">
        <div className="min-w-0">
          <div className="truncate text-sm font-semibold text-text-primary">{run.title}</div>
          <div className="text-xs text-text-quaternary">
            {run.state === 'awaiting-approval'
              ? 'waiting for approval'
              : run.state === 'running'
                ? 'running'
                : run.state}
          </div>
        </div>
        <div className="flex shrink-0 gap-1.5">
          {(run.state === 'running' || run.state === 'awaiting-approval') && (
            <button
              onClick={() => cancelRoutine(run.id)}
              className="btn-ghost px-3 py-1.5 text-xs text-error"
            >
              Cancel
            </button>
          )}
          {(run.state === 'done' || run.state === 'failed' || run.state === 'cancelled') && (
            <button
              onClick={() => dismissRoutine(run.id)}
              className="btn-ghost px-3 py-1.5 text-xs"
            >
              <Check size={12} /> Dismiss
            </button>
          )}
        </div>
      </div>

      <Stepper steps={run.steps} />

      <div className="flex max-h-72 flex-col gap-2 overflow-y-auto rounded-lg border border-[var(--border)] p-3">
        {run.messages.map((m) => (
          <MessageBubble key={m.id} msg={m} runId={run.id} />
        ))}
        <div ref={bottom} />
      </div>

      {(run.state === 'running' || run.state === 'awaiting-approval') && (
        <div className="mt-2 flex items-center gap-2">
          <input
            value={draft}
            onChange={(e) => setDraft(e.target.value)}
            onKeyDown={(e) => e.key === 'Enter' && send()}
            placeholder="Message the agent — 'approve all', 'only .pdf', 'skip x', 'cancel'"
            className="input-field flex-1 px-3 py-2 text-xs"
          />
          <button onClick={send} className="btn-primary px-3 py-2 text-xs" aria-label="send">
            <Send size={13} />
          </button>
        </div>
      )}
    </div>
  )
}
