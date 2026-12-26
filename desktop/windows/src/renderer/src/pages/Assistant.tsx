// assistant-ui chat surface — streams from the same pi_mono kernel that
// backs the home composer, via lib/assistantRuntime.ts.
import { AssistantRuntimeProvider, useLocalRuntime } from '@assistant-ui/react'
import { PageHeader } from '../components/layout/PageHeader'
import { AssistantThread } from '../components/assistant/AssistantThread'
import { thothChatAdapter } from '../lib/assistantRuntime'

export function Assistant(): React.JSX.Element {
  const runtime = useLocalRuntime(thothChatAdapter)
  return (
    <AssistantRuntimeProvider runtime={runtime}>
      <div className="flex h-full flex-col overflow-hidden">
        <PageHeader
          title={import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? 'Chat with Thoth' : 'Assistant'}
          subtitle="Chat with your Edge Brain"
        />
        <div className="flex-1 overflow-hidden">
          <AssistantThread />
        </div>
      </div>
    </AssistantRuntimeProvider>
  )
}
