import { describe, expect, it } from 'vitest'
import type { ServerTask } from '../api'
import { every, filterLog, logFields, nextRun, scanIntervalLabel, scanIntervals, took } from './taskText'

describe('task times', () => {
  it('words intervals', () => {
    expect([900, 3600, 21600, 86400, 604800].map(every)).toEqual(
      ['every 15 minutes', 'every hour', 'every 6 hours', 'every day', 'every 7 days'])
    expect([-1, 0, 3600].map(scanIntervalLabel)).toEqual(
      ['As often as the server’s setting', 'Not on a schedule', 'Every hour'])
  })
  it('offers an interval set some other way', () => {
    expect(scanIntervals(7200)).toContain(7200)
    expect(scanIntervals(3600).filter((s) => s === 3600)).toHaveLength(1)
  })
  it('words durations', () => {
    expect([40, 9_900, 59_400, 185_000, 120_000, 7_800_000, 7_200_000].map(took)).toEqual(
      ['0.0 s', '9.9 s', '59 s', '3 min 5 s', '2 min', '2 h 10 min', '2 h'])
  })
  it('says when a task runs next', () => {
    const task: ServerTask = { id: 'scan:1', kind: 'scan', every: 0 }
    expect(nextRun(task, 0)).toBe('When you start it')
    expect(nextRun({ ...task, watch: true }, 0)).toBe('When files change')
    expect(nextRun({ ...task, next: 5, watch: true }, 6000)).toBe('Soon, or when files change')
    expect(nextRun({ id: 'copy', kind: 'copy', every: 0 }, 0)).toBe('After each backup')
  })
})

describe('the log', () => {
  const lines = [
    { time: 't1', level: 'INFO', msg: 'request', path: '/api/home', status: 200 },
    { time: 't2', level: 'WARN', msg: 'cannot read book', path: 'Saga 1.cbz', err: { code: 3 } },
    { time: 't3', level: 'ERROR', msg: 'backup failed', err: '' },
  ]
  it('shows the newest first', () => {
    expect(filterLog(lines, 'all', '').map((l) => l.time)).toEqual(['t3', 't2', 't1'])
  })
  it('narrows to problems and to words', () => {
    expect(filterLog(lines, 'problems', '')).toHaveLength(2)
    expect(filterLog(lines, 'all', 'SAGA read').map((l) => l.time)).toEqual(['t2'])
  })
  it('writes a line’s fields', () => {
    expect(logFields(lines[1])).toBe('path=Saga 1.cbz err={"code":3}')
    expect(logFields(lines[2])).toBe('')
    expect(logFields({ msg: 'request', dur: 1_108_642 })).toBe('dur=1.1 ms')
    expect(logFields({ msg: 'scan finished', took: 65e9 })).toBe('took=1 min 5 s')
  })
})
