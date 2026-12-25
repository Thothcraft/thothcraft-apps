import { useEffect, useRef, useState } from 'react'
import {
  THOTH_TRAY_LABEL,
  thothTrayIcon,
  type ThothTrayAction,
  type ThothTrayState,
  type ThothTrayResult
} from '../../../../shared/thothTray'
import '../../styles/thothTray.css'

function Glyph({ state }: { state: ThothTrayState }): React.JSX.Element {
  const icon = thothTrayIcon(state)
  return (
    <svg
      viewBox="0 0 24 24"
      aria-hidden="true"
      className={'th-glyph ' + icon}
      fill="none"
      strokeLinecap="round"
      strokeLinejoin="round"
    >
      <path
        d="M10 3 5 5.5 3 12 5.5 16.5M14 21l5-2.5 2-6.5-2.5-4.5"
        stroke="currentColor"
        strokeWidth="2.25"
      />
      <g className="th-mark" strokeWidth="2.3">
        {icon === 'ready' && <path d="M12 7.7 16.3 12 12 16.3 7.7 12Z" className="th-filled" />}
        {icon === 'working' && <path d="M12 8 A4 4 0 1 1 8 12" />}
        {icon === 'attention' && (
          <>
            <path d="M12 7.8v5" />
            <circle cx="12" cy="16.2" r="1.25" className="th-filled" />
          </>
        )}
        {icon === 'paused' && <path d="M10 8.8v6.4m4-6.4v6.4" />}
        {icon === 'offline' && <path d="M8.5 15.5l7-7" />}
        {icon === 'limited' && <path d="M8.7 12h6.6" />}
      </g>
    </svg>
  )
}

export function QuickPanel({ state }: { state: ThothTrayState }): React.JSX.Element {
  const [text, setText] = useState('')
  const [mode, setMode] = useState<'ask' | 'delegate'>('ask')
  const [busy, setBusy] = useState(false)
  const [voicePhase, setVoicePhase] = useState<'idle' | 'listening' | 'transcribing'>('idle')
  const hold = useRef<Promise<ThothTrayResult> | null>(null)
  function beginVoice(): void {
    if (hold.current || busy || !state.connected || voicePhase !== 'idle') return
    setVoicePhase('listening')
    setNote('Hold to speak. Release to transcribe.')
    setError(false)
    hold.current = window.omi.thothTrayAction({ kind: 'voice-start', session: state.session })
    void hold.current
      .then((result) => {
        if (!result.ok) {
          hold.current = null
          setVoicePhase('idle')
          setNote(result.message)
          setError(true)
        }
      })
      .catch(() => {
        hold.current = null
        setVoicePhase('idle')
        setNote('Microphone unavailable.')
        setError(true)
      })
  }
  async function endVoice(cancel = false): Promise<void> {
    const started = hold.current
    if (!started) return
    hold.current = null
    setVoicePhase('transcribing')
    try {
      const start = await started
      if (!start.ok) throw new Error(start.message)
      const result = await window.omi.thothTrayAction({
        kind: cancel ? 'voice-cancel' : 'voice-stop',
        session: state.session
      })
      setNote(result.message)
      setError(!result.ok)
      if (result.ok && result.transcript)
        setText((draft) => (draft + (draft ? ' ' : '') + result.transcript).slice(0, 8000))
    } catch {
      setNote('Dictation did not complete.')
      setError(true)
    } finally {
      setVoicePhase('idle')
    }
  }
  const [note, setNote] = useState('')
  const [error, setError] = useState(false)
  const action = async (command: ThothTrayAction): Promise<boolean> => {
    if (busy || voicePhase !== 'idle') return false
    setBusy(true)
    setNote('')
    setError(false)
    try {
      const result = await window.omi.thothTrayAction(command)
      setNote(result.message)
      setError(!result.ok)
      return result.ok
    } catch {
      setNote('Thoth did not confirm this action.')
      setError(true)
      return false
    } finally {
      setBusy(false)
    }
  }
  const keyboard = useRef(false)
  useEffect(() => {
    const down = (e: KeyboardEvent): void => {
      if (e.code !== 'KeyM' || !(e.ctrlKey || e.metaKey) || !e.shiftKey || e.altKey) return
      e.preventDefault()
      if (e.repeat || hold.current || busy || !state.connected || voicePhase !== 'idle') return
      keyboard.current = true
      beginVoice()
    }
    const up = (e: KeyboardEvent): void => {
      if (keyboard.current && e.code === 'KeyM') {
        keyboard.current = false
        void endVoice()
      }
    }
    const blur = (): void => {
      if (!keyboard.current) return
      keyboard.current = false
      void endVoice(true)
    }
    window.addEventListener('keydown', down)
    window.addEventListener('keyup', up)
    window.addEventListener('blur', blur)
    return () => {
      window.removeEventListener('keydown', down)
      window.removeEventListener('keyup', up)
      window.removeEventListener('blur', blur)
    }
  })
  const request = state.request
  const task = state.task
  const safeApproval = request?.kind === 'approve' && !!request.ask.trim() && !state.limited
  const icon = thothTrayIcon(state)
  const taskPercent =
    task && task.total > 0 ? Math.min(100, Math.max(0, (task.done / task.total) * 100)) : 0
  return (
    <main className="th-panel">
      <header className="th-head">
        <Glyph state={state} />
        <div className="th-grow">
          <h1>Thoth</h1>
          <p>
            <span className={'th-connection ' + (state.connected ? 'connected' : '')} />{' '}
            {state.connected ? 'Edge Brain connected' : 'Edge Brain disconnected'}
          </p>
          {icon !== 'offline' && (
            <p>
              {THOTH_TRAY_LABEL[icon]}
              {state.active > 0 ? ' · ' + state.active + ' active' : ''}
            </p>
          )}
        </div>
        <button disabled={busy} className="th-link" onClick={() => void action({ kind: 'app' })}>
          Open app ↗
        </button>
      </header>
      <section className="th-scroll" aria-label="Current attention and context">
        {request && (
          <article className="th-request">
            <h2>
              {request.kind === 'approve'
                ? 'Approval required'
                : request.kind === 'integration'
                  ? 'Integration needed'
                  : 'Input needed'}
              {state.waiting > 1 ? ' · ' + state.waiting + ' requests' : ''}
            </h2>
            <p className="th-title">
              {request.taskTitle} · {request.title}
            </p>
            <p className="th-detail">{request.ask || 'Open the task to review this request.'}</p>
            <div className="th-actions">
              {safeApproval && (
                <>
                  <button
                    disabled={busy}
                    className="th-primary"
                    onClick={() =>
                      void action({
                        kind: 'approve',
                        session: state.session,
                        request,
                        approve: true
                      })
                    }
                  >
                    Approve
                  </button>
                  <button
                    disabled={busy}
                    onClick={() =>
                      void action({
                        kind: 'approve',
                        session: state.session,
                        request,
                        approve: false
                      })
                    }
                  >
                    Decline
                  </button>
                </>
              )}
              <button
                disabled={busy}
                onClick={() => void action({ kind: 'task', taskId: request.taskId })}
              >
                View task ↗
              </button>
            </div>
          </article>
        )}
        {task && (
          <article className="th-task">
            <div className="th-row">
              <h2>{task.title}</h2>
              <span>
                {task.done}/{task.total || '–'} stages
              </span>
            </div>
            <p>{task.detail}</p>
            {task.total > 0 && (
              <progress value={taskPercent} max={100} aria-label="Task progress" />
            )}
            <button
              disabled={busy}
              className="th-link"
              onClick={() => void action({ kind: 'task', taskId: task.id })}
            >
              View task ↗
            </button>
          </article>
        )}
        {state.answer && (
          <article className="th-context">
            <h2>Thoth&apos;s reply</h2>
            <p>{state.answer}</p>
          </article>
        )}
        {!state.answer && !request && state.finding && (
          <article className="th-context">
            <h2>Latest finding</h2>
            <p>{state.finding}</p>
          </article>
        )}
        {!state.connected && (
          <p className="th-empty">Open the app to sign in or reconnect to your Edge Brain.</p>
        )}
      </section>
      <form
        className="th-composer"
        onSubmit={(event) => {
          event.preventDefault()
          const submitted = text.trim()
          if (submitted)
            void action({ kind: mode, text: submitted, session: state.session }).then((ok) => {
              if (ok) setText((draft) => (draft.trim() === submitted ? '' : draft))
            })
        }}
      >
        <textarea
          autoFocus
          aria-label="Message Thoth"
          rows={2}
          maxLength={8000}
          value={text}
          onChange={(e) => setText(e.target.value)}
          placeholder={mode === 'ask' ? 'Ask Thoth anything…' : 'Describe an outcome…'}
        />
        <div className="th-row">
          <button type="button" aria-pressed={mode === 'ask'} onClick={() => setMode('ask')}>
            Ask
          </button>
          <button
            type="button"
            aria-pressed={mode === 'delegate'}
            onClick={() => setMode('delegate')}
          >
            Delegate
          </button>
          <button
            type="button"
            className={voicePhase === 'listening' ? 'th-recording' : ''}
            disabled={busy || !state.connected || voicePhase === 'transcribing'}
            aria-label="Hold to dictate"
            aria-pressed={voicePhase === 'listening'}
            onPointerDown={(event) => {
              if (event.button === 0) {
                event.currentTarget.setPointerCapture?.(event.pointerId)
                beginVoice()
              }
            }}
            onPointerUp={() => void endVoice()}
            onPointerCancel={() => void endVoice(true)}
            onBlur={() => void endVoice(true)}
            onKeyDown={(event) => {
              if (event.key === ' ' || event.key === 'Enter') {
                event.preventDefault()
                if (!event.repeat) beginVoice()
              }
            }}
            onKeyUp={(event) => {
              if (event.key === ' ' || event.key === 'Enter') {
                event.preventDefault()
                void endVoice()
              }
            }}
          >
            {voicePhase === 'listening'
              ? '● Listening'
              : voicePhase === 'transcribing'
                ? 'Transcribing…'
                : 'Hold mic'}
          </button>
          <div className="th-grow" />
          <button
            className="th-primary"
            type="submit"
            disabled={busy || voicePhase !== 'idle' || !state.connected || !text.trim()}
          >
            {busy ? 'Working…' : 'Send ↑'}
          </button>
        </div>
      </form>
      {note && (
        <p className={error ? 'th-error' : 'th-note'} role={error ? 'alert' : 'status'}>
          {note}
        </p>
      )}
      <footer className="th-footer">
        <button
          disabled={busy || !state.session}
          aria-pressed={state.listening}
          onClick={() => void action({ kind: 'listen', session: state.session })}
        >
          {state.listening ? '● Mic capture on' : 'Ⅱ Mic paused'}
        </button>
        <button
          disabled={busy || !state.session}
          aria-pressed={state.quiet}
          onClick={() => void action({ kind: 'quiet', session: state.session })}
        >
          Quiet {state.quiet ? 'on' : 'off'}
        </button>
        <button disabled={busy} onClick={() => void action({ kind: 'settings' })}>
          Privacy ↗
        </button>
      </footer>
    </main>
  )
}
