import { describe, expect, it } from 'vitest'
import { desktopPosition, evdevKey, evdevButton } from './liveDesktopInput'

describe('remote desktop input mapping', () => {
  it('maps a letterboxed stream without clicking in the borders', () => {
    const rect = { left: 10, top: 10, width: 100, height: 100 }
    expect(desktopPosition(60, 60, rect, 1920, 1080)).toEqual({ x: 0.5, y: 0.5 })
    expect(desktopPosition(60, 11, rect, 1920, 1080)).toBeNull()
    expect(desktopPosition(0, 0, rect, 0, 0)).toBeNull()
  })
  it('only maps known evdev keys and mouse buttons', () => {
    expect(evdevKey('KeyA')).toBe(30)
    expect(evdevKey('ArrowLeft')).toBe(105)
    expect(evdevKey('NotAKey')).toBeUndefined()
    expect(evdevButton(2)).toBe(273)
    expect(evdevButton(4)).toBeUndefined()
  })
})
