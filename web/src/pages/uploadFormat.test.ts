import { describe, expect, it } from 'vitest'
import { formatBytes, formatDuration } from './uploadFormat'

describe('formatBytes', () => {
  it('picks a unit and keeps a digit for small values', () => {
    expect(formatBytes(512)).toBe('512 B')
    expect(formatBytes(1536)).toBe('1.5 KB')
    expect(formatBytes(150 * 1024 * 1024)).toBe('150 MB')
    expect(formatBytes(3.25 * 1024 ** 3)).toBe('3.3 GB')
  })
})

describe('formatDuration', () => {
  it('rounds to seconds, minutes or hours', () => {
    expect(formatDuration(0.2)).toBe('1 s')
    expect(formatDuration(42)).toBe('42 s')
    expect(formatDuration(150)).toBe('about 3 min')
    expect(formatDuration(3 * 3600 + 20 * 60)).toBe('about 3 h 20 min')
  })
})
