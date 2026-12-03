// Page turns by touch: swipes (ReaderShell) and taps on a comic's sides (ComicReader).

/** Shortest horizontal travel, in CSS pixels, that counts as a swipe. */
const MIN_DISTANCE = 50
/** Longest a swipe may take; a slower drag is someone resting or selecting. */
const MAX_DURATION_MS = 800

/**
 * The page step for a finished touch that moved `dx`, `dy` in `ms`: 1 for the
 * next page, -1 for the previous one, 0 if it wasn't a swipe. Swiping left
 * moves forward, or right in a right-to-left book (manga).
 */
export function swipeStep(dx: number, dy: number, ms: number, rtl: boolean): -1 | 0 | 1 {
  if (Math.abs(dx) < MIN_DISTANCE || Math.abs(dx) < 1.5 * Math.abs(dy) || ms > MAX_DURATION_MS) return 0
  return (dx < 0) !== rtl ? 1 : -1
}

/**
 * Which side of a comic page a tap at `x` (0 at the left edge, 1 at the right)
 * falls on: -1 for the left third, 1 for the right third, 0 for the middle.
 */
export function tapSide(x: number): -1 | 0 | 1 {
  return x < 1 / 3 ? -1 : x > 2 / 3 ? 1 : 0
}
