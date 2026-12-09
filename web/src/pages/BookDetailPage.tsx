import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { api, bookPath, readerHref, type BookDetail, type BookState, type CollectionSummary, type ShelfStatus } from '../api'
import { BookArt } from '../components/BookArt'
import { ContentsList } from '../components/ContentsList'
import { coverDate } from '../bookDates'
import styles from './pages.module.css'

const labels: Record<ShelfStatus, string> = {
  reading: 'Reading',
  want: 'Want to read',
  finished: 'Finished',
}

function remaining(minutes: number) {
  if (minutes < 60) return `${minutes} min`
  const hours = Math.floor(minutes / 60)
  return minutes % 60 ? `${hours}h ${minutes % 60}m` : `${hours}h`
}

/** `actions` adds buttons beside Read (Monterrey Desktop: Download). */
export function BookDetailPage({ book: original, back, actions, localActions }: {
  book: BookDetail; back: string; actions?: ReactNode; localActions?: ReactNode
}) {
  const [stateOverride, setStateOverride] = useState<BookState>()
  const book = stateOverride ? { ...original, state: stateOverride } : original
  const [expanded, setExpanded] = useState(false)
  const [clipped, setClipped] = useState(false)
  const description = useRef<HTMLParagraphElement>(null)
  const heading = useRef<HTMLHeadingElement>(null)
  useEffect(() => {
    if (document.activeElement === document.body) heading.current?.focus({ preventScroll: true })
  }, [])
  useEffect(() => {
    if (expanded || !description.current) return
    const element = description.current
    const measure = () => setClipped(element.scrollHeight > element.clientHeight + 1)
    const observer = new ResizeObserver(measure)
    observer.observe(element)
    measure()
    return () => observer.disconnect()
  }, [expanded, book.description])
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [collection, setCollection] = useState('')
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const isFinished = book.state.status === 'finished'
  const percent = Math.round(book.state.totalProgression * 100)
  const readingLabel = book.pdfLocked ? 'Unlock and read' : isFinished ? 'Read again' :
    percent > 0 || book.state.lastOpenedAt ? `Continue · ${percent}%` : 'Start reading'

  useEffect(() => {
    const controller = new AbortController()
    api<CollectionSummary[]>('GET', '/api/collections', undefined, { signal: controller.signal })
      .then(setCollections).catch(() => {})
    return () => controller.abort()
  }, [])

  async function updateStatus(status: ShelfStatus) {
    setBusy(true)
    setError('')
    setNotice('')
    try {
      const state = await api<BookState>('PUT', `${bookPath(book.id)}/state`, { status })
      setStateOverride(state)
      setNotice(`Marked as ${labels[status]}.`)
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  async function addCollection(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const name = collection.trim()
    if (!name) return
    setBusy(true)
    setError('')
    setNotice('')
    try {
      const result = await api<{ value: { deleted: boolean } }>('PUT', `${bookPath(book.id)}/collection`, {
        name, updatedAt: Date.now(),
      })
      if (result.value.deleted) throw new Error('This book was removed from the collection on another device. Try again.')
      setNotice(`Added to ${name}.`)
      setCollection('')
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  return <article className={styles.bookDetail}>
    <nav className={styles.detailNav} aria-label="Book navigation">
      <a href={back} className={styles.navLink}>‹ Library</a>
      <details className={styles.bookActions}>
        <summary className={styles.circleButton} aria-label="Book actions">•••</summary>
        <div className={styles.bookMenu}>
          {(Object.keys(labels) as ShelfStatus[]).map((status) => <button
            key={status} type="button" disabled={busy || book.state.status === status}
            onClick={() => { void updateStatus(status) }}>
            Mark as {labels[status].toLowerCase()}
          </button>)}
          <form onSubmit={addCollection}>
            <label className={styles.field}>Add to collection
              <input value={collection} onChange={(e) => setCollection(e.target.value)}
                maxLength={80} list="collection-names" placeholder="Collection name" />
            </label>
            <datalist id="collection-names">{collections.map(({ name }) => <option key={name} value={name} />)}</datalist>
            <button type="submit" disabled={busy || !collection.trim()}>Add book</button>
          </form>
          <p className="t-caption">{[book.file.name, book.file.library].filter(Boolean).join(' · ')}</p>
          {localActions}
        </div>
      </details>
    </nav>

    <section className={styles.bookHero}>
      <BookArt book={book} size="hero" />
      <div className={styles.bookInfo}>
        <h1 ref={heading} tabIndex={-1} className="t-detail-title">{book.title}</h1>
        {book.subtitle && <p className={`t-subtitle ${styles.secondary}`}>{book.subtitle}</p>}
        <p className={`t-meta ${styles.secondary}`}>{[book.authors.join(', '), coverDate(book)].filter(Boolean).join(' · ')}</p>
        {!!book.tags?.length && <p className={`t-meta ${styles.secondary}`}>{book.tags.join(' · ')}</p>}
        <dl className={styles.bookStats}>
          <div><dt>Pages</dt><dd>{book.pdfLocked ? 'Locked' : book.pageCount.toLocaleString()}</dd></div>
          {!book.pdfLocked && (book.format !== 'epub' || book.layout === 'fixed') &&
            <div><dt>Left</dt><dd>{pagesLeft(book)} pages</dd></div>}
          {book.format === 'epub' && book.layout !== 'fixed' &&
            <div><dt>Time left</dt><dd>{remaining(book.minutesLeft)}</dd></div>}
          {book.format === 'epub' && <div><dt>Highlights</dt><dd>{book.highlights}</dd></div>}
        </dl>
        {book.readingUnavailable ? <p className={`t-body ${styles.secondary}`}>{book.readingUnavailable}</p>
          : <div className={styles.detailButtons}>
          <a className={styles.primary} href={readerHref(book.id, { restart: isFinished })}
            aria-label={`${readingLabel} — ${book.title}`}>{readingLabel}</a>
          {book.format === 'epub' && <a className={styles.secondaryButton}
            href={readerHref(book.id, { notes: true })}>Notes</a>}
          {actions}
        </div>}
        {error && <p className={styles.error} role="alert">{error}</p>}
        {notice && <p className={`t-body ${styles.secondary}`} role="status">{notice}</p>}
      </div>
    </section>

    {book.description && <section className={styles.bookDescription} aria-label="Description">
      <p ref={description} className={`t-description ${expanded ? '' : styles.clamped}`}>{book.description}</p>
      {(clipped || expanded) && <button type="button" className={styles.linkButton}
        aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>{expanded ? 'Less' : 'More'}</button>}
    </section>}
    {!!book.contents?.length && <section className={styles.detailContents} aria-labelledby="book-contents">
      <h2 id="book-contents" className={`t-eyebrow ${styles.tertiary}`}>Contents</h2>
      <ContentsList chapters={book.contents}
        render={(chapter) => book.readingUnavailable ? chapter.title
          : <a href={readerHref(book.id, { chapter })}>{chapter.title}</a>} />
    </section>}
  </article>
}

/** Comics and PDFs show pages left instead of a time. */
function pagesLeft(book: BookDetail) {
  const position = book.state.locator?.locations?.position
  const read = position ?? Math.round(book.state.totalProgression * book.pageCount)
  return Math.max(0, book.pageCount - read).toLocaleString()
}
