// @vitest-environment jsdom
// Verify the viewer never sends input until the Brain grants the handoff.
import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { LiveDesktop } from './LiveDesktop'

const api = vi.hoisted(() => ({ get: vi.fn(), post: vi.fn(), delete: vi.fn() }))
vi.mock('../../lib/apiClient', () => ({ omiApi: api }))
const channel = { readyState: 'open', bufferedAmount: 0, send: vi.fn(), close: vi.fn() }
class TestPeer {
  iceGatheringState = 'complete'
  connectionState = 'connected'
  localDescription = { toJSON: () => ({ type: 'offer', sdp: 'offer' }) }
  remoteDescription = null
  onconnectionstatechange?: () => void
  addTransceiver = vi.fn()
  createDataChannel = () => channel
  createOffer = async () => this.localDescription
  setLocalDescription = async () => {}
  setRemoteDescription = async () => {
    this.onconnectionstatechange?.()
  }
  close = vi.fn()
}
const prefix = '/v1/edge/remote-desktop'
beforeEach(() => {
  vi.stubGlobal('RTCPeerConnection', TestPeer)
  api.get.mockImplementation(async (path) => ({
    data: path.endsWith('/status')
      ? { online: true, busy: false, control: true, agent: true }
      : path.endsWith('/ice')
        ? []
        : { answer: { type: 'answer', sdp: 'answer' } }
  }))
  api.post.mockImplementation(async (path, body) => ({
    data: path.endsWith('/control')
      ? { controlling: body.enabled }
      : { id: 'test-session', control: true }
  }))
  api.delete.mockResolvedValue({})
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  vi.clearAllMocks()
})

it('waits for explicit control and releases it without disconnecting the view', async () => {
  render(<LiveDesktop />)
  await waitFor(() => expect(screen.getByText('Available')).toBeTruthy())
  fireEvent.click(screen.getByRole('button', { name: 'View desktop' }))
  const take = await screen.findByRole('button', { name: 'Take control' })
  const video = screen.getByLabelText('Remote screen')
  fireEvent.keyDown(video, { code: 'KeyA' })
  expect(channel.send).not.toHaveBeenCalled()
  fireEvent.click(take)
  await screen.findByRole('button', { name: 'Release control' })
  expect(api.post).toHaveBeenCalledWith(prefix + '/viewer/test-session/control', { enabled: true })
  fireEvent.keyDown(video, { code: 'KeyA' })
  expect(channel.send).toHaveBeenCalledWith(JSON.stringify({ kind: 'key', code: 30, down: true }))
  fireEvent.click(screen.getByRole('button', { name: 'Release control' }))
  await screen.findByRole('button', { name: 'Take control' })
  expect(api.post).toHaveBeenCalledWith(prefix + '/viewer/test-session/control', { enabled: false })
  expect(channel.send).toHaveBeenCalledWith(JSON.stringify({ kind: 'key', code: 30, down: false }))
  expect(api.delete).not.toHaveBeenCalled()
})
