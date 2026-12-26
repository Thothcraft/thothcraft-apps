import { useEffect, useRef, useState } from 'react'
import {
  Grid2X2,
  SunMoon,
  MessagesSquare,
  Brain,
  History,
  Notebook,
  MessageCircle,
  Target,
  CheckSquare
} from 'lucide-react'
import { getTheme, setTheme } from '../../lib/theme'
import { CalendarDays, Monitor, ListChecks, Settings2, RefreshCw } from 'lucide-react'
import { useLocation, useNavigate } from 'react-router-dom'
import mark from '../../assets/thoth-mark.png'
import { FolderSearch, AudioLines } from 'lucide-react'
import './workspace.css'

const pages = [
  { path: '/timeline', title: 'Timeline', Icon: CalendarDays },
  { path: '/agent-tasks', title: 'Tasks', Icon: ListChecks }
]

const tools = [
  ['/assistant', 'Chat with Thoth', MessageCircle],
  ['/conversations', 'Conversations', MessagesSquare],
  ['/rewind', 'Screen history', History],
  ['/memories', 'Memories', Brain],
  ['/notes', 'Notes', Notebook],
  ['/tasks', 'To-do list', CheckSquare],
  ['/goals', 'Goals', Target]
] as const

export function WorkspaceNav(): React.JSX.Element {
  const { pathname } = useLocation()
  const navigate = useNavigate()
  const [open, setOpen] = useState(false)
  const container = useRef<HTMLDivElement>(null)
  const trigger = useRef<HTMLButtonElement>(null)
  useEffect(() => {
    if (!open) return
    function dismiss(event: Event): void {
      if (!container.current?.contains(event.target as Node)) setOpen(false)
    }
    function escape(event: KeyboardEvent): void {
      if (event.key === 'Escape') {
        event.stopPropagation()
        event.preventDefault()
        setOpen(false)
        trigger.current?.focus()
      }
    }
    document.addEventListener('pointerdown', dismiss)
    document.addEventListener('focusin', dismiss)
    window.addEventListener('keydown', escape, true)
    return () => {
      document.removeEventListener('pointerdown', dismiss)
      document.removeEventListener('focusin', dismiss)
      window.removeEventListener('keydown', escape, true)
    }
  }, [open])
  return (
    <header className="tc-mast tc-settings">
      <button
        className="tc-btn"
        onClick={() => navigate('/devices')}
        aria-label="Devices"
        aria-current={pathname === '/devices' ? 'page' : undefined}
      >
        <Monitor size={17} />
        <span>Devices</span>
      </button>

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
        <div ref={container} className="craft-library">
          <button
            ref={trigger}
            className="tc-btn"
            aria-label="More tools"
            title="More tools"
            aria-expanded={open}
            onClick={() => setOpen(!open)}
          >
            <Grid2X2 size={17} />
          </button>
          {open && (
            <nav className="craft-popover" aria-label="More tools">
              {tools.map(([route, label, Icon]) => (
                <button
                  key={route}
                  aria-current={pathname === route ? 'page' : undefined}
                  onClick={() => {
                    setOpen(false)
                    navigate(route)
                  }}
                >
                  <Icon size={17} />
                  {label}
                </button>
              ))}
              <button
                onClick={() => {
                  setTheme(getTheme() === 'day' ? 'night' : 'day')
                  setOpen(false)
                }}
              >
                <SunMoon size={17} />
                Switch to {getTheme() === 'day' ? 'night' : 'day'} theme
              </button>
            </nav>
          )}
        </div>
        <button className="tc-btn" onClick={() => navigate('/settings')} aria-label="Settings">
          <Settings2 size={17} />
        </button>
      </div>
    </header>
  )
}
export function Workspace({
  title,
  children
}: {
  title: string
  children: React.ReactNode
}): React.JSX.Element {
  return (
    <div className="tc-work">
      <div className="tc-inner">
        <h1 className="sr-only">{title}</h1>
        <div className="tc-title">
          <img src={mark} alt="" width="32" height="32" />
          <span>Thothcraft</span>
          <span aria-hidden="true">/</span>
          <strong>{title}</strong>
        </div>
        {children}
      </div>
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
