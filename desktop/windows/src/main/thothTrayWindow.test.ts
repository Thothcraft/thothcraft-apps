import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { EventEmitter } from 'node:events'
import type { WebContents } from 'electron'
import { EMPTY_THOTH_TRAY, type ThothTrayCommand } from '../shared/thothTray'

const mock = vi.hoisted(() => {
  const handlers = new Map<string, (...args: unknown[]) => unknown>()
  return {
    handlers,
    events: new Map<string, (...args: unknown[]) => unknown>(),
    windows: [] as unknown[]
  }
})
vi.mock('electron', async () => {
  const { EventEmitter } = await import('node:events')
  class Window extends EventEmitter {
    visible = false
    destroyed = false
    webContents = Object.assign(new EventEmitter(), {
      send: vi.fn(),
      isDestroyed: () => false,
      setWindowOpenHandler: vi.fn()
    })
    constructor() {
      super()
      mock.windows.push(this)
    }
    isDestroyed(): boolean {
      return this.destroyed
    }
    isVisible(): boolean {
      return this.visible
    }
    show(): void {
      this.visible = true
    }
    focus = vi.fn()
    hide(): void {
      this.visible = false
    }
    destroy(): void {
      this.destroyed = true
      this.emit('closed')
    }
    setBounds = vi.fn()
    loadFile = vi.fn().mockResolvedValue(undefined)
    loadURL = vi.fn().mockResolvedValue(undefined)
  }
  return {
    BrowserWindow: Window,
    ipcMain: {
      on: (channel: string, callback: (...args: unknown[]) => unknown) =>
        mock.events.set(channel, callback),
      handle: (channel: string, callback: (...args: unknown[]) => unknown) =>
        mock.handlers.set(channel, callback),
      removeAllListeners: (name: string) => mock.events.delete(name),
      removeHandler: (name: string) => mock.handlers.delete(name)
    },
    powerMonitor: new EventEmitter(),
    screen: {
      getDisplayNearestPoint: () => ({ workArea: { x: 0, y: 0, width: 1000, height: 800 } }),
      getDisplayMatching: () => ({ workArea: { x: 0, y: 0, width: 1000, height: 800 } }),
      getCursorScreenPoint: () => ({ x: 0, y: 0 })
    },
    globalShortcut: { register: vi.fn(() => true), unregister: vi.fn() }
  }
})
vi.mock('./rendererServer', () => ({ rendererBaseUrl: () => 'http://localhost:1234' }))
vi.mock('@electron-toolkit/utils', () => ({ is: { dev: false } }))
import {
  registerThothTrayPanel,
  destroyThothTrayPanel,
  toggleThothTrayPanel
} from './thothTrayWindow'
import { powerMonitor } from 'electron'

const primary = Object.assign(new EventEmitter(), { send: vi.fn(), isDestroyed: () => false })
const state = { ...EMPTY_THOTH_TRAY, session: 'owner', connected: true, listening: true }
const emit = (channel: string, sender: unknown, ...args: unknown[]): unknown =>
  mock.events.get(channel)?.({ sender }, ...args)
const invoke = (channel: string, sender: unknown, ...args: unknown[]): unknown =>
  mock.handlers.get(channel)?.({ sender }, ...args)
type WindowStub = EventEmitter & { webContents: unknown; isVisible: () => boolean }
beforeEach(() => {
  mock.windows.length = 0
  primary.send.mockClear()
  registerThothTrayPanel({
    owner: () => primary as unknown as WebContents,
    showApp: vi.fn(),
    update: vi.fn(),
    anchor: () => ({ x: 0, y: 0, width: 0, height: 0 })
  })
  emit('tray:quick-publish', primary, state)
  primary.send.mockClear()
})
afterEach(() => {
  powerMonitor.emit('unlock-screen')
  destroyThothTrayPanel()
  primary.removeAllListeners()
})
function open(): WindowStub {
  toggleThothTrayPanel()
  const win = mock.windows[0] as WindowStub
  win.emit('ready-to-show')
  return win
}

describe('native tray window IPC and lifecycle', () => {
  it('opens the compact window, ignores unrelated senders, forwards and waits for a real owner result', async () => {
    const win = open()
    expect(win.isVisible()).toBe(true)
    expect(invoke('tray:quick-get', {})).toEqual(EMPTY_THOTH_TRAY)
    expect(invoke('tray:quick-get', win.webContents)).toEqual(state)
    const result = invoke('tray:quick-action', win.webContents, {
      kind: 'ask',
      session: 'owner',
      text: 'Hello'
    })
    const command = primary.send.mock.calls[0][1] as ThothTrayCommand
    expect(command.action).toEqual({ kind: 'ask', session: 'owner', text: 'Hello' })
    emit('tray:quick-result', {}, command.id, { ok: true, message: 'fake' })
    emit('tray:quick-result', primary, command.id, { ok: true, message: 'confirmed' })
    await expect(result).resolves.toEqual({ ok: true, message: 'confirmed' })
  })
  it('rejects stale and forged commands, clears state on owner switch and hides on lock', async () => {
    const win = open()
    await expect(
      invoke('tray:quick-action', {}, { kind: 'ask', session: 'owner', text: 'Hello' })
    ).resolves.toMatchObject({ ok: false })
    await expect(
      invoke('tray:quick-action', win.webContents, { kind: 'ask', session: 'old', text: 'Hello' })
    ).resolves.toMatchObject({ ok: false })
    expect(primary.send).not.toHaveBeenCalled()
    const pending = invoke('tray:quick-action', win.webContents, {
      kind: 'delegate',
      session: 'owner',
      text: 'Mark'
    })
    emit('tray:quick-publish', primary, { ...state, session: 'new-owner' })
    await expect(pending).resolves.toMatchObject({ ok: false })
    expect(win.isVisible()).toBe(false)
    toggleThothTrayPanel()
    powerMonitor.emit('lock-screen')
    expect(win.isVisible()).toBe(false)
    expect(invoke('tray:quick-get', win.webContents)).toEqual(EMPTY_THOTH_TRAY)
  })
})
