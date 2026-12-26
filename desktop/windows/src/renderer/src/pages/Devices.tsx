import { useNavigate } from 'react-router-dom'
import { ChevronRight, Monitor, Radar as RadarIcon, Radio } from 'lucide-react'
import { Workspace, RequestError } from '../components/edge/Workspace'
import { getPresence } from '../lib/presence'
import { useResource } from '../components/edge/useResource'
import { Radar } from './Radar'
import { useLocation } from 'react-router-dom'
import { DeviceDetail } from '../components/edge/DeviceDetail'
import { useCallback, useEffect, useState } from 'react'
import { Bluetooth, Link2, Loader2, RefreshCw, Unlink, Watch } from 'lucide-react'
import { PageHeader } from '../components/layout/PageHeader'
import { Card } from '../components/ui/Card'
import { Button } from '../components/ui/Button'
import { EmptyState } from '../components/ui/EmptyState'
import { toast } from '../lib/toast'
import {
  autoLinkRoom1,
  bleDevices,
  clearRoom1,
  enroll,
  health,
  inferKind,
  linkRoom1,
  loadRoom1,
  unenroll,
  type BleDevices,
  type Room1Config
} from '../lib/room1'

const POLL_MS = 5000

function kindIcon(kind: string): React.JSX.Element {
  const cls = 'h-4 w-4 shrink-0 text-white/50'
  switch (kind) {
    case 'watch':
      return <Watch className={cls} />
    default:
      return <Bluetooth className={cls} />
  }
}

export function Devices(): React.JSX.Element {
  const { pathname, search } = useLocation()
  const params = new URLSearchParams(search)
  const name = params.get('device')
  if (pathname === '/devices' && name) {
    return <DeviceDetail key={search} name={name} id={params.get('id')} />
  }
  if (import.meta.env.VITE_THOTHCRAFT_EDGE === '1' && pathname !== '/devices') return <></>
  if (import.meta.env.VITE_THOTHCRAFT_EDGE === '1' && !params.has('pair'))
    return <DeviceDirectory />
  return <DeviceSetup />
}

function DeviceSetup(): React.JSX.Element {
  const navigate = useNavigate()
  const [cfg, setCfg] = useState<Room1Config | undefined>(() => loadRoom1())
  // Prefilled 'room1.local' only resolves on networks with mDNS — leaving the
  // field empty makes the manual-IP fallback (the reliable path) obvious.
  const [host, setHost] = useState(cfg?.host ?? '')
  const [linking, setLinking] = useState(false)
  const [linked, setLinked] = useState<boolean | undefined>()
  const [dev, setDev] = useState<BleDevices>({ known: [], seen_now: [], links: [] })
  const [busy, setBusy] = useState<string | undefined>()

  const refresh = useCallback(async (c: Room1Config): Promise<boolean> => {
    try {
      await health(c)
      setDev(await bleDevices(c))
      setLinked(true)
      return true
    } catch {
      setLinked(false)
      return false
    }
  }, [])

  useEffect(() => {
    if (!cfg) return
    // eslint-disable-next-line react-hooks/set-state-in-effect -- intentional load-on-mount + poll; refresh's setState is async (after fetch), not a self-retriggering loop
    void refresh(cfg)
    const t = setInterval(() => void refresh(cfg), POLL_MS)
    return () => clearInterval(t)
  }, [cfg, refresh])

  // Seamless discovery: no config → probe the LAN for the node and link
  // through the signed-in account; unreachable config → re-probe and heal
  // (DHCP moved it, or the saved host was room1.local which only some
  // resolvers answer).
  useEffect(() => {
    let cancelled = false
    const attempt = async (): Promise<void> => {
      try {
        if (cfg) {
          if (linked !== false) return
          const c = await autoLinkRoom1()
          if (!cancelled && c) {
            setCfg(c)
            setLinked(true)
            toast(`Re-linked to Room1 at ${c.host}`, { tone: 'success' })
          }
          return
        }
        const c = await autoLinkRoom1()
        if (!cancelled && c) {
          setCfg(c)
          setHost(c.host)
          setLinked(true)
          toast(`Room1 found at ${c.host} — linked`, { tone: 'success' })
        }
      } catch {
        // not signed in / probe raced — the interval retries
      }
    }
    void attempt()
    const t = setInterval(() => void attempt(), 30000)
    return () => {
      cancelled = true
      clearInterval(t)
    }
  }, [cfg, linked])

  const doLink = async (): Promise<void> => {
    if (!host.trim()) {
      toast('Enter Room1’s IP address or hostname', { tone: 'error' })
      return
    }
    setLinking(true)
    try {
      const c = await linkRoom1(host.trim(), 5000)
      setCfg(c)
      setLinked(true)
      toast('Linked to Room1', { tone: 'success' })
    } catch (e) {
      toast(`Couldn't link: ${(e as Error).message}`, { tone: 'error' })
    } finally {
      setLinking(false)
    }
  }

  const doEnroll = async (address: string, kind: string, name?: string): Promise<void> => {
    if (!cfg) return
    setBusy(address)
    try {
      await enroll(cfg, address, kind, name)
      toast(`${name ?? address} connecting via Room1`, { tone: 'success' })
      await refresh(cfg)
    } catch (e) {
      toast((e as Error).message, { tone: 'error' })
    } finally {
      setBusy(undefined)
    }
  }

  const doUnenroll = async (address: string): Promise<void> => {
    if (!cfg) return
    setBusy(address)
    try {
      await unenroll(cfg, address)
      await refresh(cfg)
    } catch (e) {
      toast((e as Error).message, { tone: 'error' })
    } finally {
      setBusy(undefined)
    }
  }

  const nearby = dev.seen_now.filter((s) => !s.enrolled)
  const enrolled = dev.known
  const linkFor = (address: string): string | undefined =>
    dev.links.find((l) => l.connected && (l.subject as string) === address)
      ? 'connected'
      : undefined

  return (
    <div className="flex h-full flex-col">
      <PageHeader
        title="Room1 and wearables"
        onBack={
          import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? () => navigate('/devices') : undefined
        }
      />
      <div className="flex-1 overflow-y-auto px-6 pb-8 lg:px-10">
        <div className="mx-auto flex max-w-3xl flex-col gap-4">
          {cfg && <Radar cfg={cfg} />}
          <Card>
            <div className="flex items-center justify-between gap-4">
              <div className="min-w-0">
                <div className="flex items-center gap-2">
                  <span className="text-sm font-medium text-white">Room1</span>
                  {linked === true && (
                    <span className="rounded-full bg-emerald-500/15 px-2 py-0.5 text-[11px] text-emerald-300">
                      online
                    </span>
                  )}
                  {linked === false && (
                    <span className="rounded-full bg-white/10 px-2 py-0.5 text-[11px] text-white/50">
                      unreachable
                    </span>
                  )}
                </div>
                <p className="mt-1 text-xs text-white/50">
                  {cfg
                    ? `${cfg.host}:${cfg.port}${cfg.deviceId ? ` — ${cfg.deviceId}` : ''}`
                    : 'Searching the network for Room1… If it doesn’t appear, enter its IP address.'}
                </p>
              </div>
              {cfg ? (
                <Button
                  variant="ghost"
                  size="sm"
                  onClick={() => {
                    clearRoom1()
                    setCfg(undefined)
                    setLinked(undefined)
                    setDev({ known: [], seen_now: [], links: [] })
                  }}
                >
                  <Unlink className="h-3.5 w-3.5" /> Unlink
                </Button>
              ) : (
                <div className="flex items-center gap-2">
                  <input
                    value={host}
                    onChange={(e) => setHost(e.target.value)}
                    placeholder="IP or hostname (e.g. 10.0.0.23)"
                    className="h-8 w-40 rounded-md border border-white/10 bg-black/20 px-2 text-sm text-white placeholder:text-white/30 focus:border-white/25 focus:outline-none"
                  />
                  <Button size="sm" loading={linking} onClick={() => void doLink()}>
                    <Link2 className="h-3.5 w-3.5" /> Link
                  </Button>
                </div>
              )}
            </div>
          </Card>

          {cfg && linked && (
            <>
              <p className="px-1 text-xs text-white/40">
                Your phone connects devices automatically when nearby. Connect here to link a device
                through Room1 instead.
              </p>

              {nearby.length > 0 && (
                <Card padding="none">
                  <div className="border-b border-white/[0.06] px-5 py-3 text-xs font-medium uppercase tracking-wide text-white/40">
                    Nearby — not connected
                  </div>
                  {nearby.map((s) => (
                    <div
                      key={s.subject}
                      className="flex items-center justify-between gap-3 border-b border-white/[0.04] px-5 py-3 last:border-0"
                    >
                      <div className="flex min-w-0 items-center gap-3">
                        {kindIcon(s.kind)}
                        <div className="min-w-0">
                          <div className="truncate text-sm text-white">{s.name ?? s.subject}</div>
                          <div className="text-[11px] text-white/40">
                            {s.kind} — {s.rssi_dbm} dBm
                          </div>
                        </div>
                      </div>
                      <Button
                        size="sm"
                        variant="secondary"
                        loading={busy === s.address}
                        disabled={!s.address}
                        onClick={() =>
                          s.address && void doEnroll(s.address, inferKind(s.name), s.name)
                        }
                      >
                        Connect
                      </Button>
                    </div>
                  ))}
                </Card>
              )}

              <Card padding="none">
                <div className="flex items-center justify-between border-b border-white/[0.06] px-5 py-3">
                  <span className="text-xs font-medium uppercase tracking-wide text-white/40">
                    Connected devices
                  </span>
                  <button
                    onClick={() => cfg && void refresh(cfg)}
                    className="text-white/30 transition-colors hover:text-white/70"
                    title="Refresh"
                  >
                    <RefreshCw className="h-3.5 w-3.5" />
                  </button>
                </div>
                {enrolled.length === 0 ? (
                  <div className="px-5 py-6">
                    <EmptyState
                      icon={Bluetooth}
                      title="No devices yet"
                      description="Devices your phone or Room1 onboard show up here."
                    />
                  </div>
                ) : (
                  enrolled.map((k) => (
                    <div
                      key={k.device_id}
                      className="flex items-center justify-between gap-3 border-b border-white/[0.04] px-5 py-3 last:border-0"
                    >
                      <div className="flex min-w-0 items-center gap-3">
                        {kindIcon(k.kind)}
                        <div className="min-w-0">
                          <div className="truncate text-sm text-white">{k.name ?? k.device_id}</div>
                          <div className="text-[11px] text-white/40">{k.kind}</div>
                        </div>
                      </div>
                      <div className="flex items-center gap-2">
                        {linkFor(k.address) && (
                          <span className="rounded-full bg-emerald-500/15 px-2 py-0.5 text-[11px] text-emerald-300">
                            linked
                          </span>
                        )}
                        <Button
                          size="sm"
                          variant="ghost"
                          loading={busy === k.address}
                          onClick={() => void doUnenroll(k.address)}
                        >
                          Disconnect
                        </Button>
                      </div>
                    </div>
                  ))
                )}
              </Card>
            </>
          )}

          {cfg && linked === false && (
            <Card>
              <div className="flex items-center gap-3 text-sm text-white/60">
                <Loader2 className="h-4 w-4 animate-spin" />
                Room1 is offline — the fleet list will appear when it&apos;s back on the network.
              </div>
            </Card>
          )}
        </div>
      </div>
    </div>
  )
}

function DeviceDirectory(): React.JSX.Element {
  const navigate = useNavigate()
  const fleet = useResource('fleet', getPresence, true, 30000)
  return (
    <Workspace title="Devices">
      <div className="tc-row">
        <button className="tc-btn" onClick={() => navigate('/devices?pair=1')}>
          <Radio size={16} />
          Pair Room1 or a wearable
        </button>
        <button className="tc-btn" onClick={() => navigate('/room')}>
          <RadarIcon size={16} />
          Room1 layout
        </button>
        <button className="tc-btn" aria-label="Refresh devices" onClick={fleet.retry}>
          <RefreshCw size={16} />
        </button>
      </div>
      <RequestError error={fleet.error} retry={fleet.retry} />
      {!fleet.data && !fleet.error && <p role="status">Checking devices…</p>}
      {fleet.data?.length === 0 && (
        <p className="tc-empty">No devices found. Check your connection to the Edge Brain.</p>
      )}
      {['app', 'iot', 'extension'].map((group, i) => {
        const rows = fleet.data?.filter((d) => d.kind === group)
        if (!rows?.length) return null
        const Icon = [Monitor, Bluetooth, Link2][i]
        return (
          <section key={group} className="tc-panel craft-fleet">
            <h2>{['Computers and phones', 'Sensors and hardware', 'Browser extensions'][i]}</h2>
            {rows.map((d) => {
              const params = new URLSearchParams({ device: d.name })
              if (d.id) params.set('id', d.id)
              return (
                <button
                  key={d.id || d.endpoint || d.name}
                  onClick={() => navigate('/devices?' + params)}
                >
                  <Icon size={18} />
                  <span>
                    {d.name}
                    <small>
                      {[d.platform, d.via && 'via ' + d.via, d.activity]
                        .filter(Boolean)
                        .join(' · ')}
                    </small>
                  </span>
                  <small style={{ color: d.online ? 'var(--tc-ok)' : undefined }}>
                    {d.online ? 'Online' : 'Offline'}
                  </small>
                  <ChevronRight size={16} />
                </button>
              )
            })}
          </section>
        )
      })}
    </Workspace>
  )
}
