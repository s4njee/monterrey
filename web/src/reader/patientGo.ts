import type { EpubNavigator } from '@readium/navigator'
import type { Locator } from '@readium/shared'

type Navigator = Pick<EpubNavigator, 'go'>

/**
 * Goes to a place in the book. Readium refuses at once, and forgets the request, while it
 * is still on its way somewhere else: a book that has just opened is laid out again for its
 * font, so a chapter chosen then went nowhere. This asks again until it's free, for as long
 * as `wanted` says the reader still wants to go there.
 */
export function patientGo(navigator: Navigator, to: Locator, wanted: () => boolean, done: (ok: boolean) => void) {
  const giveUp = Date.now() + 5000
  const ask = () => {
    let answering = true
    navigator.go(to, false, (ok) => {
      if (ok || !answering || !wanted() || Date.now() > giveUp) done(ok)
      else setTimeout(() => { if (wanted()) ask(); else done(false) }, 30)
    })
    answering = false
  }
  ask()
}
