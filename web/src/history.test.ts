import { describe, expect, it } from 'vitest'
import { historyCsv, isbn13, parseCsv, planHistory, readHistory, type HistoryBook } from './history'
import { dayToMs } from './personal'

const at = dayToMs
const books: HistoryBook[] = [
  { id: 'aaaaaaaaaaaaaaaaaaaa', title: 'The Paper Garden', authors: ['Ada Marsh', 'Ben Quill'], isbns: ['9780306406157'] },
  { id: 'b', title: 'Persuasion', authors: ['Jane Austen'], status: 'reading', readings: [{ startedAt: at('2026-01-02') }] },
  { id: 'b2', title: 'Persuasion', authors: ['Jane Austen'] },
  { id: 'c', title: 'Emma', authors: ['Jane Austen'], rating: 5, status: 'finished', readings: [{ finishedAt: at('2020-05-06') }] },
  { id: 'd', title: 'Orlando: A Biography', authors: ['Virginia Woolf'] },
  { id: 'e', title: 'Letters', authors: ['Someone Else'] },
]

const goodreads = `Book Id,Title,Author,Author l-f,Additional Authors,ISBN,ISBN13,My Rating,Date Read,Date Added,Bookshelves,Exclusive Shelf,My Review,Private Notes
1,"Paper Garden, Revised (Gardens, #1)",A. Marsh,"Marsh, A.",,="0306406152",="9780306406157",4,2024/02/29,2024/01/01,,read,"Good, <b>very</b><br/>good &amp; ""long""",
2,Persuasion,Jane Austen,"Austen, Jane",,="",="",3,,2024/01/01,,read,,mine
3,Emma,Jane Austen,"Austen, Jane",,="",="",2,2020/05/06,2024/01/01,,read,,
4,Orlando,Virginia Woolf,"Woolf, Virginia",,="",="",0,,2024/01/01,to-read,to-read,,
5,Letters,Ada Marsh,"Marsh, Ada",,="",="",5,2024/13/45,2024/01/01,,read,,
`

describe('reading history', () => {
  it('reads quotes, line breaks and Goodreads ISBNs', () => {
    expect(parseCsv('\uFEFFa,"b ""c"", d"\r\n="01","x\ny"\n\n')).toEqual([['a', 'b "c", d'], ['01', 'x\ny']])
    expect(isbn13('0-306-40615-2')).toBe('9780306406157')
    expect(isbn13('12')).toBe('')
    expect(() => readHistory('Name\nx')).toThrow('no Title column')
  })

  it('adds a Goodreads history without changing what is there', () => {
    const plan = planHistory(readHistory(goodreads), books)
    expect([plan.rows, plan.matched, plan.missing.map((m) => m.title)]).toEqual([5, 4, ['Letters']])
    expect(plan.missing[0].readings).toEqual([]) // there is no such day
    expect(plan.changes.map((c) => [c.book.id, c.status, c.review, c.readings])).toEqual([
      ['aaaaaaaaaaaaaaaaaaaa', 'finished', { rating: 4, text: 'Good, very\ngood & "long"' }, [{ finishedAt: at('2024-02-29') }]],
      ['b', undefined, { rating: 3, text: 'mine' }, []], // still being read
      ['d', 'want', undefined, []],
    ])
  })

  it('reads StoryGraph', () => {
    const [row] = readHistory('Title,Authors,ISBN/UID,Read Status,Dates Read,Last Date Read,Star Rating,Review\nEmma,Jane Austen,,did-not-finish,"2023/01/02-2023/02/03, 2024/03/04",2024/03/04,3.75,\n')
    expect(row).toMatchObject({ status: 'stopped', rating: 4, readings: [{ startedAt: at('2023-01-02'), finishedAt: at('2023-02-03') }, { finishedAt: at('2024-03-04') }] })
  })

  it('writes a file that adds nothing when it is read again', () => {
    const mine: HistoryBook[] = [
      { ...books[0], title: '=The, "Paper" Garden', status: 'finished', rating: 4, text: 'Two\nlines', collections: ['Best'],
        readings: [{ startedAt: at('2024-01-02'), finishedAt: at('2024-01-05') }, { stoppedAt: at('2024-06-07') }] },
      { ...books[1], status: 'want', readings: [] },
    ]
    const csv = historyCsv(mine)
    expect(csv.split('\r\n')[0]).toContain('Book Id,Title,Author')
    expect(planHistory(readHistory(csv), mine).changes).toEqual([])
    const empty = mine.map(({ id, title, authors }) => ({ id, title, authors }))
    expect(planHistory(readHistory(csv), empty).changes.map((c) => [c.status, c.review, c.readings])).toEqual([
      ['finished', { rating: 4, text: 'Two\nlines' }, mine[0].readings], ['want', undefined, []]])
  })
})
