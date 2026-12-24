import { describe, expect, it } from 'vitest'
import { addChange, afterSending, answerTo, byteRange, copyWillDo, fileKey, publicationFiles, withChanges, type Changes } from './rules'

const url = (path: string) => new URL(path, 'https://cafe.example')

describe('files of kept books', () => {
  it('finds a file however its name was encoded and sized', () => {
    expect(fileKey(url('/api/books/b1/pub/OEBPS/a%20(1).xhtml'))).toBe(fileKey(url('/api/books/b1/pub/OEBPS/a (1).xhtml')))
    expect(fileKey(url('/api/books/b1/pages/3?w=640&v=9'))).toBe('/api/books/b1/pages/3')
    expect(fileKey(url('/api/books/b1/file?revision=2'))).toBe('/api/books/b1/file')
  })
  it('leaves the rest to the server', () => {
    for (const path of ['/api/books/b1', '/api/books/b1/pages', '/api/books/b1/file?as=original', '/api/books/b1/search?q=x', '/api/me']) {
      expect(fileKey(url(path)), path).toBeUndefined()
    }
  })
  it('asks the server for more than the copy has', () => {
    expect(copyWillDo(url('/api/books/b1/pages/3?w=1600'))).toBe(true)
    expect(copyWillDo(url('/api/books/b1/pages/3?w=3200'))).toBe(false)
    expect(copyWillDo(url('/api/books/b1/cover?size=sm'))).toBe(false)
  })
  it('cuts a PDF as a server does', () => {
    expect(byteRange('bytes=0-99', 1000)).toEqual({ start: 0, end: 99 })
    expect(byteRange('bytes=900-', 1000)).toEqual({ start: 900, end: 999 })
    expect(byteRange('bytes=-100', 1000)).toEqual({ start: 900, end: 999 })
    expect(byteRange('bytes=900-5000', 1000)).toEqual({ start: 900, end: 999 })
    expect(byteRange('bytes=1000-', 1000)).toBeNull()
    expect(byteRange(null, 1000)).toBeUndefined()
  })
  it('lists a publication once, and nothing outside it', () => {
    const at = 'https://cafe.example/api/books/b1/pub/manifest.json'
    expect(publicationFiles({
      links: [{ href: 'manifest.json' }, { href: '~readium/positions.json' }],
      readingOrder: [{ href: 'c1.xhtml' }, { href: 'c1.xhtml#two' }],
      resources: [{ href: 'https://elsewhere.example/x.css' }, { href: '../../b2/pub/x.css' }, {}],
    }, at)).toEqual(['https://cafe.example/api/books/b1/pub/~readium/positions.json', 'https://cafe.example/api/books/b1/pub/c1.xhtml'])
  })
})

describe('changes made without the server', () => {
  const book = '/api/books/b1'
  const place = (at: number, updatedAt: number) => ({ locator: { href: `c${at}`, type: 'text/html' }, totalProgression: at / 10, updatedAt })

  it('keeps the newest place, whatever order they come in', () => {
    let changes: Changes = {}
    for (const p of [place(1, 100), place(3, 300), place(2, 200)]) changes = addChange(changes, `${book}/progress`, p, 1)
    expect(changes[`${book}/progress`].body.updatedAt).toBe(300)
    expect(answerTo(changes[`${book}/progress`])).toMatchObject({ totalProgression: 0.3, progressUpdatedAt: 300 })
  })
  it('keeps both that a book was opened and that it was finished', () => {
    let changes = addChange({}, `${book}/state`, { opened: true, status: 'reading' }, 5000)
    changes = addChange(changes, `${book}/state`, { status: 'finished' }, 6000)
    expect(changes[`${book}/state`].body).toEqual({ opened: true, status: 'finished', updatedAt: 6000 })
  })
  it('refuses what the server would date itself', () => {
    expect(addChange({}, `${book}/collection`, { name: 'x' }, 1)).toEqual({})
    expect(addChange({}, `${book}/highlights`, {}, 1)).toEqual({})
  })
  it('shows them over what was saved', () => {
    let changes = addChange({}, `${book}/progress`, place(5, 500), 1)
    changes = addChange(changes, `${book}/state`, { status: 'finished', opened: true }, 7000)
    changes = addChange(changes, `${book}/highlights/h1`, { deleted: true, updatedAt: 20 }, 1)
    changes = addChange(changes, `${book}/highlights/h2`, { note: 'new', updatedAt: 30 }, 1)
    changes = addChange(changes, `${book}/marks/m1`, { kind: 'bookmark', updatedAt: 30 }, 1)
    const items = [{ id: 'h1', updatedAt: 10, value: { note: 'old' } }, { id: 'h3', updatedAt: 10, value: { note: 'other' } }]
    expect(withChanges(`${book}/highlights`, items, changes)).toEqual([
      { bookId: 'b1', id: 'h1', updatedAt: 20, value: { deleted: true } }, items[1],
      { bookId: 'b1', id: 'h2', updatedAt: 30, value: { deleted: false, note: 'new' } },
    ])
    expect(withChanges(`${book}/progress`, { progressUpdatedAt: 400 }, changes)).toMatchObject({ progressUpdatedAt: 500 })
    expect(withChanges(`${book}/progress`, { progressUpdatedAt: 600 }, changes)).toEqual({ progressUpdatedAt: 600 })
    expect(withChanges(book, { title: 'T', state: { totalProgression: 0.1 } }, changes)).toEqual(
      { title: 'T', state: { totalProgression: 0.5, locator: { href: 'c5', type: 'text/html' }, status: 'finished', lastOpenedAt: 7 } })
  })
  it('keeps what the server refuses for later, and stops when it is away', () => {
    const change = addChange({}, `${book}/progress`, place(1, 100), 1)[`${book}/progress`]
    expect(afterSending(change, 200, 0)).toBe('sent')
    expect(afterSending(change, 404, 1000)).toMatchObject({ tries: 1, retryAt: 61_000 })
    expect(afterSending({ ...change, tries: 40 }, 400, 0)).toMatchObject({ retryAt: 86_400_000 })
    for (const status of [401, 429, 500, 502]) expect(afterSending(change, status, 0)).toBe('stop')
  })
})
