import { Navigate, useLocation } from 'react-router-dom'
import { lazy, Suspense } from 'react'
import { HomeHub } from '../components/home/hub/HomeHub'

const EdgeHome = lazy(() => import('./EdgeHome'))

// Home is a switch, not a screen. The Hub (the macOS DashboardPage port) is the
// default; the edge-timeline profile gets the Edge Brain timeline surface.
//
// App-lifetime background engines (knowledge graph, screen synthesis, insights,
// retention) deliberately do NOT live here — they run from the app shell (App.tsx),
// so neither design owns them and neither can silently switch them off.
export function Home(): React.JSX.Element {
  const { pathname } = useLocation()
  if (import.meta.env.VITE_THOTHCRAFT_EDGE === '1') {
    return pathname === '/home' ? <Navigate replace to="/timeline" /> : <></>
  }
  if (import.meta.env.VITE_THOTH_EDGE_TIMELINE === '1') {
    return (
      <Suspense
        fallback={
          <p role="status" className="p-6">
            Opening timeline…
          </p>
        }
      >
        <EdgeHome />
      </Suspense>
    )
  }
  return <HomeHub />
}
