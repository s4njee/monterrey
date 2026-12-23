import { expect, it } from 'vitest'
import { sentText, type TrackedSeries } from './tracker'

it('says what AniList was sent', () => {
  const s: TrackedSeries = { seriesId: 's', series: 'Naruto', mediaId: 20, title: 'NARUTO', page: '', volumes: 0, chapters: 0, sentAt: 0, due: 0, error: '' }
  const day = () => 'then'
  expect(sentText(s, day)).toBe('Nothing finished yet.')
  expect(sentText({ ...s, due: 1 }, day)).toBe('Sending what you’ve finished…')
  expect(sentText({ ...s, volumes: 3, chapters: 20 }, day)).toBe('AniList has volume 3 and chapter 20, since then.')
  expect(sentText({ ...s, volumes: 3, error: 'No.' }, day)).toBe('No.')
})
