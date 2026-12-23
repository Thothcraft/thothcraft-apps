import { auth } from './firebase'
import { omiApi } from './apiClient'

// Capture window output is mono signed PCM16 at 16 kHz. The Brain's
// /v1/chat/transcribe accepts a multipart audio file (not Omi's raw PCM route).
export function pcm16Wav(pcm: Int16Array): ArrayBuffer {
  const data = new ArrayBuffer(44 + pcm.length * 2)
  const view = new DataView(data)
  const tag = (offset: number, value: string): void => {
    for (let i = 0; i < value.length; i++) view.setUint8(offset + i, value.charCodeAt(i))
  }
  tag(0, 'RIFF')
  view.setUint32(4, data.byteLength - 8, true)
  tag(8, 'WAVE')
  tag(12, 'fmt ')
  view.setUint32(16, 16, true)
  view.setUint16(20, 1, true)
  view.setUint16(22, 1, true)
  view.setUint32(24, 16000, true)
  view.setUint32(28, 32000, true)
  view.setUint16(32, 2, true)
  view.setUint16(34, 16, true)
  tag(36, 'data')
  view.setUint32(40, pcm.length * 2, true)
  for (let i = 0; i < pcm.length; i++) view.setInt16(44 + i * 2, pcm[i], true)
  return data
}

export async function transcribeThothVoice(pcm: Int16Array, signal: AbortSignal): Promise<string> {
  if (!pcm.length) return ''
  const owner = auth.currentUser?.uid
  const canSend = (): boolean => !!owner && auth.currentUser?.uid === owner && !signal.aborted
  if (!canSend()) throw new Error('Dictation session ended')
  const body = new FormData()
  body.append('file', new Blob([pcm16Wav(pcm)], { type: 'audio/wav' }), 'dictation.wav')
  const response = await omiApi.post<{ text: string }>('/v1/chat/transcribe', body, {
    signal,
    timeout: 60_000,
    __canSend: canSend,
    __noRetry: true
  } as Parameters<typeof omiApi.post>[2])
  if (!canSend()) throw new Error('Dictation session ended')
  return response.data.text ?? ''
}
