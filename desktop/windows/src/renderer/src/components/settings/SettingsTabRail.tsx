import { Search, ArrowLeft } from 'lucide-react'
import { cn } from '../../lib/utils'
import { VISIBLE_SETTINGS_TABS, type SettingsTabId } from './tabs'

const HOVER = 'hover:bg-[var(--nav-sel)]'

// This Back control is NOT a duplicate of the PageChromeBar "Home" pill — they go to
// different places, exactly as on macOS, which ships both:
//   - the Home pill  -> Home                    (DesktopHomeView.swift:907-917)
//   - this Back      -> the page you came FROM  (SettingsSidebar.swift:478-499, wired
//     to previousIndexBeforeSettings at DesktopHomeView.swift:855-862; Home is only
//     its fallback when there is no previous page).
export function SettingsTabRail(props: {
  active: SettingsTabId
  onSelect: (id: SettingsTabId) => void
  query: string
  onQuery: (q: string) => void
  onBack: () => void
}): React.JSX.Element {
  const { active, onSelect, query, onQuery, onBack } = props
  if (import.meta.env.VITE_THOTHCRAFT_EDGE === '1') {
    const groups: [string, SettingsTabId[]][] = [
      ['Workspace', ['workspace', 'account', 'agents', 'memories']],
      ['Capture', ['general', 'transcription', 'rewind', 'privacy']],
      ['Application', ['shortcuts', 'advanced', 'about']]
    ]
    return (
      <nav className="craft-rail" aria-label="Settings">
        <div className="craft-rail-head">
          <button aria-label="Back" onClick={onBack}>
            <ArrowLeft size={17} />
          </button>
          <h1>Settings</h1>
        </div>
        <label>
          <Search size={16} />
          <input
            type="search"
            aria-label="Search settings"
            placeholder="Search settings…"
            value={query}
            onChange={(e) => onQuery(e.target.value)}
          />
        </label>
        <select
          aria-label="Settings category"
          value={active}
          onChange={(e) => onSelect(e.target.value as SettingsTabId)}
        >
          {VISIBLE_SETTINGS_TABS.map((t) => (
            <option key={t.id} value={t.id}>
              {t.label}
            </option>
          ))}
        </select>
        {groups.map(([name, ids]) => (
          <section key={name}>
            <h2>{name}</h2>
            {ids.map((id) => {
              const tab = VISIBLE_SETTINGS_TABS.find((t) => t.id === id)
              return (
                tab && (
                  <button
                    key={id}
                    aria-current={active === id ? 'page' : undefined}
                    onClick={() => onSelect(id)}
                  >
                    <tab.Icon size={16} />
                    {tab.label}
                  </button>
                )
              )
            })}
          </section>
        ))}
      </nav>
    )
  }
  return (
    <nav className="flex w-52 shrink-0 flex-col overflow-y-auto lg:w-60 gap-1 border-r border-white/10 px-3 py-6">
      <button
        onClick={onBack}
        className={cn(
          'mb-4 flex items-center gap-2 self-start rounded-lg px-2.5 py-1.5 text-sm font-medium text-white/60 transition-colors hover:text-white/90',
          HOVER
        )}
      >
        <ArrowLeft className="h-4 w-4" strokeWidth={1.75} />
        Back
      </button>
      <h2 className="mb-3 px-2.5 font-display text-2xl font-semibold text-text-primary">
        Settings
      </h2>
      <div className="relative mb-3">
        <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-white/35" />
        <input
          value={query}
          onChange={(e) => onQuery(e.target.value)}
          placeholder="Search settings…"
          className="glass-subtle focus-ring w-full rounded-lg py-2 pl-9 pr-3 text-sm text-text-secondary placeholder:text-white/35"
        />
      </div>
      {VISIBLE_SETTINGS_TABS.map(({ id, label, Icon }) => {
        const isActive = active === id
        return (
          <button
            key={id}
            onClick={() => onSelect(id)}
            className={cn(
              'flex items-center gap-3 rounded-xl px-2.5 py-2 text-sm font-medium transition-colors duration-150',
              isActive
                ? 'nav-active text-text-primary'
                : cn('text-white/50 hover:text-white/80', HOVER)
            )}
          >
            <Icon
              className={cn(
                'h-4 w-4 shrink-0 transition-colors duration-150',
                isActive ? 'text-[color:var(--accent)]' : 'text-white/50'
              )}
              strokeWidth={1.75}
            />
            {label}
          </button>
        )
      })}
    </nav>
  )
}
