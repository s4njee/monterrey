import { expect, test } from 'vitest'
import { changesOf, changesOfMany, fieldsFor, matchDetails, reviewMatch, toForm, type Details } from './details'

const book: Details = { title: 'One', series: 'S', number: 1, year: null, authors: ['A', 'B'], tags: [], special: false }
const list = fieldsFor(false, false)
const form = () => Object.fromEntries(list.map((f) => [f.name, toForm(f, book[f.name])]))

test('only what changed is sent', () => {
  expect(changesOf(form(), book, list)).toEqual({})
  expect(changesOf({ ...form(), title: ' Two ', number: '', year: '1999', authors: 'B\n\nC\nB' }, book, list))
    .toEqual({ title: 'Two', number: null, year: 1999, authors: ['B', 'C'] })
})
test('several books take what was filled in', () => {
  const many = fieldsFor(true, true)
  expect(many.some((f) => f.name === 'title' || f.name === 'number')).toBe(false)
  expect(changesOfMany({ publisher: 'P', tags: 'x\ny', series: '' }, many, false)).toEqual({ set: { publisher: 'P' }, add: { tags: ['x', 'y'] } })
  expect(changesOfMany({ tags: 'x' }, many, true)).toEqual({ set: { tags: ['x'] }, add: {} })
})
test('a match is reviewed, and only fills gaps by itself', () => {
  const found = matchDetails({ id: '1', title: 'One!', number: '1', year: 1999, authors: ['A'], tags: ['t'], page: '', hasCover: false }, false, false)
  expect(found).toEqual({ title: 'One!', number: 1, year: 1999, authors: ['A'], tags: ['t'] })
  const rows = reviewMatch(found, book, ['tags'])
  expect(rows.map((r) => [r.name, r.take, r.locked])).toEqual([['title', false, false], ['year', true, false], ['authors', false, false], ['tags', false, true]])
})
test('a comic keeps its writers and artists apart, and a series its name', () => {
  const m = { id: '1', title: 'Saga', authors: ['W'], artists: ['P'], page: '', hasCover: true }
  expect(matchDetails(m, true, true)).toEqual({ writers: ['W'], pencillers: ['P'] })
})
