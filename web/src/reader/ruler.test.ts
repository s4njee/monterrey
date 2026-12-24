// @vitest-environment jsdom
// The rules of the reading ruler (B3.11), here and in the app's pages (app/assets/reader/aids.js).
import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'
import * as web from './ruler'

type Rules = Pick<typeof web, 'linesOf' | 'bandEnd' | 'bandStep'>
const app = {} as { __cafeRulerRules: Rules }
new Function('window', readFileSync('../app/assets/reader/aids.js', 'utf8'))(
  Object.assign(app, { addEventListener() {}, document: {}, webkit: undefined }))

const box = (left: number, right: number, top: number, height = 20) => ({ left, right, top, bottom: top + height })
const tops = (lines: web.Line[]) => lines.map((line) => line.top)

describe.each([['web', web], ['app', app.__cafeRulerRules]] as [string, Rules][])('%s', (_name, rules) => {
  it('joins what stands on one line, with a note’s number raised above it', () => {
    const lines = rules.linesOf([box(10, 200, 100), box(200, 210, 96, 12), box(210, 390, 100), box(10, 390, 130)], 400)
    expect(lines).toHaveLength(2)
    expect(lines[0]).toMatchObject({ left: 10, right: 390, top: 96, bottom: 120 })
  })

  it('keeps the lines beside a large first letter apart', () => {
    const lines = rules.linesOf([box(10, 60, 100, 80), box(60, 390, 100), box(60, 390, 130), box(60, 390, 160), box(10, 390, 190)], 400)
    expect(tops(lines)).toEqual([100, 130, 160, 190])
  })

  it('reads two columns one after the other, the right one first from right to left', () => {
    const boxes = [box(10, 190, 100), box(210, 390, 100), box(10, 190, 130), box(210, 390, 130)]
    expect(rules.linesOf(boxes, 400).map((line) => line.left)).toEqual([10, 10, 210, 210])
    expect(rules.linesOf(boxes, 400, true).map((line) => line.left)).toEqual([210, 210, 10, 10])
    // The band doesn't reach from one column to the next.
    const lines = rules.linesOf(boxes, 400)
    expect(rules.bandEnd(lines, 1, 3)).toBe(1)
    expect(rules.bandStep(lines, 0, 5, true)).toBe(2)
    expect(rules.bandStep(lines, 2, 5, false)).toBe(0)
  })

  it('moves by its own height, and says when the page has no more', () => {
    const lines = rules.linesOf([0, 1, 2, 3, 4, 5, 6].map((n) => box(10, 390, n * 30)), 400)
    expect([0, 3, 6].map((at) => rules.bandStep(lines, at, 3, true))).toEqual([3, 6, undefined])
    expect([6, 3, 1, 0].map((at) => rules.bandStep(lines, at, 3, false))).toEqual([3, 0, 0, undefined])
    // From past the end, as when turning back: the last whole band.
    expect(rules.bandStep(lines, lines.length, 3, false)).toBe(4)
  })

  it('gives a picture the band to itself', () => {
    const lines = rules.linesOf([box(10, 390, 0), box(10, 390, 30, 200), box(10, 390, 240), box(10, 390, 270)], 400)
    expect(rules.bandEnd(lines, 0, 3)).toBe(0)
    expect(rules.bandEnd(lines, 1, 3)).toBe(1)
    expect(rules.bandStep(lines, 2, 3, false)).toBe(1)
  })

  it('has nothing to show on a page without text', () => {
    expect(rules.linesOf([], 400)).toEqual([])
  })
})
