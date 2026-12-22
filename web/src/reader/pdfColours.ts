/** Lightness turned over with the hues kept: CSS `invert(1) hue-rotate(180deg)` is 1 minus this times the colour. */
const turned = [
  [-0.574, 1.430, 0.144],
  [0.426, 0.430, 0.144],
  [0.426, 1.430, -0.856],
]

const channels = (hex: string) => [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16) / 255)

/**
 * The colours of a dark PDF page (backlog B6.3) as an SVG feColorMatrix's 4x5 values: white paper becomes `bg`, black
 * text `ink`, and figures keep their hues. The app does the same (app/lib/reader/pdf_colours.dart); the cases are in
 * design/pdf-colours.json. Colours are #RRGGBB.
 */
export function darkPdfColours(bg: string, ink: string): number[] {
  const page = channels(bg), text = channels(ink)
  return [
    ...turned.flatMap((row, c) => [...row.map((part) => -(text[c] - page[c]) * part), 0, text[c]]),
    0, 0, 0, 1, 0,
  ]
}
