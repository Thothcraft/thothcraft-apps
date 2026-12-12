// Edge Brain client for the desktop fleet surface. Mirrors room1.ts: the app
// discovers the brain on the LAN (or uses the API base it was built with),
// verifies the signed-in account is the brain's local owner, and saves the
// link — one pairing per install, everything else derives from it.
import { auth } from './firebase'

const LS_KEY = 'thoth.brain'

export interface BrainConfig {
  host: string
  port: number
  account?: string
}

export function loadBrain(): BrainConfig | undefined {
  try {
    const raw = localStorage.getItem(LS_KEY)
    if (!raw) return undefined
    const cfg = JSON.parse(raw) as BrainConfig
    return cfg.host ? cfg : undefined
  } catch {
    return undefined
  }
}

export function saveBrain(cfg: BrainConfig): void {
  localStorage.setItem(LS_KEY, JSON.stringify(cfg))
}

export function clearBrain(): void {
  localStorage.removeItem(LS_KEY)
}

export function base(cfg: BrainConfig): string {
  return `http://${cfg.host}:${cfg.port}`
}

async function get<T>(cfg: BrainConfig, path: string, token?: string): Promise<T> {
  const res = await fetch(base(cfg) + path, {
    headers: token ? { Authorization: `Bearer ${token}` } : undefined
  })
  if (!res.ok) throw new Error(`HTTP ${res.status}`)
  return (await res.json()) as T
}

// One probe: only an Edge Brain answers profile:"edge" on /v1/health.
export async function brainHealth(cfg: BrainConfig): Promise<boolean> {
  try {
    const body = await get<{ status?: string; profile?: string }>(cfg, '/v1/health')
    return body.profile === 'edge'
  } catch {
    return false
  }
}

// Candidate brains for zero-config LAN discovery: the API base the build was
// pointed at (the common edge deployment), mDNS hostnames, and loopback dev
// ports. First responder identifying as an Edge Brain wins.
export function brainCandidates(apiBase?: string): Array<{ host: string; port: number }> {
  const out: Array<{ host: string; port: number }> = []
  if (apiBase) {
    try {
      const u = new URL(apiBase)
      if (u.hostname) out.push({ host: u.hostname, port: Number(u.port) || 80 })
    } catch {
      /* not a URL */
    }
  }
  for (const host of ['thoth-edge.local', 'thoth.local']) {
    if (!out.some((c) => c.host === host)) out.push({ host, port: 80 })
  }
  for (const port of [18000, 18093]) {
    if (!out.some((c) => c.host === '127.0.0.1' && c.port === port))
      out.push({ host: '127.0.0.1', port })
  }
  return out
}

export async function findBrain(
  candidates = brainCandidates(import.meta.env.VITE_OMI_API_BASE as string | undefined)
): Promise<BrainConfig | undefined> {
  const probe = async (c: { host: string; port: number }): Promise<BrainConfig | undefined> => {
    try {
      const res = await fetch(`http://${c.host}:${c.port}/v1/health`, {
        signal: AbortSignal.timeout(2500)
      })
      if (!res.ok) return undefined
      const body = (await res.json().catch(() => ({}))) as { profile?: string }
      return body.profile === 'edge' ? { host: c.host, port: c.port } : undefined
    } catch {
      return undefined
    }
  }
  const results = await Promise.all(candidates.map(probe))
  return results.find((c): c is BrainConfig => c !== undefined)
}

// Pair once: proves the signed-in account is the brain's local owner
// (/v1/edge/account is owner-gated), then persists the link. Throws on any
// step so the caller can surface why pairing failed.
export async function pairBrain(cfg: BrainConfig): Promise<BrainConfig> {
  const token = await auth.currentUser?.getIdToken()
  if (!token) throw new Error('not signed in')
  const account = await get<{ username?: string; email?: string }>(cfg, '/v1/edge/account', token)
  const paired = { ...cfg, account: account.username ?? account.email }
  saveBrain(paired)
  return paired
}
