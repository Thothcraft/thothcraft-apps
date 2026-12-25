// Multi Google account connector (main process).
//
// Generalizes the Gmail "Option B" session connector: each connected Google
// account gets its OWN persistent Electron session partition
// (`persist:omi-google-<id>`), so the user can sign several accounts in side by
// side without the cookie jars colliding. The registry (id/label/email) lives
// in userData/google-accounts.json; the cookies live in Chromium's own
// encrypted cookie store per partition — we never touch DPAPI or another app's
// profile.
//
// The same partition backs both the Gmail-style reads and the Drive session
// client (driveSession.ts) — one Google sign-in covers every google.com /
// googleapis-adjacent endpoint the account can reach.
import { BrowserWindow, app, net, session, type Session } from 'electron'
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { randomUUID } from 'node:crypto'
import { hasGoogleAuthCookies, buildGmailLoginUrl } from './gmailSessionParse'
import {
  CHROME_UA,
  installChromeIdentityOnWindow,
  installGoogleSessionHeaders
} from './chromeCompat'
import { installContextMenu } from '../contextMenu'
import type { GoogleAccountInfo } from '../../shared/types'

const LOGIN_TIMEOUT_MS = 5 * 60_000
const HTTP_TIMEOUT_MS = 30_000

interface StoredGoogleAccount {
  id: string
  label: string
  email?: string
  partition: string
  addedAt: number
}

function registryPath(): string {
  return join(app.getPath('userData'), 'google-accounts.json')
}

function loadRegistry(): StoredGoogleAccount[] {
  try {
    if (!existsSync(registryPath())) return []
    const parsed = JSON.parse(readFileSync(registryPath(), 'utf8'))
    return Array.isArray(parsed?.accounts) ? (parsed.accounts as StoredGoogleAccount[]) : []
  } catch {
    return []
  }
}

function saveRegistry(accounts: StoredGoogleAccount[]): void {
  try {
    mkdirSync(dirname(registryPath()), { recursive: true })
    writeFileSync(registryPath(), JSON.stringify({ accounts }, null, 2), 'utf8')
  } catch {
    /* best-effort */
  }
}

export function partitionForAccount(accountId: string): string {
  return `persist:omi-google-${accountId}`
}

export function getAccountSession(accountId: string): Session {
  const ses = session.fromPartition(partitionForAccount(accountId))
  installGoogleSessionHeaders(ses)
  return ses
}

/** Cookie names present for google.com in this account's partition. */
async function authCookieNames(accountId: string): Promise<string[]> {
  try {
    const ses = getAccountSession(accountId)
    const cookies = await ses.cookies.get({ url: 'https://accounts.google.com/' })
    const mail = await ses.cookies.get({ url: 'https://mail.google.com/' })
    return [...cookies, ...mail].map((c) => c.name)
  } catch {
    return []
  }
}

export async function isAccountSignedIn(accountId: string): Promise<boolean> {
  return hasGoogleAuthCookies(await authCookieNames(accountId))
}

/** GET a URL over an account's partition session. Never throws. */
export function accountHttpGet(
  accountId: string,
  url: string,
  extraHeaders?: Record<string, string>
): Promise<{ status: number | null; body: string; error?: string }> {
  return new Promise((resolve) => {
    let settled = false
    const done = (r: { status: number | null; body: string; error?: string }): void => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve(r)
    }
    let request: Electron.ClientRequest
    try {
      request = net.request({
        method: 'GET',
        url,
        session: getAccountSession(accountId),
        redirect: 'follow'
      })
    } catch (e) {
      resolve({ status: null, body: '', error: (e as Error).message })
      return
    }
    request.setHeader('User-Agent', CHROME_UA)
    for (const [k, v] of Object.entries(extraHeaders ?? {})) request.setHeader(k, v)
    const timer = setTimeout(() => {
      try {
        request.abort()
      } catch {
        /* already finished */
      }
      done({ status: null, body: '', error: 'timeout' })
    }, HTTP_TIMEOUT_MS)
    request.on('response', (response) => {
      const chunks: Buffer[] = []
      response.on('data', (chunk: Buffer) => chunks.push(chunk))
      response.on('end', () =>
        done({ status: response.statusCode, body: Buffer.concat(chunks).toString('utf8') })
      )
      response.on('error', (err: Error) => done({ status: null, body: '', error: err.message }))
    })
    request.on('error', (err: Error) => done({ status: null, body: '', error: err.message }))
    request.end()
  })
}

/** GET a URL over an account's partition, returning the raw body + headers.
 *  Used by the Drive client for binary downloads (Buffer) and for
 *  content-disposition / content-type introspection. Never throws. */
export function accountHttpGetRaw(
  accountId: string,
  url: string,
  extraHeaders?: Record<string, string>
): Promise<{
  status: number | null
  body: Buffer
  headers: Record<string, string | string[]>
  error?: string
}> {
  return new Promise((resolve) => {
    let settled = false
    const done = (r: {
      status: number | null
      body: Buffer
      headers: Record<string, string | string[]>
      error?: string
    }): void => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve(r)
    }
    let request: Electron.ClientRequest
    try {
      request = net.request({
        method: 'GET',
        url,
        session: getAccountSession(accountId),
        redirect: 'follow'
      })
    } catch (e) {
      resolve({ status: null, body: Buffer.alloc(0), headers: {}, error: (e as Error).message })
      return
    }
    request.setHeader('User-Agent', CHROME_UA)
    for (const [k, v] of Object.entries(extraHeaders ?? {})) request.setHeader(k, v)
    const timer = setTimeout(() => {
      try {
        request.abort()
      } catch {
        /* already finished */
      }
      done({ status: null, body: Buffer.alloc(0), headers: {}, error: 'timeout' })
    }, HTTP_TIMEOUT_MS)
    request.on('response', (response) => {
      const chunks: Buffer[] = []
      response.on('data', (chunk: Buffer) => chunks.push(chunk))
      response.on('end', () =>
        done({
          status: response.statusCode,
          body: Buffer.concat(chunks),
          headers: (response.headers ?? {}) as Record<string, string | string[]>
        })
      )
      response.on('error', (err: Error) =>
        done({ status: null, body: Buffer.alloc(0), headers: {}, error: err.message })
      )
    })
    request.on('error', (err: Error) =>
      done({ status: null, body: Buffer.alloc(0), headers: {}, error: err.message })
    )
    request.end()
  })
}

/**
 * Best-effort account-email discovery after sign-in: the My Account page embeds
 * the signed-in email. Returns undefined when nothing parses — the account is
 * still usable, it just shows a label instead of an address.
 */
async function discoverAccountEmail(accountId: string): Promise<string | undefined> {
  const res = await accountHttpGet(accountId, 'https://myaccount.google.com/')
  if (res.status !== 200) return undefined
  const match =
    /"([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})"/.exec(res.body) ??
    /mailto:([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})/.exec(res.body) ??
    /data-email="([a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,})"/.exec(res.body)
  return match?.[1]
}

/** List registered accounts with live signed-in status. Never throws. */
export async function listGoogleAccounts(): Promise<GoogleAccountInfo[]> {
  const out: GoogleAccountInfo[] = []
  for (const a of loadRegistry()) {
    out.push({
      id: a.id,
      label: a.label,
      email: a.email,
      connected: await isAccountSignedIn(a.id),
      addedAt: a.addedAt
    })
  }
  return out
}

export interface GoogleConnectResult {
  connected: boolean
  account?: GoogleAccountInfo
  message?: string
}

/**
 * Open the Google sign-in window on a fresh account partition and register the
 * account once auth cookies land. `hintEmail` becomes Google's login_hint (the
 * "Continue as <account>" surface). Re-connecting an existing accountId reuses
 * its partition (re-auth of a stale session).
 */
export function connectGoogleAccount(opts: {
  accountId?: string
  hintEmail?: string
}): Promise<GoogleConnectResult> {
  const accountId = opts.accountId ?? randomUUID()
  const ses = getAccountSession(accountId)
  return new Promise((resolve) => {
    let settled = false
    const parent = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0] ?? undefined
    const win = new BrowserWindow({
      width: 520,
      height: 700,
      parent,
      show: false,
      title: 'Connect Google account',
      autoHideMenuBar: true,
      webPreferences: {
        session: ses,
        contextIsolation: true,
        nodeIntegration: false,
        sandbox: true
      }
    })
    installChromeIdentityOnWindow(win.webContents)
    installContextMenu(win)

    const cleanups: Array<() => void> = []
    const settle = (r: GoogleConnectResult): void => {
      if (settled) return
      settled = true
      cleanups.forEach((fn) => fn())
      resolve(r)
    }

    const finishConnected = async (): Promise<void> => {
      if (settled) return
      try {
        await ses.cookies.flushStore()
      } catch {
        /* best-effort */
      }
      const email = await discoverAccountEmail(accountId)
      const accounts = loadRegistry()
      const existing = accounts.findIndex((a) => a.id === accountId)
      const stored: StoredGoogleAccount = {
        id: accountId,
        label: email ?? opts.hintEmail ?? `Google account ${accounts.length + 1}`,
        email: email ?? opts.hintEmail,
        partition: partitionForAccount(accountId),
        addedAt: existing >= 0 ? accounts[existing].addedAt : Date.now()
      }
      if (existing >= 0) accounts[existing] = stored
      else accounts.push(stored)
      saveRegistry(accounts)
      settle({
        connected: true,
        account: { id: accountId, label: stored.label, email: stored.email, connected: true }
      })
      if (!win.isDestroyed()) win.close()
    }

    const check = async (): Promise<void> => {
      if (settled) return
      if (hasGoogleAuthCookies(await authCookieNames(accountId))) await finishConnected()
    }

    win.webContents.on('did-navigate', () => void check())
    win.webContents.on('did-navigate-in-page', () => void check())
    win.webContents.on('did-frame-navigate', () => void check())
    win.on('closed', () => settle({ connected: false, message: 'Sign-in window was closed.' }))

    const poll = setInterval(() => void check(), 1500)
    cleanups.push(() => clearInterval(poll))
    const timer = setTimeout(() => {
      settle({ connected: false, message: 'Timed out waiting for Google sign-in.' })
      if (!win.isDestroyed()) win.close()
    }, LOGIN_TIMEOUT_MS)
    cleanups.push(() => clearTimeout(timer))

    win.once('ready-to-show', () => win.show())
    void win.loadURL(buildGmailLoginUrl(opts.hintEmail), { userAgent: CHROME_UA })
  })
}

/** Remove an account: wipe its partition (cookies + storage) and drop the row. */
export async function disconnectGoogleAccount(accountId: string): Promise<void> {
  try {
    const ses = getAccountSession(accountId)
    await ses.clearStorageData({
      storages: ['cookies', 'localstorage', 'indexdb', 'serviceworkers']
    })
    await ses.clearCache()
  } catch {
    /* best-effort */
  }
  saveRegistry(loadRegistry().filter((a) => a.id !== accountId))
}

export async function renameGoogleAccount(accountId: string, label: string): Promise<void> {
  const accounts = loadRegistry()
  const a = accounts.find((x) => x.id === accountId)
  if (!a) return
  a.label = label.trim() || a.label
  saveRegistry(accounts)
}

/**
 * Run a Google OAuth consent page and capture the authorization code from its
 * loopback redirect (http://127.0.0.1:53682/?code=…) without a local server.
 * Used by Edge Brain task integrations: the brain owns the token; this window
 * only relays the one-time code. Reuses the hardened Chrome identity so Google
 * does not flag the window as an insecure embedded browser.
 */
export function googleOAuthCode(authUrl: string, redirectUri: string): Promise<{ code?: string; error?: string }> {
  const url = new URL(authUrl)
  if (url.protocol !== 'https:' || url.hostname !== 'accounts.google.com') {
    return Promise.resolve({ error: 'Not a Google consent URL' })
  }
  // Reuse an already signed-in account partition so consent is one click.
  const signedIn = loadRegistry()[0]
  const ses = signedIn ? getAccountSession(signedIn.id) : session.fromPartition('persist:omi-google-oauth')
  installGoogleSessionHeaders(ses)
  return new Promise((resolve) => {
    let settled = false
    const parent = BrowserWindow.getFocusedWindow() ?? BrowserWindow.getAllWindows()[0] ?? undefined
    const win = new BrowserWindow({
      width: 520, height: 720, parent, show: false, title: 'Connect Google Drive', autoHideMenuBar: true,
      webPreferences: { session: ses, contextIsolation: true, nodeIntegration: false, sandbox: true }
    })
    installChromeIdentityOnWindow(win.webContents)
    const settle = (r: { code?: string; error?: string }): void => {
      if (settled) return
      settled = true
      clearTimeout(timer)
      resolve(r)
      if (!win.isDestroyed()) win.close()
    }
    const intercept = (event: Electron.Event, target: string): void => {
      if (!target.startsWith(redirectUri)) return
      event.preventDefault()
      const back = new URL(target)
      if (back.origin !== 'http://127.0.0.1:53682' || back.pathname !== '/' ||
          !url.searchParams.get('state') || back.searchParams.get('state') !== url.searchParams.get('state')) {
        settle({ error: 'Unexpected Google sign-in response' })
        return
      }
      const code = back.searchParams.get('code')
      settle(code ? { code } : { error: back.searchParams.get('error') ?? 'No code returned' })
    }
    win.webContents.on('will-redirect', intercept)
    win.webContents.on('will-navigate', intercept)
    win.on('closed', () => settle({ error: 'Window closed' }))
    const timer = setTimeout(() => settle({ error: 'Timed out' }), LOGIN_TIMEOUT_MS)
    win.once('ready-to-show', () => win.show())
    void win.loadURL(authUrl, { userAgent: CHROME_UA })
  })
}
