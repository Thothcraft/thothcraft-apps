import { afterEach, describe, expect, it, vi } from 'vitest'
import { ThothTrayVoice } from './thothTrayVoice'
const handle = () => ({
  analyser: { getByteFrequencyData: vi.fn() },
  drain: vi.fn().mockResolvedValue(new Int16Array([1, 2])),
  dispose: vi.fn()
})
afterEach(() => vi.useRealTimers())
describe('tray push-to-talk lifecycle', () => {
  it('uses one capture and transcribes only after release', async () => {
    const capture = handle()
    const transcribe = vi.fn().mockResolvedValue('Mark the submission')
    const voice = new ThothTrayVoice(vi.fn().mockResolvedValue(capture), transcribe)
    await voice.begin()
    expect(transcribe).not.toHaveBeenCalled()
    await expect(voice.finish()).resolves.toBe('Mark the submission')
    expect(capture.drain).toHaveBeenCalledOnce()
    expect(transcribe).toHaveBeenCalledOnce()
    await Promise.resolve()
    expect(capture.dispose).toHaveBeenCalledOnce()
  })
  it('cancels while the microphone starts and discards the late capture', async () => {
    const capture = handle()
    let resolve!: (value: ReturnType<typeof handle>) => void
    let signal!: AbortSignal
    const transcribe = vi.fn()
    const voice = new ThothTrayVoice((s) => {
      signal = s
      return new Promise((r) => {
        resolve = r
      })
    }, transcribe)
    const started = voice.begin()
    voice.cancel()
    expect(signal.aborted).toBe(true)
    resolve(capture)
    await expect(started).rejects.toThrow('cancelled')
    expect(capture.dispose).toHaveBeenCalledOnce()
    expect(transcribe).not.toHaveBeenCalled()
  })
  it('caps an abandoned hold and never transcribes it', async () => {
    vi.useFakeTimers()
    const capture = handle()
    const transcribe = vi.fn()
    const voice = new ThothTrayVoice(vi.fn().mockResolvedValue(capture), transcribe, 100)
    await voice.begin()
    await vi.advanceTimersByTimeAsync(100)
    expect(capture.dispose).toHaveBeenCalledOnce()
    await expect(voice.finish()).rejects.toThrow('not started')
    expect(transcribe).not.toHaveBeenCalled()
  })
})
