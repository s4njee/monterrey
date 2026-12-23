import { describe, expect, it } from 'vitest'
import { addsText, canMove, choicesOf, type Move, type MovedReader } from './kavita'

const none = { places: 0, finished: 0, want: 0, ratings: 0, notes: 0, collections: 0, lists: 0 }
const reader = (r: Partial<MovedReader>): MovedReader => ({ id: 1, name: 'Ada', admin: false, to: { user: 1 }, adds: none, notHere: 0, ...r })
const move = (...readers: MovedReader[]): Move => ({ readers, files: 1, matched: 1, missing: [], written: false, differ: 0, differences: [] })

describe('moving from Kavita', () => {
  it('says what is new', () => {
    expect(addsText(none)).toBe('Nothing new')
    expect(addsText({ ...none, places: 1, finished: 1, want: 2, lists: 1 })).toBe('1 place (1 finished), 2 books to read, 1 reading list')
  })
  it('waits until each problem is settled or left out', () => {
    const stuck = reader({ id: 3, problem: 'none of the libraries they can see in Kavita is here' })
    expect(canMove(move(reader({}), stuck))).toBe(false)
    expect(canMove(move(reader({}), { ...stuck, to: { skip: true } }))).toBe(true)
    expect(canMove(move(reader({ to: { skip: true } })))).toBe(false)
  })
  it('sends the same choices back', () => {
    expect(choicesOf(move(reader({}), reader({ id: 2, to: { create: 'ben' } })))).toEqual({ 1: { user: 1 }, 2: { create: 'ben' } })
  })
})
