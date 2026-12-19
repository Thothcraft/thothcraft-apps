// Google Drive reads over an account's session partition (main process).
//
// Same "Option B" credential model as the Gmail connector: no OAuth client —
// the account's google.com cookies auto-attach on every request. Because
// googleapis.com's v3 API requires Bearer tokens we replay the endpoints the
// Drive WEB app itself uses:
//   • search — the drive.google.com search page, whose server-side payload
//     embeds the result list (parsed out of the AF data / flip-entry markup)
//   • folder listing — embeddedfolderview (stable markup for a known folder id)
//   • download — uc?export=download (binary) with the large-file confirm hop,
//     falling back to docs/spreadsheets/presentation export for native types
// These are unofficial surfaces; when Google shifts markup the search returns
// a clear error to the caller rather than a wrong list.
import { shell } from 'electron'
import { createWriteStream } from 'node:fs'
import { mkdir, stat } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join, basename } from 'node:path'
import { accountHttpGet, accountHttpGetRaw, isAccountSignedIn } from './googleAccounts'
import type { DriveFileInfo, DriveSearchResult, DriveDownloadResult } from '../../shared/types'

const NOT_SIGNED_IN: DriveSearchResult = {
  ok: false,
  files: [],
  error: 'Not signed in. Connect the Google account first.'
}

/** Extract `id` from a Drive file/folder URL or bare 25+ char id. */
export function extractDriveId(input: string): string | null {
  const m =
    /[-\w]{25,}/.exec(input)?.[0] ??
    /\/d\/([-\w]+)/.exec(input)?.[1] ??
    /[?&]id=([-\w]+)/.exec(input)?.[1]
  return m ?? null
}

// ── Search ──────────────────────────────────────────────────────────────────

/** Parse the `flip-entry` markup used by embedded folder views. */
function parseFlipEntries(html: string, files: Map<string, DriveFileInfo>): void {
  const rowRe = /flip-entry[^>]*id="entry-([-\w]{20,})"[\s\S]*?flip-entry-title[^>]*>([^<]+)</g
  let m: RegExpExecArray | null
  while ((m = rowRe.exec(html)) !== null) {
    files.set(m[1], { id: m[1], name: decodeEntities(m[2].trim()) })
  }
}

/** Parse file tuples out of Drive's embedded AF data (`["<id>",...,"<name>"`). */
function parseEmbeddedTuples(html: string, files: Map<string, DriveFileInfo>): void {
  // Entries look like: ["<25+ id>",["<parent>"],"<name>","<mime>",... — pull
  // id + the first short human name + a mime if present.
  const tupleRe =
    /\["([-\w]{25,})",\s*(?:\[[^\]]{0,200}\],\s*)?"([^"\\]{1,200})",\s*"(application\/vnd\.google-apps\.[a-z.]+|[^"\\]{0,80})"/g
  let m: RegExpExecArray | null
  while ((m = tupleRe.exec(html)) !== null) {
    const [, id, name, mime] = m
    if (!name || /^(https?:|root$|shared)/i.test(name)) continue
    files.set(id, { id, name: decodeEntities(name), mimeType: mime || undefined })
  }
}

/** `data-id` + aria/tooltip markup seen on the new search grid. */
function parseDataIds(html: string, files: Map<string, DriveFileInfo>): void {
  const re = /data-id="([-\w]{20,})"[\s\S]{0,400}?(?:aria-label|data-tooltip|title)="([^"]{1,200})"/g
  let m: RegExpExecArray | null
  while ((m = re.exec(html)) !== null) {
    if (!files.has(m[1])) files.set(m[1], { id: m[1], name: decodeEntities(m[2].trim()) })
  }
}

function decodeEntities(s: string): string {
  return s
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;|&apos;/g, "'")
    .replace(/\\u003d/g, '=')
    .replace(/\\u0026/g, '&')
}

async function searchViaEmbeddedFolder(
  accountId: string,
  folderId: string
): Promise<DriveSearchResult> {
  const res = await accountHttpGet(
    accountId,
    `https://drive.google.com/embeddedfolderview?id=${encodeURIComponent(folderId)}#list`
  )
  if (res.status !== 200) {
    return { ok: false, files: [], error: `Drive folder view returned HTTP ${res.status ?? res.error}` }
  }
  const files = new Map<string, DriveFileInfo>()
  parseFlipEntries(res.body, files)
  if (files.size === 0) {
    return { ok: false, files: [], error: 'Folder is empty or its listing could not be read.' }
  }
  return { ok: true, files: [...files.values()] }
}

/**
 * Search an account's Drive. `query` is free text (matched against the web
 * search's own tokenizer), `folder:<id>`, or a Drive folder URL. Files are
 * returned as {id, name, mimeType?} — caller-approved before any download.
 */
export async function searchDriveFiles(
  accountId: string,
  query: string,
  maxResults = 50
): Promise<DriveSearchResult> {
  if (!(await isAccountSignedIn(accountId))) return NOT_SIGNED_IN
  const q = query.trim()
  const folderId = q.startsWith('folder:')
    ? q.slice(7).trim()
    : /drive\.google\.com\/.*folders\//.test(q)
      ? extractDriveId(q)
      : null
  if (folderId) return searchViaEmbeddedFolder(accountId, folderId)

  const res = await accountHttpGet(
    accountId,
    `https://drive.google.com/drive/u/0/search?q=${encodeURIComponent(q || ' ')}`
  )
  if (res.status === 401 || res.status === 403) {
    return { ok: false, files: [], error: 'Drive session expired — reconnect the account.' }
  }
  if (res.status !== 200) {
    return { ok: false, files: [], error: `Drive search returned HTTP ${res.status ?? res.error}` }
  }
  const files = new Map<string, DriveFileInfo>()
  parseEmbeddedTuples(res.body, files)
  parseFlipEntries(res.body, files)
  parseDataIds(res.body, files)
  const list = [...files.values()].slice(0, maxResults)
  if (list.length === 0) {
    return {
      ok: false,
      files: [],
      error:
        'No files matched — or Drive changed its markup. Try `folder:<id>` / a Drive folder URL as the query.'
    }
  }
  return { ok: true, files: list }
}

// ── Download ────────────────────────────────────────────────────────────────

function filenameFromDisposition(headers: Record<string, string | string[]>): string | null {
  const cd = headers['content-disposition'] ?? headers['Content-Disposition']
  const v = Array.isArray(cd) ? cd[0] : cd
  if (!v) return null
  const star = /filename\*=UTF-8''([^;]+)/i.exec(v)
  if (star) return decodeURIComponent(star[1].replace(/"/g, '')).trim()
  const plain = /filename="?([^";]+)"?/i.exec(v)
  return plain ? plain[1].trim() : null
}

/** The confirm hop Google serves for large / virus-scanned files. */
function extractConfirmLink(html: string): string | null {
  const m =
    /href="(\/uc\?export=download[^"]*?confirm=[^"&]+[^"]*)"/.exec(html) ??
    /(confirm=[^&'"]+)/.exec(html)
  if (!m) return null
  const path = m[1].startsWith('/')
    ? `https://drive.google.com${m[1].replace(/&amp;/g, '&')}`
    : `https://drive.google.com/uc?export=download&${m[1]}`
  return path
}

/** Google-native (docs/sheets/slides) export endpoints keyed by mime family. */
function exportUrlsFor(mime: string | undefined, id: string): string[] {
  switch (mime) {
    case 'application/vnd.google-apps.document':
      return [`https://docs.google.com/document/d/${id}/export?format=pdf`]
    case 'application/vnd.google-apps.spreadsheet':
      return [
        `https://docs.google.com/spreadsheets/d/${id}/export?format=xlsx`,
        `https://docs.google.com/spreadsheets/d/${id}/export?format=pdf`
      ]
    case 'application/vnd.google-apps.presentation':
      return [`https://docs.google.com/presentation/d/${id}/export?format=pdf`]
    case 'application/vnd.google-apps.drawing':
      return [`https://docs.google.com/drawings/d/${id}/export/pdf`]
    default:
      return []
  }
}

/**
 * Download one Drive file into a Desktop folder. `destDirName` MUST be a simple
 * folder name (no separators — it resolves under ~/Desktop); it is created.
 * Returns the written path + byte count.
 */
export async function downloadDriveFile(
  accountId: string,
  fileId: string,
  destDirName: string,
  mimeType?: string,
  nameHint?: string
): Promise<DriveDownloadResult> {
  if (!(await isAccountSignedIn(accountId))) {
    return { ok: false, error: 'Not signed in. Connect the Google account first.' }
  }
  if (/[/\\]|\.\./.test(destDirName) || !destDirName.trim()) {
    return { ok: false, error: 'Destination must be a simple folder name under ~/Desktop.' }
  }
  const destDir = join(homedir(), 'Desktop', destDirName.trim())
  await mkdir(destDir, { recursive: true })

  const candidates: { url: string; name: string }[] = []
  for (const url of exportUrlsFor(mimeType, fileId)) {
    candidates.push({ url, name: '' })
  }
  candidates.push({ url: `https://drive.google.com/uc?export=download&id=${fileId}`, name: '' })

  let lastErr = 'Download failed.'
  for (const cand of candidates) {
    let res = await accountHttpGetRaw(accountId, cand.url)
    // Large-file confirm: Google returns an HTML interstitial — refetch the
    // confirm link once.
    const ct = firstHeader(res.headers['content-type'])
    if (res.status === 200 && ct.includes('text/html')) {
      const confirm = extractConfirmLink(res.body.toString('utf8'))
      if (confirm) res = await accountHttpGetRaw(accountId, confirm)
    }
    const ct2 = firstHeader(res.headers['content-type'])
    if (res.status !== 200) {
      lastErr = `HTTP ${res.status ?? res.error}`
      continue
    }
    if (ct2.includes('text/html') && res.body.length < 1024 * 1024) {
      lastErr = 'Drive returned an HTML page instead of the file (likely needs in-app confirmation).'
      continue
    }
    const name = sanitizeFilename(
      filenameFromDisposition(res.headers) ?? nameHint ?? `${fileId}${extForMime(mimeType)}`
    )
    const dest = join(destDir, name)
    await writeBufferToFile(dest, res.body)
    return { ok: true, path: dest, name, bytes: res.body.length }
  }
  return { ok: false, error: lastErr }
}

function firstHeader(v: string | string[] | undefined): string {
  return (Array.isArray(v) ? v[0] : v ?? '').toLowerCase()
}

function sanitizeFilename(name: string): string {
  const b = basename(name)
    .replace(/[\\/:*?"<>|]/g, '_')
    .split('')
    .filter((c) => c.charCodeAt(0) > 0x1f)
    .join('')
  return b.length > 0 ? b : 'download'
}

function extForMime(mime: string | undefined): string {
  switch (mime) {
    case 'application/vnd.google-apps.document':
      return '.pdf'
    case 'application/vnd.google-apps.spreadsheet':
      return '.xlsx'
    case 'application/vnd.google-apps.presentation':
      return '.pdf'
    default:
      return ''
  }
}

async function writeBufferToFile(path: string, buf: Buffer): Promise<void> {
  await new Promise<void>((resolve, reject) => {
    const ws = createWriteStream(path)
    ws.on('error', reject)
    ws.on('finish', () => resolve())
    ws.end(buf)
  })
}

// ── Verification helpers ────────────────────────────────────────────────────

/** List a Desktop folder's contents for the verify step. */
export async function listDesktopDir(dirName: string): Promise<
  { ok: true; files: { name: string; size: number }[] } | { ok: false; error: string }
> {
  if (/[/\\]|\.\./.test(dirName) || !dirName.trim()) {
    return { ok: false, error: 'Not a simple Desktop folder name.' }
  }
  const dir = join(homedir(), 'Desktop', dirName.trim())
  try {
    const { readdir } = await import('node:fs/promises')
    const entries = await readdir(dir)
    const files: { name: string; size: number }[] = []
    for (const name of entries) {
      const s = await stat(join(dir, name))
      if (s.isFile()) files.push({ name, size: s.size })
    }
    return { ok: true, files }
  } catch (e) {
    return { ok: false, error: (e as Error).message }
  }
}

/** Open a Desktop folder in the system file manager (the "reveal" action). */
export async function openDesktopDir(dirName: string): Promise<void> {
  if (/[/\\]|\.\./.test(dirName) || !dirName.trim()) return
  try {
    await shell.openPath(join(homedir(), 'Desktop', dirName.trim()))
  } catch {
    /* best-effort */
  }
}
