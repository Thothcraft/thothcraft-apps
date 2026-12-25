/** Only open a relative note inside a named vault. Never accept protocol
 * commands, free-form paths or arguments supplied to another app. */
export function obsidianNote(value: unknown): string | null {
  if (typeof value !== 'string' || !value.startsWith('obsidian://open?') || value.length > 4096) return null
  try {
    const url = new URL(value)
    const vault = url.searchParams.get('vault')
    const file = url.searchParams.get('file')
    if (url.hash || !vault || !file || url.searchParams.size !== 2) return null
    const unsafe = (part: string): boolean =>
      !part || part.trim() !== part || part.startsWith('.') || /[\\/:%?#]/.test(part) ||
      Array.from(part).some(c => c.charCodeAt(0) < 32)
    if (unsafe(vault) || file.split('/').some(unsafe) || !/\.(md|canvas|base)$/i.test(file)) return null
    return 'obsidian://open?vault=' + encodeURIComponent(vault) + '&file=' + encodeURIComponent(file)
  } catch {
    return null
  }
}
