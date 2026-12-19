import { useCallback, useEffect, useState } from 'react'
import { CircleCheck, Loader2, Plus, RefreshCw, Trash2 } from 'lucide-react'
import { toast } from '../../lib/toast'
import type { GoogleAccountInfo } from '../../../../shared/types'

// Multi Google account manager. Each account owns a persistent session
// partition in main — "Add account" opens a Google sign-in window on a fresh
// partition, and the list reflects the live cookie state per account.
export function GoogleAccountsSection(): React.JSX.Element {
  const [accounts, setAccounts] = useState<GoogleAccountInfo[]>([])
  const [busy, setBusy] = useState(false)
  const [hint, setHint] = useState('')

  const refresh = useCallback((): void => {
    window.omi
      .googleAccountsList?.()
      .then(setAccounts)
      .catch(() => {})
  }, [])

  useEffect(() => refresh(), [refresh])

  const connect = async (): Promise<void> => {
    if (busy) return
    setBusy(true)
    try {
      const res = await window.omi.googleAccountsConnect({
        hintEmail: hint.trim() || undefined
      })
      if (res.connected) {
        toast(`Connected ${res.account?.email ?? res.account?.label ?? 'account'}`, {
          tone: 'success'
        })
        setHint('')
      } else if (res.message) {
        toast('Account not connected', { tone: 'warn', body: res.message })
      }
      refresh()
    } catch (e) {
      toast('Could not connect account', { tone: 'error', body: (e as Error).message })
    } finally {
      setBusy(false)
    }
  }

  const disconnect = async (id: string): Promise<void> => {
    if (busy) return
    setBusy(true)
    try {
      await window.omi.googleAccountsDisconnect(id)
      toast('Account disconnected', { tone: 'success' })
      refresh()
    } catch (e) {
      toast('Could not disconnect', { tone: 'error', body: (e as Error).message })
    } finally {
      setBusy(false)
    }
  }

  const reconnect = async (a: GoogleAccountInfo): Promise<void> => {
    if (busy) return
    setBusy(true)
    try {
      const res = await window.omi.googleAccountsConnect({
        accountId: a.id,
        hintEmail: a.email
      })
      if (res.connected) toast('Account reconnected', { tone: 'success' })
      else if (res.message) toast('Reconnect failed', { tone: 'warn', body: res.message })
      refresh()
    } catch (e) {
      toast('Could not reconnect', { tone: 'error', body: (e as Error).message })
    } finally {
      setBusy(false)
    }
  }

  return (
    <div className="flex flex-col gap-2">
      {accounts.length === 0 && (
        <p className="text-sm text-text-tertiary">
          No Google accounts connected. Add one to search Drive and move files.
        </p>
      )}
      {accounts.map((a) => (
        <div
          key={a.id}
          className="glass-subtle flex items-center justify-between gap-3 rounded-xl px-4 py-3"
        >
          <div className="min-w-0">
            <div className="flex items-center gap-2 text-sm font-medium text-text-primary">
              {a.connected ? (
                <CircleCheck size={14} className="shrink-0 text-success" />
              ) : (
                <span className="h-[14px] w-[14px] shrink-0 rounded-full border border-[var(--border-strong)]" />
              )}
              <span className="truncate">{a.label}</span>
            </div>
            {a.email && a.email !== a.label && (
              <div className="mt-0.5 truncate text-xs text-text-tertiary">{a.email}</div>
            )}
            {!a.connected && (
              <div className="mt-0.5 text-xs text-text-quaternary">Session expired or signed out</div>
            )}
          </div>
          <div className="flex shrink-0 items-center gap-2">
            {!a.connected && (
              <button
                onClick={() => void reconnect(a)}
                disabled={busy}
                className="btn-ghost px-3 py-1.5 text-xs disabled:opacity-40"
                title="Re-open sign-in on this account's session"
              >
                <RefreshCw size={12} /> Reconnect
              </button>
            )}
            <button
              onClick={() => void disconnect(a.id)}
              disabled={busy}
              className="btn-ghost px-3 py-1.5 text-xs disabled:opacity-40"
              title="Remove account and clear its session"
            >
              <Trash2 size={12} /> Remove
            </button>
          </div>
        </div>
      ))}
      <div className="mt-1 flex items-center gap-2">
        <input
          value={hint}
          onChange={(e) => setHint(e.target.value)}
          placeholder="email hint (optional)"
          className="input-field max-w-[220px] px-3 py-2 text-sm"
        />
        <button
          onClick={() => void connect()}
          disabled={busy}
          className="btn-primary px-4 py-2 text-sm disabled:opacity-40"
        >
          {busy ? <Loader2 size={14} className="animate-spin" /> : <Plus size={14} />} Add account
        </button>
      </div>
    </div>
  )
}
