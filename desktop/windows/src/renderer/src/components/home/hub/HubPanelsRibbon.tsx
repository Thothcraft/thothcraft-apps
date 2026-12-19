import { useNavigate } from 'react-router-dom'
import { Bot, ChartLine, Folder, House, MessageSquareText, NotebookPen } from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { cn } from '../../../lib/utils'

// Second ribbon row under HubStatRibbon: entry points to the edge panels that
// don't have a stat count — Timeline, Notes, Files, Room, Assistant. Same cell
// language as the stat ribbon so the hub reads as one surface.
// Edge profile: the app surfaces exactly four destinations — Home (the hub
// itself), Timeline, Tasks (agent tasks on the brain), Files.

type PanelCell = {
  label: string
  Icon: LucideIcon
  to: string
}

const IS_EDGE = import.meta.env.VITE_THOTHCRAFT_EDGE === '1'

const EDGE_PANELS: PanelCell[] = [
  { label: 'Timeline', Icon: ChartLine, to: '/timeline' },
  { label: 'Tasks', Icon: Bot, to: '/agent-tasks' },
  { label: 'Files', Icon: Folder, to: '/files' }
]

const PANELS: PanelCell[] = IS_EDGE
  ? EDGE_PANELS
  : [
      { label: 'Timeline', Icon: ChartLine, to: '/timeline' },
      { label: 'Notes', Icon: NotebookPen, to: '/notes' },
      { label: 'Files', Icon: Folder, to: '/files' },
      { label: 'Room', Icon: House, to: '/room' },
      { label: 'Assistant', Icon: MessageSquareText, to: '/assistant' }
    ]

export function HubPanelsRibbon(): React.JSX.Element {
  const navigate = useNavigate()

  return (
    <div
      className={cn(
        'flex h-[46px] w-full overflow-hidden rounded-2xl border border-home-hairline/80',
        'bg-home-tile/[0.88] shadow-[0_8px_10px_rgba(0,0,0,0.16)]'
      )}
    >
      {PANELS.map(({ label, Icon, to }, i) => (
        <button
          key={to}
          type="button"
          onClick={() => navigate(to)}
          className={cn(
            'focus-ring flex flex-1 items-center justify-center gap-1.5 border-home-hairline/70',
            'px-[10px] text-home-secondary transition-colors duration-150',
            'hover:bg-home-tileHover hover:text-home-ink',
            i > 0 && 'border-l'
          )}
        >
          <Icon className="h-[12px] w-[12px] shrink-0" strokeWidth={2.5} />
          <span className="text-[11px] font-medium leading-none">{label}</span>
        </button>
      ))}
    </div>
  )
}
