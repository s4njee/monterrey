import { expect, test } from 'vitest'
import { highlightRects, lineBoxes, markAt, pageMarks, type LineBox } from './pdfHighlights'

test('words on a line join, lines and columns stay apart', () => {
  expect(lineBoxes([[0.1, 0.1, 0.2, 0.12], [0.21, 0.1, 0.4, 0.121], [0.1, 0.13, 0.3, 0.15], [0.55, 0.131, 0.9, 0.15], [0.2, 0.2, 0.2, 0.3]]))
    .toEqual([[0.1, 0.1, 0.4, 0.121], [0.1, 0.13, 0.3, 0.15], [0.55, 0.131, 0.9, 0.15]])
})

const record = (id: string, position: number, rects: unknown, deleted = false) =>
  ({ id, updatedAt: 1, value: { locator: { locations: { position, rects } }, deleted } })

test('only sound boxes are drawn, on their page', () => {
  const box: LineBox = [0.1, 0.1, 0.5, 0.2]
  expect(highlightRects({ locations: { rects: [box, [0.5, 0, 0.1, 1], [0, 0, 2, 1], 'x', [1, 2]] } })).toEqual([box])
  expect(highlightRects(undefined)).toEqual([])
  const pages = pageMarks([record('a', 2, [box]), record('b', 2, [box], true), record('c', 3, undefined)])
  expect([...pages.keys()]).toEqual([2])
  expect(pages.get(2)!.map((m) => m.record.id)).toEqual(['a'])
})

test('a tap finds the smallest highlight under it', () => {
  const marks = pageMarks([record('big', 1, [[0, 0, 1, 0.5]]), record('small', 1, [[0.2, 0.2, 0.3, 0.3]])]).get(1)
  expect(markAt(marks, 0.25, 0.25)?.record.id).toBe('small')
  expect(markAt(marks, 0.6, 0.4)?.record.id).toBe('big')
  expect(markAt(marks, 0.6, 0.9)).toBeUndefined()
})
