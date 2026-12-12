// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { brainCandidates, clearBrain, loadBrain, saveBrain, findBrain } from './brain'

describe('brainCandidates', () => {
  it('puts the configured API base first', () => {
    const c = brainCandidates('http://10.0.0.59:18093')
    expect(c[0]).toEqual({ host: '10.0.0.59', port: 18093 })
  })

  it('includes mDNS hostnames and loopback dev ports', () => {
    const c = brainCandidates(undefined)
    expect(c).toContainEqual({ host: 'thoth-edge.local', port: 80 })
    expect(c).toContainEqual({ host: 'thoth.local', port: 80 })
    expect(c).toContainEqual({ host: '127.0.0.1', port: 18000 })
    expect(c).toContainEqual({ host: '127.0.0.1', port: 18093 })
  })

  it('does not duplicate the API base host among fallbacks', () => {
    const c = brainCandidates('http://thoth-edge.local:80')
    expect(c.filter((x) => x.host === 'thoth-edge.local')).toHaveLength(1)
  })
})

describe('loadBrain/saveBrain', () => {
  afterEach(() => clearBrain())

  it('round-trips a saved config', () => {
    saveBrain({ host: '10.0.0.59', port: 18093, account: 'gad' })
    expect(loadBrain()).toEqual({ host: '10.0.0.59', port: 18093, account: 'gad' })
  })

  it('rejects configs without a host', () => {
    localStorage.setItem('thoth.brain', JSON.stringify({ port: 18093 }))
    expect(loadBrain()).toBeUndefined()
  })
})

describe('findBrain', () => {
  afterEach(() => vi.unstubAllGlobals())

  it('returns the first candidate whose /v1/health reports profile "edge"', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async (url: string) => {
        const edge = url.includes('10.0.0.59')
        return {
          ok: edge,
          json: async () => (edge ? { status: 'ok', profile: 'edge' } : {})
        } as Response
      })
    )
    const found = await findBrain([{ host: '10.0.0.59', port: 18093 }])
    expect(found).toEqual({ host: '10.0.0.59', port: 18093 })
  })

  it('rejects a non-edge service answering on the port', async () => {
    vi.stubGlobal(
      'fetch',
      vi.fn(async () => ({ ok: true, json: async () => ({ profile: 'cloud' }) }) as Response)
    )
    expect(await findBrain([{ host: '10.0.0.59', port: 18093 }])).toBeUndefined()
  })

  it('tolerates unreachable candidates', async () => {
    vi.stubGlobal('fetch', vi.fn(async () => Promise.reject(new Error('refused'))))
    expect(await findBrain([{ host: '10.0.0.99', port: 18093 }])).toBeUndefined()
  })
})
