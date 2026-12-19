import { ipcMain, net } from 'electron'

// LAN file-server proxy for the Files page + presence probe. Remote device
// file servers (the mac bridge, adb bridge) don't send CORS or
// Private-Network-Access headers, so the renderer can't fetch them — main's
// net.fetch isn't bound by either. The renderer passes a fully qualified
// endpoint URL + bearer token; we forward and hand back status + body.

interface FilesFetchArgs {
  url: string
  token?: string
  method?: 'GET' | 'POST' | 'PUT' | 'DELETE'
  path: string
  params?: Record<string, string>
  body?: string
  contentType?: string
}

export function registerFilesProxyHandlers(): void {
  ipcMain.handle('files:fetch', async (_e, args: FilesFetchArgs) => {
    const u = new URL(`${args.url.replace(/\/+$/, '')}${args.path}`)
    for (const [k, v] of Object.entries(args.params ?? {})) {
      u.searchParams.set(k, v)
    }
    const headers: Record<string, string> = {}
    if (args.token) headers.Authorization = `Bearer ${args.token}`
    if (args.body !== undefined) {
      headers['Content-Type'] = args.contentType ?? 'application/json'
    }
    const res = await net.fetch(u.toString(), {
      method: args.method ?? 'GET',
      headers,
      body: args.body,
      signal: AbortSignal.timeout(15_000)
    })
    const body = await res.text()
    return { status: res.status, body }
  })
}
