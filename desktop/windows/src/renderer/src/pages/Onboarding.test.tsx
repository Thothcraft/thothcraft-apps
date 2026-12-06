// @vitest-environment jsdom
import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react'
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest'
import { Onboarding } from './Onboarding'

const calls = vi.hoisted(() => ({
  complete: vi.fn(),
  consent: vi.fn(),
  settings: vi.fn(),
  save: vi.fn()
}))

vi.mock('../lib/preferences', () => ({ completeOnboarding: calls.complete }))
vi.mock('../lib/backgroundConsent', () => ({ persistBackgroundConsent: calls.consent }))

beforeEach(() => {
  vi.clearAllMocks()
  calls.settings.mockResolvedValue({ captureEnabled: true, intervalMs: 1000 })
  calls.save.mockResolvedValue(undefined)
  vi.stubGlobal('omi', { rewindGetSettings: calls.settings, rewindSetSettings: calls.save })
})
afterEach(() => {
  cleanup()
  vi.unstubAllGlobals()
})

describe('Thothcraft setup', () => {
  it('opens the workspace with both capture options off by default', async () => {
    render(<Onboarding />)
    fireEvent.click(screen.getByRole('button', { name: 'Open Thothcraft' }))
    await waitFor(() => expect(calls.complete).toHaveBeenCalledOnce())
    expect(calls.save).toHaveBeenCalledWith({ captureEnabled: false, intervalMs: 1000 })
    expect(calls.consent).toHaveBeenCalledWith({ listening: false, launchAtLogin: false })
  })

  it('keeps setup open if the capture settings cannot be saved', async () => {
    calls.save.mockRejectedValueOnce(new Error('Disk error'))
    render(<Onboarding />)
    fireEvent.click(screen.getByRole('button', { name: 'Open Thothcraft' }))
    expect(await screen.findByRole('alert')).toBeTruthy()
    expect(calls.complete).not.toHaveBeenCalled()
  })
})
