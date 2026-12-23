import type { PttCapture } from './ptt/capture'

// Coordinates one explicit hold. No automatic send, no second mic graph.
// The existing capture window handles ptt-dispose even before a mic starts.
type Hold = {
  controller: AbortController
  capture: Promise<PttCapture>
  deadline: ReturnType<typeof setTimeout>
}
export class ThothTrayVoice {
  private hold: Hold | undefined
  constructor(
    private start: (signal: AbortSignal) => Promise<PttCapture>,
    private transcribe: (pcm: Int16Array, signal: AbortSignal) => Promise<string>,
    private limitMs = 30_000
  ) {}
  async begin(): Promise<void> {
    this.cancel()
    const controller = new AbortController()
    const capture = this.start(controller.signal)
    const hold = { controller, capture, deadline: setTimeout(() => this.cancel(), this.limitMs) }
    this.hold = hold
    try {
      await capture
      if (this.hold !== hold || controller.signal.aborted) throw new Error('Dictation cancelled')
    } catch (error) {
      if (this.hold === hold) this.cancel()
      throw error
    }
  }
  async finish(): Promise<string> {
    const hold = this.hold
    if (!hold) throw new Error('Dictation not started')
    clearTimeout(hold.deadline)
    try {
      const capture = await hold.capture
      const pcm = await capture.drain()
      if (hold.controller.signal.aborted) throw new Error('Dictation cancelled')
      const text = await this.transcribe(pcm, hold.controller.signal)
      if (hold.controller.signal.aborted) throw new Error('Dictation cancelled')
      return text
    } finally {
      if (this.hold === hold) this.cancel()
    }
  }
  cancel(): void {
    const hold = this.hold
    if (!hold) return
    this.hold = undefined
    clearTimeout(hold.deadline)
    hold.controller.abort()
    void hold.capture.then(
      (capture) => capture.dispose(),
      () => {}
    )
  }
}
