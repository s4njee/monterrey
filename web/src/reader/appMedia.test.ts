import { expect, it, vi } from 'vitest'
// The app's script, run here because the app's own tests have no JavaScript.
import script from '../../../app/assets/reader/media.js?raw'

type Page = { __cafeShown?: (path: string) => void; __cafeQuiet?: () => void; location: { pathname: string } }

it('plays films in their place, and stops what plays on a page that is left', () => {
  const pause = vi.fn()
  const player = (id: string, paused: boolean) => ({ paused, pause: () => pause(id), setAttribute: vi.fn() })
  const players = [player('sound', true), player('film', false)]
  const page: Page = { location: { pathname: '/key/OEBPS/part%201.xhtml' } }
  new Function('window', 'document', script)(page, { readyState: 'complete', querySelectorAll: () => players })
  expect(players[1].setAttribute).toHaveBeenCalledWith('playsinline', '')
  page.__cafeShown!('OEBPS/part 1.xhtml')
  expect(pause).not.toHaveBeenCalled()
  page.__cafeShown!('OEBPS/part 2.xhtml')
  expect(pause.mock.calls).toEqual([['film']])
  page.__cafeQuiet!()
  expect(pause).toHaveBeenCalledTimes(2)
})
