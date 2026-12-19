import { createSignal } from '../../lib/signal'
import type { LocalTaskInput } from '../../lib/localTasks'

// One-shot handoff across kept-mounted routes. Never pass an endpoint token,
// file contents, or a task instruction through browser history.
export const pendingFile = createSignal<LocalTaskInput | null>(null)
