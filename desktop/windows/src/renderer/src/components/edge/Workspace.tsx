import { CalendarDays, Monitor, ListChecks, Settings2, RefreshCw } from 'lucide-react'
import { useLocation, useNavigate } from 'react-router-dom'
import mark from '../../assets/thoth-mark.png'
import { FolderSearch, AudioLines } from 'lucide-react'
import './workspace.css'

const pages = [
  { path: '/timeline', title: 'Timeline', Icon: CalendarDays },
  { path: '/agent-tasks', title: 'Tasks', Icon: ListChecks }
]

export function Workspace({
  title,
  children
}: {
  title: string
  children: React.ReactNode
}): React.JSX.Element {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  return (
    <div className="tc-work">
      <main className="tc-inner">
        <header className="tc-mast">
          <button className="tc-btn" onClick={() => navigate('/devices')} aria-label="Devices">
            <Monitor size={17} />
            <span>Devices</span>
          </button>
          <h1 className="sr-only">{title}</h1>
          <nav className="tc-segment" aria-label="Thothcraft workspace">
            {pages.map(({ path, title: label, Icon }) => (
              <button
                key={path}
                aria-current={pathname === path ? 'page' : undefined}
                onClick={() => navigate(path)}
                title={label}
                aria-label={label}
              >
                <Icon size={15} />
                <span>{label}</span>
              </button>
            ))}
          </nav>
          <div className="tc-row tc-tools">
            <button
              className="tc-btn"
              aria-label="Ask Thoth"
              title="Ask Thoth"
              onClick={() => window.omi.thothTrayOpen()}
            >
              <AudioLines size={17} />
            </button>
            <button
              className="tc-btn"
              aria-label="File index"
              title="File index"
              onClick={() => navigate('/files')}
            >
              <FolderSearch size={17} />
            </button>
            <button className="tc-btn" onClick={() => navigate('/settings')} aria-label="Settings">
              <Settings2 size={17} />
            </button>
          </div>
        </header>
        <div className="tc-title">
          <img src={mark} alt="" width="32" height="32" />
          <span>Thothcraft</span>
          <span aria-hidden="true">/</span>
          <strong>{title}</strong>
        </div>
        {children}
      </main>
    </div>
  )
}

export function RequestError({
  error,
  retry
}: {
  error?: string
  retry: () => void
}): React.JSX.Element | null {
  return error ? (
    <div className="tc-row tc-alert" role="alert">
      <span>{error}</span>
      <button className="tc-btn" onClick={retry}>
        <RefreshCw size={14} />
        Retry
      </button>
    </div>
  ) : null
}
