// assistant-ui ChatModelAdapter over the existing mainChatSend /
// onMainChatEvent IPC surface — the pi_mono streaming kernel stays the
// engine; this only reshapes its events into assistant-ui message parts.
import type {
  ChatModelAdapter,
  ChatModelRunResult,
  ThreadAssistantMessagePart
} from '@assistant-ui/react'
import type { MainChatEvent } from '../../../shared/types'

const textParts = (text: string, reasoning: string): ThreadAssistantMessagePart[] => [
  ...(reasoning ? [{ type: 'reasoning' as const, text: reasoning }] : []),
  { type: 'text', text }
]

export const thothChatAdapter: ChatModelAdapter = {
  async *run({ messages, abortSignal }): AsyncGenerator<ChatModelRunResult, void> {
    const userText =
      messages
        .at(-1)
        ?.content.filter((p) => p.type === 'text')
        .map((p) => p.text)
        .join('\n') ?? ''
    const requestId = crypto.randomUUID()
    let runId: string | null = null
    let text = ''
    let reasoning = ''
    let finished = false
    let notify = (): void => {}

    const off = window.omi.onMainChatEvent((e: MainChatEvent) => {
      if (e.requestId !== requestId) return
      if (e.type === 'accepted') runId = e.runId
      else if (e.type === 'text_delta') text += e.text
      else if (e.type === 'thinking_delta') reasoning += e.text
      else if (e.type === 'run_finished') finished = true
      else return
      notify()
    })

    abortSignal.addEventListener('abort', () => {
      if (runId) void window.omi.mainChatCancel(runId)
      finished = true
      notify()
    })

    const sendP = window.omi
      .mainChatSend({
        requestId,
        prompt: userText,
        cleanUserText: userText
      })
      .catch(() => null)

    try {
      while (!finished && !abortSignal.aborted) {
        let wake: () => void = () => {}
        const waiter = new Promise<void>((r) => {
          wake = r
        })
        notify = wake
        if (!finished && !abortSignal.aborted) await waiter
        notify = () => {}
        yield { content: textParts(text, reasoning) }
      }

      const res = await sendP
      if (res && res.text && res.text !== text) {
        yield { content: textParts(res.text, reasoning) }
      }
      yield {
        status:
          res?.terminalStatus === 'failed'
            ? { type: 'incomplete', reason: 'error', error: res.error ?? 'run failed' }
            : { type: 'complete', reason: 'stop' }
      }
    } finally {
      off()
    }
  }
}
