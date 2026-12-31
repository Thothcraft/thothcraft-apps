// @vitest-environment jsdom
import { afterEach, expect, it, vi } from 'vitest'
import { waitFor, fireEvent } from '@testing-library/react'
import '../../../../../../../web/extension/src/companion/workspace.js'

const id = 'computer1'
const client = { id, name: 'PC', kind: 'pc', online: true, alerts: true, connected: [] }
const snapshot = {
  devices: [client],
  tasks: [],
  lessons: [],
  history: [],
  catalog: { 'room.switch': { title: 'Switch', params: { endpoint: 'Device', power: 'Power' } } },
  watch: { face: 1, color: '#2684FF', apps: 0, reminders: true, tasks: true },
  dream: { enabled: false },
  turns: [],
  now: 12345678
}

let close: () => void
afterEach(() => {
  close?.()
  document.body.replaceChildren()
})

async function mount() {
  const host = document.createElement('div')
  document.body.appendChild(host)
  const request = vi.fn(async (payload: unknown) => {
    const body = payload as { action: string }
    if (body.action === 'sync') return snapshot
    if (body.action === 'timeline')
      return {
        minutes: [
          {
            minute: '2026-12-30T12:00:00Z',
            observations: [
              { label: '<img src=x onerror=alert(1)>', device: 'Phone', kind: 'meeting' }
            ]
          }
        ]
      }
    if (body.action === 'room')
      return { devices: [{ id: '123456789abcdef0:1', name: 'Lamp' }], joining: 0 }
    return { ok: true }
  })
  close = window.mountThoth(host, {
    id,
    name: 'PC',
    kind: 'pc',
    initial: 'timeline',
    css: 'workspace.css',
    avatar: 'thoth.webp',
    city: 'city.webp',
    request,
    advanced: vi.fn(),
    google: vi.fn()
  })
  const root = host.shadowRoot!
  await waitFor(() => expect(root.querySelector('.event')).toBeTruthy())
  async function click(action: string, key?: string) {
    const selector = '[data-do="' + action + '"]' + (key ? '[data-id="' + key + '"]' : '')
    const button = root.querySelector<HTMLButtonElement>(selector)!
    expect(button, selector).toBeTruthy()
    fireEvent.click(button)
    await waitFor(() => expect(button.disabled).toBe(false))
  }
  return { root, request, click }
}

it('keeps untrusted event labels inert and the chat draft across navigation', async () => {
  const { root, click } = await mount()
  expect(root.querySelector('.event img')).toBeNull()
  expect(root.querySelector('.event')?.textContent).toContain('<img')
  const draft = root.querySelector<HTMLTextAreaElement>('#draft')!
  draft.value = 'Draft'
  await click('nav', 'tasks')
  expect(root.querySelector('#draft')).toBe(draft)
  expect(draft.value).toBe('Draft')
  expect(root.querySelector('article')?.textContent).toContain('No tasks yet')
})

it('sends the settings actually selected for the watch', async () => {
  const { root, request, click } = await mount()
  await click('nav', 'devices')
  await click('nav', 'watch')
  fireEvent.click(root.querySelector('#app2')!)
  fireEvent.click(root.querySelector('#watchTasks')!)
  await click('style')
  expect(request).toHaveBeenCalledWith({
    device_id: id,
    action: 'watch',
    data: {
      ...snapshot.watch,
      color: '#2684ff',
      apps: 4,
      tasks: false
    }
  })
})

it('records an appliance demonstration without actuating anything', async () => {
  const { root, request, click } = await mount()
  await click('nav', 'practice')
  await click('nav', 'train')
  await click('record')
  await waitFor(() => expect(root.querySelector('[data-do=capture][data-id]')).toBeTruthy())
  await click('capture', '123456789abcdef0:1')
  await click('review')
  expect(root.querySelector('#p0endpoint')).toBeTruthy()
  expect(request.mock.calls.map(([body]) => body)).toEqual([
    expect.objectContaining({ action: 'sync' }),
    expect.objectContaining({ action: 'timeline' }),
    expect.objectContaining({ action: 'room', data: { action: 'list' } })
  ])
})
