/** Same owner-scoped Edge Brain contracts as the desktop client. No local or
 * cloud fallback: a missing Edge gateway is an explicit unconnected state. */
export type Turn = { turn_id: string; task_id?: string | null; source: string; question: string; answer: string; status: string }
export type ThothState = { presence: string; turns: Turn[]; active: string[] }
export type Observation = { id: string; ts: string; device: string; kind: string; label: string; detail?: string }
export type Minute = { minute: string; status: string; observation_count: number; observations: Observation[] }
export type Timeline = { minutes: Minute[]; reports: { start: string; end: string; status: string; summary?: string }[]; truncated: boolean }
export type Step = { id: string; title: string; needs: string[]; status: string; progress: string; output: string; ask: string; kind: string; spec?: Record<string,unknown> }
export type Task = { id: string; title: string; status: string; progress: { done: number; total: number }; steps: Step[]; error?: string; legacy?: boolean; notes?: { text:string; at:number }[] }

// Validate the portions of responses consumed by the workspace before rendering.
type JsonObject = Record<string, unknown>
const object = (value: unknown): value is JsonObject => !!value && typeof value === 'object' && !Array.isArray(value);
const strings = (value: unknown): value is string[] => Array.isArray(value) && value.every(v => typeof v === 'string');
const fields = (value: unknown, keys: string[]): value is JsonObject =>
  object(value) && keys.every(key => typeof value[key] === 'string');
const count = (value: unknown): value is number => Number.isInteger(value) && Number(value) >= 0;
const validStep = (step: unknown) => fields(step, ['id','title','status','kind']) && strings(step.needs);
const validTask = (task: unknown) => fields(task, ['id','title','status']) &&
  Array.isArray(task.steps) && task.steps.every(validStep);
const validMinute = (m: unknown) => fields(m, ['minute','status']) && count(m.observation_count) &&
  Array.isArray(m.observations) && m.observations.every(o => fields(o, ['id','kind','device','label']));

export function parseState(value: unknown): ThothState {
  if (!fields(value, ['presence']) || !Array.isArray(value.turns) ||
    !value.turns.every(turn => fields(turn, ['turn_id','source','question','answer','status'])) ||
    !strings(value.active)) throw new Error('Unsupported Edge Brain state response.');
  return value as ThothState;
}
export function parseTimeline(value: unknown): Timeline {
  if (!object(value) || !Array.isArray(value.minutes) || !value.minutes.every(validMinute) ||
    !Array.isArray(value.reports) || !value.reports.every(r => fields(r, ['start','end','status'])) ||
    typeof value.truncated !== 'boolean') throw new Error('Unsupported Edge Brain timeline response.');
  return value as Timeline;
}
export function parseTasks(value: unknown): Task[] {
  if (!object(value) || !Array.isArray(value.tasks) || !value.tasks.every(validTask))
    throw new Error('Unsupported Edge Brain tasks response.');
  return value.tasks as Task[];
}
export function stepKey(taskId: string, stepId: string): string {
  return JSON.stringify([taskId, stepId]);
}
export function pendingTurn(previous: { text: string; id: string } | null, text: string, newId: () => string) {
  return previous?.text === text ? previous : { text, id: newId() };
}

export async function edgeRequest<T>(path: string, token: string, options: RequestInit = {}): Promise<T> {
  const timeout = AbortSignal.timeout(options.method === "POST" ? 120000 : 15000);
  const signal = options.signal ? AbortSignal.any([options.signal, timeout]) : timeout;
  const response = await fetch('/api/brain/' + path, {
    ...options,
    signal,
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
