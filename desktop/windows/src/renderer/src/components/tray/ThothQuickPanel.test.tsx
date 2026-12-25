// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from 'vitest'
import { render, cleanup, fireEvent, screen, waitFor } from '@testing-library/react'
import { QuickPanel } from './ThothQuickPanel'
import { EMPTY_THOTH_TRAY, type ThothTrayState } from '../../../../shared/thothTray'

const state: ThothTrayState = {
  ...EMPTY_THOTH_TRAY,
  session: 'owner',
  connected: true,
  listening: true,
  waiting: 1,
  request: {
    taskId: 'mark14',
    stepId: 'upload',
    title: 'Upload',
    taskTitle: 'Mark submission 14',
    kind: 'approve',
    ask: 'Upload feedback.md to CS2211 / Team 14?'
  }
}
const bridge = (result: { ok: boolean; message: string }) => {
  const action = vi.fn().mockResolvedValue(result)
  Object.defineProperty(window, 'omi', { configurable: true, value: { thothTrayAction: action } })
  return action
}
afterEach(cleanup)
describe('Thoth quick panel', () => {
  it('sends the exact visible approval scope and waits for acknowledgement', async () => {
    const action = bridge({ ok: true, message: 'Approval recorded.' })
    render(<QuickPanel state={state} />)
    expect(screen.getByText(state.request!.ask)).toBeTruthy()
    fireEvent.click(screen.getByRole('button', { name: /^Approve$/ }))
    await waitFor(() => expect(screen.getByText('Approval recorded.')).toBeTruthy())
    expect(action).toHaveBeenCalledWith({
      kind: 'approve',
      session: 'owner',
      request: state.request,
      approve: true
    })
  })
  it('keeps a failed delegate draft and clears it only after confirmation', async () => {
    const action = bridge({ ok: false, message: 'Brain refused' })
    render(<QuickPanel state={state} />)
    fireEvent.click(screen.getByRole('button', { name: 'Delegate' }))
    const input = screen.getByRole('textbox') as HTMLTextAreaElement
    fireEvent.change(input, { target: { value: 'Mark then upload' } })
    fireEvent.click(screen.getByRole('button', { name: 'Send ↑' }))
    await waitFor(() => expect(screen.getByText('Brain refused')).toBeTruthy())
    expect(input.value).toBe('Mark then upload')
    action.mockResolvedValue({ ok: true, message: 'Task started' })
    fireEvent.click(screen.getByRole('button', { name: 'Send ↑' }))
    await waitFor(() => expect(input.value).toBe(''))
    expect(action).toHaveBeenLastCalledWith({
      kind: 'delegate',
      session: 'owner',
      text: 'Mark then upload'
    })
  })
  it('does not offer an approval for integration login or offline status', () => {
    bridge({ ok: true, message: '' })
    const { rerender } = render(
      <QuickPanel state={{ ...state, request: { ...state.request!, kind: 'integration' } }} />
    )
    expect(screen.queryByRole('button', { name: /^Approve$/ })).toBeNull()
    rerender(<QuickPanel state={{ ...EMPTY_THOTH_TRAY, session: 'owner' }} />)
    expect(screen.getByRole('button', { name: 'Send ↑' }).hasAttribute('disabled')).toBe(true)
    expect(screen.queryByText('Mark submission 14')).toBeNull()
  })
  it('holds to record and inserts the transcript without auto-sending', async () => {
    const action = bridge({ ok: true, message: 'Listening' })
    action.mockResolvedValueOnce({ ok: true, message: 'Listening' }).mockResolvedValueOnce({
      ok: true,
      message: 'Review dictated text',
      transcript: 'Mark submission 14'
    })
    render(<QuickPanel state={state} />)
    const mic = screen.getByRole('button', { name: 'Hold to dictate' })
    fireEvent.keyDown(mic, { key: ' ' })
    expect(action).toHaveBeenCalledWith({ kind: 'voice-start', session: 'owner' })
    fireEvent.keyUp(mic, { key: ' ' })
    await waitFor(() =>
      expect((screen.getByRole('textbox') as HTMLTextAreaElement).value).toBe('Mark submission 14')
    )
    expect(action).toHaveBeenLastCalledWith({ kind: 'voice-stop', session: 'owner' })
    expect(action).toHaveBeenCalledTimes(2)
  })
})
it('stops hotkey dictation on release and cancels on blur', async () => {
  const action = bridge({ ok: true, message: 'Ready' })
  render(<QuickPanel state={state} />)
  const key = { code: 'KeyM', ctrlKey: true, shiftKey: true }
  fireEvent.keyDown(window, key)
  fireEvent.keyDown(window, { ...key, repeat: true })
  fireEvent.keyUp(window, key)
  await waitFor(() =>
    expect(action).toHaveBeenLastCalledWith({ kind: 'voice-stop', session: 'owner' })
  )
  fireEvent.keyDown(window, { ...key, ctrlKey: false, metaKey: true })
  fireEvent.blur(window)
  await waitFor(() =>
    expect(action).toHaveBeenLastCalledWith({ kind: 'voice-cancel', session: 'owner' })
  )
  expect(action).toHaveBeenCalledTimes(4)
})
