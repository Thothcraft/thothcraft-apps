// Tray is a projection, never a second chat/task authority.
export type ThothTrayIcon = 'ready' | 'working' | 'attention' | 'paused' | 'offline' | 'limited'
export type ThothTrayRequest = {
  taskId: string
  stepId: string
  taskTitle: string
  title: string
  ask: string
  kind: string
}
export type ThothTrayState = {
  session: string
  connected: boolean
  limited: boolean
  reasoning: boolean
  listening: boolean
  quiet: boolean
  active: number
  waiting: number
  request?: ThothTrayRequest
  task?: { id: string; title: string; done: number; total: number; detail: string }
  answer?: string
  finding?: string
}
export const EMPTY_THOTH_TRAY: ThothTrayState = {
  session: '',
  connected: false,
  limited: false,
  reasoning: false,
  listening: false,
  quiet: false,
  active: 0,
  waiting: 0
}
export function thothTrayIcon(s: ThothTrayState): ThothTrayIcon {
  if (!s.connected) return 'offline'
  if (s.waiting > 0 && !s.limited) return 'attention'
  if (s.limited) return 'limited'
  if (s.reasoning || s.active > 0) return 'working'
  if (!s.listening) return 'paused'
  return 'ready'
}
export const THOTH_TRAY_LABEL: Record<ThothTrayIcon, string> = {
  ready: 'Available',
  working: 'Working',
  attention: 'Needs your attention',
  paused: 'Microphone paused',
  offline: 'Edge Brain disconnected',
  limited: 'Limited access'
}
export function thothTrayTooltip(s: ThothTrayState): string {
  // Never display owner-specific task names or messages in the OS tooltip.
  return [
    'Thoth',
    THOTH_TRAY_LABEL[thothTrayIcon(s)],
    s.connected && s.waiting ? `${s.waiting} request(s)` : '',
    s.connected && s.active ? `${s.active} active` : '',
    s.quiet ? 'Quiet' : ''
  ]
    .filter(Boolean)
    .join(' · ')
}
export type ThothTrayAction =
  | { kind: 'ask' | 'delegate'; session: string; text: string }
  | { kind: 'approve'; session: string; request: ThothTrayRequest; approve: boolean }
  | { kind: 'listen' | 'quiet' | 'voice-start' | 'voice-stop' | 'voice-cancel'; session: string }
  | { kind: 'app' | 'settings' | 'close' }
  | { kind: 'task'; taskId: string }
export type ThothTrayResult = { ok: boolean; message: string; transcript?: string }
export type ThothTrayCommand = { id: number; action: ThothTrayAction }
export function sameThothRequest(a: ThothTrayRequest | undefined, b: ThothTrayRequest): boolean {
  return (
    !!a &&
    a.taskId === b.taskId &&
    a.stepId === b.stepId &&
    a.kind === b.kind &&
    a.title === b.title &&
    a.ask === b.ask &&
    a.taskTitle === b.taskTitle
  )
}
export function trayActionAllowed(state: ThothTrayState, action: ThothTrayAction): boolean {
  if (action.kind === 'app' || action.kind === 'settings' || action.kind === 'close') return true
  if (action.kind === 'task')
    return (
      state.connected &&
      (state.task?.id === action.taskId || state.request?.taskId === action.taskId)
    )
  if (!('session' in action) || !state.session || state.session !== action.session) return false
  if (action.kind === 'quiet' || action.kind === 'listen' || action.kind === 'voice-cancel')
    return true
  if (!state.connected) return false
  if (action.kind === 'voice-start' || action.kind === 'voice-stop') return true
  if (action.kind === 'approve')
    return (
      !state.limited &&
      action.request.kind === 'approve' &&
      !!action.request.ask.trim() &&
      sameThothRequest(state.request, action.request)
    )
  if (action.kind === 'ask' || action.kind === 'delegate')
    return !!action.text.trim() && action.text.length <= 8000
  return false
}
export type TrayBounds = { x: number; y: number; width: number; height: number }
export function positionThothPanel(
  work: TrayBounds,
  anchor: TrayBounds,
  width: number,
  height: number
): TrayBounds {
  const w = Math.min(width, work.width)
  const h = Math.min(height, work.height)
  const valid = anchor.width > 0 && anchor.height > 0
  const centerX = valid ? anchor.x + anchor.width / 2 : work.x + work.width
  const below = anchor.y + anchor.height + 8
  const above = anchor.y - h - 8
  const preferredY = valid
    ? below + h <= work.y + work.height
      ? below
      : above
    : work.y + work.height - h
  return {
    x: Math.round(Math.max(work.x, Math.min(centerX - w / 2, work.x + work.width - w))),
    y: Math.round(Math.max(work.y, Math.min(preferredY, work.y + work.height - h))),
    width: w,
    height: h
  }
}
