import { describe, expect, it } from 'vitest'
import { pagedCommand } from './pagedShortcuts'

describe('paged reader shortcuts', () => {
  it('recognizes direct navigation and unmodified page zoom keys', () => {
    expect(['Home', 'End', 'g', '+', '=', '-', '0'].map((key) => pagedCommand(key, false)))
      .toEqual(['first', 'last', 'go', 'zoomIn', 'zoomIn', 'zoomOut', 'zoomReset'])
    expect(pagedCommand('+', true)).toBe('zoomIn')
    expect(pagedCommand('G', true)).toBeUndefined()
    expect(pagedCommand('Home', true)).toBeUndefined()
    expect(pagedCommand('ArrowRight', false)).toBeUndefined()
  })
})
