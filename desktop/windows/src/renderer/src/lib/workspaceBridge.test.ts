import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { readFile, resetEndpoints, roots } from './fileEndpoint'
import { getPresence } from './presence'
import { omiApi } from './apiClient'

vi.mock('./apiClient', () => ({ omiApi: { get: vi.fn() } }))

const endpoint = {
  name: 'lab',
  label: 'Office Mac',
  url: 'https://example.invalid',
  token: 'test-only'
}
const bridge = vi.fn()

beforeEach(() => {
  vi.stubGlobal('window', { omi: { filesFetch: bridge } })
})
afterEach(() => {
  vi.unstubAllGlobals()
  vi.resetAllMocks()
  resetEndpoints()
})

describe('File bridge', () => {
  it('displays raw text including valid JSON without changing the bytes', async () => {
    for (const body of ['# Notes\n', '{"a": 1}', '']) {
      bridge.mockResolvedValueOnce({ status: 200, body })
      expect(await readFile(endpoint, 'Notes/meeting.md')).toBe(body)
    }
    expect(bridge).toHaveBeenCalledWith(
      expect.objectContaining({
        method: 'GET',
        path: '/files/read',
        params: { path: 'Notes/meeting.md' }
      })
    )
  })

  it('distinguishes a missing roots API from denied access', async () => {
    bridge.mockResolvedValueOnce({ status: 404, body: '' })
    expect(await roots(endpoint)).toEqual([{ id: '/', name: '/', path: '/' }])
    bridge.mockResolvedValueOnce({ status: 403, body: '' })
    await expect(roots(endpoint)).rejects.toThrow('HTTP 403')
  })
})

describe('Device inventory', () => {
  it('merges hardware with file access and keeps recently observed devices distinct', async () => {
    vi.mocked(omiApi.get)
      .mockResolvedValueOnce({
        data: { devices: [{ name: 'Office Mac', platform: 'macOS', id: 'A' }] }
      })
      .mockResolvedValueOnce({ data: { endpoints: [endpoint] } })
      .mockResolvedValueOnce({
        data: {
          minutes: [
            {
              observations: [
                { device: 'PineBuds', kind: 'voice', label: 'Speech', ts: '2026-12-19T11:05:00Z' },
                { device: 'Desktop notes', kind: 'note.pin', label: 'Reminder' }
              ]
            }
          ]
        }
      })
      .mockRejectedValueOnce(new Error('older brain without compute-link'))
    bridge.mockResolvedValueOnce({ status: 200, body: '{}' })
    const result = await getPresence()
    expect(result).toHaveLength(2)
    expect(result[0]).toMatchObject({ id: 'A', name: 'Office Mac', endpoint: 'lab', online: true })
    expect(result[1]).toMatchObject({
      name: 'PineBuds',
      observedOnly: true,
      online: false,
      activity: 'Speech'
    })
    expect(JSON.stringify(result)).not.toContain(endpoint.token)
    expect(omiApi.get).toHaveBeenCalledWith('/v1/local/timeline', { params: { minutes: 15 } })
  })

  it('reports failure when all four sources fail', async () => {
    vi.mocked(omiApi.get).mockRejectedValue(new Error('offline'))
    await expect(getPresence()).rejects.toThrow('unavailable')
  })
})
