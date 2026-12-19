// Local file-server client. The desktop daemon-side file server
// (src/main/files/fileServer.ts) publishes {name, url, token} to the brain at
// /v2/files/endpoints; any client (this renderer, the phone) discovers it from
// there and talks to the sandboxed root over plain HTTP.
import axios from 'axios'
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

// {method} {endpoint.url}{path}. Prefers the main-process proxy — remote
// device servers don't send CORS/Private-Network-Access headers, so renderer
// fetch can only reach CORS-enabled servers (the local desktop's). The axios
// fallback keeps this usable in unit tests and plain-browser dev.
async function request(
  ep: FileEndpoint,
  method: 'GET' | 'POST' | 'PUT' | 'DELETE',
  path: string,
  params?: Record<string, string>,
  body?: string,
  contentType?: string,
  asText = false
): Promise<{ status: number; data: unknown }> {
  if (typeof window !== 'undefined' && window.omi?.filesFetch) {
    const res = await window.omi.filesFetch({
      url: ep.url,
      token: ep.token,
      method,
      path,
      params,
      body,
      contentType
    })
    if (res.status < 200 || res.status >= 300) {
      const err = new Error(`HTTP ${res.status}`) as Error & { status?: number }
      err.status = res.status
      throw err
    }
    return { status: res.status, data: asText ? res.body : res.body ? JSON.parse(res.body) : null }
  }
  const { status, data } = await axios
    .create({
      baseURL: ep.url.replace(/\/+$/, ''),
      headers: { Authorization: `Bearer ${ep.token}` },
      timeout: 15_000
    })
    .request({
      method,
      url: path,
      params,
      data: body,
      responseType: asText ? 'text' : 'json',
      headers: contentType ? { 'Content-Type': contentType } : {}
    })
  return { status, data }
}

function getJson(
  ep: FileEndpoint,
  path: string,
  params?: Record<string, string>
): Promise<{ status: number; data: unknown }> {
  return request(ep, 'GET', path, params)
}

export async function roots(ep: FileEndpoint): Promise<FileRoot[]> {
  try {
    const { data } = await getJson(ep, '/roots')
    return (data as { roots?: FileRoot[] })?.roots ?? []
  } catch (e) {
    // Servers that answer but don't implement /roots (e.g. the mac bridge,
    // which only serves /files?path=) still get a browseable top level.
    // A connection failure re-throws — that device is offline, not rootless.
    const status =
      (e as { status?: number })?.status ?? (axios.isAxiosError(e) ? e.response?.status : undefined)
    if (status !== 404 && status !== 405 && status !== 501) throw e
    return [{ id: '/', name: '/', path: '/' }]
  }
}

export async function listDir(ep: FileEndpoint, path: string): Promise<FileEntry[]> {
  const { data } = await getJson(ep, '/files', { path })
  // The mac bridge returns {type:'dir'|'file'} instead of {dir:boolean}.
  return ((data as { entries?: (FileEntry & { type?: string })[] })?.entries ?? []).map((e) => ({
    ...e,
    dir: e.dir === true || e.type === 'dir'
  }))
}

export async function readFile(ep: FileEndpoint, path: string): Promise<string> {
  const { data } = await request(ep, 'GET', '/files/read', { path }, undefined, undefined, true)
  return typeof data === 'string' ? data : String(data)
}

export async function writeFile(ep: FileEndpoint, path: string, body: string): Promise<void> {
  await request(ep, 'PUT', '/files/write', { path }, body, 'text/plain; charset=utf-8', true)
}

export async function mkdir(ep: FileEndpoint, path: string): Promise<void> {
  await request(ep, 'POST', '/files/mkdir', undefined, JSON.stringify({ path }))
}

export async function remove(ep: FileEndpoint, path: string, recursive = false): Promise<void> {
  await request(ep, 'DELETE', '/files', { path, recursive: recursive ? '1' : '0' })
}
