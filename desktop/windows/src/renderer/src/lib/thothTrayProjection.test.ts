import { describe, expect, it } from 'vitest'
import { projectThothTray, waitingRequests } from './thothTrayProjection'
import type { ThothTask } from './thothTasks'

const task = (id: string, status: ThothTask['status']): ThothTask => ({
  id,
  title: id,
  template: 'task',
  status,
  error: '',
  notes: [],
  params: {},
  created: 0,
  updated: 0,
  progress: { done: 1, total: 2 },
  steps: [
    {
      id: 'step',
      title: 'Upload',
      kind: 'approve',
      needs: [],
      grp: '',
      status: status === 'waiting' ? 'waiting' : 'running',
      progress: 'Working',
      output: '',
      ask: 'Upload feedback.md?',
      verified: '',
      spec: {}
    }
  ]
})
const input = { session: 'owner-session', presence: 'available', listening: true, quiet: false }
describe('Thoth tray projection', () => {
  it('shows a scoped request and another active task, not a redundant row', () => {
    const s = projectThothTray({
      ...input,
      tasks: [task('marking', 'waiting'), task('synthesis', 'running'), task('done', 'done')]
    })
    expect(s.request?.taskId).toBe('marking')
    expect(s.task?.id).toBe('synthesis')
    expect(s.active).toBe(2)
    expect(s.waiting).toBe(1)
    expect(projectThothTray({ ...input, tasks: [task('marking', 'waiting')] }).task).toBeUndefined()
  })
  it('clears sensitive state on disconnect, missing session or failed task fetch', () => {
    const args = {
      ...input,
      tasks: [task('marking', 'waiting')],
      answer: 'private',
      finding: 'private'
    }
    for (const changes of [{ session: '' }, { presence: 'offline' }, { presence: undefined }]) {
      const s = projectThothTray({ ...args, ...changes })
      expect(s.connected).toBe(false)
      expect(s.request).toBeUndefined()
      expect(s.answer).toBeUndefined()
      expect(s.finding).toBeUndefined()
    }
    const degraded = projectThothTray({ ...args, taskError: true })
    expect(degraded.limited).toBe(true)
    expect(degraded.request).toBeUndefined()
  })
  it('ignores legacy runs that cannot be approved via the graph API', () => {
    expect(waitingRequests([{ ...task('legacy', 'waiting'), legacy: true }])).toEqual([])
  })
})
