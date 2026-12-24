import { Fragment, useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { api, bookPath, openedIn, readerHref, seriesHref, type BookDetail, type BookState, type CollectionSummary, type ShelfStatus } from '../api'
import { useMay } from '../access'
import { PrivateBookAction } from '../components/PrivateShelves'
import { BookArt } from '../components/BookArt'
import { ContentsList } from '../components/ContentsList'
import { coverDate } from '../bookDates'
import { pageLabels } from '../reader/printedPages'
import { placeBook } from '../reader/readingPlace'
import { creditRows } from './credits'
import styles from './pages.module.css'
import { AddTo } from '../components/AddTo'
import { BookDiary } from '../components/BookDiary'
import { KoreaderPlace } from '../components/KoreaderPlace'
import { SendToKindle } from '../components/SendToKindle'
import { termHref, type Term } from '../filters'
import extra from './library.module.css'

const labels: Record<ShelfStatus, string> = {
  reading: 'Reading',
  want: 'Want to read',
  finished: 'Finished',
  stopped: 'Stopped reading',
}

function remaining(minutes: number) {
  if (minutes < 60) return `${minutes} min`
  const hours = Math.floor(minutes / 60)
  return minutes % 60 ? `${hours}h ${minutes % 60}m` : `${hours}h`
}

/** `actions` adds buttons beside Read (Monterrey Desktop: Download). */
export function BookDetailPage({ book: original, back, actions, localActions, kavita, notice: told = '' }: {
  book: BookDetail; back: string; actions?: ReactNode; localActions?: ReactNode
  /** The place in the Kavita it came from (Monterrey Desktop, B13.8). */
  kavita?: ReactNode
  /** What was just done to the book, to say so. */
  notice?: string
}) {
  const may = useMay()
  const [stateOverride, setStateOverride] = useState<BookState>()
  const book = stateOverride ? { ...original, state: stateOverride } : original
  // Who made a comic (B8.13); a book's publisher stays in its own place.
  const credits = isComic(book.format) ? creditRows(book.credits, book.publisher) : []
  // What a book is about; a comic's credits have it already.
  const about: Term[] = isComic(book.format) ? (book.tags ?? []).map((name) => ({ role: 'tag', name })) : [
    ...(book.credits?.genres ?? []).map((name) => ({ role: 'genre' as const, name })),
    // A tag written into the file is one of its subjects too (B17.7).
    ...(book.credits?.tags ?? book.tags ?? []).filter((name) => !book.credits?.genres?.some((g) => g.toLowerCase() === name.toLowerCase()))
      .map((name) => ({ role: 'tag' as const, name })),
    ...(book.publisher ? [{ role: 'publisher' as const, name: book.publisher }] : []),
  ]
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
  const [notice, setNotice] = useState(told)
  const [listing, setListing] = useState(false)
  const [diary, setDiary] = useState(0)
  const [collection, setCollection] = useState('')
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const order = openedIn()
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
      setDiary((n) => n + 1)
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
          <button type="button" onClick={() => setListing(true)}>Add to a reading list…</button>
          {(!book.desktop || book.desktop.server) && <PrivateBookAction books={[book.id]} done={setNotice} />}
          <p className="t-caption">{[book.file.source ?? book.file.name, book.file.library].filter(Boolean).join(' · ')}
            {book.file.source && <> · Read as an EPUB{!window.__MONTERREY_DESKTOP__ && may.download && <>. <a href={`/api/books/${encodeURIComponent(book.id)}/file?as=original`} download>Original file</a></>}</>}</p>
          {localActions}
        </div>
      </details>
    </nav>

    <section className={styles.bookHero}>
      <BookArt book={book} size="hero" />
      <div className={styles.bookInfo}>
        {book.seriesId && <p className="t-meta"><a className={styles.seriesLink} href={seriesHref(book.seriesId)}>{book.series}</a></p>}
        <h1 ref={heading} tabIndex={-1} className="t-detail-title">{book.title}</h1>
        {book.subtitle && <p className={`t-subtitle ${styles.secondary}`}>{book.subtitle}</p>}
        <p className={`t-meta ${styles.secondary}`}>
          <TermLinks terms={book.authors.map((name) => ({ role: 'person', name }))} />
          {book.authors.length > 0 && coverDate(book) && ' · '}{coverDate(book)}</p>
        {!!about.length && <p className={`t-meta ${styles.secondary}`}><TermLinks terms={about} separator=" · " /></p>}
        <dl className={styles.bookStats}>
          <div><dt>Pages</dt><dd>{book.pdfLocked ? 'Locked' : book.pageCount.toLocaleString()}</dd></div>
          {!book.pdfLocked && (book.format !== 'epub' || book.layout === 'fixed') &&
            <div><dt>Left</dt><dd>{pagesLeft(book)} pages</dd></div>}
          {book.format === 'epub' && book.layout !== 'fixed' &&
            <div><dt>Time left</dt><dd>{remaining(book.minutesLeft)}</dd></div>}
          {(book.format === 'epub' || book.format === 'pdf') && <div><dt>Highlights</dt><dd>{book.highlights}</dd></div>}
        </dl>
        {book.readingUnavailable ? <p className={`t-body ${styles.secondary}`}>{book.readingUnavailable}</p>
          : <div className={styles.detailButtons}>
          <a className={styles.primary} href={readerHref(book.id, { restart: isFinished, order })}
            aria-label={`${readingLabel} — ${book.title}`}>{readingLabel}</a>
          {book.format === 'epub' && <a className={styles.secondaryButton}
            href={readerHref(book.id, { notes: true, order })}>Notes</a>}
          {actions}
        </div>}
        {!book.readingUnavailable && <KoreaderPlace book={book.id} order={order} />}
        {(book.format === 'epub' || book.format === 'pdf') && book.desktop?.server !== false && <SendToKindle book={book.id} />}
        {kavita}
        {error && <p className={styles.error} role="alert">{error}</p>}
        {notice && <p className={`t-body ${styles.secondary}`} role="status">{notice}</p>}
      </div>
    </section>
    {listing && <AddTo kind="list" books={[book.id]} close={() => setListing(false)} done={(message) => { setListing(false); setNotice(message) }} />}

    {book.description && <section className={styles.bookDescription} aria-label="Description">
      <p ref={description} className={`t-description ${expanded ? '' : styles.clamped}`}>{book.description}</p>
      {(clipped || expanded) && <button type="button" className={styles.linkButton}
        aria-expanded={expanded} onClick={() => setExpanded(!expanded)}>{expanded ? 'Less' : 'More'}</button>}
    </section>}
    {credits.length > 0 && <section className={styles.detailCredits} aria-labelledby="book-credits">
      <h2 id="book-credits" className={`t-eyebrow ${styles.tertiary}`}>Who made it</h2>
      <dl>{credits.map((row) => <div key={row.label}><dt>{row.label}</dt><dd>{row.role ? <TermLinks terms={row.values.map((name) => ({ role: row.role!, name }))} /> : row.values.join(', ')}</dd></div>)}</dl>
      {book.credits?.web && <p className="t-caption"><a href={book.credits.web} target="_blank" rel="noreferrer noopener">More about this comic</a></p>}
    </section>}
    <BookDiary book={book.id} revision={diary} />
    {!!book.contents?.length && <section className={styles.detailContents} aria-labelledby="book-contents">
      <h2 id="book-contents" className={`t-eyebrow ${styles.tertiary}`}>Contents</h2>
      <ContentsList chapters={book.contents} book={placeBook(book)}
        printed={(page) => pageLabels(book.pageLabels, book.pageCount)[page - 1]}
        render={(chapter) => book.readingUnavailable ? chapter.title
          : <a href={readerHref(book.id, { chapter, order })}>{chapter.title}</a>} />
    </section>}
  </article>
}

/** Names that lead to everything else with them (B10.5). */
function TermLinks({ terms, separator = ', ' }: { terms: Term[]; separator?: string }) {
  return terms.map(({ role, name }, i) => <Fragment key={`${role}:${name}`}>
    {i > 0 && separator}<a className={extra.termLink} href={termHref(role, name)}>{name}</a></Fragment>)
}

/** Comics and PDFs show pages left instead of a time. */
function pagesLeft(book: BookDetail) {
  const position = book.state.locator?.locations?.position
  const read = position ?? Math.round(book.state.totalProgression * book.pageCount)
  return Math.max(0, book.pageCount - read).toLocaleString()
}

function isComic(format: string) {
  return ['cbz', 'cbr', 'cb7', 'cbt', 'images'].includes(format)
}
