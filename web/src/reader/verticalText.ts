// Text written from top to bottom runs on past the side of the screen instead of into columns.
// Readium would go straight to the next chapter, so the reader moves by a screen itself, as the
// app does (app/assets/reader/vertical-taps.js).

/** Moves vertical text on or back by a screen, less a line. False when it's not vertical, or the
 * chapter has no more that way. */
export function turnVertical(win: Window, forward: boolean) {
  const doc = win.document
  const mode = win.getComputedStyle(doc.documentElement).writingMode
  const page = doc.scrollingElement
  if (!page || !mode.startsWith('vertical')) return false
  const width = page.clientWidth
  // scrollLeft counts from the start of the text: down from 0 when lines go to the left.
  const at = Math.abs(page.scrollLeft)
  const room = forward ? page.scrollWidth - width - at : at
  if (room < 4) return false
  const line = parseFloat(win.getComputedStyle(doc.body).lineHeight) || 0
  const step = Math.min(room, Math.max(width - line, width / 2))
  page.scrollBy({ left: forward === (mode === 'vertical-rl') ? -step : step, behavior: 'instant' })
  return true
}
