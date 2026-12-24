/**
 * LAN file server — the phone's browse-all Files page reaches this box
 * directly on the local network.
 *
 * Serves a sandboxed root (~/Thothcraft by default) over plain HTTP with a
 * per-install bearer token; Brain `/v2/files/endpoints` carries the URL +
 * token so the app discovers the address without any manual setup.
 *
 * Route shape mirrors room1's `/api/v1/files*` surface:
 *   GET    /roots                      → {roots:[{id:'shared',name,path}]}
 *   GET    /files?path=                → {entries:[{name,dir,size,mtime}]}
 *   GET    /files/read?path=           → octet stream
 *   PUT    /files/write?path=          → raw body → file
 *   POST   /files/mkdir   {path}       → create dir
 *   POST   /files/copy    {from,to}    → copy within root
 *   DELETE /files?path=&recursive=1    → delete
 */
import { app } from 'electron'
import { createServer, IncomingMessage, Server, ServerResponse } from 'http'
import { hostname, networkInterfaces } from 'os'
import { join, resolve, sep } from 'path'
import {
  existsSync,
  lstatSync,
  mkdirSync,
  promises as fsp,
  readFileSync,
  realpathSync,
  writeFileSync
} from 'fs'
import { randomBytes } from 'crypto'
import { getAbortSignal, getBackendSession } from '../assistants/core/session'

const PORT = 47821 // preferred; falls back to an ephemeral port
const REGISTER_MS = 5 * 60_000
const MAX_WRITE = 512 * 1024 * 1024

let server: Server | null = null
let registerTimer: NodeJS.Timeout | null = null
let rootDir = ''
let token = ''
let boundPort = 0

function loadOrCreateToken(): string {
  const file = join(app.getPath('userData'), 'files-token')
  try {
    const t = readFileSync(file, 'utf8').trim()
    if (t.length >= 32) return t
  } catch {
    /* first run */
  }
  const t = randomBytes(24).toString('base64url')
  try {
    writeFileSync(file, t, { mode: 0o600 })
  } catch {
    /* token stays in memory; still works for this run */
  }
  return t
}

function lanIp(): string | null {
  for (const infos of Object.values(networkInterfaces())) {
    for (const i of infos ?? []) {
      if (i.family === 'IPv4' && !i.internal) return i.address
    }
  }
  return null
}

function resolveInRoot(rel: string): string | null {
  const target = resolve(rootDir, rel.replace(/^\/+/, ''))
  if (target !== rootDir && !target.startsWith(rootDir + sep)) return null
  let current = rootDir
  for (const part of target
    .slice(rootDir.length + 1)
    .split(sep)
    .filter(Boolean)) {
    current = join(current, part)
    try {
      if (lstatSync(current).isSymbolicLink()) return null
    } catch (error) {
      if ((error as NodeJS.ErrnoException).code !== 'ENOENT') return null
      break
    }
  }
  return target
}

function json(res: ServerResponse, code: number, body: unknown): void {
  const data = JSON.stringify(body)
  res.writeHead(code, {
    'Content-Type': 'application/json',
    'Content-Length': Buffer.byteLength(data)
  })
  res.end(data)
}

function readBody(req: IncomingMessage, cap = MAX_WRITE): Promise<Buffer> {
  return new Promise((resolvePromise, reject) => {
    const chunks: Buffer[] = []
    let size = 0
    req.on('data', (c: Buffer) => {
      size += c.length
      if (size > cap) {
        req.destroy()
        reject(new Error('too large'))
        return
      }
      chunks.push(c)
    })
    req.on('end', () => resolvePromise(Buffer.concat(chunks)))
    req.on('error', reject)
  })
}

async function handle(req: IncomingMessage, res: ServerResponse): Promise<void> {
  // Local web clients (desktop renderer, phone webviews) fetch this server
  // cross-origin from a loopback page, so CORS + Private Network Access
  // headers are required on every response — including auth failures.
  res.setHeader('Access-Control-Allow-Origin', '*')
  res.setHeader('Access-Control-Allow-Methods', 'GET, POST, PUT, DELETE, OPTIONS')
  res.setHeader('Access-Control-Allow-Headers', 'Authorization, Content-Type')
  res.setHeader('Access-Control-Allow-Private-Network', 'true')
  if (req.method === 'OPTIONS') {
    res.writeHead(204)
    res.end()
    return
  }
  if (req.headers.authorization !== `Bearer ${token}`) {
    return json(res, 401, { error: 'unauthorized' })
  }
  const url = new URL(req.url ?? '/', 'http://x')
  const path = url.pathname
  const rel = url.searchParams.get('path') ?? ''

  // Both /roots and /files/roots answer the same contract — the shared
  // client (room-node shape) always calls under /files/.
  if (req.method === 'GET' && (path === '/roots' || path === '/files/roots')) {
    return json(res, 200, {
      roots: [{ id: 'shared', name: 'Desktop files', path: rootDir }]
    })
  }
  if (req.method === 'GET' && path === '/files') {
    const target = resolveInRoot(rel)
    if (!target) return json(res, 400, { error: 'path escapes root' })
    let ents
    try {
      ents = await fsp.readdir(target, { withFileTypes: true })
    } catch {
      return json(res, 404, { error: 'not found' })
    }
    const entries: { name: string; dir: boolean; size: number; mtime: number }[] = []
    for (const e of ents) {
      if (e.isSymbolicLink()) continue
      try {
        const st = await fsp.lstat(join(target, e.name))
        entries.push({
          name: e.name,
          dir: e.isDirectory(),
          size: st.size,
          mtime: Math.floor(st.mtimeMs / 1000)
        })
      } catch {
        /* vanished between readdir/stat */
      }
    }
    entries.sort((a, b) => Number(b.dir) - Number(a.dir) || a.name.localeCompare(b.name))
    return json(res, 200, { path: rel, entries })
  }
  if (req.method === 'GET' && path === '/files/read') {
    const target = resolveInRoot(rel)
    if (!target) return json(res, 400, { error: 'path escapes root' })
    try {
      const data = await fsp.readFile(target)
      res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Content-Length': data.length,
        'Content-Disposition': `attachment; filename="${target.split(sep).pop()}"`
      })
      res.end(data)
      return
    } catch {
      return json(res, 404, { error: 'not found' })
    }
  }
  if (req.method === 'PUT' && path === '/files/write') {
    const target = resolveInRoot(rel)
    if (!target) return json(res, 400, { error: 'path escapes root' })
    const data = await readBody(req)
    if (resolveInRoot(rel) !== target) return json(res, 400, { error: 'path changed' })
    await fsp.mkdir(resolve(target, '..'), { recursive: true })
    const temporary = await fsp.mkdtemp(join(resolve(target, '..'), '.thothcraft-'))
    try {
      const staged = join(temporary, 'upload')
      await fsp.writeFile(staged, data, { flag: 'wx', mode: 0o600 })
      await fsp.rename(staged, target)
    } finally {
      await fsp.rm(temporary, { recursive: true, force: true })
    }
    return json(res, 200, { path: rel, size: data.length })
  }
  if (req.method === 'POST' && path === '/files/mkdir') {
    const target = resolveInRoot(
      rel || String(JSON.parse((await readBody(req)).toString() || '{}').path ?? '')
    )
    if (!target) return json(res, 400, { error: 'path escapes root' })
    await fsp.mkdir(target, { recursive: true })
    return json(res, 200, { path: rel })
  }
  if (req.method === 'POST' && path === '/files/copy') {
    const body = JSON.parse((await readBody(req)).toString() || '{}')
    const src = resolveInRoot(String(body.from ?? ''))
    let dst = resolveInRoot(String(body.to ?? ''))
    if (!src || !dst) return json(res, 400, { error: 'path escapes root' })
    try {
      const st = await fsp.stat(src)
      if (st.isDirectory()) {
        await fsp.cp(src, dst, {
          recursive: true,
          filter: (from, to) =>
            resolveInRoot(from.slice(rootDir.length + 1)) === from &&
            resolveInRoot(to.slice(rootDir.length + 1)) === to
        })
      } else {
        if (existsSync(dst) && (await fsp.stat(dst)).isDirectory()) {
          dst = join(dst, src.split(sep).pop() ?? 'file')
        }
        if (resolveInRoot(dst.slice(rootDir.length + 1)) !== dst) {
          return json(res, 400, { error: 'invalid destination' })
        }
        await fsp.mkdir(resolve(dst, '..'), { recursive: true })
        await fsp.copyFile(src, dst)
      }
      return json(res, 200, { from: body.from, to: body.to })
    } catch {
      return json(res, 404, { error: 'not found' })
    }
  }
  if (req.method === 'DELETE' && path === '/files') {
    const target = resolveInRoot(rel)
    if (!target || target === rootDir) return json(res, 400, { error: 'invalid path' })
    try {
      await fsp.rm(target, { recursive: url.searchParams.get('recursive') === '1' })
      return json(res, 200, { path: rel, deleted: true })
    } catch {
      return json(res, 404, { error: 'not found' })
    }
  }
  json(res, 404, { error: 'not found' })
}

async function registerEndpoint(): Promise<void> {
  const session = getBackendSession()
  const ip = lanIp()
  if (!session?.apiBase || !session.token || !ip || !boundPort) return
  try {
    const host = hostname().replace(/[^a-z0-9-]+/gi, '-').toLowerCase() || 'desktop'
    await fetch(`${session.apiBase.replace(/\/+$/, '')}/v2/files/endpoints`, {
      method: 'PUT',
      headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${session.token}` },
      body: JSON.stringify({
        // doc_id is name — without the host suffix every machine the user
        // runs the app on overwrites the same 'desktop' row.
        name: `desktop-${host}`,
        label: `Desktop · ${hostname()}`,
        url: `http://${ip}:${boundPort}`,
        token
      }),
      signal: getAbortSignal()
    })
  } catch {
    /* retry on the next interval */
  }
}

export function startFileServer(): void {
  if (server) return
  const configuredRoot = process.env.THOTHCRAFT_SHARED_DIR?.trim()
  const selectedRoot = configuredRoot
    ? resolve(configuredRoot)
    : join(app.getPath('home'), 'Thothcraft')
  if (!configuredRoot) mkdirSync(selectedRoot, { recursive: true })
  if (!lstatSync(selectedRoot).isDirectory()) throw new Error('Choose a real directory to share')
  rootDir = realpathSync(selectedRoot)
  token = loadOrCreateToken()
  server = createServer((req, res) => {
    handle(req, res).catch(() => json(res, 500, { error: 'internal' }))
  })
  server.on('error', () => {
    // Preferred port taken — fall back to ephemeral.
    server?.listen(0, '0.0.0.0')
  })
  server.listen(PORT, '0.0.0.0')
  server.on('listening', () => {
    boundPort = (server?.address() as { port: number } | null)?.port ?? 0
    void registerEndpoint()
  })
  registerTimer = setInterval(() => void registerEndpoint(), REGISTER_MS)
  console.log('[files] LAN file server up, root', rootDir)
}

export function stopFileServer(): void {
  if (registerTimer) clearInterval(registerTimer)
  registerTimer = null
  server?.close()
  server = null
}
