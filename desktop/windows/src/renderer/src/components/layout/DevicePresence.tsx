import { useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import * as DropdownMenu from '@radix-ui/react-dropdown-menu'
import {
  ArrowUpRight,
  ChevronRight,
  FolderOpen,
  Laptop,
  MonitorSmartphone,
  Puzzle,
  Radio
} from 'lucide-react'
import type { LucideIcon } from 'lucide-react'
import { getPresence } from '../../lib/presence'
import type { PresenceDevice, PresenceKind } from '../../lib/presence'
import { cn } from '../../lib/utils'

// Top-left device presence for the edge build: one pill showing how many of the
// user's machines/IoT are reachable, opening to a per-device list — name, what
// it is (app / IoT / extension), whether it's online, what it's doing (latest
// timeline observation), and which device it rides on when known.
//
// Same pill geometry as PageChromeBar's Home button so the two read as a row.

const KIND_ICON: Record<PresenceKind, LucideIcon> = {
  app: Laptop,
  iot: Radio,
  extension: Puzzle
}

const KIND_LABEL: Record<PresenceKind, string> = {
  app: 'app',
  iot: 'IoT',
  extension: 'extension'
}

function kindIcon(d: PresenceDevice): LucideIcon {
  if (d.kind === 'iot' && /phone|android|mac|book|desktop|laptop/i.test(d.name)) {
    return MonitorSmartphone
  }
  return KIND_ICON[d.kind]
}

export function DevicePresence(): React.JSX.Element | null {
  const navigate = useNavigate()
  const [failed, setFailed] = useState(false)
  const [devices, setDevices] = useState<PresenceDevice[] | null>(null)

  useEffect(() => {
    let live = true
    const refresh = (): void => {
      getPresence()
        .then((d) => {
          if (live) {
            setDevices(d)
            setFailed(false)
          }
        })
        .catch(() => {
          if (live) setFailed(true)
        })
    }
    refresh()
    const t = setInterval(refresh, 30_000)
    return () => {
      live = false
      clearInterval(t)
    }
  }, [])

  if (failed)
    return (
      <button
        className="glass-subtle rounded-full px-3 py-1 text-xs"
        onClick={() => navigate('/devices')}
      >
        Devices unavailable
      </button>
    )
  if (!devices) return null

  const online = devices.filter((d) => d.online)
  const anyOnline = online.length > 0

  return (
    <DropdownMenu.Root>
      <DropdownMenu.Trigger asChild>
        <button
          type="button"
          title="Connected devices"
          aria-label="Connected devices"
          className={cn(
            'glass-subtle focus-ring inline-flex select-none items-center gap-[7px] rounded-full',
            'border border-[var(--glass-border)] px-[11px] py-[7px] text-[12px] font-semibold',
            'transition-colors',
            anyOnline
              ? 'text-[color:var(--success)] hover:text-white'
              : 'text-[color:var(--text-secondary)] hover:text-white'
          )}
        >
          <span
            className={cn(
              'h-[7px] w-[7px] shrink-0 rounded-full',
              anyOnline ? 'bg-[color:var(--success)]' : 'bg-[color:var(--text-secondary)]/60'
            )}
          />
          {online.length}/{devices.length}
        </button>
      </DropdownMenu.Trigger>
      <DropdownMenu.Portal>
        <DropdownMenu.Content
          align="start"
          sideOffset={8}
          className="z-50 max-h-[70vh] w-[290px] overflow-y-auto rounded-xl border border-home-hairline bg-home-panel p-1.5 shadow-[0_16px_40px_rgba(0,0,0,0.5)]"
        >
          {devices.map((d) => {
            const Icon = kindIcon(d)
            const detailUrl =
              '/devices?' +
              new URLSearchParams(
                d.id ? { device: d.name, id: d.id } : { device: d.name }
              ).toString()
            return (
              // Hover opens the device card in-place (Radix Sub menus open on
              // pointer entry) — no new window, no navigation until selected.
              <DropdownMenu.Sub key={d.id || d.name}>
                <DropdownMenu.SubTrigger
                  onClick={() => navigate(detailUrl)}
                  className="flex cursor-pointer outline-none data-[highlighted]:bg-[var(--glass-border)] data-[state=open]:bg-[var(--glass-border)] items-center gap-2 rounded-lg px-[9px] py-[7px] text-[13px] text-home-ink"
                >
                  <Icon
                    className="h-[13px] w-[13px] shrink-0 text-home-secondary"
                    strokeWidth={2.5}
                  />
                  <div className="min-w-0 flex-1">
                    <div className="truncate font-medium">{d.name}</div>
                    <div className="truncate text-[11px] text-home-secondary">
                      {d.observedOnly ? 'Recently seen' : d.online ? 'Online' : 'Offline'} ·{' '}
                      {KIND_LABEL[d.kind]}
                      {d.via ? ` via ${d.via}` : ''}
                      {d.online && d.activity ? ` — ${d.activity}` : ''}
                      {!d.online && d.lastSeen
                        ? ` — last seen ${new Date(d.lastSeen).toLocaleString()}`
                        : ''}
                    </div>
                  </div>
                  <span
                    className={cn(
                      'h-[7px] w-[7px] shrink-0 rounded-full',
                      d.online ? 'bg-[color:var(--success)]' : 'bg-[color:var(--text-secondary)]/40'
                    )}
                    title={d.online ? 'online' : 'offline'}
                  />
                  <ChevronRight size={14} />
                </DropdownMenu.SubTrigger>
                <DropdownMenu.Portal>
                  <DropdownMenu.SubContent
                    sideOffset={8}
                    className="z-50 w-[260px] rounded-xl border border-home-hairline bg-home-panel p-3 text-home-ink shadow-[0_16px_40px_rgba(0,0,0,0.5)]"
                  >
                    <div className="flex items-center gap-2">
                      <Icon className="h-[18px] w-[18px] text-home-secondary" strokeWidth={2} />
                      <div className="min-w-0 flex-1">
                        <div className="truncate text-[13px] font-semibold">{d.name}</div>
                        <div className="truncate text-[11px] text-home-secondary">
                          {KIND_LABEL[d.kind]}
                          {d.platform ? ` · ${d.platform}` : ''}
                          {d.via ? ` · via ${d.via}` : ''}
                        </div>
                      </div>
                      <span
                        className={cn(
                          'h-[8px] w-[8px] shrink-0 rounded-full',
                          d.online
                            ? 'bg-[color:var(--success)]'
                            : 'bg-[color:var(--text-secondary)]/40'
                        )}
                      />
                    </div>
                    <div className="mt-1.5 text-[12px] text-home-secondary">
                      {d.observedOnly
                        ? 'Seen recently — reachability unknown'
                        : d.online
                          ? 'Online'
                          : 'Offline'}
                      {d.lastSeen ? ` · last seen ${new Date(d.lastSeen).toLocaleString()}` : ''}
                    </div>
                    {d.activity && <div className="mt-1 truncate text-[12px]">{d.activity}</div>}
                    {!!d.capabilities?.length && (
                      <div className="mt-1.5 flex flex-wrap gap-1">
                        {d.capabilities.slice(0, 6).map((cap) => (
                          <span
                            key={cap}
                            className="rounded-md bg-[var(--glass-border)] px-1.5 py-0.5 text-[10px] text-home-secondary"
                          >
                            {cap}
                          </span>
                        ))}
                      </div>
                    )}
                    {!!d.sensors?.length && (
                      <div className="mt-1 text-[11px] text-home-secondary">
                        {d.sensors.length} sensor{d.sensors.length === 1 ? '' : 's'} ·{' '}
                        {d.sensors
                          .slice(0, 4)
                          .map((s) => s.type)
                          .join(', ')}
                      </div>
                    )}
                    <div className="mt-2 flex gap-1.5 border-t border-home-hairline pt-2">
                      <DropdownMenu.Item
                        onSelect={() => navigate(detailUrl)}
                        className="flex flex-1 cursor-pointer items-center justify-center gap-1 rounded-lg bg-[var(--glass-border)] px-2 py-1.5 text-[12px] outline-none data-[highlighted]:bg-[var(--glass-border)]/70"
                      >
                        Open <ArrowUpRight size={12} />
                      </DropdownMenu.Item>
                      {d.endpoint && (
                        <DropdownMenu.Item
                          onSelect={() =>
                            navigate('/files?endpoint=' + encodeURIComponent(d.endpoint!))
                          }
                          className="flex flex-1 cursor-pointer items-center justify-center gap-1 rounded-lg bg-[var(--glass-border)] px-2 py-1.5 text-[12px] outline-none data-[highlighted]:bg-[var(--glass-border)]/70"
                        >
                          Files <FolderOpen size={12} />
                        </DropdownMenu.Item>
                      )}
                    </div>
                  </DropdownMenu.SubContent>
                </DropdownMenu.Portal>
              </DropdownMenu.Sub>
            )
          })}
          {devices.length === 0 && (
            <div className="px-[9px] py-[7px] text-[12px] text-home-secondary">
              No devices registered
            </div>
          )}
          <DropdownMenu.Separator className="my-1 border-t border-home-hairline" />
          <DropdownMenu.Item
            className="cursor-pointer rounded-lg p-2 text-xs text-home-ink outline-none data-[highlighted]:bg-[var(--glass-border)]"
            onSelect={() => navigate('/devices')}
          >
            Pair and manage devices
          </DropdownMenu.Item>
        </DropdownMenu.Content>
      </DropdownMenu.Portal>
    </DropdownMenu.Root>
  )
}
