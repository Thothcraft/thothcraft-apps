// Edge-brain remote access: after the user signs in, offer to let the edge
// brain reach this machine over SSH. On consent we fetch the brain's public
// key (`GET /v1/edge/ssh-public-key`), install it in ~/.ssh/authorized_keys,
// ensure the OS SSH server is running, then report the endpoint back
// (`POST /v1/edge/devices/ssh`) so the brain knows where to connect.
//
// Electron-free (same shape as auth/signInFlow.ts): ipc/remoteAccess.ts
// supplies the consent dialog, the elevated sshd-enable glue, and the os/fs
// bits. Every step is best-effort — a failure is reported, never thrown
// through the sign-in path.

import {
  mkdirSync,
  readFileSync,
  appendFileSync,
  writeFileSync,
  chmodSync,
  existsSync
} from 'node:fs'
import { join } from 'node:path'
import { isIPv4 } from 'node:net'

export function privateIPv4(value: string): boolean {
  return isIPv4(value) && /^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[789]\d|1[01]\d|12[0-7])\.)/.test(value)
}

export function brainKey(publicKey: string): string {
  if (!/^ssh-ed25519 [A-Za-z0-9+/]{68}(?: [A-Za-z0-9_.-]+)?$/.test(publicKey) ||
      /[\r\n]/.test(publicKey) || !publicKey.startsWith('ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI')) {
    throw new Error('malformed Brain public key')
  }
  return publicKey.split(' ').slice(0, 2).join(' ')
}
import type { RemoteAccessResult } from '../shared/types'

export interface RemoteAccessDeps {
  apiBase: string
  token: string
  homeDir: string
  sshUser: string
  deviceName: string
  addresses: string[]
  /** Persisted decision: null = ask, true/false = remembered. */
  consent: boolean | null
  /** Show the one-time consent prompt; resolve true = user allowed. */
  promptConsent: () => Promise<boolean>
  /** Persist the consent decision. */
  saveConsent: (granted: boolean) => void
  /** Enable + start the OS SSH server (elevated). Throws on failure. */
  enableSshd: (sources: string[]) => Promise<void>
  platform?: NodeJS.Platform
  trustedKey?: string
  rememberKey?: (key: string) => void
  /** Read the sshd host public keys (/etc/ssh/*_key.pub) so the brain can pin
   *  this host in known_hosts. Missing keys are simply absent. */
  hostPublicKeys: () => Promise<string[]>
  fetchImpl?: typeof fetch
  log?: (msg: string, extra?: unknown) => void
}

export type { RemoteAccessResult }

/** Dedupe-append the brain key into ~/.ssh/authorized_keys (0700/0600). */
export function authorizeKey(homeDir: string, publicKey: string, sources: string[] = []): void {
  const identity = brainKey(publicKey)
  if (!sources.every(privateIPv4)) throw new Error('Invalid source address')
  const dir = join(homeDir, '.ssh')
  mkdirSync(dir, { recursive: true })
  chmodSync(dir, 0o700)
  const path = join(dir, 'authorized_keys')
  const existing = existsSync(path) ? readFileSync(path, 'utf8') : ''
  const key = (sources.length ? 'from="' + sources.join(',') + '",' : '') + 'restrict ' + publicKey
  if (existing.split('\n').some(line => !line.trimStart().startsWith('#') && line.includes(identity))) return
  if (existsSync(path)) {
    appendFileSync(path, (existing.endsWith('\n') || existing === '' ? '' : '\n') + key + '\n')
  } else {
    writeFileSync(path, key + '\n')
  }
  chmodSync(path, 0o600)
}

export async function provisionRemoteAccess(deps: RemoteAccessDeps): Promise<RemoteAccessResult> {
  const log = deps.log ?? ((): void => {})
  const apiBase = deps.apiBase.replace(/\/+$/, '')
  const fetchImpl = deps.fetchImpl ?? fetch
  const headers = { Authorization: `Bearer ${deps.token}` }

  let granted = deps.consent
  if (granted === null) {
    granted = await deps.promptConsent()
    deps.saveConsent(granted)
  }
  if (!granted) {
    log('remote access declined')
    return { ok: true, registered: false, sshd: 'unavailable' }
  }

  let publicKey: string
  let sources: string[] = []
  try {
    const res = await fetchImpl(`${apiBase}/v1/edge/ssh-public-key`, { headers, redirect: 'error', signal: AbortSignal.timeout(15000) })
    if (!res.ok) throw new Error(`ssh-public-key ${res.status}`)
    const doc = await res.json() as { public_key?: string, source_addresses?: string[] }
    publicKey = doc.public_key ?? ''
    const id = brainKey(publicKey)
    if (deps.trustedKey && deps.trustedKey !== id) throw new Error('Brain identity changed. Pair again before granting access.')
    sources = [...new Set((doc.source_addresses ?? []).filter(privateIPv4))]
    if (deps.platform === 'win32' && !sources.length) throw new Error('Configure a private Brain SSH address first.')
    if (!deps.addresses.some(privateIPv4)) throw new Error('Connect to a private network or Tailscale first.')
  } catch (e) {
    const error = `could not fetch brain SSH key: ${(e as Error).message}`
    log(error)
    return { ok: false, error }
  }

  const sshd = 'enabled' as const
  try {
    await deps.enableSshd(sources)
    authorizeKey(deps.homeDir, publicKey, sources)
    deps.rememberKey?.(brainKey(publicKey))
  } catch (e) {
    return { ok: false, error: 'SSH setup failed: ' + (e as Error).message }
  }

  let hostKeys: string[] = []
  try {
    hostKeys = await deps.hostPublicKeys()
  } catch (e) {
    log('host public keys unreadable', { error: (e as Error).message })
  }

  if (!hostKeys.length) return { ok: false, error: 'No SSH host public keys available.' }
  try {
    const res = await fetchImpl(`${apiBase}/v1/edge/devices/ssh`, {
      method: 'POST', redirect: 'error', signal: AbortSignal.timeout(55000),
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        ssh_user: deps.sshUser,
        addresses: deps.addresses.filter(privateIPv4).slice(0, 8),
        platform: deps.platform === 'win32' ? 'windows' : deps.platform === 'darwin' ? 'mac' : 'linux',
        port: 22,
        device_name: deps.deviceName,
        host_public_keys: hostKeys
      })
    })
    if (!res.ok) throw new Error(`register ${res.status}`)
    if ((await res.json() as { verified?: boolean }).verified !== true) {
      throw new Error('The Brain could not verify SSH access.')
    }
    log('remote access registered with brain', { addresses: deps.addresses, sshd })
    return { ok: true, registered: true, sshd }
  } catch (e) {
    const error = `brain registration failed: ${(e as Error).message}`
    log(error)
    return { ok: false, error }
  }
}
