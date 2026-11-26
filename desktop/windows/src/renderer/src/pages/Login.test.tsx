// @vitest-environment jsdom
import { describe, it, expect, vi, beforeEach, afterEach } from 'vitest'
import { render, cleanup, fireEvent, screen, waitFor } from '@testing-library/react'

const signInWithProvider = vi.hoisted(() => vi.fn())

vi.mock('../lib/firebase', () => ({ signInWithProvider }))

import { Login } from './Login'

beforeEach(() => {
  signInWithProvider.mockReset().mockResolvedValue({ uid: 'test-user' })
})

afterEach(() => {
  cleanup()
})

describe('Login page', () => {
  it('offers Google sign-in only (thothcraft drops Apple)', () => {
    render(<Login />)

    const buttons = screen.getAllByRole('button')
    expect(buttons).toHaveLength(1)
    expect(buttons[0].textContent).toContain('Continue with Google')
    expect(screen.queryByRole('button', { name: /Apple/i })).toBeNull()
  })

  it('starts Google sign-in through the shared provider bridge', async () => {
    render(<Login />)

    fireEvent.click(screen.getByRole('button', { name: 'Continue with Google' }))

    await waitFor(() => expect(signInWithProvider).toHaveBeenCalledWith('google'))
  })
})
