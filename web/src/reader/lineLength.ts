// ts-toolkit measures a line length as N widths of the digit "0", which is wider
// than an average letter of prose (in Literata by about a fifth). The margin
// choices are characters of prose (backlog R2.3), so convert them per font.

const sample = 'The evening light fell across the table, and she turned the page slowly; ' +
  'nothing in the letter was quite what anyone had expected of him.'
const ratios = new Map<string, number>()
const proseWidths = new Map<string, number>()
const keywords = new Set(['system-ui', 'serif', 'sans-serif', 'monospace'])
const css = (family: string) => keywords.has(family) ? family : `"${family}"`
let canvas: HTMLCanvasElement | undefined

/**
 * Prose characters per "0" width in a font: 66 prose characters need
 * 66 / ratio zeros. Undefined until the font has loaded (then use a fallback).
 */
export function proseRatio(family: string): number | undefined {
  const cached = ratios.get(family)
  if (cached) return cached
  if (!document.fonts.check(`16px ${css(family)}`)) return undefined
  canvas ??= document.createElement('canvas')
  const context = canvas.getContext('2d')
  if (!context) return undefined
  context.font = `16px ${css(family)}`
  const prose = context.measureText(sample).width / sample.length
  const zero = context.measureText('0'.repeat(20)).width / 20
  const ratio = zero / prose
  proseWidths.set(family, prose / 16)
  ratios.set(family, ratio)
  return ratio
}

/** Resolves once the font can be measured (fonts load lazily). */
export async function loadForMeasuring(family: string) {
  try {
    await document.fonts.load(`16px ${css(family)}`, sample)
  } catch { /* measured with the fallback ratio */ }
}

/** The ts-toolkit line length (in "0" widths) for a target in prose characters. */
export function zerosFor(chars: number, family: string) {
  return Math.round(chars / (proseRatio(family) ?? 1.2))
}

const tablet = 600

/**
 * The gutter for one page of text, in CSS pixels before the toolkit's zoom (`scale`), or the usual
 * `gutter` where the line fits. On a small tablet held upright, larger text leaves no room for the
 * line and the margins; the margins give way first, as in the app (B3.10). A line keeps Normal's
 * length, or the choice's own if that's shorter. Phones never have the room and keep their margins.
 */
export function fittingGutter(width: number, scale: number, chars: number, normal: number, family: string, gutter: number) {
  const prose = proseRatio(family) === undefined ? undefined : proseWidths.get(family)
  if (!prose || width < tablet) return gutter
  const line = prose * 16 * scale * Math.min(chars, normal)
  // A little is kept, for letters that lean past their place.
  return Math.max(2, Math.min(gutter, Math.floor((width - line) / 2 / scale)))
}
