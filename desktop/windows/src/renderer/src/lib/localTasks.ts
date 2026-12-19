// Edge agent tasks — /v1/local-tasks on the local brain. Tasks are
// fire-and-forget: run returns a task_id, the codex agent works in
// ~/Thothcraft/tasks/<id>/ on the host, and clients poll /status for a
// live activity line. The list endpoint gives every client the same cards.
import { omiApi } from './apiClient'

export interface LocalTaskInput {
  name: string
  text?: string
  path?: string
  endpoint?: string
}

export interface FileEndpoint {
  name: string
  label: string
  url: string
}

export async function listFileEndpoints(): Promise<FileEndpoint[]> {
  const { data } = await omiApi.get('/v2/files/endpoints')
  return (data?.endpoints ?? []).map((e: { name?: string; label?: string; url?: string }) => ({
    name: e.name ?? '',
    label: e.label ?? e.name ?? '',
    url: e.url ?? ''
  }))
}

export interface LocalTask {
  task_id: string
  prompt: string
  created_at: number
  inputs: { name: string; path?: string }[]
  state: 'running' | 'done' | 'failed' | 'unknown'
  model?: string
  files: string[]
}

export interface LocalTaskStatus {
  task_id: string
  state: 'running' | 'done' | 'failed' | 'unknown'
  activity: string
  files: string[]
}

export async function listLocalTasks(): Promise<LocalTask[]> {
  const { data } = await omiApi.get('/v1/local-tasks')
  return (data?.tasks ?? []) as LocalTask[]
}

export async function runLocalTask(
  prompt: string,
  inputs: LocalTaskInput[]
): Promise<{ task_id: string }> {
  const { data } = await omiApi.post('/v1/local-tasks/run', {
    prompt,
    inputs: inputs.map((i) => ({
      name: i.name,
      ...(i.text ? { text: i.text } : {}),
      ...(i.path ? { path: i.path } : {}),
      ...(i.endpoint ? { endpoint: i.endpoint } : {})
    }))
  })
  return { task_id: String(data?.task_id ?? '') }
}

export async function localTaskStatus(taskId: string): Promise<LocalTaskStatus> {
  const { data } = await omiApi.get(`/v1/local-tasks/${taskId}/status`)
  return data as LocalTaskStatus
}

export function localTaskFileUrl(taskId: string, path: string): string {
  return `/v1/local-tasks/${taskId}/file?path=${encodeURIComponent(path)}`
}

export async function readLocalTaskFile(taskId: string, path: string): Promise<string> {
  const { data } = await omiApi.get(localTaskFileUrl(taskId, path), { responseType: 'text' })
  return typeof data === 'string' ? data : String(data)
}

export async function readLocalTaskBlob(taskId: string, path: string): Promise<string> {
  const { data } = await omiApi.get(localTaskFileUrl(taskId, path), {
    responseType: 'blob'
  })
  return URL.createObjectURL(data as Blob)
}
