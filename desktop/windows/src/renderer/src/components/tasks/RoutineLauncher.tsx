import { useEffect, useState, useSyncExternalStore } from 'react'
import { FolderInput, Play } from 'lucide-react'
import type { GoogleAccountInfo } from '../../../../shared/types'
import {
  getRoutineRuns,
  onRoutineRunsChange,
  startDriveMoveRoutine,
  type RoutineRun
} from '../../lib/taskRoutines'
import { RoutineRunCard } from './RoutineRunCard'

// Composer for the Drive → Desktop move routine plus the live list of routine
// runs. Runs are multi-task — starting one doesn't block the existing local
// task runner below.

function useRoutineRuns(): RoutineRun[] {
  return useSyncExternalStore(onRoutineRunsChange, getRoutineRuns)
}

export function RoutineLauncher(): React.JSX.Element {
  const runs = useRoutineRuns()
  const [accounts, setAccounts] = useState<GoogleAccountInfo[]>([])
  const [accountId, setAccountId] = useState('')
  const [query, setQuery] = useState('')
  const [folder, setFolder] = useState('')
  const [err, setErr] = useState('')

  useEffect(() => {
    window.omi
      .googleAccountsList?.()
      .then((list) => {
        const connected = list.filter((a) => a.connected)
        setAccounts(connected)
        if (connected.length > 0) setAccountId((prev) => prev || connected[0].id)
      })
      .catch(() => {})
  }, [])

  const account = accounts.find((a) => a.id === accountId)
  const canStart = !!account && !!query.trim()

  const start = (): void => {
    if (!account) return
    setErr('')
    void startDriveMoveRoutine({
      accountId: account.id,
      accountLabel: account.email || account.label,
      query: query.trim(),
      folderName: folder.trim()
    }).catch((e) => setErr((e as Error).message))
    setQuery('')
  }

  return (
    <div className="mb-6">
      <div className="glass-subtle rounded-xl p-4">
        <div className="mb-3 flex items-center gap-2 text-sm font-semibold text-text-primary">
          <FolderInput size={15} className="text-info" />
          Drive → Desktop routine
        </div>
        <div className="flex flex-wrap items-center gap-2">
          <select
            value={accountId}
            onChange={(e) => setAccountId(e.target.value)}
            className="input-field px-3 py-2 text-xs"
            style={{ maxWidth: 220 }}
            title="Google account"
          >
            {accounts.length === 0 && <option value="">Connect an account in Settings</option>}
            {accounts.map((a) => (
              <option key={a.id} value={a.id}>
                {a.email || a.label}
              </option>
            ))}
          </select>
          <input
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => e.key === 'Enter' && canStart && start()}
            placeholder="Drive search, e.g. name contains 'invoice'"
            className="input-field flex-1 px-3 py-2 text-xs"
            style={{ minWidth: 200 }}
          />
          <input
            value={folder}
            onChange={(e) => setFolder(e.target.value)}
            placeholder="Desktop folder name"
            className="input-field px-3 py-2 text-xs"
            style={{ width: 180 }}
          />
          <button onClick={start} disabled={!canStart} className="btn-primary px-3 py-2 text-xs">
            <Play size={13} /> Start routine
          </button>
        </div>
        {err && <div className="mt-2 text-xs text-error">{err}</div>}
      </div>
      <div className="mt-3 flex flex-col gap-3">
        {runs.map((r) => (
          <RoutineRunCard key={r.id} run={r} />
        ))}
      </div>
    </div>
  )
}
