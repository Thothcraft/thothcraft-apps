import { useCallback, useEffect, useRef, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { auth, onAuthStateChanged } from '../../lib/firebase'
import { getPreferences, onPreferencesChange, setPreferences } from '../../lib/preferences'
import { askThoth, useThoth } from '../../lib/thoth'
import { controlThothTask, createThothTask, listThothTasks } from '../../lib/thothTasks'
import { projectThothTray, waitingRequests } from '../../lib/thothTrayProjection'
import { startPttCapture } from '../../lib/ptt/capture'
import { transcribeThothVoice } from '../../lib/thothVoiceTransport'
import { ThothTrayVoice } from '../../lib/thothTrayVoice'
import { useResource } from '../edge/useResource'
import {
  sameThothRequest,
  trayActionAllowed,
  EMPTY_THOTH_TRAY,
  type ThothTrayResult
} from '../../../../shared/thothTray'

// The primary signed-in renderer is the sole network and mutation authority.
// Tray renderers see only this in-memory projection and never initialize Firebase.
export function ThothTrayHost(): null {
  const navigate = useNavigate()
  const [voice] = useState(
    () => new ThothTrayVoice((signal) => startPttCapture({ signal }), transcribeThothVoice)
  )
  useEffect(() => {
    const unsub = window.omi?.onThothTrayCancelVoice?.(() => voice.cancel())
    return () => {
      unsub?.()
      voice.cancel()
    }
  }, [voice])
  const [owner, setOwner] = useState(() => ({
    uid: auth.currentUser?.uid ?? '',
    session: crypto.randomUUID()
  }))
  const liveOwner = useRef(owner)
  const [prefs, setPrefs] = useState(getPreferences)
  const [quickTurn, setQuickTurn] = useState<{ session: string; id: string }>()
  const thoth = useThoth()
  const session = owner.uid && owner.uid === auth.currentUser?.uid ? owner.session : ''
  const loadQueue = useCallback(
    () =>
      listThothTasks(
        () =>
          !!session && liveOwner.current.session === session && auth.currentUser?.uid === owner.uid
      ),
    [session, owner.uid]
  )
  const queue = useResource('tray-' + session, loadQueue, !!session && !!thoth, 8_000)
  const retry = useRef(queue.retry)
  useEffect(() => {
    retry.current = queue.retry
  }, [queue.retry])
  useEffect(() => {
    const refresh = (): void => retry.current()
    window.addEventListener('thoth:tasks', refresh)
    return () => window.removeEventListener('thoth:tasks', refresh)
  }, [])
  useEffect(
    () =>
      onAuthStateChanged(auth, () => {
        const uid = auth.currentUser?.uid ?? ''
        if (uid !== liveOwner.current.uid) {
          const next = { uid, session: crypto.randomUUID() }
          liveOwner.current = next
          setOwner(next)
          voice.cancel()
          window.omi?.thothTrayPublish?.(EMPTY_THOTH_TRAY)
        }
      }),
    [voice]
  )
  useEffect(() => onPreferencesChange(setPrefs), [])
  useEffect(
    () =>
      window.omi?.onTrayToggleQuiet?.(() =>
        setPreferences({ thothQuiet: !getPreferences().thothQuiet })
      ),
    []
  )

  const answer =
    quickTurn?.session === session
      ? thoth?.turns.find((turn) => turn.turn_id === quickTurn?.id)?.answer
      : undefined
  const projection = projectThothTray({
    session,
    presence: thoth?.presence,
    listening: !!prefs.continuousRecording,
    quiet: !!prefs.thothQuiet,
    tasks: queue.data,
    taskError: !!queue.error,
    answer,
    finding: thoth?.working_context.recent_findings[0]
  })
  useEffect(() => {
    window.omi?.thothTrayPublish?.(projection)
  }, [projection])
  useEffect(() => () => window.omi?.thothTrayPublish?.(EMPTY_THOTH_TRAY), [])
  useEffect(
    () =>
      window.omi?.onThothTrayCommand?.(({ id, action }) => {
        const fail = (message: string): ThothTrayResult => ({ ok: false, message })
        const sameOwner = (): boolean =>
          !!session && liveOwner.current.session === session && auth.currentUser?.uid === owner.uid
        const execute = async (): Promise<ThothTrayResult> => {
          if (action.kind === 'settings') {
            navigate(session ? '/settings' : '/login')
            return { ok: true, message: '' }
          }
          if (!sameOwner() || !trayActionAllowed(projection, action))
            return fail('Request changed. Reopen Thoth.')
          if (action.kind === 'voice-cancel') {
            voice.cancel()
            return { ok: true, message: 'Dictation cancelled.' }
          }
          if (action.kind === 'voice-start') {
            await voice.begin()
            if (!sameOwner()) {
              voice.cancel()
              return fail('Session changed.')
            }
            return { ok: true, message: 'Listening…' }
          }
          if (action.kind === 'voice-stop') {
            const transcript = await voice.finish()
            if (!sameOwner()) return fail('Session changed.')
            return transcript.trim()
              ? { ok: true, message: 'Review the dictated text before sending.', transcript }
              : fail('No speech detected.')
          }
          if (action.kind === 'task') {
            navigate('/agent-tasks?run=' + encodeURIComponent(action.taskId))
            return { ok: true, message: '' }
          }
          if (action.kind === 'listen') {
            setPreferences({ continuousRecording: !getPreferences().continuousRecording })
            return { ok: true, message: 'Microphone preference updated.' }
          }
          if (action.kind === 'quiet') {
            setPreferences({ thothQuiet: !getPreferences().thothQuiet })
            return { ok: true, message: 'Notification preference updated.' }
          }
          if (action.kind === 'approve') {
            // Re-fetch and revalidate the exact prompt before the user-authorized write.
            const latest = await listThothTasks(sameOwner)
            if (
              !sameOwner() ||
              !waitingRequests(latest).some((r) => sameThothRequest(r, action.request))
            )
              return fail('Approval request changed. Review it in Tasks.')
            await controlThothTask(
              action.request.taskId,
              'approve',
              {
                step: action.request.stepId,
                approve: action.approve
              },
              sameOwner
            )
            retry.current()
            return sameOwner()
              ? { ok: true, message: action.approve ? 'Approval recorded.' : 'Decline recorded.' }
              : fail('Session changed.')
          }
          if (action.kind === 'delegate') {
            const task = await createThothTask({ text: action.text }, sameOwner)
            retry.current()
            return sameOwner()
              ? { ok: true, message: 'Task started: ' + task.title }
              : fail('Session changed.')
          }
          if (action.kind === 'ask') {
            const turnId = crypto.randomUUID()
            await askThoth(action.text, turnId, sameOwner)
            if (!sameOwner()) return fail('Session changed.')
            setQuickTurn({ session, id: turnId })
            return { ok: true, message: 'Sent to shared Thoth thread.' }
          }
          return fail('Unsupported action.')
        }
        void execute()
          .then((result) => window.omi.thothTrayResult(id, result))
          .catch(() => {
            window.omi.thothTrayResult(
              id,
              fail('No confirmation from Edge Brain. Check Tasks before retrying.')
            )
          })
      }),
    [projection, owner.uid, session, navigate, voice]
  )
  return null
}
