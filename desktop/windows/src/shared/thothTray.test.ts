import { describe, expect, it } from 'vitest'
import {
  EMPTY_THOTH_TRAY,
  positionThothPanel,
  sameThothRequest,
  thothTrayIcon,
  thothTrayTooltip,
  trayActionAllowed,
  type ThothTrayRequest
} from './thothTray'

const ready = { ...EMPTY_THOTH_TRAY, session: 'owner-session', connected: true, listening: true }
const request: ThothTrayRequest = {
  taskId: 'task-1',
  stepId: 'step-2',
  taskTitle: 'Private marking',
  title: 'Upload',
  ask: 'Upload feedback.md to Team 14?',
  kind: 'approve'
}
const pending = { ...ready, waiting: 1, request }
describe('Thoth native tray semantics', () => {
  it('distinguishes all six states; connectivity outranks stale requests', () => {
    expect(thothTrayIcon(ready)).toBe('ready')
    expect(thothTrayIcon({ ...ready, listening: false })).toBe('paused')
    expect(thothTrayIcon({ ...ready, reasoning: true, listening: false })).toBe('working')
    expect(thothTrayIcon(pending)).toBe('attention')
    expect(thothTrayIcon({ ...pending, connected: false })).toBe('offline')
    expect(thothTrayIcon({ ...pending, limited: true })).toBe('limited')
  })
  it('never puts private task details in the OS tooltip', () => {
    expect(thothTrayTooltip(pending)).toContain('1 request')
    expect(thothTrayTooltip(pending)).not.toContain(request.taskTitle)
    expect(thothTrayTooltip(pending)).not.toContain('feedback.md')
    expect(thothTrayTooltip(pending).length).toBeLessThan(127)
  })
  it('allows only current scoped approvals and rejects revised prompts, stale sessions and disconnected state', () => {
    const action = { kind: 'approve' as const, session: ready.session, request, approve: true }
    expect(trayActionAllowed(pending, action)).toBe(true)
    expect(trayActionAllowed(pending, { ...action, approve: false })).toBe(true)
    expect(
      trayActionAllowed(pending, {
        ...action,
        request: { ...request, ask: 'Upload somewhere else' }
      })
    ).toBe(false)
    expect(trayActionAllowed(pending, { ...action, session: 'old' })).toBe(false)
    expect(trayActionAllowed({ ...pending, limited: true }, action)).toBe(false)
    expect(trayActionAllowed({ ...pending, connected: false }, action)).toBe(false)
    expect(sameThothRequest(request, { ...request, stepId: 'other' })).toBe(false)
  })
  it('keeps the draft offline and permits local controls without a network connection', () => {
    expect(trayActionAllowed(ready, { kind: 'ask', session: ready.session, text: 'hello' })).toBe(
      true
    )
    expect(trayActionAllowed(ready, { kind: 'delegate', session: ready.session, text: ' ' })).toBe(
      false
    )
    expect(
      trayActionAllowed(
        { ...ready, connected: false },
        { kind: 'ask', session: ready.session, text: 'hello' }
      )
    ).toBe(false)
    expect(
      trayActionAllowed({ ...ready, connected: false }, { kind: 'quiet', session: ready.session })
    ).toBe(true)
    expect(trayActionAllowed(ready, { kind: 'task', taskId: 'unknown' })).toBe(false)
    expect(trayActionAllowed(pending, { kind: 'task', taskId: request.taskId })).toBe(true)
  })
  it('positions top and bottom trays and clamps secondary displays and missing geometry', () => {
    const work = { x: -1920, y: 24, width: 1920, height: 1016 }
    expect(positionThothPanel(work, { x: -10, y: 0, width: 20, height: 24 }, 400, 540)).toEqual({
      x: -400,
      y: 32,
      width: 400,
      height: 540
    })
    expect(positionThothPanel(work, { x: -200, y: 1040, width: 20, height: 20 }, 400, 540)).toEqual(
      { x: -400, y: 492, width: 400, height: 540 }
    )
    expect(positionThothPanel(work, { x: 0, y: 0, width: 0, height: 0 }, 400, 540)).toEqual({
      x: -400,
      y: 500,
      width: 400,
      height: 540
    })
  })
})
