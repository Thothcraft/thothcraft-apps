// App color theme — 'night' (the macOS dark ramp, default) vs 'day' (light).
// The mechanism mirrors fontScale.ts: a single root attribute
// (`html[data-theme]`) flips every CSS token in globals.css, and the pref lives
// in preferences.ts so all windows (main, bar, toast, capture) follow the same
// value via the cross-window 'storage' sync.
//
// Explicit-init model: `main.tsx` calls `initTheme()` once at startup for EVERY
// window — unlike font scale, theming is not visually exempt in secondary
// windows (the bar/toast should match the app).
import { getPreferences, setPreferences, onPreferencesChange } from './preferences'

export type AppTheme = 'night' | 'day'

export function getTheme(): AppTheme {
  return getPreferences().theme === 'day' ? 'day' : 'night'
}

export function setTheme(theme: AppTheme): void {
  setPreferences({ theme })
}

export function toggleTheme(): AppTheme {
  const next: AppTheme = getTheme() === 'day' ? 'night' : 'day'
  setTheme(next)
  return next
}

/** Write the theme to the root element. Skips redundant writes. */
export function applyTheme(theme: AppTheme | string | undefined | null): void {
  if (typeof document === 'undefined') return
  const next: AppTheme = theme === 'day' ? 'day' : 'night'
  if (document.documentElement.dataset.theme === next) return
  document.documentElement.dataset.theme = next
}

let initialized = false
export function initTheme(): void {
  if (typeof window === 'undefined' || typeof document === 'undefined') return
  if (initialized) return
  initialized = true
  applyTheme(getTheme())
  onPreferencesChange((p) => applyTheme(p.theme))
}
