import { describe, expect, it } from 'vitest'
import { guessKind } from './libraryKinds'

describe('guessKind', () => {
  it('reads a kind from the folder path', () => {
    expect(guessKind('/Manga')).toBe('manga')
    expect(guessKind('/media/Manhwa/Solo')).toBe('manga')
    expect(guessKind('/Comics/Marvel')).toBe('comics')
    expect(guessKind('/Graphic Novels')).toBe('comics')
    expect(guessKind('/Novels')).toBe('books')
    expect(guessKind('')).toBe('books')
  })
})
