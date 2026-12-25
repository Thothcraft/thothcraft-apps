import { expect, test } from 'vitest'
import { obsidianNote } from './thothObsidian'

test('opens only supported files in a selected vault', () => {
  for (const ext of ['md', 'canvas', 'base']) {
    const url = 'obsidian://open?vault=My%20vault&file=Notes%2FExample.' + ext
    expect(obsidianNote(url)).toBe(url)
  }
})
test('rejects commands, escapes, ambiguous paths and extra parameters', () => {
  const root = 'obsidian://open?vault=Test&file='
  for (const uri of ['obsidian://new?vault=Test&file=a.md', 'file:///tmp/a.md',
    ...['a.md&append=1', '../a.md', '%2e%2e%2Fa.md', 'a%00.md', 'C:%5Ca.md', '.obsidian/a.md',
       '%252e%252e%252fa.md', 'a.md#q', 'a.exe', '/a.md'].map(path => root + path)]) {
    expect(obsidianNote(uri)).toBeNull()
  }
})
