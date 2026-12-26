import { WorkspaceNav } from '../edge/Workspace'
import { useLocation } from 'react-router-dom'
import { PageChromeBar } from './PageChromeBar'
import { showsPageChrome } from '../../routes/manifest'
import { useKeyboardNav } from '../../hooks/useKeyboardNav'

export function AppChrome({ children }: { children: React.ReactNode }): React.JSX.Element {
  const { pathname } = useLocation()
  useKeyboardNav()

  return (
    <main className="page-outlet relative z-10 flex min-h-0 flex-1 flex-col overflow-hidden">
      {import.meta.env.VITE_THOTHCRAFT_EDGE === '1' ? (
        <WorkspaceNav />
      ) : (
        showsPageChrome(pathname) && <PageChromeBar />
      )}
      <div className="min-h-0 flex-1">{children}</div>
    </main>
  )
}
