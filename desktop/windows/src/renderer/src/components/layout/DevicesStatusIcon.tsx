// Connected-devices status icon anchored at the title bar's left edge —
// the same at-a-glance fleet state the Android app shows in its top bar.
// Green dot while any fleet member (Edge Brain or Room1) is reachable;
// click routes to the Devices page where pairing lives.
import { useEffect, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { Bluetooth } from 'lucide-react'
import { brainHealth, loadBrain } from '../../lib/brain'
import { health as room1Health, loadRoom1 } from '../../lib/room1'

const POLL_MS = 30000

export function DevicesStatusIcon(): React.JSX.Element {
  const navigate = useNavigate()
  const [connected, setConnected] = useState(false)

  useEffect(() => {
    let cancelled = false
    const check = async (): Promise<void> => {
      const brain = loadBrain()
      const room1 = loadRoom1()
      const results = await Promise.all([
        brain ? brainHealth(brain) : Promise.resolve(false),
        room1
          ? room1Health(room1)
              .then(() => true)
              .catch(() => false)
          : Promise.resolve(false)
      ])
      if (!cancelled) setConnected(results.some(Boolean))
    }
    void check()
    const t = setInterval(() => void check(), POLL_MS)
    return () => {
      cancelled = true
      clearInterval(t)
    }
  }, [])

  return (
    <button
      type="button"
      onClick={() => navigate('/devices')}
      title={
        connected ? 'Devices connected — manage fleet' : 'No devices connected — pair a device'
      }
      aria-label={
        connected ? 'Devices connected, open Devices' : 'No devices connected, open Devices'
      }
      className="absolute left-2 top-1/2 flex h-6 w-7 -translate-y-1/2 items-center justify-center rounded-md text-white/50 transition-colors hover:bg-white/10 hover:text-white/80"
      style={{ WebkitAppRegion: 'no-drag' } as React.CSSProperties}
    >
      <Bluetooth className="h-3.5 w-3.5" />
      <span
        aria-hidden
        className={`absolute right-0.5 top-0.5 h-1.5 w-1.5 rounded-full ${
          connected ? 'bg-emerald-400' : 'bg-white/25'
        }`}
      />
    </button>
  )
}
