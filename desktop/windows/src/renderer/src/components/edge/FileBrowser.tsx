import { useCallback, useState } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { ChevronRight, FileText, Folder, HardDrive, Paperclip, RefreshCw, X } from 'lucide-react'
import {
  listDir,
  listEndpoints,
  readFile,
  resetEndpoints,
  roots,
  type FileEndpoint,
  type FileEntry,
  type FileRoot
} from '../../lib/fileEndpoint'
import { readableSize, taskAttachment } from '../../lib/workspace'
import { pendingFile } from './taskDraft'
import { Workspace, RequestError } from './Workspace'
import { LocalIndex } from './LocalIndex'
import { useResource } from './useResource'

function Preview({
  ep,
  file,
  path,
  close
}: {
  ep: FileEndpoint
  file: FileEntry
  path: string
  close: () => void
}): React.JSX.Element {
  const navigate = useNavigate()
  const text =
    /\.(md|markdown|txt|log|json|ya?ml|toml|csv|py|ts|tsx|js|jsx|sh|xml|html|css)$/i.test(file.name)
  const previewable = text && file.size >= 0 && file.size <= 512 * 1024
  const load = useCallback(() => readFile(ep, path), [ep, path])
  const preview = useResource(path, load, previewable)
  const input = taskAttachment(ep.name, path, file.name)
  const modified = file.mtime && new Date(file.mtime < 1e12 ? file.mtime * 1000 : file.mtime)
  return (
    <aside className="tc-panel tc-stack">
      <div className="tc-bar">
        <h2>{file.name}</h2>
        <button className="tc-btn" aria-label="Close preview" onClick={close}>
          <X size={14} />
        </button>
      </div>
      <small>
        {ep.label || ep.name} · {path}
      </small>
      <small>
        {readableSize(file.size)}
        {modified ? ' · ' + modified.toLocaleString() : ''}
      </small>
      <button
        className="tc-btn primary"
        disabled={!input}
        onClick={() => {
          if (!input) return
          pendingFile.set(input)
          navigate('/agent-tasks')
        }}
      >
        <Paperclip size={14} />
        Attach to task
      </button>
      <RequestError {...preview} />
      {previewable ? (
        <pre>{preview.data ?? (preview.error ? '' : 'Reading file…')}</pre>
      ) : (
        <p className="tc-sub">
          {text ? 'Text preview limit is 512 KB.' : 'Preview unavailable for this file type.'}
        </p>
      )}
    </aside>
  )
}

function FolderContents({
  ep,
  root,
  parts,
  go
}: {
  ep: FileEndpoint
  root: FileRoot
  parts: string[]
  go: (parts: string[]) => void
}): React.JSX.Element {
  const [search, setSearch] = useState('')
  const [sort, setSort] = useState('Name')
  const [selected, select] = useState('')
  // The desktop API publishes the absolute path of the shared directory for
  // display only. Its /files paths must be relative to that sandbox.
  const base = root.id === 'shared' ? '' : root.path
  const path = base ? [base.replace(/\/$/, ''), ...parts].join('/') || '/' : parts.join('/')
  const load = useCallback(() => listDir(ep, path), [ep, path])
  const folder = useResource(path, load)
  const entries = (folder.data ?? [])
    .filter((e) => e.name.toLowerCase().includes(search.toLowerCase()))
    .sort(
      (a, b) =>
        Number(b.dir) - Number(a.dir) ||
        (sort === 'Modified' ? b.mtime - a.mtime : sort === 'Size' ? b.size - a.size : 0) ||
        a.name.localeCompare(b.name, undefined, { numeric: true })
    )
  const file = entries.find((e) => e.name === selected && !e.dir)
  const child = (name: string): string => (path ? path.replace(/\/$/, '') + '/' + name : name)
  return (
    <div className={file ? 'tc-files-preview' : 'tc-stack'}>
      <div className="tc-panel tc-stack">
        <div className="tc-row">
          <button className="tc-btn" onClick={() => go([])}>
            {root.name}
          </button>
          {parts.map((part, index) => (
            <button className="tc-btn" key={index} onClick={() => go(parts.slice(0, index + 1))}>
              <ChevronRight size={12} />
              {part}
            </button>
          ))}
        </div>
        <div className="tc-row">
          <input
            type="search"
            placeholder="Find in folder"
            aria-label="Find in folder"
            className="tc-input tc-grow"
            value={search}
            onChange={(e) => setSearch(e.target.value)}
          />
          <select
            aria-label="Sort files"
            className="tc-input"
            value={sort}
            onChange={(e) => setSort(e.target.value)}
          >
            <option>Name</option>
            <option>Modified</option>
            <option>Size</option>
          </select>
          <button className="tc-btn" aria-label="Refresh folder" onClick={folder.retry}>
            <RefreshCw size={14} />
          </button>
        </div>
        <RequestError {...folder} />
        {!folder.error && !entries.length && (
          <p className="tc-empty">
            {!folder.data
              ? 'Opening folder…'
              : search
                ? 'No matching files.'
                : 'This folder is empty.'}
          </p>
        )}
        <div>
          {entries.map((entry) => {
            const Icon = entry.dir ? Folder : FileText
            return (
              <button
                key={entry.name}
                className="tc-line"
                aria-pressed={selected === entry.name}
                onClick={() => (entry.dir ? go([...parts, entry.name]) : select(entry.name))}
              >
                <Icon size={16} />
                <span className="tc-grow">{entry.name}</span>
                {entry.dir ? <ChevronRight size={14} /> : <small>{readableSize(entry.size)}</small>}
              </button>
            )
          })}
        </div>
      </div>
      {file && (
        <Preview
          key={file.name}
          ep={ep}
          file={file}
          path={child(file.name)}
          close={() => select('')}
        />
      )}
    </div>
  )
}

function EndpointView({ ep }: { ep: FileEndpoint }): React.JSX.Element {
  const [index, setIndex] = useState(0)
  const [parts, setParts] = useState<string[]>([])
  const load = useCallback(() => roots(ep), [ep])
  const locations = useResource(ep.name, load)
  const root = locations.data?.[index]
  return (
    <div className="tc-stack">
      <RequestError
        error={
          locations.error && 'Cannot open this device. Check its connection and file permissions.'
        }
        retry={locations.retry}
      />
      {!locations.data && !locations.error && <p className="tc-empty">Connecting…</p>}
      {locations.data?.length === 0 && (
        <p className="tc-empty">No folders shared by this device.</p>
      )}
      {locations.data && locations.data.length > 1 && (
        <div className="tc-row">
          {locations.data.map((entry, i) => (
            <button
              key={entry.id}
              className="tc-btn"
              aria-pressed={index === i}
              onClick={() => {
                setIndex(i)
                setParts([])
              }}
            >
              {entry.name}
            </button>
          ))}
        </div>
      )}
      {root && (
        <FolderContents
          key={JSON.stringify([root.id, parts])}
          ep={ep}
          root={root}
          parts={parts}
          go={setParts}
        />
      )}
    </div>
  )
}

export function FileBrowser(): React.JSX.Element {
  const { pathname, search } = useLocation()
  const navigate = useNavigate()
  const active = pathname === '/files'
  const endpoints = useResource('devices', listEndpoints, active)
  const requested = new URLSearchParams(search).get('endpoint')
  const ep = requested ? endpoints.data?.find((e) => e.name === requested) : endpoints.data?.[0]
  const refresh = (): void => {
    resetEndpoints()
    endpoints.retry()
  }
  return (
    <Workspace title="Files">
      <LocalIndex />
      <div className="tc-files">
        <aside className="tc-panel">
          <div className="tc-bar">
            <h2>Shared devices</h2>
            <button className="tc-btn" aria-label="Reload devices" onClick={refresh}>
              <RefreshCw size={14} />
            </button>
          </div>
          {endpoints.data?.map((item) => (
            <button
              className="tc-line"
              key={item.name}
              aria-pressed={ep?.name === item.name}
              onClick={() => navigate('/files?endpoint=' + encodeURIComponent(item.name))}
            >
              <HardDrive size={15} />
              {item.label || item.name}
            </button>
          ))}
          <button className="tc-line" onClick={() => navigate('/notes')}>
            <FileText size={15} />
            Notes editor
          </button>
        </aside>
        <div className="tc-stack">
          <RequestError error={endpoints.error} retry={refresh} />
          {active && ep && <EndpointView key={ep.name} ep={ep} />}
          {!ep && !endpoints.error && (
            <p className="tc-empty">
              {!endpoints.data
                ? 'Finding devices…'
                : requested
                  ? 'Device unavailable. Choose another device or reload.'
                  : 'No devices are sharing files.'}
            </p>
          )}
        </div>
      </div>
    </Workspace>
  )
}
