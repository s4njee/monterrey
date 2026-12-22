import { expect, test } from 'vitest'
import shared from '../../../design/pdf-colours.json'
import { darkPdfColours } from './pdfColours'

const rgb = (hex: string) => [1, 3, 5].map((at) => parseInt(hex.slice(at, at + 2), 16))

test('dark PDF pages match the shared cases', () => {
  for (const { bg, ink, colours } of shared.cases) {
    const m = darkPdfColours(bg, ink)
    for (const [from, to] of Object.entries(colours)) {
      const seen = [0, 1, 2].map((c) => {
        const value = rgb(from).reduce((sum, v, k) => sum + m[c * 5 + k] * v, m[c * 5 + 4] * 255)
        return Math.min(255, Math.max(0, value))
      })
      rgb(to).forEach((want, c) => expect(Math.abs(seen[c] - want), `${bg} ${from}`).toBeLessThanOrEqual(1.01))
    }
  }
})
