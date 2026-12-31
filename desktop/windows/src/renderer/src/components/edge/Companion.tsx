import { useEffect, useRef, useState } from 'react'
import { useLocation, useNavigate } from 'react-router-dom'
import { omiApi } from '../../lib/apiClient'
import '../../../../../../../web/extension/src/companion/workspace.js'
import css from '../../../../../../../web/extension/src/companion/workspace.css?url'
import avatar from '../../../../../../../web/extension/src/companion/thoth.webp?url'
import city from '../../../../../../../web/extension/src/companion/city.webp?url'
import { DayTimeline } from './DayTimeline'
import { TaskDesk } from './TaskDesk'

declare global {
  interface Window {
    mountThoth: (
      host: HTMLElement,
      options: {
        id: string
        name: string
        kind: 'pc'
        initial: string
        css: string
        avatar: string
        city: string
        request: (body: unknown) => Promise<unknown>
        advanced: () => void
        google: (url: string) => void
      }
    ) => () => void
  }
}

export function Companion({
  initial,
  home = false
}: {
  initial: 'timeline' | 'tasks'
  home?: boolean
}): React.JSX.Element {
  const { pathname, search } = useLocation()
  const navigate = useNavigate()
  const visible = pathname === (home ? '/home' : initial === 'tasks' ? '/agent-tasks' : '/timeline')
  const [details, setDetails] = useState(false)
  const host = useRef<HTMLDivElement>(null)
  const advanced = details || (!home && !!search)
  useEffect(() => {
    if (!host.current || !visible || advanced) return
    const id = localStorage.getItem('thoth.deviceId') || crypto.randomUUID()
    localStorage.setItem('thoth.deviceId', id)
    return window.mountThoth(host.current, {
      id,
      name: navigator.platform || 'Computer',
      kind: 'pc',
      initial,
      css,
      avatar,
      city,
      request: async (body) => {
        // Never replay a command automatically after a lost acknowledgement.
        const config = { timeout: 42000, __noRetry: true }
        return (await omiApi.post('/v1/thoth/companion', body, config)).data
      },
      advanced: () => (home ? navigate('/timeline?details=1') : setDetails(true)),
      google: (url) => {
        if (new URL(url).origin !== 'https://accounts.google.com')
          throw new Error('Invalid Google address')
        void window.omi.openExternalUrl(url)
      }
    })
  }, [initial, visible, advanced, home, navigate])
  if (advanced) {
    return (
      <>
        <button
          className="self-start px-4 py-2"
          onClick={() => {
            setDetails(false)
            if (search) navigate(pathname)
          }}
        >
          ‹ Workspace
        </button>
        {initial === 'timeline' ? <DayTimeline /> : <TaskDesk />}
      </>
    )
  }
  return <div ref={host} style={{ flex: 1, minHeight: 0, width: '100%', height: '100%' }} />
}
