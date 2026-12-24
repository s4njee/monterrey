// The reading aids (backlog B3.11, B3.12), kept in this browser: a phone and a desk want
// different ones.
import { deviceSetting, savedObject } from '../deviceSetting'
import { eInk } from '../eInk'
import { reducedMotion } from '../inputSettings'

export const turnChoices = { none: 'At once', slide: 'Slide', fade: 'Soft fade' } as const
export type Turn = keyof typeof turnChoices
export const rulerMost = 5
export const speeds = 10

export type ReadingAids = {
  /** Lines the ruler shows, 0 for none. */
  ruler: number
  /** Whether scrolled pages offer to scroll by themselves, and how fast (1 to 10). */
  scroll: boolean
  speed: number
  turn: Turn
}

const whole = (value: unknown, low: number, high: number, usual: number) =>
  Number.isInteger(value) && (value as number) >= low && (value as number) <= high ? value as number : usual

export function parseAids(saved: string | null): ReadingAids {
  const value = savedObject(saved)
  return {
    ruler: whole(value.ruler, 0, rulerMost, 0),
    scroll: value.scroll === true,
    speed: whole(value.speed, 1, speeds, 4),
    turn: typeof value.turn === 'string' && Object.hasOwn(turnChoices, value.turn) ? value.turn as Turn : 'none',
  }
}

const setting = deviceSetting('monterrey.reading-aids', parseAids, JSON.stringify)
export const readingAids = setting.get
export const useReadingAids = setting.use
export const setReadingAids = (change: Partial<ReadingAids>) => setting.set((current) => ({ ...current, ...change }))

/** Pixels a second at a speed: each step is a third faster. The app's are the same. */
export const scrollSpeed = (speed: number) => 10 * 1.35 ** (speed - 1)

/** How a page turns now: an e-ink screen shows no steps between, and Reduce Motion nothing that moves. */
export const turnNow = (): Turn => {
  const { turn } = setting.get()
  return eInk().on || (turn === 'slide' && reducedMotion()) ? 'none' : turn
}

const turning = new WeakSet<HTMLElement>()

/** Turns the page with `act`, which `element` shows; `towards` is the side the next page comes from. */
export function turnPage(element: HTMLElement | null | undefined, towards: 1 | -1, act: () => void) {
  const how = turnNow()
  // Turning fast, the pages just change.
  if (how === 'none' || !element?.animate || turning.has(element)) { act(); return }
  const away = (side: number) => how === 'slide' ? { transform: `translateX(${side * 18}%)`, opacity: 0 } : { opacity: 0 }
  const here = how === 'slide' ? { transform: 'none', opacity: 1 } : { opacity: 1 }
  turning.add(element)
  const out = element.animate([here, away(-towards)], { duration: 90, easing: 'ease-in', fill: 'forwards' })
  const done = () => {
    act()
    // The new page is drawn before it's shown.
    requestAnimationFrame(() => requestAnimationFrame(() => {
      turning.delete(element)
      out.cancel()
      element.animate([away(towards), here], { duration: 160, easing: 'ease-out' })
    }))
  }
  out.finished.then(done, done)
}
