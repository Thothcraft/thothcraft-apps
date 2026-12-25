import { omiApi } from './apiClient'

export type StepStatus = 'pending' | 'running' | 'waiting' | 'done' | 'failed' | 'cancelled'
export type TaskStep = {
  id: string
  kind: string
  title: string
  needs: string[]
  grp: string
  status: StepStatus
  progress: string
  output: string
  ask: string
  verified: string
  spec: Record<string, unknown>
}
export type ThothTask = {
  inbox?: 'mine' | 'city' | 'history'
  source?: string
  id: string
  title: string
  plan_issue?: string
  request?: string
  template: string
  status: 'pending_approval' | 'queued' | 'running' | 'waiting' | 'paused' | 'done' | 'failed' | 'cancelled'
  error: string
  notes: { at: number; text: string }[]
  params: Record<string, string>
  created: number
  updated: number
  progress: { done: number; total: number }
  steps: TaskStep[]
  /** Legacy /v1/local-tasks run flattened into the task list by the brain. */
  legacy?: boolean
  files?: string[]
}
export type TaskTemplate = { id: string; title: string; summary: string; params: Record<string, string>; steps: string[] }
export type ControlAction = 'replan' | 'launch' | 'modify' | 'pause' | 'resume' | 'stop' | 'retry' | 'augment' | 'answer' | 'approve'

export async function listThothTasks(canSend?: () => boolean): Promise<ThothTask[]> {
  return (await omiApi.get<{ tasks: ThothTask[] }>('/v1/thoth/tasks', { __canSend: canSend } as Parameters<typeof omiApi.get>[1])).data.tasks
}

export async function listTemplates(): Promise<TaskTemplate[]> {
  return (await omiApi.get<{ templates: TaskTemplate[] }>('/v1/thoth/templates')).data.templates
}

export async function createThothTask(body: {
  text?: string
  template?: string
  params?: Record<string, string>
}, canSend?: () => boolean): Promise<ThothTask> {
  return (await omiApi.post<ThothTask>('/v1/thoth/tasks', { ...body, source: 'desktop', autostart: false }, { timeout: 240_000, __canSend: canSend } as Parameters<typeof omiApi.post>[2])).data
}

export async function controlThothTask(
  id: string,
  action: ControlAction,
  extra: { text?: string; step?: string; approve?: boolean } = {},
  canSend?: () => boolean
): Promise<ThothTask> {
  return (await omiApi.post<ThothTask>(`/v1/thoth/tasks/${encodeURIComponent(id)}/control`, { action, ...extra }, { __canSend: canSend } as Parameters<typeof omiApi.post>[2])).data
}

export async function googleStatus(): Promise<{ connected: boolean; account: string | null }> {
  return (await omiApi.get<{ google: { connected: boolean; account: string | null } }>('/v1/thoth/integrations')).data.google
}

/** Brain owns the token; the desktop only runs the consent window and relays the code. */
export async function connectGoogleDrive(): Promise<string> {
  const start = (await omiApi.post<{ auth_url: string; redirect_uri: string; state: string }>('/v1/thoth/integrations/google/start')).data
  const result = await window.omi.googleOAuthCode(start.auth_url, start.redirect_uri)
  if (!result.code) throw new Error(result.error ?? 'Google sign-in did not finish')
  const done = (await omiApi.post<{ account: string }>('/v1/thoth/integrations/google/code', { code: result.code, state: start.state })).data
  return done.account
}

/** Layer steps by dependency depth for the graph view. */
export function layers(steps: TaskStep[]): TaskStep[][] {
  const depth = new Map<string, number>()
  const byId = new Map(steps.map((s) => [s.id, s]))
  const visit = (s: TaskStep, seen = new Set<string>()): number => {
    if (depth.has(s.id)) return depth.get(s.id)!
    if (seen.has(s.id)) return 0
    seen.add(s.id)
    const d = Math.max(-1, ...s.needs.map((n) => (byId.has(n) ? visit(byId.get(n)!, seen) : -1))) + 1
    depth.set(s.id, d)
    return d
  }
  steps.forEach((s) => visit(s))
  const out: TaskStep[][] = []
  steps.forEach((s) => (out[depth.get(s.id)!] ??= []).push(s))
  return out.filter(Boolean)
}
