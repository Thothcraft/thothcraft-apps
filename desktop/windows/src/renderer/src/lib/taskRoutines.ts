// Task routines — multi-step agent runs with a chat-like management surface.
//
// A routine is a sequence of steps (search → approve → move → verify). Each run
// owns a message thread: the agent narrates what it's doing, posts an approval
// card with the found files, and the user answers with either the action
// buttons or plain chat ("approve all", "skip the pngs", "cancel"). Several
// runs may be in flight at once (multi-task) — the store fans out updates to
// all subscribers.
import type { DriveFileInfo } from '../../../shared/types'

export interface RoutineAction {
  id: string
  label: string
  kind?: 'primary' | 'danger' | 'ghost'
}

export interface RoutineMessage {
  id: string
  role: 'user' | 'agent' | 'system'
  text: string
  ts: number
  /** File list rendered as an approval card (per-file checkboxes). */
  files?: DriveFileInfo[]
  /** Buttons rendered under the message. */
  actions?: RoutineAction[]
}

export type StepStatus = 'pending' | 'running' | 'awaiting' | 'done' | 'failed' | 'skipped'
export interface RoutineStep {
  id: string
  label: string
  status: StepStatus
  detail?: string
}

export interface RoutineRun {
  id: string
  title: string
  state: 'running' | 'awaiting-approval' | 'done' | 'failed' | 'cancelled'
  createdAt: number
  steps: RoutineStep[]
  messages: RoutineMessage[]
  /** Desktop destination folder name for move runs. */
  destFolder?: string
}

interface PendingApproval {
  messageId: string
  files: DriveFileInfo[]
  resolve: (approved: DriveFileInfo[] | null) => void
}

interface InternalRun {
  run: RoutineRun
  approval: PendingApproval | null
  cancelled: boolean
}

let nextMsg = 0
const msgId = (): string => `m${++nextMsg}-${Date.now()}`

let nextRun = 0
const runId = (): string => `run-${++nextRun}-${Date.now().toString(36)}`

const runs = new Map<string, InternalRun>()
const listeners = new Set<() => void>()
// Snapshot cache: useSyncExternalStore requires a referentially-stable value
// between notifications — rebuild it only inside notify().
let snapshot: RoutineRun[] = []

function notify(): void {
  snapshot = [...runs.values()].map((r) => r.run).sort((a, b) => b.createdAt - a.createdAt)
  listeners.forEach((cb) => cb())
}

export function onRoutineRunsChange(cb: () => void): () => void {
  listeners.add(cb)
  return () => listeners.delete(cb)
}

export function getRoutineRuns(): RoutineRun[] {
  return snapshot
}

function mutate(id: string, fn: (r: InternalRun) => void): void {
  const r = runs.get(id)
  if (!r) return
  fn(r)
  notify()
}

function post(id: string, msg: Omit<RoutineMessage, 'id' | 'ts'>): string {
  const mid = msgId()
  mutate(id, (r) => r.run.messages.push({ ...msg, id: mid, ts: Date.now() }))
  return mid
}

function setStep(id: string, stepId: string, status: StepStatus, detail?: string): void {
  mutate(id, (r) => {
    const s = r.run.steps.find((x) => x.id === stepId)
    if (s) {
      s.status = status
      if (detail !== undefined) s.detail = detail
    }
  })
}

export interface DriveMoveArgs {
  accountId: string
  accountLabel: string
  query: string
  folderName: string
}

/**
 * The built-in "move files from Drive → new Desktop folder" routine:
 *   search → (await user approval of found files) → download each → verify.
 * Runs entirely against the account's session — the chat thread is the run log.
 */
export async function startDriveMoveRoutine(args: DriveMoveArgs): Promise<string> {
  const id = runId()
  const folder = args.folderName.trim() || `Drive import ${new Date().toISOString().slice(0, 10)}`
  runs.set(id, {
    run: {
      id,
      title: `Move Drive files → ~/Desktop/${folder}`,
      state: 'running',
      createdAt: Date.now(),
      destFolder: folder,
      steps: [
        { id: 'search', label: `Search Drive (${args.accountLabel})`, status: 'pending' },
        { id: 'approve', label: 'Approve found files', status: 'pending' },
        { id: 'move', label: `Move to ~/Desktop/${folder}`, status: 'pending' },
        { id: 'verify', label: 'Verify files landed', status: 'pending' }
      ],
      messages: []
    },
    approval: null,
    cancelled: false
  })
  post(id, {
    role: 'user',
    text: `Move the Drive files matching "${args.query}" into a new Desktop folder "${folder}" using ${args.accountLabel}.`
  })
  void executeDriveMove(id, args, folder)
  return id
}

async function executeDriveMove(id: string, args: DriveMoveArgs, folder: string): Promise<void> {
  try {
    // ── Step 1: search ────────────────────────────────────────────────────
    setStep(id, 'search', 'running')
    post(id, { role: 'agent', text: `Searching Drive for "${args.query}"…` })
    const res = await window.omi.driveSearch(args.accountId, args.query)
    if (runs.get(id)?.cancelled) return finish(id, 'cancelled')
    if (!res.ok) {
      setStep(id, 'search', 'failed', res.error)
      post(id, {
        role: 'agent',
        text: `Search failed: ${res.error ?? 'unknown error'}`,
        actions: [
          { id: 'retry', label: 'Retry search', kind: 'primary' },
          { id: 'cancel', label: 'Cancel run', kind: 'danger' }
        ]
      })
      return finish(id, 'failed')
    }
    setStep(id, 'search', 'done', `${res.files.length} file${res.files.length === 1 ? '' : 's'}`)
    if (res.files.length === 0) {
      post(id, { role: 'agent', text: 'No files matched that query.' })
      return finish(id, 'done')
    }

    // ── Step 2: approval ──────────────────────────────────────────────────
    setStep(id, 'approve', 'awaiting', `${res.files.length} found`)
    mutate(id, (r) => (r.run.state = 'awaiting-approval'))
    const mid = post(id, {
      role: 'agent',
      text: `Found ${res.files.length} file${res.files.length === 1 ? '' : 's'}. Review the list — only checked files will be moved:`,
      files: res.files,
      actions: [
        { id: 'approve', label: 'Approve checked files', kind: 'primary' },
        { id: 'approve-all', label: 'Approve all', kind: 'ghost' },
        { id: 'cancel', label: 'Cancel', kind: 'danger' }
      ]
    })
    const approved = await new Promise<DriveFileInfo[] | null>((resolve) => {
      mutate(id, (r) => (r.approval = { messageId: mid, files: res.files, resolve }))
    })
    if (runs.get(id)?.cancelled || approved === null) {
      setStep(id, 'approve', 'skipped', 'cancelled')
      return finish(id, 'cancelled')
    }
    if (approved.length === 0) {
      setStep(id, 'approve', 'skipped', 'nothing selected')
      post(id, { role: 'agent', text: 'No files approved — nothing to move.' })
      return finish(id, 'done')
    }
    setStep(id, 'approve', 'done', `${approved.length} approved`)
    post(id, {
      role: 'agent',
      text: `Approved ${approved.length} of ${res.files.length} — moving into ~/Desktop/${folder}.`
    })

    // ── Step 3: move (download each approved file) ────────────────────────
    setStep(id, 'move', 'running', `0/${approved.length}`)
    const moved: { file: DriveFileInfo; name: string; bytes: number }[] = []
    const failures: { file: DriveFileInfo; error: string }[] = []
    for (let i = 0; i < approved.length; i++) {
      if (runs.get(id)?.cancelled) return finish(id, 'cancelled')
      const f = approved[i]
      setStep(id, 'move', 'running', `${i + 1}/${approved.length} · ${f.name}`)
      const dl = await window.omi.driveDownload(args.accountId, f.id, folder, f.mimeType, f.name)
      if (dl.ok) {
        moved.push({ file: f, name: dl.name ?? f.name, bytes: dl.bytes ?? 0 })
        post(id, { role: 'agent', text: `✓ ${dl.name ?? f.name} (${fmtBytes(dl.bytes)})` })
      } else {
        failures.push({ file: f, error: dl.error ?? 'unknown' })
        post(id, {
          role: 'agent',
          text: `✗ ${f.name}: ${dl.error ?? 'download failed'}`
        })
      }
    }
    setStep(
      id,
      'move',
      failures.length ? 'failed' : 'done',
      `${moved.length}/${approved.length} moved`
    )

    // ── Step 4: verify ────────────────────────────────────────────────────
    setStep(id, 'verify', 'running')
    const listing = await window.omi.localfsListDesktopDir(folder)
    if (!listing.ok) {
      setStep(id, 'verify', 'failed', listing.error)
      post(id, { role: 'agent', text: `Verification failed: ${listing.error}` })
      return finish(id, moved.length > 0 ? 'done' : 'failed')
    }
    const present = new Map(listing.files.map((f) => [f.name, f.size]))
    const missing = moved.filter((m) => !present.has(m.name))
    const empty = moved.filter((m) => (present.get(m.name) ?? 0) === 0)
    if (missing.length === 0 && empty.length === 0 && failures.length === 0) {
      setStep(id, 'verify', 'done', `${moved.length} verified on disk`)
      post(id, {
        role: 'agent',
        text: `Verified: all ${moved.length} file${moved.length === 1 ? '' : 's'} exist in ~/Desktop/${folder} with non-zero size.`,
        actions: [{ id: 'reveal', label: `Open ~/Desktop/${folder}`, kind: 'primary' }]
      })
      return finish(id, 'done')
    }
    setStep(id, 'verify', 'failed', `${missing.length} missing, ${empty.length} empty`)
    post(id, {
      role: 'agent',
      text:
        `Verification found issues:` +
        (missing.length ? `\n• missing: ${missing.map((m) => m.name).join(', ')}` : '') +
        (empty.length ? `\n• zero bytes: ${empty.map((m) => m.name).join(', ')}` : '') +
        (failures.length ? `\n• failed: ${failures.map((f) => f.file.name).join(', ')}` : ''),
      actions: [
        { id: 'retry-failed', label: 'Retry failed files', kind: 'primary' },
        { id: 'reveal', label: `Open ~/Desktop/${folder}`, kind: 'ghost' },
        { id: 'close', label: 'Dismiss', kind: 'ghost' }
      ]
    })
    return finish(id, failures.length ? 'failed' : 'done')
  } catch (e) {
    post(id, { role: 'agent', text: `Run failed: ${(e as Error).message}` })
    return finish(id, 'failed')
  }
}

function finish(id: string, state: RoutineRun['state']): void {
  mutate(id, (r) => {
    r.run.state = state
    r.approval = null
  })
}

// ── User interaction ────────────────────────────────────────────────────────

/** Checkboxes in the approval card are kept renderer-side; on approve the
 *  caller passes the checked file ids. */
export function respondToApproval(id: string, actionId: string, selectedIds?: string[]): void {
  const r = runs.get(id)
  if (!r) return
  if (actionId === 'cancel') {
    cancelRoutine(id)
    return
  }
  if (r.approval && (actionId === 'approve' || actionId === 'approve-all')) {
    const pending = r.approval
    const chosen =
      actionId === 'approve-all'
        ? pending.files
        : pending.files.filter((f) => (selectedIds ?? []).includes(f.id))
    post(id, {
      role: 'user',
      text:
        actionId === 'approve-all'
          ? `Approve all ${pending.files.length} files.`
          : `Approve ${chosen.length} selected file${chosen.length === 1 ? '' : 's'}.`
    })
    mutate(id, (x) => (x.approval = null))
    pending.resolve(chosen)
    return
  }
  // Non-approval actions.
  if (actionId === 'reveal') {
    if (r.run.destFolder) void window.omi.localfsOpenDesktopDir(r.run.destFolder)
    return
  }
  if (actionId === 'retry' || actionId === 'retry-failed' || actionId === 'close') {
    post(id, { role: 'system', text: 'Start a new run to retry.' })
    return
  }
}

/** Chat input: typed management commands during a run. */
export function sendRoutineMessage(id: string, text: string): void {
  const r = runs.get(id)
  if (!r) return
  const t = text.trim()
  if (!t) return
  post(id, { role: 'user', text: t })
  const lower = t.toLowerCase()
  if (/\b(cancel|stop|abort)\b/.test(lower)) {
    cancelRoutine(id)
    return
  }
  if (r.approval) {
    if (/\b(all|approve all|yes all)\b/.test(lower)) {
      respondToApproval(id, 'approve-all')
      return
    }
    if (/\b(approve|yes|go ahead|proceed|ok)\b/.test(lower)) {
      respondToApproval(id, 'approve-all')
      return
    }
    // "skip <substr>" / "only <substr>" refine the selection.
    const skip = /\bskip\s+(.+)/.exec(lower)
    const only = /\bonly\s+(.+)/.exec(lower)
    if (skip) {
      const chosen = r.approval.files.filter((f) => !f.name.toLowerCase().includes(skip[1]))
      respondToApproval(id, 'approve', chosen.map((f) => f.id))
      return
    }
    if (only) {
      const chosen = r.approval.files.filter((f) => f.name.toLowerCase().includes(only[1]))
      respondToApproval(id, 'approve', chosen.map((f) => f.id))
      return
    }
    post(id, {
      role: 'agent',
      text: 'Waiting for approval — check files in the card above, or say "approve all", "only <text>", "skip <text>", or "cancel".'
    })
    return
  }
  post(id, {
    role: 'agent',
    text: 'Noted — the run is already underway. Say "cancel" to stop it.'
  })
}

export function cancelRoutine(id: string): void {
  const r = runs.get(id)
  if (!r) return
  r.cancelled = true
  if (r.approval) {
    const pending = r.approval
    r.approval = null
    pending.resolve(null)
  }
  post(id, { role: 'system', text: 'Run cancelled.' })
  finish(id, 'cancelled')
}

export function dismissRoutine(id: string): void {
  runs.delete(id)
  notify()
}

function fmtBytes(n: number | undefined): string {
  if (!n) return ''
  if (n < 1024) return `${n} B`
  if (n < 1024 * 1024) return `${(n / 1024).toFixed(1)} KB`
  return `${(n / (1024 * 1024)).toFixed(1)} MB`
}
