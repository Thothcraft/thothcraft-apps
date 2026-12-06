// Electron wiring for the backend-mediated provider sign-in flow. The actual
// flow (loopback listener, authorize URL, token exchange) lives in
// src/main/auth/signInFlow.ts and is Electron-free; this file supplies
// the browser opener, file logging, and window surfacing.
import { app, ipcMain, shell } from 'electron'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import { appendFileSync } from 'fs'
import { join } from 'path'
import { startSignIn } from '../auth/signInFlow'
import type { SignInProvider, SignInResult } from '../../shared/types'

// Main-process console.log only reaches the dev-server terminal, which is easy
// to miss. Also append to userData/sign-in.log so a failed field sign-in
// can be traced after the fact (same pattern as integrations/oauth.ts).
function authLog(msg: string, extra?: unknown): void {
  const line = `[${new Date().toISOString()}] ${msg}${extra !== undefined ? ' ' + JSON.stringify(extra) : ''}`
  console.log('[sign-in]', line)
  try {
    appendFileSync(join(app.getPath('userData'), 'sign-in.log'), line + '\n')
  } catch {
    /* best-effort logging only */
  }
}

function apiBase(): string {
  const broker = import.meta.env.VITE_OMI_AUTH_API_BASE
  if (broker) {
    const url = new URL(broker)
    if (
      url.protocol !== 'https:' ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      url.pathname !== '/'
    ) {
      throw new Error('The Thothcraft sign-in broker must be an HTTPS origin')
    }
    return url.origin
  }
  return import.meta.env.VITE_OMI_API_BASE || 'https://api.omi.me'
}

const execFileAsync = promisify(execFile)

async function openAuthorizationBrowser(url: string): Promise<void> {
  if (process.platform === 'linux') {
    try {
      const { stdout } = await execFileAsync('xdg-settings', ['get', 'default-web-browser'], {
        timeout: 3_000
      })
      if (/^(firefox[._-]|org\.mozilla\.firefox\.)/i.test(stdout.trim())) {
        // On GNOME, the desktop opener can silently hand off to an existing
        // Firefox instance without bringing its authorization tab forward.
        try {
          await execFileAsync('firefox', ['--new-window', url], { timeout: 10_000 })
        } catch {
          // A confined Snap cannot always start as a child of the desktop app.
          // Ask the user's desktop service manager to launch that same browser.
          const desktop = ['DISPLAY', 'WAYLAND_DISPLAY', 'XAUTHORITY'].flatMap((key) =>
            process.env[key] ? [`--setenv=${key}=${process.env[key]}`] : []
          )
          await execFileAsync(
            'systemd-run',
            [
              '--user',
              '--quiet',
              '--wait',
              '--pipe',
              ...desktop,
              '/usr/bin/firefox',
              '--new-window',
              url
            ],
            { timeout: 10_000 }
          )
          authLog('Opened Firefox through the desktop session')
        }
        return
      }
    } catch {
      authLog('Direct browser launch unavailable; trying the system opener')
    }
  }
  await shell.openExternal(url)
}

/**
 * Register the auth IPC. `onSignedIn` surfaces the main window after the
 * loopback callback lands (the browser holds foreground focus at that point —
 * see index.ts for the focus-steal implementation).
 */
export function registerAuthHandlers(onSignedIn: () => void): void {
  ipcMain.handle('auth:signIn', async (_event, provider: unknown): Promise<SignInResult> => {
    if (provider !== 'google' && provider !== 'apple') {
      return { ok: false, error: 'Unsupported sign-in provider' }
    }
    if (import.meta.env.VITE_OMI_AUTH_API_BASE && provider !== 'google') {
      return { ok: false, error: 'Sign in with Google on the Thothcraft profile' }
    }
    authLog(`${provider} sign-in requested`)
    const result = await startSignIn(provider as SignInProvider, {
      apiBase: apiBase(),
      openExternal: openAuthorizationBrowser,
      log: authLog
    })
    if (result.ok) {
      authLog(`${provider} sign-in complete — surfacing window`)
      onSignedIn()
    }
    return result
  })
}
