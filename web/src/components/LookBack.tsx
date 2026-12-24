import { useEffect, useState } from 'react'
import { api } from '../api'
import { lookBack, type PastNote } from '../reader/lookBack'
import { noteHref, type NotesBook } from '../reader/notes'
import styles from './lookBack.module.css'

/** Today's handful of past highlights, on the library's home page once the reader asks for them (B7.7). */
export function LookBack() {
  const [notes, setNotes] = useState<PastNote[]>([])
  useEffect(() => {
    const controller = new AbortController()
    api<{ books: NotesBook[] }>('GET', '/api/notes', undefined, { signal: controller.signal })
      .then((list) => setNotes(lookBack(list.books, new Date().toLocaleDateString('sv')))).catch(() => { /* The library is still there without them. */ })
    return () => controller.abort()
  }, [])
  if (!notes.length) return null
  return <section className={styles.lookBack} aria-label="From your highlights">
    <h2 className="t-section-title">From your highlights</h2>
    <ul>
      {notes.map(({ book, entry }) => <li key={`${book.id} ${entry.record.id}`}>
        <a href={noteHref(book, entry.position, entry.record.value.locator)}>
          <q>{entry.quote}</q>
          <span className="t-caption">{[book.title, book.authors.join(', ')].filter(Boolean).join(' · ')}</span>
        </a>
      </li>)}
    </ul>
  </section>
}
