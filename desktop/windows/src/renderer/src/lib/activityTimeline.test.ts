import { describe, expect, it } from 'vitest'
import {
  appHue,
  bucketizeFrames,
  labelIntervals,
  roomPredictionEvents
} from './activityTimeline'
import type { PredictionRow } from './activityTimeline'

const pred = (ts: number, task: string, label: string, subject?: string): PredictionRow => ({
  ts,
  task,
  label,
  confidence: 0.9,
  subject
})

describe('roomPredictionEvents', () => {
  it('collapses per-tick predictions to label changes per task', () => {
    const rows = [
      pred(100, 'presence', 'empty'),
      pred(101, 'presence', 'empty'),
      pred(102, 'presence', 'occupied'),
      pred(103, 'zone', 'L_NEAR'),
      pred(104, 'zone', 'L_NEAR'),
      pred(105, 'zone', 'M_FAR'),
      pred(106, 'activity', 'standing', 'watch')
    ]
    const out = roomPredictionEvents(rows, { L_NEAR: 'Desk', M_FAR: 'Bed' })
    expect(out.map((e) => e.label)).toEqual([
      'Room empty',
      'Room occupied',
      'In Desk',
      'In Bed',
      'Standing'
    ])
    expect(out[4].device).toBe('watch')
    expect(out.every((e) => e.kind === 'physical')).toBe(true)
  })

  it('skips unknown labels and EMPTY zones', () => {
    const rows = [
      pred(1, 'zone', 'UNKNOWN'),
      pred(2, 'zone', 'EMPTY'),
      pred(3, 'presence', 'occupied')
    ]
    expect(roomPredictionEvents(rows, {}).map((e) => e.label)).toEqual(['Room occupied'])
  })
})

describe('labelIntervals', () => {
  it('builds merged open-ended intervals until the next label', () => {
    const rows = [
      pred(10, 'presence', 'empty'),
      pred(20, 'presence', 'empty'),
      pred(30, 'presence', 'occupied'),
      pred(40, 'presence', 'empty')
    ]
    const out = labelIntervals(rows, 'presence', 50_000)
    expect(out).toEqual([
      { start: 10_000, end: 30_000, label: 'empty' },
      { start: 30_000, end: 40_000, label: 'occupied' },
      { start: 40_000, end: 50_000, label: 'empty' }
    ])
  })

  it('ignores unknown labels', () => {
    const out = labelIntervals([pred(1, 'presence', 'unknown')], 'presence', 5000)
    expect(out).toEqual([])
  })
})

describe('bucketizeFrames', () => {
  it('counts frames and picks the dominant app per bucket', () => {
    const t0 = 0
    const t1 = 60_000
    const frames = [
      { ts: 5_000, app: 'code' },
      { ts: 9_000, app: 'code' },
      { ts: 12_000, app: 'firefox' },
      { ts: 45_000, app: 'slack' }
    ]
    const buckets = bucketizeFrames(frames, t0, t1, 6)
    expect(buckets).toHaveLength(6)
    expect(buckets[0].frames).toBe(2)
    expect(buckets[0].app).toBe('code')
    expect(buckets[1].app).toBe('firefox')
    expect(buckets[4].app).toBe('slack')
    expect(buckets[5].app).toBeNull()
  })

  it('clamps out-of-range frames into the edge buckets', () => {
    const buckets = bucketizeFrames([{ ts: 999_999, app: 'x' }], 0, 60_000, 6)
    expect(buckets[5].frames).toBe(1)
  })
})

describe('appHue', () => {
  it('is deterministic and in-range', () => {
    expect(appHue('code')).toBe(appHue('code'))
    expect(appHue('a')).not.toBe(appHue('b'))
    expect(appHue('firefox')).toBeGreaterThanOrEqual(0)
    expect(appHue('firefox')).toBeLessThan(360)
  })
})
