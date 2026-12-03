import { useEffect, useState, type CSSProperties, type ReactNode } from 'react'
import { api, detailHref, readerHref, type BookList, type CollectionSummary, type Home, type ShelfStatus } from '../api'
import { onCommand } from '../platform'
import { BookArt } from '../components/BookArt'
import styles from './pages.module.css'

const tabs = { all: 'All books', reading: 'Reading', want: 'Want to read', finished: 'Finished', collections: 'Collections' }
const sorts = { recent: 'Recent', title: 'Title', author: 'Author', progress: 'Progress' }
type Tab = keyof typeof tabs
type Sort = keyof typeof sorts
type Filters = { tab: Tab; sort: Sort; query: string; collection: string; source: string }

function readFilters(): Filters {
  const query = new URLSearchParams(location.search)
  const tab = query.get('shelf') ?? 'all'
  const sort = query.get('sort') ?? 'recent'
  return {
    tab: Object.hasOwn(tabs, tab) ? tab as Tab : 'all',
    sort: Object.hasOwn(sorts, sort) ? sort as Sort : 'recent',
    query: query.get('q') ?? '',
    collection: tab === 'collections' ? query.get('collection') ?? '' : '',
    source: query.get('source') ?? '',
  }
}

function writeFilters(filters: Filters) {
  const query = new URLSearchParams()
  if (filters.tab !== 'all') query.set('shelf', filters.tab)
  if (filters.sort !== 'recent') query.set('sort', filters.sort)
  if (filters.query) query.set('q', filters.query)
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.source) query.set('source', filters.source)
  const href = query.size ? `/?${query}` : '/'
  history.replaceState(history.state, '', href)
  try { sessionStorage.setItem('monterrey.shelf', href) } catch { /* storage may be blocked */ }
}

function shelfPath(filters: Filters) {
  const query = new URLSearchParams({ sort: filters.sort, limit: '32' })
  if (filters.tab !== 'all' && filters.tab !== 'collections') query.set('status', filters.tab satisfies ShelfStatus)
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.query.trim()) query.set('q', filters.query.trim())
  if (filters.source) query.set('source', filters.source)
  return `/api/books?${query}`
}

// Shelf cover size (the slider beside Sort): a cover width in px. The grid fits as
// many columns as the width allows. Remembered per browser.
const coverMin = 90
const coverMax = 280
const coverKey = 'monterrey.coverWidth'

function useCoverWidth() {
  const [width, setWidth] = useState(() => {
    try {
      const saved = Number(localStorage.getItem(coverKey))
      if (saved >= coverMin && saved <= coverMax) return saved
    } catch { /* storage may be blocked */ }
    return window.innerWidth <= 600 ? 100 : 150
  })
  const change = (next: number) => {
    setWidth(next)
    try { localStorage.setItem(coverKey, String(next)) } catch { /* optional */ }
  }
  return [width, change] as const
}

function BookIcon({ size }: { size: number }) {
  return <svg width={size} height={size} viewBox="0 0 16 16" aria-hidden="true">
    <rect x="3" y="1.5" width="10" height="13" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.5" />
    <line x1="5.5" y1="1.5" x2="5.5" y2="14.5" stroke="currentColor" strokeWidth="1.5" />
  </svg>
}

export type Source = { value: string; label: string }

/**
 * `emptyLibrary` replaces the shelves when there are no books at all (Monterrey Desktop's welcome).
 * `sources` adds a filter by where books are (Monterrey Desktop signed in to a server).
 */
export function LibraryPage({ headerActions, emptyLibrary, sources }: {
  headerActions: ReactNode
  emptyLibrary?: ReactNode
  sources?: Source[]
}) {
  const [filters, setFilters] = useState(() => {
    const read = readFilters()
    return sources?.some((s) => s.value === read.source) ? read : { ...read, source: '' }
  })
  const [coverWidth, setCoverWidth] = useCoverWidth()
  const [search, setSearch] = useState(() => Boolean(readFilters().query))
  const [home, setHome] = useState<Home>()
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const [revision, setRevision] = useState(0)
  const [shelf, setShelf] = useState<{ key: string; data: BookList }>()
  const [failure, setFailure] = useState<{ key: string; message: string }>()
  const [moreKey, setMoreKey] = useState<string>()
  const collectionIndex = filters.tab === 'collections' && !filters.collection
  const base = shelfPath(filters)
  const key = `${collectionIndex ? 'collections' : base}#${revision}`
  const data = shelf?.key === key ? shelf.data : undefined
  const error = failure?.key === key ? failure.message : undefined

  function update(change: Partial<Filters>) {
    const next = { ...filters, ...change }
    setFilters(next)
    writeFilters(next)
  }

  useEffect(() => {
    const refresh = (event: Event) => {
      if (event.type === 'focus' || (event as PageTransitionEvent).persisted) setRevision((n) => n + 1)
    }
    const changed = () => setRevision((n) => n + 1)
    window.addEventListener('focus', refresh)
    window.addEventListener('pageshow', refresh)
    window.addEventListener('monterrey:library-changed', changed)
    return () => {
      window.removeEventListener('focus', refresh)
      window.removeEventListener('pageshow', refresh)
      window.removeEventListener('monterrey:library-changed', changed)
    }
  }, [])

  // Edit ▸ Find in Monterrey Desktop opens the library search.
  useEffect(() => onCommand('find', () => {
    setSearch(true)
    requestAnimationFrame(() => document.querySelector<HTMLInputElement>('input[type="search"]')?.focus())
  }), [])

  useEffect(() => {
    const signal = new AbortController()
    api<Home>('GET', '/api/home', undefined, { signal: signal.signal })
      .then(setHome)
      .catch(() => {})
    return () => signal.abort()
  }, [revision])

  useEffect(() => {
    const controller = new AbortController()
    const options = { signal: controller.signal }
    async function load() {
      try {
        if (collectionIndex) {
          const result = await api<CollectionSummary[]>('GET', '/api/collections', undefined, options)
          if (controller.signal.aborted) return
          setCollections(result)
          setShelf({ key, data: { items: [], total: 0, nextCursor: '' } })
        } else {
          const result = await api<BookList>('GET', base, undefined, options)
          if (!controller.signal.aborted) setShelf({ key, data: result })
        }
      } catch (e) {
        if (!controller.signal.aborted) setFailure({ key, message: (e as Error).message })
      }
    }
    const timer = window.setTimeout(() => { void load() }, filters.query ? 180 : 0)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [base, key, collectionIndex, filters.query])

  async function loadMore() {
    if (!data?.nextCursor || moreKey === key) return
    setMoreKey(key)
    setFailure(undefined)
    try {
      const next = await api<BookList>('GET', `${base}&cursor=${encodeURIComponent(data.nextCursor)}`)
      setShelf((previous) => {
        if (previous?.key !== key) return previous
        const seen = new Set(previous.data.items.map((book) => book.id))
        return { key, data: { ...next, items: [...previous.data.items, ...next.items.filter((book) => !seen.has(book.id))] } }
      })
    } catch (e) {
      setFailure({ key, message: (e as Error).message })
    } finally {
      setMoreKey((current) => current === key ? undefined : current)
    }
  }

  const resume = home?.continueReading
  const isSearching = Boolean(filters.query.trim())
  const emptyText = isSearching ? 'No books match your search.' :
    filters.tab === 'reading' ? 'Books you start reading appear here.' :
    filters.tab === 'want' ? 'Mark a book as Want to read to add it here.' :
    filters.tab === 'finished' ? 'Finished books appear here.' :
    'There are no books on this shelf.'

  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title">Library</h1>
      <nav className={styles.headerActions} aria-label="Library controls">
        <button type="button" className={styles.circleButton} aria-label={search ? 'Close search' : 'Search library'}
          aria-expanded={search} onClick={() => {
            setSearch(!search)
            if (search) update({ query: '' })
            else if (collectionIndex) update({ tab: 'all' })
          }}>
          {search ? '×' : <span className={styles.searchGlyph} aria-hidden="true" />}
        </button>
        {headerActions}
      </nav>
    </header>
    {search && <input
      className={styles.searchField} type="search" aria-label="Search books"
      placeholder="Title, author or series" autoFocus value={filters.query}
      onChange={(e) => update({ query: e.target.value })}
    />}
    <nav className={styles.shelfTabs} aria-label="Shelves">
      {(Object.keys(tabs) as Tab[]).map((tab) => <button
        type="button" key={tab} aria-pressed={filters.tab === tab}
        onClick={() => {
          update({ tab, collection: '', ...(tab === 'collections' ? { query: '' } : {}) })
          if (tab === 'collections') setSearch(false)
        }}
      >{tabs[tab]}</button>)}
    </nav>

    {resume && !isSearching && (
      <a className={styles.continueCard} aria-label={`Continue reading ${resume.book.title}`} href={readerHref(resume.book.id)}>
        <BookArt book={resume.book} size="card" />
        <div className={styles.continueText}>
          <span className={`t-eyebrow ${styles.accent}`}>Continue reading</span>
          <span className="t-card-title">{resume.book.title}</span>
          <span className={`t-body ${styles.secondary}`}>
            {[resume.chapter, resume.minutesLeftInChapter ? `${resume.minutesLeftInChapter} min left in chapter` : '']
              .filter(Boolean).join(' · ')}
          </span>
          <div className={styles.progressRow}>
            <div className={styles.track} aria-hidden="true">
              <div className={styles.fill} style={{ width: `${resume.book.state.totalProgression * 100}%` }} />
            </div>
            <span className={`t-status ${styles.secondary}`}>{Math.round(resume.book.state.totalProgression * 100)}%</span>
          </div>
        </div>
      </a>
    )}

    <div className={styles.shelfHeader}>
      <h2 className="t-section-title">{collectionIndex ? 'Your collections' :
        filters.collection ? filters.collection : isSearching ? 'Search results' : 'On your shelf'}</h2>
      <div className={styles.shelfTools}>
        <label className={styles.coverSize} title="Cover size">
          <BookIcon size={12} />
          <input type="range" min={coverMin} max={coverMax} step={5} value={coverWidth} aria-label="Cover size"
            aria-valuetext={`${Math.round((coverWidth - coverMin) / (coverMax - coverMin) * 100)}%`}
            onChange={(e) => setCoverWidth(Number(e.target.value))} />
          <BookIcon size={20} />
        </label>
        {!collectionIndex && sources && sources.length > 1 && <select className={styles.shelfSort}
          aria-label="Show books from" value={filters.source} onChange={(e) => update({ source: e.target.value })}>
          {sources.map((s) => <option key={s.value} value={s.value}>{s.label}</option>)}
        </select>}
        {!collectionIndex && <select className={styles.shelfSort} aria-label="Sort shelf" value={filters.sort}
          onChange={(e) => update({ sort: e.target.value as Sort })}>
          {(Object.keys(sorts) as Sort[]).map((sort) => <option key={sort} value={sort}>{sorts[sort]}</option>)}
        </select>}
      </div>
    </div>
    {filters.collection && <button type="button" className={styles.linkButton} onClick={() => update({ collection: '' })}>
      All collections
    </button>}
    {error && <div className={styles.shelfStatus} role="alert">
      <p className={styles.error}>{error}</p>
      <button type="button" className={styles.secondaryButton}
        onClick={data?.nextCursor ? loadMore : () => setRevision((n) => n + 1)}>Retry</button>
    </div>}
    {!data && !error && <p className={styles.shelfStatus} role="status">Loading…</p>}
    {data && collectionIndex && (collections.length > 0 ? (
      <ul className={styles.collectionList}>
        {collections.map(({ name, books }) => <li key={name}>
          <button type="button" onClick={() => update({ collection: name })}>
            <span>{name}</span><span>{books} {books === 1 ? 'book' : 'books'}</span>
          </button>
        </li>)}
      </ul>
    ) : <p className={styles.shelfStatus}>Add a book to a collection from Book Detail.</p>)}
    {data && !collectionIndex && (data.items.length > 0 ? (
      <>
        <ul className={styles.grid} style={{ '--cover-w': `${coverWidth}px` } as CSSProperties}>
          {data.items.map((book) => (
            <li key={book.id} className={styles.gridItem}>
              <a href={detailHref(book.id)} aria-label={`Details for ${book.title}`} title={book.title}>
                <BookArt book={book} size="grid" />
              </a>
              {book.state.totalProgression > 0 && <div className={styles.shelfTrack}
                role="progressbar" aria-label={`Progress in ${book.title}`}
                aria-valuenow={Math.round(book.state.totalProgression * 100)}>
                <div className={styles.shelfFill} style={{ width: `${book.state.totalProgression * 100}%` }} />
              </div>}
            </li>
          ))}
        </ul>
        {data.nextCursor && !error && <div className={styles.shelfStatus}>
          <button type="button" className={styles.secondaryButton}
            disabled={moreKey === key} onClick={loadMore}>
            {moreKey === key ? 'Loading…' : 'Load more books'}
          </button>
        </div>}
      </>
    ) : emptyLibrary && home?.total === 0 && !isSearching ? emptyLibrary : <p className={styles.shelfStatus}>{emptyText}</p>)}
  </>
}
