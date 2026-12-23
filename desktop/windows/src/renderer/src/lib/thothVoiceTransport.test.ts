import { describe, expect, it, vi } from 'vitest'
vi.mock('./firebase', () => ({ auth: { currentUser: { uid: 'user' } } }))
vi.mock('./apiClient', () => ({
  omiApi: { post: vi.fn().mockResolvedValue({ data: { text: 'hello' } }) }
}))
import { pcm16Wav, transcribeThothVoice } from './thothVoiceTransport'
import { omiApi } from './apiClient'
describe('Brain dictation wire contract', () => {
  it('encodes mono 16 kHz signed PCM into a WAV header and little endian body', () => {
    const data = pcm16Wav(new Int16Array([-123, 456]))
    const v = new DataView(data)
    expect(String.fromCharCode(...new Uint8Array(data).slice(0, 4))).toBe('RIFF')
    expect(v.getUint16(22, true)).toBe(1)
    expect(v.getUint32(24, true)).toBe(16000)
    expect(v.getUint32(40, true)).toBe(4)
    expect(v.getInt16(44, true)).toBe(-123)
    expect(v.getInt16(46, true)).toBe(456)
  })
  it('uploads a multipart file to the Brain chat transcription route', async () => {
    await expect(
      transcribeThothVoice(new Int16Array([42]), new AbortController().signal)
    ).resolves.toBe('hello')
    const [path, form] = vi.mocked(omiApi.post).mock.calls[0] as [string, FormData]
    expect(path).toBe('/v1/chat/transcribe')
    const file = form.get('file') as File
    expect(file.name).toBe('dictation.wav')
    expect(file.type).toBe('audio/wav')
  })
})
