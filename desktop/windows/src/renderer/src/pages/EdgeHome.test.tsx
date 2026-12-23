// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { cleanup, fireEvent, render, screen } from '@testing-library/react'
import { MemoryRouter } from 'react-router-dom'

const mocks = vi.hoisted(() => ({
  user: { getIdToken: async () => 'fixture-token' },
  send: vi.fn()
}))

vi.mock('../lib/firebase', () => ({
  auth: { currentUser: mocks.user },
  onAuthStateChanged: (_auth: unknown, change: (user: typeof mocks.user) => void) => {
    change(mocks.user)
    return () => {}
  }
}))
vi.mock('../hooks/useAuth', () => ({ useAuth: () => ({ user: mocks.user, loading: false }) }))
vi.mock('../state/appState', () => ({
  useAppState: () => ({ chat: { history: [], sending: false, send: mocks.send } })
}))
vi.mock('../components/home/hub/HubChatPanel', () => ({
  HubChatPanel: ({ children }: { children: React.ReactNode }) => <>{children}</>
}))

import EdgeHome from './EdgeHome'

afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
  mocks.send.mockReset()
})

it('reads minute evidence and sends the selected UTC minute through the shared chat', async () => {
  const minute = '2026-12-06T13:50:00Z'
  const fetchTimeline = vi.fn().mockResolvedValue({
    ok: true,
    json: async () => ({
      minutes: [
        {
          minute,
          status: 'observed',
          observations: [{ id: 'app-1', kind: 'digital', device: 'MacBook', label: 'Terminal' }]
        }
      ],
      reports: [
        {
          start: minute,
          end: '2026-12-06T14:00:00Z',
          status: 'completed',
          summary: 'A foreground application was observed.'
        }
      ],
      truncated: false
    })
  })
  vi.stubGlobal('fetch', fetchTimeline)
  render(
    <MemoryRouter>
      <EdgeHome />
    </MemoryRouter>
  )
  const cell = await screen.findByRole('button', { name: /observed/ })
  expect(fetchTimeline).toHaveBeenCalledWith(
    expect.stringContaining('/v1/local/timeline?minutes=60'),
    expect.objectContaining({ headers: { Authorization: 'Bearer fixture-token' } })
  )
  fireEvent.click(cell)
  expect(screen.getByText('Terminal')).toBeTruthy()
  expect(screen.getByText('A foreground application was observed.')).toBeTruthy()
  fireEvent.click(screen.getByRole('button', { name: 'Chat' }))
  fireEvent.change(screen.getByRole('textbox', { name: 'Message' }), {
    target: { value: 'Which application was active?' }
  })
  fireEvent.click(screen.getByRole('button', { name: 'Send' }))
  expect(mocks.send).toHaveBeenCalledWith('Which application was active?', {
    edge: {
      context: {
        type: 'timeline',
        start_date: minute,
        end_date: '2026-12-06T13:51:00.000Z'
      }
    }
  })
})
