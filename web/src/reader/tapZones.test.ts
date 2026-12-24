import { describe, expect, it } from 'vitest'
import shared from '../../../design/tap-zones.json'
import { tapZone } from './tapZones'

describe('tapZone', () => {
  it.each(shared.cases)('$x of $width, right to left $rtl: $zone', ({ x, width, rtl, zone }) => {
    expect(tapZone(x, width, rtl)).toBe(zone)
  })
})
