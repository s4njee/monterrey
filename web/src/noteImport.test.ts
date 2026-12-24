import { describe, expect, it } from 'vitest'
import { importId, phrases, readClippings, readLua } from './noteImport'

const entry = (title: string, about: string, text = '') => `\uFEFF${title}\r\n${about}\r\n\r\n${text}\r\n==========\r\n`

describe('Kindle clippings', () => {
  it('reads quotes with their notes, and leaves out bookmarks and earlier versions of a quote', () => {
    const { books, loose } = readClippings(
      entry('Middlemarch (Penguin Classics) (Eliot, George)', '- Your Highlight on page 7 | Location 100-102 | Added on Monday, April 21, 2014 10:08:07 PM', 'that kind of')
      + entry('Middlemarch (Penguin Classics) (Eliot, George)', '- Your Highlight on page 7 | Location 100-104 | Added on Monday, April 21, 2014 10:08:09 PM', 'that kind of beauty')
      + entry('Middlemarch (Penguin Classics) (Eliot, George)', '- Your Note on page 7 | Location 104 | Added on Monday, April 21, 2014 10:09:00 PM', 'Opening line')
      + entry('Middlemarch (Penguin Classics) (Eliot, George)', '- Your Note on page 9 | Location 900 | Added on Monday, April 21, 2014 10:09:00 PM', 'On nothing')
      + entry('Middlemarch (Penguin Classics) (Eliot, George)', '- Your Bookmark on page 9 | Location 900 | Added on Monday, April 21, 2014 10:09:00 PM'))
    expect(loose).toBe(1)
    expect(books).toEqual([{ title: 'Middlemarch (Penguin Classics)', author: 'Eliot, George', clippings: [{
      text: 'that kind of beauty', note: 'Opening line', color: 'paper', style: 'highlight', page: 7, at: new Date(2014, 3, 21, 22, 8, 9).getTime() }] }])
  })

  it.each([
    ['- Ihre Markierung bei Position 1234-38 | Hinzugefügt am Montag, 21. April 2014 22:08:09', '- Ihre Notiz bei Position 1238 | Hinzugefügt am Montag, 21. April 2014 22:08:19'],
    ['- Votre surlignement à l’emplacement 1234-1238 | Ajouté le lundi 21 avril 2014 22:08:09', '- Votre note à l’emplacement 1238 | Ajouté le lundi 21 avril 2014 22:08:19'],
    ['- Seu destaque na posição 1234-1238 | Adicionado: segunda-feira, 21 de abril de 2014 22:08:09', '- Sua nota na posição 1238 | Adicionado: segunda-feira, 21 de abril de 2014 22:08:19'],
    ['- 您在位置 #1234-1238的标注 | 添加于 2014年4月21日星期一 下午10:08:09', '- 您在位置 #1238 的笔记 | 添加于 2014年4月21日星期一 下午10:08:19'],
  ])('in other languages: %s', (quote, note) => {
    const [{ clippings }] = readClippings(entry('A Book (Someone)', quote, 'words') + entry('A Book (Someone)', note, 'mine')).books
    expect(clippings).toEqual([expect.objectContaining({ text: 'words', note: 'mine', at: new Date(2014, 3, 21, 22, 8, 9).getTime() })])
  })
})

describe('KOReader', () => {
  it('reads a sidecar', () => {
    const [found] = readClippings(`-- we can read Lua syntax here!
return {
    ["annotations"] = {
        [1] = {
            ["chapter"] = "One", ["color"] = "green", ["datetime"] = "2024-05-06 07:08:09", ["drawer"] = "underscore",
            ["note"] = "A \\"note\\"\\
on two lines", ["page"] = "/body/DocFragment[3]", ["pageno"] = 25, ["text"] = "Caf\\195\\169 words",
        },
        [2] = { ["datetime"] = "2024-05-06 07:08:10", ["page"] = "/body", ["pageno"] = 26, ["text"] = "in One" },
    },
    ["doc_pages"] = 100,
    ["doc_props"] = { ["authors"] = "Ada Fixture\\
Second Author", ["title"] = "Notes and Links" },
}`).books
    expect(found).toEqual({ title: 'Notes and Links', author: 'Ada Fixture', clippings: [{ text: 'Café words', note: 'A "note"\non two lines',
      color: 'sage', style: 'underline', page: 25, through: .25, at: new Date(2024, 4, 6, 7, 8, 9).getTime() }] })
  })

  it('reads an older sidecar, with notes among the bookmarks', () => {
    const [found] = readClippings(`return {
      ["highlight"] = { [12] = { [1] = { ["datetime"] = "2020-01-02 03:04:05", ["drawer"] = "lighten", ["text"] = "first" },
        [2] = { ["datetime"] = "2020-01-02 03:04:06", ["drawer"] = "lighten", ["text"] = "second" } } },
      ["bookmarks"] = { [1] = { ["datetime"] = "2020-01-02 03:04:05", ["notes"] = "first", ["text"] = "Mine" },
        [2] = { ["datetime"] = "2020-01-02 03:04:06", ["notes"] = "second", ["text"] = "Page 12 second @ 2020-01-02 03:04:06" } },
      ["stats"] = { ["title"] = "Old", ["authors"] = "Someone", ["pages"] = 24 } }`).books
    expect(found.clippings.map(({ text, note, page, through }) => [text, note, page, through])).toEqual([['first', 'Mine', 12, .5], ['second', '', 12, .5]])
  })

  it('reads its JSON export', () => {
    const one = { title: 'A', author: 'B', number_of_pages: 10, entries: [{ sort: 'highlight', text: 'words', note: 'n', page: 5, time: 1700000000, color: 'red', drawer: 'lighten' }] }
    const { books } = readClippings(JSON.stringify({ version: 'json/1.0.0', documents: [one, { title: 'Empty', entries: {} }] }))
    expect(books).toEqual([{ title: 'A', author: 'B', clippings: [{ text: 'words', note: 'n', page: 5, through: .5, at: 1700000000000, color: 'rose', style: 'highlight' }] }])
    expect(readClippings(JSON.stringify(one)).books).toHaveLength(1)
  })

  it('runs nothing, and refuses what it can’t read', () => {
    expect(() => readLua('return { a = os.exit() }')).toThrow()
    expect(() => readLua('return { ["a"] = "never closed')).toThrow()
    for (const text of ['', 'hello', '{}', 'return {}']) expect(() => readClippings(text)).toThrow('No highlights were found')
  })
})

describe('finding a quote', () => {
  it('looks for parts short enough', () => {
    const long = 'The tide table hung by the door, and nobody had corrected it since the harbour silted up. '.repeat(3)
    expect(phrases('Short  words')).toEqual(['Short words'])
    for (const phrase of [...phrases(long), ...phrases('漢字'.repeat(300))]) expect(new TextEncoder().encode(phrase).length).toBeLessThanOrEqual(190)
    expect(phrases(long)).toHaveLength(3)
    for (const phrase of phrases(long)) expect(long.replace(/\s+/g, ' ')).toContain(phrase)
  })

  it('gives a quote the same id each time', () => {
    expect(importId('a  b\nc')).toBe(importId('a b c'))
    expect(importId('a b c')).not.toBe(importId('a b d'))
    expect(importId('x')).toMatch(/^import-[0-9a-f]{16}$/)
  })
})
