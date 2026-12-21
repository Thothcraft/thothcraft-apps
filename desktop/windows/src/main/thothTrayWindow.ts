import {
  BrowserWindow,
  ipcMain,
  powerMonitor,
  screen,
  globalShortcut,
  type Rectangle,
  type WebContents
} from 'electron'
import { join } from 'path'
import { is } from '@electron-toolkit/utils'
import { rendererBaseUrl } from './rendererServer'
import {
  EMPTY_THOTH_TRAY,
  positionThothPanel,
  trayActionAllowed,
  type ThothTrayAction,
  type ThothTrayCommand,
  type ThothTrayResult,
  type ThothTrayState
} from '../shared/thothTray'

const shortcut = process.env.OMI_THOTH_TRAY_SHORTCUT || 'CommandOrControl+Shift+Space'
const failure = (message: string): ThothTrayResult => ({ ok: false, message })
let panel: BrowserWindow | null = null
let requestedVisible = false
let panelReady = false
let ownerWindow: () => WebContents | null = () => null
let state = EMPTY_THOTH_TRAY
let locked = false
let sequence = 0
let shortcutRegistered = false
let pending:
  | {
      id: number
      session: string
      resolve: (result: ThothTrayResult) => void
      timer: ReturnType<typeof setTimeout>
    }
  | undefined
let showApp: () => void = () => {}
let updateIcon: (s: ThothTrayState) => void = () => {}
let getAnchor: () => Rectangle = () => ({ x: 0, y: 0, width: 0, height: 0 })

function isOwner(sender: WebContents): boolean {
  return sender === ownerWindow() && !sender.isDestroyed()
}
function isPanel(sender: WebContents): boolean {
  return !!panel && !panel.isDestroyed() && sender === panel.webContents
}
function finish(result: ThothTrayResult): void {
  if (!pending) return
  clearTimeout(pending.timer)
  const { resolve } = pending
  pending = undefined
  resolve(result)
}
function publish(s: ThothTrayState): void {
  if (pending && s.session !== pending.session) finish(failure('Session changed.'))
  if (s.session !== state.session) hide()
  if (!s.connected && state.connected) ownerWindow()?.send('tray:quick-cancel-voice')
  state = s
  updateIcon(s)
  if (panel && !panel.isDestroyed())
    panel.webContents.send('tray:quick-state', locked ? EMPTY_THOTH_TRAY : s)
}
function hide(): void {
  requestedVisible = false
  ownerWindow()?.send('tray:quick-cancel-voice')
  if (panel && !panel.isDestroyed()) panel.hide()
}
function lock(): void {
  locked = true
  hide()
  if (panel && !panel.isDestroyed()) panel.webContents.send('tray:quick-state', EMPTY_THOTH_TRAY)
}
function unlock(): void {
  locked = false
  if (panel && !panel.isDestroyed()) panel.webContents.send('tray:quick-state', state)
}
function ensurePanel(): BrowserWindow {
  if (panel && !panel.isDestroyed()) return panel
  const win = new BrowserWindow({
    width: 400,
    height: 540,
    show: false,
    frame: false,
    alwaysOnTop: true,
    resizable: false,
    skipTaskbar: true,
    backgroundColor: '#1d232a',
    webPreferences: {
      preload: join(__dirname, '../preload/index.js'),
      contextIsolation: true,
      sandbox: false,
      nodeIntegration: false,
      backgroundThrottling: false
    }
  })
  panel = win
  panelReady = false
  win.once('ready-to-show', () => {
    panelReady = true
    if (requestedVisible && !locked && !win.isDestroyed()) {
      win.show()
      win.focus()
    }
  })
  // No external navigation or popups; only the projected state and narrow actions are used.
  win.webContents.setWindowOpenHandler(() => ({ action: 'deny' }))
  win.webContents.on('will-navigate', (event) => event.preventDefault())
  win.on('blur', hide)
  win.on('closed', () => {
    if (panel === win) {
      panel = null
      panelReady = false
      requestedVisible = false
    }
  })
  win.webContents.on('before-input-event', (event, input) => {
    if (input.type === 'keyDown' && input.key === 'Escape') {
      event.preventDefault()
      hide()
    }
  })
  const base = is.dev ? process.env.ELECTRON_RENDERER_URL : rendererBaseUrl()
  const load = base
    ? win.loadURL(base.replace(/\/$/, '') + '/thoth-tray.html#/thoth-tray')
    : win.loadFile(join(__dirname, '../renderer/thoth-tray.html'), { hash: 'thoth-tray' })
  void load.catch(() => {
    if (!win.isDestroyed()) win.destroy()
    showApp()
  })
  return win
}

export function toggleThothTrayPanel(): void {
  if (locked) return
  if (requestedVisible) {
    hide()
    return
  }
  requestedVisible = true
  const win = ensurePanel()
  let anchor = { x: 0, y: 0, width: 0, height: 0 }
  try {
    anchor = getAnchor()
  } catch {
    /* Linux may not expose tray geometry */
  }
  const display =
    anchor.width && anchor.height
      ? screen.getDisplayMatching(anchor)
      : screen.getDisplayNearestPoint(screen.getCursorScreenPoint())
  // Wayland compositors can disallow client positioning. The same normal
  // utility window remains usable there even when placement is compositor-owned.
  try {
    win.setBounds(positionThothPanel(display.workArea, anchor, 400, 540))
  } catch {
    /* compositor owns position */
  }
  if (panelReady) {
    win.show()
    win.focus()
  }
}

export function registerThothTrayPanel(deps: {
  owner: () => WebContents | null
  showApp: () => void
  anchor: () => Rectangle
  update: (s: ThothTrayState) => void
}): void {
  ownerWindow = deps.owner
  const primary = ownerWindow()
  primary?.on('render-process-gone', () => publish(EMPTY_THOTH_TRAY))
  primary?.on('did-start-loading', () => publish(EMPTY_THOTH_TRAY))
  showApp = deps.showApp
  getAnchor = deps.anchor
  updateIcon = deps.update
  ipcMain.on('tray:quick-open', (event) => {
    if (isOwner(event.sender)) toggleThothTrayPanel()
  })
  ipcMain.on('tray:quick-publish', (event, next: ThothTrayState) => {
    if (isOwner(event.sender) && next && typeof next.session === 'string') publish(next)
  })
  ipcMain.handle('tray:quick-get', (event) =>
    isPanel(event.sender) && !locked ? state : EMPTY_THOTH_TRAY
  )
  ipcMain.on('tray:quick-result', (event, id: number, result: ThothTrayResult) => {
    if (isOwner(event.sender) && pending?.id === id) finish(result)
  })
  ipcMain.handle('tray:quick-action', async (event, action: ThothTrayAction) => {
    if (!isPanel(event.sender) || locked || !action || !trayActionAllowed(state, action))
      return failure('This action is no longer available.')
    if (action.kind === 'close') {
      hide()
      return { ok: true, message: '' }
    }
    if (action.kind === 'app') {
      hide()
      showApp()
      return { ok: true, message: '' }
    }
    const primary = ownerWindow()
    if (!primary || primary.isDestroyed()) return failure('Open Thothcraft and sign in.')
    if (action.kind === 'settings' || action.kind === 'task') {
      hide()
      showApp()
    }
    if (pending) return failure('Another request is still processing.')
    const id = ++sequence
    return await new Promise<ThothTrayResult>((resolve) => {
      pending = {
        id,
        session: state.session,
        resolve,
        timer: setTimeout(() => {
          finish(failure('No confirmation received. Check the main app before retrying.'))
        }, 250_000)
      }
      const command: ThothTrayCommand = { id, action }
      primary.send('tray:quick-command', command)
    })
  })
  powerMonitor.on('lock-screen', lock)
  powerMonitor.on('suspend', lock)
  powerMonitor.on('unlock-screen', unlock)
  powerMonitor.on('resume', unlock)
  try {
    shortcutRegistered = globalShortcut.register(shortcut, toggleThothTrayPanel)
  } catch {
    /* menu remains available */
  }
}
export function destroyThothTrayPanel(): void {
  ipcMain.removeAllListeners('tray:quick-open')
  ipcMain.removeAllListeners('tray:quick-publish')
  ipcMain.removeAllListeners('tray:quick-result')
  ipcMain.removeHandler('tray:quick-get')
  ipcMain.removeHandler('tray:quick-action')
  powerMonitor.removeListener('lock-screen', lock)
  powerMonitor.removeListener('suspend', lock)
  powerMonitor.removeListener('unlock-screen', unlock)
  powerMonitor.removeListener('resume', unlock)
  if (shortcutRegistered) globalShortcut.unregister(shortcut)
  shortcutRegistered = false
  finish(failure('Thothcraft is closing.'))
  panel?.destroy()
  panel = null
  state = EMPTY_THOTH_TRAY
}
