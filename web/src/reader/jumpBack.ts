// Where the reader was before each jump, newest last, so "Back to page 45" can return there,
// and again to the place before (B4.1). A jump is anything that isn't a page turn. The app has
// the same rules (app/lib/reader/jump_back.dart); their cases are in design/reading-tools.json.
import { useCallback, useState } from 'react'

const limitPlaces = 20
type Same<T> = (a: T, b: T) => boolean

/** Remembers `from` as a jump leaves it. The same page twice in a row is kept once. */
export function leave<T>(places: readonly T[], from: T, same: Same<T>, limit = limitPlaces): readonly T[] {
  const last = places.at(-1)
  return last !== undefined && same(last, from) ? places : [...places, from].slice(-limit)
}

/** The reader is on `here`: a place they came back to by themselves is no longer offered. */
export function arrive<T>(places: readonly T[], here: T, same: Same<T>): readonly T[] {
  let kept = places.length
  while (kept > 0 && same(places[kept - 1], here)) kept--
  return kept === places.length ? places : places.slice(0, kept)
}

/** `same` must keep its identity between renders. */
export function useJumpBack<T>(same: Same<T>) {
  const [places, setPlaces] = useState<readonly T[]>([])
  return {
    target: places.at(-1),
    left: useCallback((from: T) => setPlaces((p) => leave(p, from, same)), [same]),
    arrived: useCallback((here: T) => setPlaces((p) => arrive(p, here, same)), [same]),
    /** Forgets the newest place, as Back returns to it. */
    taken: useCallback(() => setPlaces((p) => p.slice(0, -1)), []),
  }
}
