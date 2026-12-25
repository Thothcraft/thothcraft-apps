import { useEffect, useState } from 'react'
import type { FileIndexStatus, IndexedFileRecord } from '../../../../shared/types'
import { FolderSearch } from 'lucide-react'

export function LocalIndex(): React.JSX.Element {
  const [status, setStatus] = useState<FileIndexStatus>()
  const [scanning, setScanning] = useState(false)
  const [query, setQuery] = useState('')
  const [results, setResults] = useState<IndexedFileRecord[]>([])
  const [error, setError] = useState('')
  useEffect(() => {
    let active = true
    if (scanning) return
    const read = (): void => {
      void window.omi
        .indexFilesStatus()
        .then((s) => {
          if (active) setStatus(s)
        })
        .catch(() => {
          if (active) setError('Could not load the local index.')
        })
    }
    read()
    const timer = status?.running ? setInterval(read, 1500) : undefined
    return () => {
      active = false
      clearInterval(timer)
    }
  }, [scanning, status?.running])
  useEffect(() => {
    let active = true
    setResults([])
    if (!query.trim()) return
    const timer = setTimeout(() => {
      void window.omi
        .kgSearchFiles(query.trim(), undefined, 40)
        .then((rows) => {
          if (active) setResults(rows)
        })
        .catch(() => {
          if (active) setError('Search is unavailable. Try again.')
        })
    }, 180)
    return () => {
      active = false
      clearTimeout(timer)
    }
  }, [query, status?.lastRunAt])
  async function scan(): Promise<void> {
    setScanning(true)
    setError('')
    try {
      setStatus(await window.omi.indexFilesScan())
    } catch {
      setError('Scan failed. Check folder permissions and retry.')
    } finally {
      setScanning(false)
    }
  }
  const running = scanning || status?.running
  return (
    <section className="tc-panel tc-stack" aria-label="Local file index">
      <div className="tc-bar">
        <h2>This computer</h2>
        <button className="tc-btn" onClick={() => void scan()} disabled={running}>
          <FolderSearch size={16} />
          {running ? 'Indexing…' : status?.lastRunAt ? 'Refresh index' : 'Index files'}
        </button>
      </div>
      <p className="tc-sub" role="status">
        {status?.lastRunAt
          ? status.filesIndexed.toLocaleString() +
            ' entries · Updated ' +
            new Date(status.lastRunAt).toLocaleString()
          : 'Index names and metadata in Documents, Downloads, Desktop and project folders. Windows includes Start menu shortcuts. The index refreshes on startup.'}
      </p>
      {error && <p role="alert">{error}</p>}
      {!!status?.lastRunAt && (
        <input
          className="tc-input"
          placeholder="Find a file or folder"
          aria-label="Find a file or folder"
          type="search"
          value={query}
          onChange={(e) => setQuery(e.target.value)}
        />
      )}
      {query.trim() && !results.length && !error && <p className="tc-sub">No matches</p>}
      {results.map((row) => (
        <div className="tc-index-row" key={row.path}>
          <strong>{row.filename}</strong>
          <span className="tc-sub select-text">{row.path}</span>
        </div>
      ))}
    </section>
  )
}
