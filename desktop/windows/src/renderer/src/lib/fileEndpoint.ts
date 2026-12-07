// Local file-server client. The desktop daemon-side file server
// (src/main/files/fileServer.ts) publishes {name, url, token} to the brain at
// /v2/files/endpoints; any client (this renderer, the phone) discovers it from
// there and talks to the sandboxed root over plain HTTP.
import axios, { type AxiosInstance } from 'axios'
import { omiApi } from './apiClient'

export interface FileEndpoint {
  name: string
  url: string
  token: string
  label: string
}

export interface FileEntry {
  name: string
  dir: boolean
  size: number
  mtime: number
}

export interface FileRoot {
  id: string
  name: string
  path: string
}

let cached: FileEndpoint[] | null = null

export async function listEndpoints(): Promise<FileEndpoint[]> {
  if (cached) return cached
  const { data } = await omiApi.get('/v2/files/endpoints')
  cached = ((data?.endpoints ?? []) as FileEndpoint[]).filter(
    (e: FileEndpoint) => typeof e?.url === 'string' && e.url.startsWith('http')
  )
  return cached
}

export function resetEndpoints(): void {
  cached = null
}

function client(ep: FileEndpoint): AxiosInstance {
  return axios.create({
    baseURL: ep.url.replace(/\/+$/, ''),
    headers: { Authorization: `Bearer ${ep.token}` },
    timeout: 15_000
  })
}

export async function roots(ep: FileEndpoint): Promise<FileRoot[]> {
  const { data } = await client(ep).get('/roots')
  return data?.roots ?? []
}

export async function listDir(ep: FileEndpoint, path: string): Promise<FileEntry[]> {
  const { data } = await client(ep).get('/files', { params: { path } })
  return data?.entries ?? []
}

export async function readFile(ep: FileEndpoint, path: string): Promise<string> {
  const { data } = await client(ep).get('/files/read', {
    params: { path },
    responseType: 'text'
  })
  return typeof data === 'string' ? data : String(data)
}

export async function writeFile(ep: FileEndpoint, path: string, body: string): Promise<void> {
  await client(ep).put('/files/write', body, {
    params: { path },
    headers: { 'Content-Type': 'text/plain; charset=utf-8' }
  })
}

export async function mkdir(ep: FileEndpoint, path: string): Promise<void> {
  await client(ep).post('/files/mkdir', { path })
}

export async function remove(ep: FileEndpoint, path: string, recursive = false): Promise<void> {
  await client(ep).delete('/files', { params: { path, recursive: recursive ? 1 : 0 } })
}
