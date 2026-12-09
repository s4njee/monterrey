import { describe, expect, it } from 'vitest'
import { pageFromInput, pagedCommand } from './pagedShortcuts'

describe('paged reader shortcuts', () => {
  it('recognizes direct navigation and unmodified page zoom keys', () => {
    expect(['Home', 'End', 'g', '+', '=', '-', '0'].map((key) => pagedCommand(key, false)))
      .toEqual(['first', 'last', 'go', 'zoomIn', 'zoomIn', 'zoomOut', 'zoomReset'])
    expect(pagedCommand('+', true)).toBe('zoomIn')
    expect(pagedCommand('G', true)).toBeUndefined()
    expect(pagedCommand('Home', true)).toBeUndefined()
    expect(pagedCommand('ArrowRight', false)).toBeUndefined()
  })

  it('accepts only complete whole page numbers inside the book', () => {
    expect([' 1 ', '05', '12'].map((value) => pageFromInput(value, 12))).toEqual([1, 5, 12])
    for (const value of ['', '0', '-1', '13', '1.0', '2e0', '2a', '9007199254740999']) {
      expect(pageFromInput(value, 12)).toBeUndefined()
    }
  })
})
