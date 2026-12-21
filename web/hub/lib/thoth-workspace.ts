/** Same owner-scoped Edge Brain contracts as the desktop client. No local or
 * cloud fallback: a missing Edge gateway is an explicit unconnected state. */
export type Turn = { turn_id: string; source: string; question: string; answer: string; status: string }
export type ThothState = { presence: string; turns: Turn[]; active: string[] }
export type Observation = { id: string; ts: string; device: string; kind: string; label: string; detail?: string }
export type Minute = { minute: string; status: string; observation_count: number; observations: Observation[] }
export type Timeline = { minutes: Minute[]; reports: { start: string; end: string; status: string; summary?: string }[]; truncated: boolean }
export type Step = { id: string; title: string; needs: string[]; status: string; progress: string; output: string; ask: string; kind: string }
export type Task = { id: string; title: string; status: string; progress: { done: number; total: number }; steps: Step[]; error?: string; legacy?: boolean }

export async function edgeRequest<T>(path: string, token: string, options: RequestInit = {}): Promise<T> {
  const response = await fetch('/api/brain/' + path, {
    ...options,
    cache: 'no-store',
    headers: { Accept: 'application/json', 'Content-Type': 'application/json', ...(token ? { Authorization: 'Bearer ' + token } : {}) },
  });
  if (!response.ok) {
    if (response.status === 403 || response.status === 401) throw new Error('This session is not authorized by your Edge Brain.');
    if (response.status === 404 || response.status === 503) throw new Error('Edge Brain gateway unavailable. Use the desktop app until secure remote access is connected.');
    throw new Error('Edge Brain request failed (' + response.status + ').');
  }
  return response.json() as Promise<T>;
}
