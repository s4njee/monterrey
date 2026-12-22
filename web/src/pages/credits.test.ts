import { describe, expect, it } from 'vitest'
import { creditRows } from './credits'

describe('creditRows', () => {
  it('lists people first, then the publisher, then what the comic is about', () => {
    expect(creditRows({
      writers: ['Ed Brubaker'], pencillers: ['Sean Phillips'], inkers: ['Sean Phillips'],
      colorists: ['Elizabeth Breitweiser'], editors: ['A', 'B'], characters: ['Jack'],
      storyArcs: ['Criminal'], imprint: 'Icon', ageRating: 'Mature 17+',
    }, 'Marvel')).toEqual([
      { label: 'Writer', values: ['Ed Brubaker'], role: 'person' },
      { label: 'Art', values: ['Sean Phillips'], role: 'person' },
      { label: 'Colors', values: ['Elizabeth Breitweiser'], role: 'person' },
      { label: 'Editors', values: ['A', 'B'], role: 'person' },
      { label: 'Publisher', values: ['Marvel'], role: 'publisher' },
      { label: 'Imprint', values: ['Icon'] },
      { label: 'Story arc', values: ['Criminal'], role: 'arc' },
      { label: 'Characters', values: ['Jack'], role: 'character' },
      { label: 'Age rating', values: ['Mature 17+'] },
    ])
  })

  it('keeps pencils and inks apart when different people did them', () => {
    expect(creditRows({ pencillers: ['P'], inkers: ['I'] }).map((row) => row.label)).toEqual(['Pencils', 'Inks'])
  })

  it('has nothing to show without credits or a publisher', () => {
    expect(creditRows(undefined)).toEqual([])
    expect(creditRows({})).toEqual([])
    expect(creditRows(undefined, 'Image')).toEqual([{ label: 'Publisher', values: ['Image'], role: 'publisher' }])
    expect(creditRows({ imprint: 'Image' }, 'Image')).toEqual([{ label: 'Publisher', values: ['Image'], role: 'publisher' }])
  })
})
