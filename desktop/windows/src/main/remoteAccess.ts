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
  enableSshd: () => Promise<void>
  /** Read the sshd host public keys (/etc/ssh/*_key.pub) so the brain can pin
   *  this host in known_hosts. Missing keys are simply absent. */
  hostPublicKeys: () => Promise<string[]>
  fetchImpl?: typeof fetch
  log?: (msg: string, extra?: unknown) => void
}

export type { RemoteAccessResult }

/** Dedupe-append the brain key into ~/.ssh/authorized_keys (0700/0600). */
export function authorizeKey(homeDir: string, publicKey: string): void {
  const dir = join(homeDir, '.ssh')
  mkdirSync(dir, { recursive: true })
  chmodSync(dir, 0o700)
  const path = join(dir, 'authorized_keys')
  const existing = existsSync(path) ? readFileSync(path, 'utf8') : ''
  const key = publicKey.trim()
  if (!key.startsWith('ssh-')) throw new Error('brain returned a malformed SSH public key')
  if (
    existing
      .split('\n')
      .some(
        (line) =>
          line.trim().split(/\s+/).slice(0, 2).join(' ') === key.split(/\s+/).slice(0, 2).join(' ')
      )
  ) {
    return
  }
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
  try {
    const res = await fetchImpl(`${apiBase}/v1/edge/ssh-public-key`, { headers })
    if (!res.ok) throw new Error(`ssh-public-key ${res.status}`)
    publicKey = ((await res.json()) as { public_key?: string }).public_key ?? ''
  } catch (e) {
    const error = `could not fetch brain SSH key: ${(e as Error).message}`
    log(error)
    return { ok: false, error }
  }

  try {
    authorizeKey(deps.homeDir, publicKey)
  } catch (e) {
    const error = `authorized_keys write failed: ${(e as Error).message}`
    log(error)
    return { ok: false, error }
  }

  let sshd: 'enabled' | 'unavailable' = 'enabled'
  try {
    await deps.enableSshd()
    log('ssh server enabled')
  } catch (e) {
    sshd = 'unavailable'
    log('sshd enable failed', { error: (e as Error).message })
  }

  let hostKeys: string[] = []
  try {
    hostKeys = await deps.hostPublicKeys()
  } catch (e) {
    log('host public keys unreadable', { error: (e as Error).message })
  }

  try {
    const res = await fetchImpl(`${apiBase}/v1/edge/devices/ssh`, {
      method: 'POST',
      headers: { ...headers, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        ssh_user: deps.sshUser,
        addresses: deps.addresses,
        port: 22,
        device_name: deps.deviceName,
        host_public_keys: hostKeys
      })
    })
    if (!res.ok) throw new Error(`register ${res.status}`)
    log('remote access registered with brain', { addresses: deps.addresses, sshd })
    return { ok: true, registered: true, sshd }
  } catch (e) {
    const error = `brain registration failed: ${(e as Error).message}`
    log(error)
    return { ok: false, error }
  }
}
