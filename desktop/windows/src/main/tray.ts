// System-tray presence + close-to-tray control surface. The tray is the app's
// anchor while every window is hidden: it shows listening state, toggles the
// main window, and owns the only real Quit affordance. Pure presentation logic
// (icon/tooltip/menu label per state) lives in trayState.ts; this file is the
// Electron wiring.
import { Tray, Menu, ipcMain, nativeImage, type NativeImage } from 'electron'
import idleIconPath from '../../resources/tray/idle.ico?asset'
import listeningIconPath from '../../resources/tray/listening.ico?asset'
import pausedIconPath from '../../resources/tray/paused.ico?asset'
import thothAvailablePath from '../../resources/tray/thoth-available.png?asset'
import thothReasoningPath from '../../resources/tray/thoth-reasoning.png?asset'
import thothStartingPath from '../../resources/tray/thoth-starting.png?asset'
import thothDegradedPath from '../../resources/tray/thoth-degraded.png?asset'
import thothOfflinePath from '../../resources/tray/thoth-offline.png?asset'
import { buildTrayMenuTemplate, describeTray, isTrayState, type TrayState } from './trayState'

export interface TrayDeps {
  /** Surface + focus the main window (used by Open Thothcraft / Settings / left-click). */
  showMainWindow: () => void
  /** Hide the main window (left-click when it is already visible). */
  hideMainWindow: () => void
  /** Whether the main window is currently visible (drives left-click toggle). */
  isMainWindowVisible: () => boolean
  /** Tray Pause/Resume clicked — the renderer flips its pref and reports back. */
  toggleListening: () => void
  /** Settings menu item — show the window and route to Settings. */
  openSettings: () => void
  /** "Toggle OMI Bar" menu item — toggle the companion bar (fallback for
   *  when the global hotkey can't register, e.g. native Wayland). */
  openBar: () => void
  /** "Check for Updates" — run a manual update check (see updater.ts). */
  checkForUpdates: () => void
  /** "Screen Analysis" checkbox — flip the screenAnalysisEnabled master. The tray
   *  checkbox is refreshed from the persisted value via setTrayScreenCapture, so
   *  this only writes the setting (the coordinator re-syncs off that write). */
  toggleScreenCapture: () => void
  /** Quit for real. */
  quit: () => void
}

let tray: Tray | null = null
let deps: TrayDeps | null = null
let thoth = ''
function onThoth(_event: Electron.IpcMainEvent, value: unknown): void {
  if (
    typeof value === 'string' &&
    ['available', 'starting', 'reasoning', 'degraded', 'offline'].includes(value)
  ) {
    thoth = value
    render()
  }
}
let currentState: TrayState = 'idle'
let updateReady = false
// Reflects screenAnalysisEnabled for the "Screen Analysis" checkbox. Pushed in via
// setTrayScreenCapture (mirroring updateReady/setTrayUpdateReady) so the tray
// tracks the setting wherever it changes from — the menu toggle, a backend sync,
// or a future Settings switch. Seeded at createTray.
let screenCaptureEnabled = false

const iconPaths: Record<TrayState, string> = {
  idle: idleIconPath,
  listening: listeningIconPath,
  paused: pausedIconPath
}
// Edge builds carry the thoth mark + a presence dot; the listening icon still
// wins while actually recording since that is the signal that must not be
// missed. Non-edge builds never see these paths.
const thothIconPaths: Record<string, string> = {
  available: thothAvailablePath,
  reasoning: thothReasoningPath,
  starting: thothStartingPath,
  degraded: thothDegradedPath,
  offline: thothOfflinePath
}
const iconCache: Partial<Record<string, NativeImage>> = {}

function iconFor(state: TrayState, thothState: string): NativeImage {
  let path = iconPaths[state]
  let key: string = state
  if (
    import.meta.env.VITE_THOTHCRAFT_EDGE === '1' &&
    state !== 'listening' &&
    thothIconPaths[thothState]
  ) {
    key = 'thoth-' + thothState
    path = thothIconPaths[thothState]
  }
  const cached = iconCache[key]
  if (cached) return cached
  const img = nativeImage.createFromPath(path)
  iconCache[key] = img
  return img
}

export function createTray(d: TrayDeps): Tray {
  ipcMain.removeListener('tray:thoth', onThoth)
  ipcMain.on('tray:thoth', onThoth)
  deps = d
  tray = new Tray(iconFor(currentState, thoth))
  // Left-click toggles the main window (standard Windows tray behavior).
  tray.on('click', () => {
    if (!deps) return
    if (deps.isMainWindowVisible()) deps.hideMainWindow()
    else deps.showMainWindow()
  })
  render()
  return tray
}

function render(): void {
  if (!tray || tray.isDestroyed() || !deps) return
  const d = deps
  const p = describeTray(currentState, { updateReady })
  tray.setImage(iconFor(currentState, thoth))
  tray.setToolTip(thoth ? p.tooltip + ' · Thoth ' + thoth + ' · Edge Brain' : p.tooltip)
  // TrayDeps is a superset of TrayMenuActions, so it satisfies the pure builder's
  // action interface directly.
  tray.setContextMenu(
    Menu.buildFromTemplate(
      buildTrayMenuTemplate(
        {
          toggleLabel: p.toggleLabel,
          screenCaptureEnabled,
          // Edge builds gate every proactive assistant off — the checkbox would
          // flip a setting nothing consumes.
          screenAnalysisAvailable: import.meta.env.VITE_THOTHCRAFT_EDGE !== '1',
          // setBarEnabled is a no-op on Linux — the persistent bar can't be
          // parked off-screen on tiling compositors, so the toggle is dead.
          barAvailable: process.platform === 'win32',
          // updater.start() gates on win32 — on Linux the item can only fail.
          updatesAvailable: process.platform === 'win32'
        },
        d
      )
    )
  )
}

/** Update the tray to reflect the renderer's reported listening state. */
export function updateTrayState(state: unknown): void {
  if (!isTrayState(state) || state === currentState) return
  currentState = state
  render()
}

/** Reflect a staged auto-update in the tray tooltip. */
export function setTrayUpdateReady(ready: boolean): void {
  if (updateReady === ready) return
  updateReady = ready
  render()
}

/** Reflect the current screenAnalysisEnabled value in the "Screen Analysis"
 *  checkbox. Called on startup (seed) and on every settings write, so the tray
 *  stays in sync no matter where the setting changes from. */
export function setTrayScreenCapture(enabled: boolean): void {
  if (screenCaptureEnabled === enabled) return
  screenCaptureEnabled = enabled
  render()
}

/** Whether a live Tray exists (E2E asserts the real thing, not a constant). */
export function isTrayCreated(): boolean {
  return !!tray && !tray.isDestroyed()
}

export function destroyTray(): void {
  ipcMain.removeListener('tray:thoth', onThoth)
  if (tray && !tray.isDestroyed()) tray.destroy()
  tray = null
  deps = null
}
