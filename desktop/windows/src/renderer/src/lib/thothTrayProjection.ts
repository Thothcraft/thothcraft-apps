import {
  EMPTY_THOTH_TRAY,
  type ThothTrayRequest,
  type ThothTrayState
} from '../../../shared/thothTray'
import type { ThothTask } from './thothTasks'

export function waitingRequests(tasks: ThothTask[]): ThothTrayRequest[] {
  return tasks
    .filter((task) => task.status === 'waiting' && !task.legacy)
    .flatMap((task) =>
      task.steps
        .filter((step) => step.status === 'waiting')
        .map((step) => ({
          taskId: task.id,
          stepId: step.id,
          taskTitle: task.title,
          title: step.title,
          ask: step.ask,
          kind: step.kind
        }))
    )
}

export function projectThothTray(input: {
  session: string
  presence?: string
  listening: boolean
  quiet: boolean
  tasks?: ThothTask[]
  taskError?: boolean
  answer?: string
  finding?: string
}): ThothTrayState {
  const { session, presence, listening, quiet } = input
  const base = { ...EMPTY_THOTH_TRAY, session, listening, quiet }
  if (!session || !presence || ['offline', 'disconnected'].includes(presence)) return base
  const tasks = input.taskError ? [] : (input.tasks ?? [])
  const active = tasks.filter((task) =>
    ['queued', 'running', 'waiting', 'paused'].includes(task.status)
  )
  const requests = waitingRequests(active)
  const request = requests[0]
  // Never duplicate the request as a second progress row.
  const task = active.find(
    (t) => t.id !== request?.taskId && ['running', 'queued', 'paused'].includes(t.status)
  )
  const step = task?.steps.find((s) => s.status === 'running')
  return {
    ...base,
    connected: true,
    limited: presence === 'degraded' || !!input.taskError || !input.tasks,
    reasoning: ['reasoning', 'starting'].includes(presence),
    active: active.length,
    waiting: requests.length,
    request,
    task: task && {
      id: task.id,
      title: task.title,
      done: task.progress.done,
      total: task.progress.total,
      detail: step?.progress || step?.title || task.status
    },
    answer: input.answer,
    finding: input.finding
  }
}
