import { useEffect, useState } from 'react'

// Kept-mounted routes can pause their requests. Invalidate old responses on a
// key change, keep the last good data during refresh and never overlap polls.
export function useResource<T>(
  key: string,
  load: () => Promise<T>,
  active = true,
  pollMs = 0
): { data?: T; error?: string; retry: () => void } {
  const [result, setResult] = useState<{ key: string; data?: T; error?: string }>()
  const [revision, setRevision] = useState(0)
  useEffect(() => {
    if (!active) return
    let stopped = false
    let timer: ReturnType<typeof setTimeout>
    async function fetchResource(): Promise<void> {
      try {
        const data = await load()
        if (!stopped) setResult({ key, data })
      } catch (err) {
        const error = err instanceof Error ? err.message : 'Request failed'
        if (!stopped)
          setResult((prev) => ({ key, data: prev?.key === key ? prev.data : undefined, error }))
      }
      if (!stopped && pollMs) timer = setTimeout(fetchResource, pollMs)
    }
    void fetchResource()
    return () => {
      stopped = true
      clearTimeout(timer)
    }
  }, [key, load, active, pollMs, revision])
  const current = result?.key === key ? result : undefined
  return { data: current?.data, error: current?.error, retry: () => setRevision((v) => v + 1) }
}
