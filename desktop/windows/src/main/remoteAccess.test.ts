import { describe, expect, it } from 'vitest'
import { mkdtempSync, readFileSync, existsSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { authorizeKey, provisionRemoteAccess, type RemoteAccessDeps } from './remoteAccess'

const KEY = 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA thothcraft-edge-brain'

function deps(overrides: Partial<RemoteAccessDeps> = {}): RemoteAccessDeps {
  return {
    apiBase: 'http://brain.local:18000',
    token: 'tok',
    homeDir: mkdtempSync(join(tmpdir(), 'ra-')),
    sshUser: 'gad',
    deviceName: 'host',
    addresses: ['10.0.0.2'],
    consent: true,
    promptConsent: async () => true,
    saveConsent: () => {},
    enableSshd: async () => {},
    hostPublicKeys: async () => ['ssh-ed25519 AAAAHOSTKEY host'],
    fetchImpl: async () => new Response('{}', { status: 200 }),
    ...overrides
  }
}

describe('authorizeKey', () => {
  it('writes the key once and dedupes on repeat', () => {
    const home = mkdtempSync(join(tmpdir(), 'ra-'))
    authorizeKey(home, KEY)
    authorizeKey(home, KEY)
    const body = readFileSync(join(home, '.ssh', 'authorized_keys'), 'utf8')
    expect(body.trim().split('\n')).toHaveLength(1)
  })
  it('rejects a malformed key', () => {
    const home = mkdtempSync(join(tmpdir(), 'ra-'))
    expect(() => authorizeKey(home, 'not-a-key')).toThrow('malformed')
    expect(existsSync(join(home, '.ssh', 'authorized_keys'))).toBe(false)
  })
})

describe('provisionRemoteAccess', () => {
  it('prompts once, installs the key, enables sshd, registers', async () => {
    const calls: string[] = []
    let postBody: Record<string, unknown> = {}
    let savedConsent: boolean | undefined
    const home = mkdtempSync(join(tmpdir(), 'ra-'))
    const fetchImpl: typeof fetch = async (url, init) => {
      calls.push(`${init?.method ?? 'GET'} ${url}`)
      if (init?.method === 'POST') postBody = JSON.parse(String(init.body))
      if (String(url).endsWith('ssh-public-key')) {
        return new Response(JSON.stringify({ public_key: KEY }), { status: 200 })
      }
      return new Response(JSON.stringify({ registered: true, verified: true }), { status: 201 })
    }
    const result = await provisionRemoteAccess(
      deps({
        homeDir: home,
        consent: null,
        promptConsent: async () => true,
        saveConsent: (g) => {
          savedConsent = g
        },
        enableSshd: async () => {
          calls.push('sshd')
        },
        fetchImpl
      })
    )
    expect(result).toEqual({ ok: true, registered: true, sshd: 'enabled' })
    expect(savedConsent).toBe(true)
    expect(calls[0]).toBe('GET http://brain.local:18000/v1/edge/ssh-public-key')
    expect(calls[1]).toBe('sshd')
    expect(calls[2]).toBe('POST http://brain.local:18000/v1/edge/devices/ssh')
    expect(postBody.host_public_keys).toEqual(['ssh-ed25519 AAAAHOSTKEY host'])
    expect(readFileSync(join(home, '.ssh', 'authorized_keys'), 'utf8')).toContain(KEY)
  })

  it('does nothing when the user declines', async () => {
    const fetchImpl: typeof fetch = async () => {
      throw new Error('should not fetch')
    }
    const result = await provisionRemoteAccess(
      deps({ consent: null, promptConsent: async () => false, fetchImpl })
    )
    expect(result).toEqual({ ok: true, registered: false, sshd: 'unavailable' })
  })

  it('never registers when sshd cannot be enabled', async () => {
    const fetchImpl: typeof fetch = async (url) =>
      String(url).endsWith('ssh-public-key')
        ? new Response(JSON.stringify({ public_key: KEY }), { status: 200 })
        : new Response(JSON.stringify({ registered: true, verified: true }), { status: 201 })
    const result = await provisionRemoteAccess(
      deps({
        enableSshd: async () => {
          throw new Error('no sshd')
        },
        fetchImpl
      })
    )
    expect(result.ok).toBe(false)
  })

  it('fails cleanly when the brain lacks the route', async () => {
    const fetchImpl: typeof fetch = async () => new Response('nf', { status: 404 })
    const result = await provisionRemoteAccess(deps({ fetchImpl }))
    expect(result.ok).toBe(false)
    if (!result.ok) expect(result.error).toContain('404')
  })
})

describe('paired Brain checks', () => {
  it.each([KEY + '\nssh-ed25519 x', 'ssh-ed25519 bad', 'ssh-rsa bad'])('rejects invalid keys before writing', key => {
    const home = mkdtempSync(join(tmpdir(), 'ra-'))
    expect(() => authorizeKey(home, key)).toThrow()
    expect(existsSync(join(home, '.ssh', 'authorized_keys'))).toBe(false)
  })
  it('rejects an unpaired or replacement key before elevation', async () => {
    let elevated = false
    const result = await provisionRemoteAccess(deps({
      trustedKey: 'different', platform: 'win32',
      enableSshd: async () => { elevated = true },
      fetchImpl: async () => new Response(JSON.stringify({public_key: KEY, source_addresses:['10.0.0.4']}))
    }))
    expect(result.ok).toBe(false)
    expect(elevated).toBe(false)
  })
  it('restricts Windows source addresses and requires verified registration', async () => {
    const d = deps({platform:'win32', enableSshd: async sources => { expect(sources).toEqual(['100.77.0.8']) },
      fetchImpl: async url => new Response(JSON.stringify(String(url).endsWith('ssh-public-key')
        ? {public_key:KEY,source_addresses:['100.77.0.8','8.8.8.8']} : {registered:true,verified:false}))})
    expect((await provisionRemoteAccess(d)).ok).toBe(false)
    expect(readFileSync(join(d.homeDir,'.ssh','authorized_keys'),'utf8')).toContain('from="100.77.0.8",restrict ')
  })
})
