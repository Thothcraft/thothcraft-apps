// assistant-ui thread UI over the pi_mono streaming kernel — see
// lib/assistantRuntime.ts for the ChatModelAdapter.
import { AuiIf, ComposerPrimitive, MessagePrimitive, ThreadPrimitive } from '@assistant-ui/react'
import { MarkdownTextPrimitive } from '@assistant-ui/react-markdown'
import { ArrowUp, Loader2, Square } from 'lucide-react'
import type { FC } from 'react'

const MarkdownText: FC = () => (
  <MarkdownTextPrimitive className="prose prose-invert prose-sm max-w-none text-sm leading-relaxed text-zinc-200 prose-pre:bg-zinc-900 prose-pre:text-zinc-300" />
)

const Reasoning: FC<{ text: string }> = ({ text }) => (
  <details className="mb-2 rounded-md border border-zinc-800 bg-zinc-900/60 px-3 py-2 text-xs text-zinc-500">
    <summary className="cursor-pointer select-none">Thinking…</summary>
    <div className="mt-2 whitespace-pre-wrap">{text}</div>
  </details>
)

const UserMessage: FC = () => (
  <MessagePrimitive.Root className="mb-4 flex justify-end">
    <div className="max-w-[80%] rounded-2xl rounded-br-sm bg-zinc-700/70 px-4 py-2.5 text-sm text-zinc-100">
      <MessagePrimitive.Parts components={{ Text: MarkdownText }} />
    </div>
  </MessagePrimitive.Root>
)

const AssistantMessage: FC = () => (
  <MessagePrimitive.Root className="mb-4 flex justify-start">
    <div className="max-w-[85%] rounded-2xl rounded-bl-sm bg-zinc-800/60 px-4 py-2.5 text-sm text-zinc-200">
      <MessagePrimitive.Parts components={{ Text: MarkdownText, Reasoning }} />
      <AuiIf condition={(s) => s.message.status?.type === 'running'}>
        <Loader2 className="mt-1 h-3.5 w-3.5 animate-spin text-zinc-500" />
      </AuiIf>
      <MessagePrimitive.Error>
        <div className="text-xs text-red-400">The turn failed — try again.</div>
      </MessagePrimitive.Error>
    </div>
  </MessagePrimitive.Root>
)

export const AssistantThread: FC = () => (
  <ThreadPrimitive.Root className="flex h-full flex-col">
    <ThreadPrimitive.Viewport className="flex-1 overflow-y-auto px-4 py-4">
      <AuiIf condition={(s) => s.thread.isEmpty}>
        <div className="flex h-full items-center justify-center text-sm text-zinc-500">
          Ask anything — the Edge Brain streams the reply here.
        </div>
      </AuiIf>
      <ThreadPrimitive.Messages components={{ UserMessage, AssistantMessage }} />
    </ThreadPrimitive.Viewport>
    <div className="border-t border-zinc-800 p-3">
      <ComposerPrimitive.Root className="flex items-end gap-2 rounded-xl border border-zinc-700 bg-zinc-900 px-3 py-2">
        <ComposerPrimitive.Input
          placeholder="Message…"
          autoFocus
          className="max-h-40 min-h-9 flex-1 resize-none bg-transparent text-sm text-zinc-100 outline-none placeholder:text-zinc-500"
        />
        <AuiIf condition={(s) => !s.thread.isRunning}>
          <ComposerPrimitive.Send className="flex h-8 w-8 items-center justify-center rounded-lg bg-zinc-100 text-zinc-900 transition hover:bg-white disabled:opacity-40">
            <ArrowUp className="h-4 w-4" />
          </ComposerPrimitive.Send>
        </AuiIf>
        <AuiIf condition={(s) => s.thread.isRunning}>
          <ComposerPrimitive.Cancel className="flex h-8 w-8 items-center justify-center rounded-lg bg-zinc-700 text-zinc-200 transition hover:bg-zinc-600">
            <Square className="h-3.5 w-3.5" />
          </ComposerPrimitive.Cancel>
        </AuiIf>
      </ComposerPrimitive.Root>
    </div>
  </ThreadPrimitive.Root>
)
