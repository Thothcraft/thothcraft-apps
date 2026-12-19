import { FileBrowser } from '../components/edge/FileBrowser'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Tree, type TreeApi } from 'react-arborist'
import { FileText, Folder, FolderOpen, RefreshCw } from 'lucide-react'
import { useLocation, useNavigate } from 'react-router-dom'
import { PageHeader } from '../components/layout/PageHeader'
import {
  FileEndpoint,
  FileEntry,
  listDir,
  listEndpoints,
  readFile,
  roots
} from '../lib/fileEndpoint'

// Browse-all Files view: every device that publishes a file-server endpoint to
// the brain (/v2/files/endpoints) shows up as a top-level root. Subfolders load
// lazily on expand. Text files preview inline; .md can be handed to Notes.

interface FileNode {
  id: string
  name: string
  path: string
  dir: boolean
  size: number
  endpoint: FileEndpoint
  children?: FileNode[]
}

function fmtSize(n: number): string {
  if (n >= 1 << 20) return `${(n / (1 << 20)).toFixed(1)} MB`
  if (n >= 1 << 10) return `${(n / (1 << 10)).toFixed(1)} KB`
  return `${n} B`
}

export function Files(): React.JSX.Element {
  return import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? <FileBrowser /> : <LegacyFiles />
}

function LegacyFiles(): React.JSX.Element {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const active = pathname === '/files'
  const [tree, setTree] = useState<FileNode[]>([])
  const [loading, setLoading] = useState(true)
  const [error, setError] = useState<string | null>(null)
  const [preview, setPreview] = useState<{ path: string; body: string } | null>(null)
  const treeApi = useRef<TreeApi<FileNode> | null>(null)
  const endpointsRef = useRef<FileEndpoint[]>([])

  const loadChildren = useCallback(async (ep: FileEndpoint, path: string): Promise<FileNode[]> => {
    const entries = await listDir(ep, path).catch(() => [] as FileEntry[])
    return entries
      .sort((a, b) => Number(b.dir) - Number(a.dir) || a.name.localeCompare(b.name))
      .map((e) => ({
        id: `${ep.name}:${path}/${e.name}`,
        name: e.name,
        path: `${path}/${e.name}`,
        dir: e.dir,
        size: e.size,
        endpoint: ep,
        children: e.dir ? [] : undefined
      }))
  }, [])

  const load = useCallback(async () => {
    setLoading(true)
    try {
      const eps = await listEndpoints()
      endpointsRef.current = eps
      const top: FileNode[] = []
      for (const ep of eps) {
        for (const root of await roots(ep).catch(() => [])) {
          top.push({
            id: `${ep.name}:${root.path}`,
            name: `${ep.label || ep.name} — ${root.name}`,
            path: root.path,
            dir: true,
            size: 0,
            endpoint: ep,
            children: await loadChildren(ep, root.path)
          })
        }
      }
      setTree(top)
      setError(null)
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Files unavailable')
    } finally {
      setLoading(false)
    }
  }, [loadChildren])

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- intentional load-on-mount refresh
    if (active) void load()
  }, [active, load])

  const openFile = async (node: FileNode): Promise<void> => {
    if (node.dir) return
    if (/\.(md|markdown)$/i.test(node.name)) {
      // Hand .md to the Notes editor when the file lives under Notes/.
      navigate('/notes')
      setPreview(null)
      return
    }
    if (
      /\.(txt|log|json|ya?ml|toml|csv|py|ts|tsx|js|jsx|sh|xml|html|css)$/i.test(node.name) &&
      node.size < 512 * 1024
    ) {
      const body = await readFile(node.endpoint, node.path).catch(() => '(unreadable)')
      setPreview({ path: node.path, body })
    }
  }

  const expand = async (node: FileNode): Promise<void> => {
    if (!node.dir || (node.children && node.children.length > 0)) return
    node.children = await loadChildren(node.endpoint, node.path)
    setTree((t) => [...t])
  }

  return (
    <div className="flex h-full flex-col overflow-hidden">
      <PageHeader
        title="Files"
        subtitle="Shared folders across your devices"
        actions={
          <button
            onClick={() => void load()}
            title="Refresh"
            className="rounded-md p-2 text-zinc-400 hover:bg-zinc-800"
          >
            <RefreshCw size={15} />
          </button>
        }
      />
      {loading && <div className="pt-10 text-center text-sm text-zinc-500">Loading files…</div>}
      {error && (
        <div className="mx-4 mt-4 rounded-lg border border-red-900/50 bg-red-950/40 p-4 text-sm text-red-300">
          {error}
        </div>
      )}
      {!loading && !error && (
        <div className="flex min-h-0 flex-1">
          <div className="w-80 shrink-0 overflow-y-auto border-r border-zinc-800 py-2">
            {tree.length === 0 && (
              <p className="px-3 py-2 text-xs text-zinc-500">
                No devices are publishing files. The desktop app shares ~/Thothcraft automatically;
                other devices register via /v2/files/endpoints.
              </p>
            )}
            <Tree<FileNode>
              ref={treeApi}
              data={tree}
              width="100%"
              height={640}
              rowHeight={26}
              indent={14}
            >
              {({ node, style }) => (
                <div
                  style={style}
                  className="flex cursor-default items-center gap-1.5 rounded px-1 text-[13px] text-zinc-400 hover:bg-zinc-800/60"
                  onClick={async () => {
                    if (node.isInternal) {
                      await expand(node.data)
                      node.toggle()
                    } else {
                      void openFile(node.data)
                    }
                  }}
                >
                  {node.isInternal ? (
                    node.isOpen ? (
                      <FolderOpen size={13} className="shrink-0 opacity-60" />
                    ) : (
                      <Folder size={13} className="shrink-0 opacity-60" />
                    )
                  ) : (
                    <FileText size={13} className="shrink-0 opacity-60" />
                  )}
                  <span className="truncate">{node.data.name}</span>
                  {!node.isInternal && node.data.size > 0 && (
                    <span className="ml-auto text-[10px] text-zinc-600">
                      {fmtSize(node.data.size)}
                    </span>
                  )}
                </div>
              )}
            </Tree>
          </div>
          <div className="min-w-0 flex-1 overflow-y-auto p-4">
            {preview ? (
              <>
                <div className="mb-2 text-xs text-zinc-500">{preview.path}</div>
                <pre className="whitespace-pre-wrap rounded-lg border border-zinc-800 bg-zinc-900/60 p-4 text-[13px] text-zinc-200">
                  {preview.body}
                </pre>
              </>
            ) : (
              <div className="flex h-full items-center justify-center text-sm text-zinc-500">
                Pick a file to preview it — .md notes open in the editor
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
