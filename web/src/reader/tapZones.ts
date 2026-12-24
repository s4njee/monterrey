// Where a tap on a page goes (B2.8), by the app's rule (app/lib/reader/tap_zones.dart): the outer
// 30% on each side, and at least 80 pixels, turns the page; the middle shows or hides the controls.
// Right-to-left books turn forward on the left. Both are tested with design/tap-zones.json.

export type TapZone = 'back' | 'forward' | 'controls'

/** The zone a tap `x` pixels from the left lands in, on a page `width` pixels wide. */
export function tapZone(x: number, width: number, rtl: boolean): TapZone {
  const edge = Math.min(Math.max(width * 0.3, 80), width / 2)
  if (x >= edge && x < width - edge) return 'controls'
  return x < edge === rtl ? 'forward' : 'back'
}

/**
 * How far from the left of `surface` a tap in one of its frames fell. Readium gives a tap's place in
 * the device's own pixels, before the frame is scaled, and for the right-hand page of a spread adds
 * the width of the left one.
 */
export function tapPlace(tap: { x: number; targetFrameSrc: string }, surface: Element) {
  const shown = [...surface.querySelectorAll('iframe')].filter((frame) =>
    frame.contentWindow && getComputedStyle(frame).visibility !== 'hidden' && frame.getBoundingClientRect().width > 0)
  const frame = shown.find((frame) => frame.contentWindow?.location.href === tap.targetFrameSrc)
  if (!frame?.contentWindow) return undefined
  const box = frame.getBoundingClientRect(), own = frame.contentWindow.innerWidth
  let x = tap.x / window.devicePixelRatio
  if (x > own) x -= shown.find((other) => other !== frame)?.contentWindow?.innerWidth ?? 0
  return box.left - surface.getBoundingClientRect().left + x * box.width / own
}
