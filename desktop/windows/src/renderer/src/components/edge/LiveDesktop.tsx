import { useEffect, useRef, useState } from 'react'
import { omiApi } from '../../lib/apiClient'
import {
  desktopPosition,
  evdevButton,
  evdevKey,
  type DesktopInput
} from '../../lib/liveDesktopInput'

const root = '/v1/edge/remote-desktop'
type Status = { online: boolean; busy: boolean; control: boolean; agent: boolean }

function waitForIce(peer: RTCPeerConnection): Promise<void> {
  if (peer.iceGatheringState === 'complete') return Promise.resolve()
  return new Promise((resolve, reject) => {
    const finish = (error?: Error): void => {
      peer.removeEventListener('icegatheringstatechange', changed)
      window.clearTimeout(timer)
      error ? reject(error) : resolve()
    }
    const changed = (): void => {
      if (peer.iceGatheringState === 'complete') finish()
    }
    const timer = window.setTimeout(() => finish(new Error('ICE gathering timed out')), 15_000)
    peer.addEventListener('icegatheringstatechange', changed)
  })
}

export function LiveDesktop(): React.JSX.Element {
  const [status, setStatus] = useState<Status>()
  const [message, setMessage] = useState('')
  const [connected, setConnected] = useState(false)
  const [connecting, setConnecting] = useState(false)
  const [control, setControl] = useState(false)
  const [controlAvailable, setControlAvailable] = useState(false)
  const [switchingControl, setSwitchingControl] = useState(false)
  const video = useRef<HTMLVideoElement>(null)
  const peer = useRef<RTCPeerConnection | null>(null)
  const channel = useRef<RTCDataChannel | null>(null)
  const session = useRef<string | null>(null)
  const timer = useRef<number | null>(null)
  const generation = useRef(0)
  const keys = useRef(new Set<number>())
  const buttons = useRef(new Set<number>())
  const lastMove = useRef(0)

  function send(input: DesktopInput): void {
    if (channel.current?.readyState === 'open' && channel.current.bufferedAmount < 32_768) {
      channel.current.send(JSON.stringify(input))
    }
  }

  function release(): void {
    for (const code of keys.current) send({ kind: 'key', code, down: false })
    for (const code of buttons.current) send({ kind: 'button', code, down: false })
    keys.current.clear()
    buttons.current.clear()
  }

  function close(): void {
    ++generation.current
    release()
    if (timer.current !== null) window.clearInterval(timer.current)
    timer.current = null
    const sid = session.current
    session.current = null
    channel.current?.close()
    channel.current = null
    peer.current?.close()
    peer.current = null
    if (video.current) video.current.srcObject = null
    if (sid) void omiApi.delete(root + '/viewer/' + encodeURIComponent(sid)).catch(() => {})
  }

  function disconnect(): void {
    close()
    setConnected(false)
    setConnecting(false)
    setControl(false)
    setControlAvailable(false)
    setSwitchingControl(false)
  }

  useEffect(() => {
    let gone = false
    const refresh = async (): Promise<void> => {
      try {
        const response = await omiApi.get<Status>(root + '/status')
        if (!gone) setStatus(response.data)
      } catch {
        if (!gone) setStatus(undefined)
      }
    }
    void refresh()
    const id = window.setInterval(() => void refresh(), 3000)
    const blur = (): void => release()
    window.addEventListener('blur', blur)
    return () => {
      gone = true
      window.clearInterval(id)
      window.removeEventListener('blur', blur)
      close()
    }
    // The callbacks exclusively use refs, making mount/unmount the session boundary.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  async function connect(): Promise<void> {
    disconnect()
    const rev = generation.current
    setConnecting(true)
    setMessage('')
    let p: RTCPeerConnection | null = null
    let sid: string | null = null
    try {
      const iceServers = (await omiApi.get<RTCIceServer[]>(root + '/ice')).data
      if (generation.current !== rev) return
      p = new RTCPeerConnection({ iceServers })
      peer.current = p
      p.addTransceiver('video', { direction: 'recvonly' })
      const input = p.createDataChannel('thoth-input', { ordered: true })
      channel.current = input
      input.onclose = () => {
        if (generation.current === rev) {
          setMessage('Desktop input channel closed')
          disconnect()
        }
      }
      p.ontrack = (event) => {
        if (generation.current !== rev || !video.current) return
        video.current.srcObject = event.streams[0] ?? new MediaStream([event.track])
        void video.current.play().catch(() => {})
      }
      p.onconnectionstatechange = () => {
        if (generation.current !== rev) return
        if (p?.connectionState === 'connected') {
          setConnected(true)
          setConnecting(false)
        } else if (p?.connectionState === 'failed' || p?.connectionState === 'closed') {
          setMessage('Desktop connection closed')
          disconnect()
        }
      }
      await p.setLocalDescription(await p.createOffer())
      await waitForIce(p)
      if (generation.current !== rev) return
      const result = await omiApi.post<{ id: string; control: boolean }>(
        root + '/viewer',
        p.localDescription?.toJSON()
      )
      sid = result.data.id
      if (generation.current !== rev) {
        void omiApi.delete(root + '/viewer/' + encodeURIComponent(sid)).catch(() => {})
        return
      }
      session.current = sid
      setControlAvailable(result.data.control)
      let pending = false
      let deadline = Date.now() + 35_000
      const poll = async (): Promise<void> => {
        if (pending || generation.current !== rev || !p) return
        pending = true
        try {
          const response = await omiApi.get<{ answer: RTCSessionDescriptionInit | null }>(
            root + '/viewer/' + encodeURIComponent(sid!)
          )
          if (generation.current !== rev) return
          if (response.data.answer && !p.remoteDescription)
            await p.setRemoteDescription(response.data.answer)
          if (p.connectionState === 'connected') deadline = Infinity
          if (Date.now() > deadline) throw new Error('Desktop did not connect in time')
        } catch {
          if (generation.current === rev) {
            setMessage('Desktop session lost or timed out')
            disconnect()
          }
        } finally {
          pending = false
        }
      }
      timer.current = window.setInterval(() => void poll(), 1000)
      void poll()
    } catch {
      if (generation.current === rev) {
        setMessage('Could not connect to the Edge Brain desktop')
        disconnect()
      }
    }
  }

  async function changeControl(): Promise<void> {
    const sid = session.current
    const rev = generation.current
    if (!sid || switchingControl) return
    const enabled = !control
    setSwitchingControl(true)
    setMessage('')
    release()
    if (!enabled) setControl(false)
    try {
      const result = await omiApi.post<{ controlling: boolean }>(
        root + '/viewer/' + encodeURIComponent(sid) + '/control',
        { enabled }
      )
      if (generation.current === rev) setControl(result.data.controlling)
    } catch {
      if (generation.current === rev) {
        setMessage('Control handoff failed; disconnected for safety')
        disconnect()
      }
    } finally {
      if (generation.current === rev) setSwitchingControl(false)
    }
  }

  function move(event: React.PointerEvent<HTMLVideoElement>, force = false): boolean {
    const v = video.current
    if (!v || !control) return false
    const pos = desktopPosition(
      event.clientX,
      event.clientY,
      v.getBoundingClientRect(),
      v.videoWidth,
      v.videoHeight
    )
    if (!pos) return false
    if (force || performance.now() - lastMove.current >= 25) {
      lastMove.current = performance.now()
      send({ kind: 'move', ...pos })
    }
    return true
  }

  return (
    <section className="tc-panel tc-stack" aria-label="Live Edge Brain desktop">
      <div className="tc-row">
        <div className="tc-grow">
          <h2>Live desktop</h2>
          <small role="status">
            {connected
              ? 'Connected'
              : connecting
                ? 'Connecting…'
                : status?.online
                  ? status.busy
                    ? 'In use'
                    : 'Available'
                  : 'Host offline'}
          </small>
        </div>
        {connected || connecting ? (
          <button className="tc-btn" onClick={disconnect}>
            Disconnect
          </button>
        ) : (
          <button
            className="tc-btn primary"
            disabled={!status?.online || status.busy}
            onClick={() => void connect()}
          >
            View desktop
          </button>
        )}
        {connected && controlAvailable && (
          <button
            className="tc-btn"
            aria-pressed={control}
            disabled={switchingControl}
            onClick={() => void changeControl()}
          >
            {switchingControl ? 'Switching…' : control ? 'Release control' : 'Take control'}
          </button>
        )}
      </div>
      {message && <p role="alert">{message}</p>}
      {!status?.online && !connected && (
        <small>Start the live desktop host in the Ubuntu graphical session.</small>
      )}
      <video
        ref={video}
        autoPlay
        playsInline
        muted
        tabIndex={control ? 0 : -1}
        aria-label="Remote screen"
        style={{
          width: '100%',
          aspectRatio: '16 / 9',
          objectFit: 'contain',
          background: '#101014',
          outline: control ? '2px solid #58a6ff' : 'none',
          display: connected || connecting ? 'block' : 'none'
        }}
        onPointerMove={(e) => {
          move(e)
        }}
        onPointerDown={(e) => {
          const code = evdevButton(e.button)
          if (!code || !move(e, true)) return
          e.preventDefault()
          e.currentTarget.focus()
          e.currentTarget.setPointerCapture(e.pointerId)
          buttons.current.add(code)
          send({ kind: 'button', code, down: true })
        }}
        onPointerUp={(e) => {
          const code = evdevButton(e.button)
          if (!code || !buttons.current.delete(code)) return
          move(e, true)
          send({ kind: 'button', code, down: false })
          if (e.currentTarget.hasPointerCapture(e.pointerId))
            e.currentTarget.releasePointerCapture(e.pointerId)
        }}
        onPointerCancel={release}
        onBlur={release}
        onContextMenu={(e) => {
          if (control) e.preventDefault()
        }}
        onWheel={(e) => {
          if (control) send({ kind: 'wheel', dx: Math.sign(e.deltaX), dy: Math.sign(e.deltaY) })
        }}
        onKeyDown={(e) => {
          if (!control) return
          const code = evdevKey(e.code)
          if (code === undefined) return
          e.preventDefault()
          if (!keys.current.has(code)) {
            keys.current.add(code)
            send({ kind: 'key', code, down: true })
          }
        }}
        onKeyUp={(e) => {
          if (!control) return
          const code = evdevKey(e.code)
          if (code !== undefined && keys.current.delete(code)) {
            e.preventDefault()
            send({ kind: 'key', code, down: false })
          }
        }}
      />
      {connected && !control && <small>View only — Thoth may use the desktop.</small>}
      {control && (
        <small>
          Click the screen to focus the remote keyboard. Release control before returning to your
          local desktop.
        </small>
      )}
    </section>
  )
}
