import { describe, expect, it } from 'vitest'
import {
  dayBounds,
  dayKey,
  dayRequests,
  deviceRole,
  laneFor,
  occupiedOf,
  detailStats,
  MINUTE,
  readableSize,
  shiftDay,
  taskAttachment
} from './workspace'

describe('Edge day navigation', () => {
  it('keeps the current minute, excluding the previous and next calendar day', () => {
    const now = new Date(2026, 11, 19, 0, 2, 9)
    const key = dayKey(now)
    expect(key).toBe('2026-12-19')
    expect(dayRequests(key, now.getTime())).toEqual([
      { minutes: 3, end: new Date(2026, 11, 19, 0, 3).toISOString() }
    ])
    expect(dayRequests(shiftDay(key, 1), now.getTime())).toEqual([])
    expect(shiftDay('2026-12-31', 1)).toBe('2027-01-01')
    expect(shiftDay('2024-03-01', -1)).toBe('2024-02-29')
  })

  it.each(['2026-03-08', '2026-11-01', '2026-12-19'])('covers all minutes once on %s', (day) => {
    const { start, end } = dayBounds(day)
    const chunks = dayRequests(day, end + 5 * MINUTE)
    let cursor = end
    for (const part of chunks) {
      expect(Date.parse(part.end)).toBe(cursor)
      expect(part.minutes).toBeGreaterThan(0)
      expect(part.minutes).toBeLessThanOrEqual(1440)
      cursor -= part.minutes * MINUTE
    }
    expect(cursor).toBe(start)
  })

  it('groups observations by source and preserves unknown sources', () => {
    expect(
      ['browser', 'audio', 'room', 'gps', 'meeting', 'task.run', 'note.pin', 'new-source'].map(
        laneFor
      )
    ).toEqual(['Digital', 'Voice', 'Physical', 'Location', 'Calendar', 'Tasks', 'Pins', 'System'])
    expect(['occupancy', 'activity', 'imu.window'].map(laneFor)).toEqual([
      'Occupancy',
      'Activity',
      'Physical'
    ])
  })

  it('reads occupancy state and flattens JSON details into statistics', () => {
    expect(occupiedOf({ kind: 'occupancy', label: 'Room empty' })).toBe(false)
    expect(occupiedOf({ kind: 'occupancy', label: 'Room occupied' })).toBe(true)
    expect(occupiedOf({ kind: 'digital', label: 'Room empty' })).toBeNull()
    expect(
      detailStats(JSON.stringify({ decision: 'accepted', distance: 1.23456, axes: { x_std_g: 0.0042 } }))
    ).toEqual([
      ['decision', 'accepted'],
      ['distance', '1.235'],
      ['axes.x std g', '0.004']
    ])
    expect(detailStats('motion 10.5Hz n=22')).toBeNull()
  })
})

describe('Device and file handoff', () => {
  it('distinguishes gateways, peripherals and extensions across platforms', () => {
    expect(deviceRole('Room1', 'linux')).toBe('Room1')
    expect(deviceRole('My watch', 'android')).toBe('Watch')
    expect(deviceRole('PineBuds Pro')).toBe('PineBuds')
    expect(deviceRole('office', 'linux')).toBe('Computer')
    expect(deviceRole('Edge Brain')).toBe('Edge Brain')
    expect(deviceRole('iPhone')).toBe('Phone')
    expect(deviceRole('Omi Necklace')).toBe('Necklace')
    expect(deviceRole('MacBook browser', '', 'extension')).toBe('Browser')
    expect(deviceRole('unidentified')).toBe('Sensor')
  })

  it('keeps the file reference local to its publishing endpoint', () => {
    expect(taskAttachment('mac', 'Notes/Test #1.md', 'Test #1.md')).toEqual({
      endpoint: 'mac',
      path: 'Notes/Test #1.md',
      name: 'Test #1.md'
    })
    expect(taskAttachment('', 'x', 'x')).toBeNull()
    expect(taskAttachment('pc', '../x', 'x')).toBeNull()
    expect(taskAttachment('pc', 'x', 'y')).toBeNull()
    expect(taskAttachment('pc', 'a/b', 'a/b')).toBeNull()
    expect(readableSize(2048)).toBe('2.0 KB')
    expect(readableSize(0)).toBe('0 B')
  })
})
