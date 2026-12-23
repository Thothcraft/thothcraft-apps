import { useEffect, useState } from 'react'
import { createRoot } from 'react-dom/client'
import { EMPTY_THOTH_TRAY } from '../../shared/thothTray'
import { QuickPanel } from './components/tray/ThothQuickPanel'

export function TrayApp(): React.JSX.Element {
  const [state, setState] = useState(EMPTY_THOTH_TRAY)
  useEffect(() => {
    let disposed = false
    let received = false
    const unsub = window.omi.onThothTrayState((next) => {
      received = true
      setState(next)
    })
    void window.omi
      .thothTrayGet()
      .then((next) => {
        if (!disposed && !received) setState(next)
      })
      .catch(() => {})
    return () => {
      disposed = true
      unsub()
    }
  }, [])
  return <QuickPanel key={state.session} state={state} />
}

createRoot(document.getElementById('root')!).render(<TrayApp />)
