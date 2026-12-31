import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Tree, type TreeApi } from 'react-arborist'
import CodeMirror from '@uiw/react-codemirror'
import { markdown, markdownLanguage } from '@codemirror/lang-markdown'
import { languages } from '@codemirror/language-data'
import { FileText, FilePlus, FolderPlus, Trash2 } from 'lucide-react'
import { Navigate, useLocation } from 'react-router-dom'
import { PageHeader } from '../components/layout/PageHeader'
import {
  FileEndpoint,
  FileEntry,
  listDir,
  listEndpoints,
  mkdir,
  readFile,
  remove,
  roots,
  writeFile
} from '../lib/fileEndpoint'

// Obsidian-style notes: plain .md files under `Notes/` in the file server's
// shared root — readable by Codex/agents as ordinary files. [[wikilinks]]
// navigate by name; a backlinks rail lists notes that link to the open note.

interface NoteNode {
  id: string
  name: string
  path: string
  children?: NoteNode[]
}

const NOTES_DIR = 'Notes'
const WIKILINK = /\[\[([^\]]+)\]\]/g

async function toTree(ep: FileEndpoint, dir: string): Promise<NoteNode[]> {
  const entries = await listDir(ep, dir).catch(() => [] as FileEntry[])
  const nodes: NoteNode[] = []
  for (const e of entries
    .filter((x) => x.dir || x.name.endsWith('.md'))
    .sort((a, b) => Number(b.dir) - Number(a.dir) || a.name.localeCompare(b.name))) {
    const path = `${dir}/${e.name}`
    nodes.push({
      id: path,
      name: e.name,
      path,
      children: e.dir ? await toTree(ep, path) : undefined
    })
  }
  return nodes
}

export function Notes(): React.JSX.Element {
  return import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? (
    <Navigate to="/timeline" replace />
  ) : (
    <HostedNotes />
  )
}

function HostedNotes(): React.JSX.Element {
  const { pathname } = useLocation()
  const active = pathname === '/notes'
  const [endpoint, setEndpoint] = useState<FileEndpoint | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [tree, setTree] = useState<NoteNode[]>([])
  const [open, setOpen] = useState<string | null>(null)
  const [draft, setDraft] = useState('')
  const [dirty, setDirty] = useState(false)
  const [all, setAll] = useState<Map<string, string>>(new Map())
  const treeApi = useRef<TreeApi<NoteNode> | null>(null)
  const saveTimer = useRef<ReturnType<typeof setTimeout> | null>(null)

  const refresh = useCallback(
    async (ep: FileEndpoint) => {
      await listDir(ep, NOTES_DIR).catch(async (e) => {
        // First run — the Notes dir doesn't exist yet.
        if (String(e?.response?.status ?? '') === '404' || e?.response?.status === 400) {
          await mkdir(ep, NOTES_DIR).catch(() => {})
          return []
        }
        throw e
      })
      const nodes = await toTree(ep, NOTES_DIR)
      setTree(nodes)
      // Index every .md name for wikilink navigation + backlinks.
      const index = new Map<string, string>()
      const walk = (items: NoteNode[]): void => {
        for (const n of items) {
          if (n.children) walk(n.children)
          else {
            index.set(n.name.replace(/\.md$/, ''), n.path)
            if (open === null) setOpen(n.path)
          }
        }
      }
      walk(nodes)
      setAll(index)
    },
    [open]
  )

  useEffect(() => {
    if (!active) return
    let cancelled = false
    ;(async () => {
      try {
        const eps = await listEndpoints()
        const ep = eps[0]
        if (!ep) throw new Error('No file endpoint published — start the desktop app or daemon')
        await roots(ep) // sanity: endpoint answers
        setEndpoint(ep)
        await refresh(ep)
        setError(null)
      } catch (e) {
        setError(e instanceof Error ? e.message : 'Notes unavailable')
      } finally {
        if (!cancelled) setLoading(false)
      }
    })()
    return () => {
      cancelled = true
    }
  }, [active, refresh])

  useEffect(() => {
    if (!endpoint || !open) return
    // eslint-disable-next-line react-hooks/set-state-in-effect -- opening a file resets the dirty flag
    setDirty(false)
    readFile(endpoint, open)
      .then(setDraft)
      .catch(() => setDraft(''))
  }, [endpoint, open])

  const scheduleSave = useCallback(
    (body: string) => {
      if (!endpoint || !open) return
      if (saveTimer.current) clearTimeout(saveTimer.current)
      saveTimer.current = setTimeout(async () => {
        await writeFile(endpoint, open, body).catch(() => {})
        setDirty(false)
      }, 800)
    },
    [endpoint, open]
  )

  const openByName = useCallback(
    (name: string) => {
      const target = all.get(name)
      if (target) setOpen(target)
      else if (endpoint) {
        const path = `${NOTES_DIR}/${name.replace(/[^\w\- ]/g, '')}.md`
        void writeFile(endpoint, path, `# ${name}\n`).then(() => {
          setOpen(path)
          void refresh(endpoint)
        })
      }
    },
    [all, endpoint, refresh]
  )

  const [linkedFrom, setLinkedFrom] = useState<string[]>([])
  useEffect(() => {
    if (!endpoint || !open) {
      // eslint-disable-next-line react-hooks/set-state-in-effect -- clears backlinks when no note is open
      setLinkedFrom([])
      return
    }
    const self = open.split('/').pop()!.replace(/\.md$/, '')
    const needle = `[[${self}]]`
    let cancelled = false
    ;(async () => {
      const hits: string[] = []
      for (const [name, path] of all) {
        if (path === open) continue
        const body = await readFile(endpoint, path).catch(() => '')
        if (body.includes(needle)) hits.push(name)
      }
      if (!cancelled) setLinkedFrom(hits)
    })()
    return () => {
      cancelled = true
    }
  }, [endpoint, open, all])

  const outgoing = useMemo(() => {
    const names = new Set<string>()
    for (const m of draft.matchAll(WIKILINK)) names.add(m[1])
    return [...names]
  }, [draft])

  const newNote = (): void => {
    const name = `Note ${new Date().toISOString().slice(0, 10)} ${Math.floor(Math.random() * 100)}`
    openByName(name)
  }

  const deleteOpen = async (): Promise<void> => {
    if (!endpoint || !open) return
    await remove(endpoint, open).catch(() => {})
    setOpen(null)
    await refresh(endpoint)
  }

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <PageHeader
        title="Notes"
        subtitle={
          open ? open.replace(`${NOTES_DIR}/`, '') : 'Markdown notes on your Edge file share'
        }
        actions={
          <div className="flex gap-1">
            <button
              onClick={newNote}
              title="New note"
              className="rounded-md p-2 text-zinc-400 hover:bg-zinc-800"
            >
              <FilePlus size={15} />
            </button>
            <button
              onClick={() =>
                endpoint && mkdir(endpoint, `${NOTES_DIR}/Folder`).then(() => refresh(endpoint))
              }
              title="New folder"
              className="rounded-md p-2 text-zinc-400 hover:bg-zinc-800"
            >
              <FolderPlus size={15} />
            </button>
            <button
              onClick={deleteOpen}
              title="Delete note"
              disabled={!open}
              className="rounded-md p-2 text-zinc-400 hover:bg-zinc-800 disabled:opacity-30"
            >
              <Trash2 size={15} />
            </button>
          </div>
        }
      />
      {loading && <div className="pt-10 text-center text-sm text-zinc-500">Loading notes…</div>}
      {error && (
        <div className="mx-4 mt-4 rounded-lg border border-red-900/50 bg-red-950/40 p-4 text-sm text-red-300">
          {error}
        </div>
      )}
      {!loading && !error && (
        <div className="flex min-h-0 flex-1">
          <div className="w-56 shrink-0 overflow-y-auto border-r border-zinc-800 py-2">
            {tree.length === 0 && (
              <p className="px-3 py-2 text-xs text-zinc-500">No notes yet — create one.</p>
            )}
            <Tree<NoteNode>
              ref={treeApi}
              data={tree}
              openByDefault
              width="100%"
              height={640}
              rowHeight={28}
              indent={14}
              selection={open ?? undefined}
              onSelect={(nodes) => nodes[0] && !nodes[0].isInternal && setOpen(nodes[0].data.path)}
            >
              {({ node, style }) => (
                <div
                  style={style}
                  className={`flex cursor-default items-center gap-1.5 rounded px-1 text-[13px] ${
                    node.isSelected
                      ? 'bg-zinc-700/60 text-zinc-100'
                      : 'text-zinc-400 hover:bg-zinc-800/60'
                  }`}
                  onClick={() => (node.isInternal ? node.toggle() : setOpen(node.data.path))}
                >
                  <FileText size={13} className="shrink-0 opacity-60" />
                  <span className="truncate">{node.data.name}</span>
                </div>
              )}
            </Tree>
          </div>
          <div className="flex min-w-0 flex-1 flex-col">
            {open ? (
              <>
                <div className="flex items-center justify-between border-b border-zinc-800 px-4 py-1.5 text-[11px] text-zinc-500">
                  <span>{open}</span>
                  <span>{dirty ? 'Saving…' : 'Saved'}</span>
                </div>
                <div className="min-h-0 flex-1 overflow-y-auto">
                  <CodeMirror
                    value={draft}
                    height="100%"
                    theme="dark"
                    extensions={[markdown({ base: markdownLanguage, codeLanguages: languages })]}
                    onChange={(v) => {
                      setDraft(v)
                      setDirty(true)
                      scheduleSave(v)
                    }}
                  />
                </div>
                <div className="border-t border-zinc-800 px-4 py-2">
                  {outgoing.length > 0 && (
                    <div className="mb-1 flex flex-wrap gap-1.5">
                      <span className="text-[11px] text-zinc-500">Links:</span>
                      {outgoing.map((n) => (
                        <button
                          key={n}
                          onClick={() => openByName(n)}
                          className="rounded bg-zinc-800 px-1.5 py-0.5 text-[11px] text-sky-300 hover:bg-zinc-700"
                        >
                          [[{n}]]
                        </button>
                      ))}
                    </div>
                  )}
                  {linkedFrom.length > 0 && (
                    <div className="flex flex-wrap gap-1.5">
                      <span className="text-[11px] text-zinc-500">Backlinks:</span>
                      {linkedFrom.map((n) => (
                        <button
                          key={n}
                          onClick={() => openByName(n)}
                          className="rounded bg-zinc-800 px-1.5 py-0.5 text-[11px] text-violet-300 hover:bg-zinc-700"
                        >
                          {n}
                        </button>
                      ))}
                    </div>
                  )}
                </div>
              </>
            ) : (
              <div className="flex flex-1 items-center justify-center text-sm text-zinc-500">
                Select or create a note
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
