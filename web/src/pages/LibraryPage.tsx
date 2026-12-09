import { useEffect, useRef, useState, type CSSProperties, type ReactNode } from 'react'
import { api, detailHref, readerHref, type BookList, type CollectionSummary, type Decades, type Home, type ShelfStatus } from '../api'
import { desktop, onCommand, type LocalFolder } from '../platform'
import { coverMax, coverMin } from '../libraryAppearance'
import { BookArt } from '../components/BookArt'
import { coverDate } from '../bookDates'
import { DecadeRow } from '../components/DecadeRow'
import { isDecade, yearsOf, type DecadeOrder } from '../decades'
import styles from './pages.module.css'

const tabs = { all: 'All books', reading: 'Reading', want: 'Want to read', finished: 'Finished', collections: 'Collections' }
const sorts = { recent: 'Recent', title: 'Title', author: 'Author', progress: 'Progress' }
type Tab = keyof typeof tabs
type Sort = keyof typeof sorts
type Filters = {
  tab: Tab; sort: Sort; query: string; collection: string; source: string; format: string; tag: string; series: string
  /** Comics from a decade ('1960', 'undated'), a year in it, and their order (C3.2). */
  decade: string; year: string; order: DecadeOrder
}
const formats = [['', 'Any format'], ['epub', 'EPUB'], ['pdf', 'PDF'], ['comics', 'All comics'], ['cbz', 'CBZ'],
  ['cbr', 'CBR'], ['cb7', 'CB7'], ['cbt', 'CBT'], ['images', 'Image folder']]

function readFilters(): Filters {
  const query = new URLSearchParams(location.search)
  const tab = query.get('shelf') ?? 'all'
  const sort = query.get('sort') ?? 'recent'
  const decade = isDecade(query.get('decade') ?? '') ? query.get('decade') ?? '' : ''
  const year = query.get('year') ?? ''
  return {
    tab: Object.hasOwn(tabs, tab) ? tab as Tab : 'all',
    sort: Object.hasOwn(sorts, sort) ? sort as Sort : 'recent',
    query: query.get('q') ?? '',
    collection: tab === 'collections' ? query.get('collection') ?? '' : '',
    source: query.get('source') ?? '',
    format: formats.some(([id]) => id === query.get('format')) ? query.get('format') ?? '' : '',
    tag: query.get('tag') ?? '',
    series: query.get('series') ?? '',
    decade,
    year: decade !== 'undated' && decade && yearsOf(decade).includes(year) ? year : '',
    order: query.get('order') === 'grouped' ? 'grouped' : 'published',
  }
}

function rememberLibrary(href: string) {
  try { sessionStorage.setItem('monterrey.shelf', href) } catch { /* storage may be blocked */ }
}

function filterParams(filters: Filters, folder: string) {
  const query = new URLSearchParams()
  if (folder) query.set('folder', folder)
  if (filters.tab !== 'all') query.set('shelf', filters.tab)
  if (filters.sort !== 'recent') query.set('sort', filters.sort)
  if (filters.query) query.set('q', filters.query)
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.source) query.set('source', filters.source)
  if (desktop) for (const field of ['format', 'tag', 'series'] as const) {
    if (filters[field]) query.set(field, filters[field])
  }
  if (filters.decade) query.set('decade', filters.decade)
  if (filters.decade && filters.year) query.set('year', filters.year)
  if (filters.decade && filters.decade !== 'undated' && filters.order === 'grouped') query.set('order', 'grouped')
  return query
}

function writeFilters(filters: Filters, folder: string) {
  const query = filterParams(filters, folder)
  const href = query.size ? `/?${query}` : '/'
  history.replaceState(history.state, '', href)
  rememberLibrary(href)
}

/** The shelf's scope: folder, shelf, collection, source and the desktop's catalog filters. */
function scopeParams(filters: Filters, folder: string, query = new URLSearchParams()) {
  if (folder) query.set('folder', folder)
  if (filters.tab !== 'all' && filters.tab !== 'collections') query.set('status', filters.tab satisfies ShelfStatus)
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.source) query.set('source', filters.source)
  if (desktop) for (const field of ['format', 'tag', 'series'] as const) {
    if (filters[field].trim()) query.set(field, filters[field].trim())
  }
  return query
}

function decadesPath(filters: Filters, folder: string) {
  const query = scopeParams(filters, folder)
  return `/api/books/decades${query.size ? `?${query}` : ''}`
}

function shelfPath(filters: Filters, folder: string) {
  const sort = !filters.decade ? filters.sort : filters.decade === 'undated' ? 'title' : filters.order
  const query = scopeParams(filters, folder, new URLSearchParams({ sort, limit: '32' }))
  if (filters.decade) query.set('decade', filters.decade)
  if (filters.decade && filters.year) query.set('year', filters.year)
  if (filters.query.trim()) {
    query.set('q', filters.query.trim())
    if (!desktop) query.set('text', '1')
  }
  return `/api/books?${query}`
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
export function LibraryPage({ headerActions, emptyLibrary, sources, folder = '', localFolders, onFolderChange, coverWidth, setCoverWidth }: {
  headerActions: ReactNode
  emptyLibrary?: ReactNode
  sources?: Source[]
  folder?: string
  localFolders?: LocalFolder[]
  onFolderChange?: (folder: string) => void
  coverWidth: number
  setCoverWidth: (width: number) => void
}) {
  const [filters, setFilters] = useState(() => {
    const read = readFilters()
    return sources?.some((s) => s.value === read.source) ? read : { ...read, source: '' }
  })
  const [search, setSearch] = useState(() => Boolean(readFilters().query))
  const [home, setHome] = useState<Home>()
  const [facets, setFacets] = useState<{ series: string[]; tags: string[] }>({ series: [], tags: [] })
  const [saved, setSaved] = useState<Record<string, string>>({})
  const [selectedSearch, selectSearch] = useState('')
  const [searchName, setSearchName] = useState('')
  const [catalogError, setCatalogError] = useState('')
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const [revision, setRevision] = useState(0)
  const [shelf, setShelf] = useState<{ key: string; data: BookList }>()
  const [failure, setFailure] = useState<{ key: string; message: string }>()
  const [moreKey, setMoreKey] = useState<string>()
  const [decades, setDecades] = useState<{ path: string; data: Decades }>()
  const continueLink = useRef<HTMLAnchorElement>(null)
  const offeredContinue = useRef(false)
  const activeFolder = localFolders?.find(({ id }) => id === folder)
  const collectionIndex = filters.tab === 'collections' && !filters.collection && !filters.query.trim()
  const base = shelfPath(filters, folder)
  const scope = folder ? `?${new URLSearchParams({ folder })}` : ''
  const key = `${collectionIndex ? 'collections' : base}#${revision}`
  const data = shelf?.key === key ? shelf.data : undefined
  const error = failure?.key === key ? failure.message : undefined

  function update(change: Partial<Filters>) {
    const next = { ...filters, ...change }
    setFilters(next)
    writeFilters(next, folder)
  }

  useEffect(() => { rememberLibrary(location.pathname + location.search) }, [])

  useEffect(() => {
    if (!desktop) return
    const controller = new AbortController()
    api<typeof facets>('GET', '/api/local/catalog/facets', undefined, { signal: controller.signal }).then(setFacets).catch(() => {})
    api<typeof saved>('GET', '/api/local/catalog/searches', undefined, { signal: controller.signal }).then(setSaved).catch(() => {})
    return () => controller.abort()
  }, [revision])

  async function saveSearch(name: string, query: string | null) {
    setCatalogError('')
    try {
      await api('PUT', '/api/local/catalog/searches', { name, query })
      setSaved(await api<typeof saved>('GET', '/api/local/catalog/searches'))
      setSearchName('')
      if (query === null) selectSearch('')
    } catch (error) { setCatalogError((error as Error).message) }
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
    api<Home>('GET', `/api/home${scope}`, undefined, { signal: signal.signal })
      .then(setHome)
      .catch(() => {})
    return () => signal.abort()
  }, [revision, scope])

  useEffect(() => {
    const controller = new AbortController()
    const options = { signal: controller.signal }
    async function load() {
      try {
        if (collectionIndex) {
          const result = await api<CollectionSummary[]>('GET', `/api/collections${scope}`, undefined, options)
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
  }, [base, key, collectionIndex, filters.query, scope])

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

  const decadeScope = decadesPath(filters, folder)
  useEffect(() => {
    const controller = new AbortController()
    api<Decades>('GET', decadeScope, undefined, { signal: controller.signal })
      .then((data) => setDecades({ path: decadeScope, data }))
      .catch(() => {})
    return () => controller.abort()
  }, [decadeScope, revision])
  const decadeCounts = decades?.path === decadeScope ? decades.data : undefined
  const grouped = Boolean(filters.decade && filters.decade !== 'undated' && filters.order === 'grouped')

  const resume = home?.continueReading
  const isSearching = Boolean(filters.query.trim())
  const continueId = resume?.book.id
  useEffect(() => {
    if (!folder || !continueId || isSearching || offeredContinue.current) return
    offeredContinue.current = true
    const active = document.activeElement
    // Enter resumes the book immediately after landing, but don't steal
    // focus if the user has already started using other library controls.
    if (!active || active === document.body || active === document.documentElement) {
      continueLink.current?.focus({ preventScroll: true })
    }
  }, [folder, continueId, isSearching])

  const emptyText = isSearching ? 'No books match your search.' :
    filters.tab === 'reading' ? 'Books you start reading appear here.' :
    filters.tab === 'want' ? 'Mark a book as Want to read to add it here.' :
    filters.tab === 'finished' ? 'Finished books appear here.' :
    folder ? 'There are no readable books in this folder yet.' : 'There are no books on this shelf.'

  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title" dir="auto">{activeFolder?.name ?? (folder ? 'Library folder' : 'Library')}</h1>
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
    {onFolderChange && (folder || Boolean(localFolders?.length)) && <div className={styles.folderControl}>
      <label>
        <span>Browse library</span>
        <select value={folder} className={styles.shelfSort} onChange={(e) => onFolderChange(e.target.value)}>
          <option value="">All books</option>
          {folder && !activeFolder && <option value={folder}>This folder</option>}
          {localFolders?.map(({ id, name, path }) => <option key={id} value={id} title={path}>{name}</option>)}
        </select>
      </label>
    </div>}
    {search && <input
      className={styles.searchField} type="search" aria-label="Search books"
      placeholder={desktop ? 'Title, author or series' : 'Title, author, series or book text'} autoFocus value={filters.query}
      onChange={(e) => update({ query: e.target.value })}
    />}
    {desktop && <details className={styles.catalogFilters}>
      <summary>Catalog filters and saved searches</summary>
      <div className={styles.catalogTools}>
        <label>Format<select value={filters.format} onChange={(e) => update({ format: e.target.value })}>
          {formats.map(([id, label]) => <option key={id} value={id}>{label}</option>)}
        </select></label>
        <label>Tag<input list="catalog-tags" placeholder="Any tag" value={filters.tag} onChange={(e) => update({ tag: e.target.value })} />
          <datalist id="catalog-tags">{facets.tags.map((tag) => <option key={tag}>{tag}</option>)}</datalist></label>
        <label>Series<input list="catalog-series" placeholder="Any series" value={filters.series} onChange={(e) => update({ series: e.target.value })} />
          <datalist id="catalog-series">{facets.series.map((series) => <option key={series}>{series}</option>)}</datalist></label>
        <button className={styles.secondaryButton} type="button" onClick={() => update({ tag: '', series: '', format: '' })}>Clear filters</button>
      </div>
      <div className={styles.catalogTools}>
        <label>Saved searches<select value={selectedSearch} onChange={(e) => selectSearch(e.target.value)}>
          <option value="">Choose saved search</option>
          {Object.keys(saved).map((name) => <option key={name}>{name}</option>)}
        </select></label>
        <button className={styles.secondaryButton} type="button" disabled={!selectedSearch}
          onClick={() => location.assign(`/?${new URLSearchParams(saved[selectedSearch])}`)}>Open saved search</button>
        <button className={styles.secondaryButton} type="button" disabled={!selectedSearch}
          onClick={() => { void saveSearch(selectedSearch, null) }}>Forget saved search</button>
      </div>
      <form className={styles.catalogTools} onSubmit={(event) => {
        event.preventDefault()
        if (searchName.trim()) void saveSearch(searchName.trim(), filterParams(filters, folder).toString())
      }}>
        <label>Search name<input value={searchName} maxLength={80} onChange={(e) => setSearchName(e.target.value)} /></label>
        <button className={styles.secondaryButton} type="submit" disabled={!searchName.trim()}>Save current search</button>
      </form>
      {catalogError && <p role="alert">{catalogError}</p>}
    </details>}
    <nav className={styles.shelfTabs} aria-label="Shelves">
      {(Object.keys(tabs) as Tab[]).map((tab) => <button
        type="button" key={tab} aria-pressed={filters.tab === tab}
        onClick={() => {
          update({ tab, collection: '', ...(tab === 'collections' ? { query: '' } : {}) })
          if (tab === 'collections') setSearch(false)
        }}
      >{tabs[tab]}</button>)}
    </nav>

    {decadeCounts && (decadeCounts.decades.length > 0 || filters.decade) && !collectionIndex && !isSearching &&
      <DecadeRow decades={decadeCounts} decade={filters.decade} year={filters.year} order={filters.order}
        onChange={(change) => update(change)} />}

    {resume && !isSearching && !filters.decade && (
      <a ref={continueLink} className={styles.continueCard} aria-label={`Continue reading ${resume.book.title}`}
        href={readerHref(resume.book.id)}>
        <BookArt book={resume.book} size="card" />
        <div className={styles.continueText}>
          <span className={`t-eyebrow ${styles.accent}`}>{folder ? 'Continue' : 'Continue reading'}</span>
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
        filters.collection ? filters.collection : isSearching ? 'Search results' :
        filters.decade === 'undated' ? 'Undated comics' : filters.decade ? `${filters.year || `${filters.decade}s`} comics` : 'On your shelf'}</h2>
      <div className={styles.shelfTools}>
        {(desktop || !isSearching) && <label className={styles.coverSize} title="Cover size">
          <BookIcon size={12} />
          <input type="range" min={coverMin} max={coverMax} step={5} value={coverWidth} aria-label="Cover size"
            aria-valuetext={`${Math.round((coverWidth - coverMin) / (coverMax - coverMin) * 100)}%`}
            onChange={(e) => setCoverWidth(Number(e.target.value))} />
          <BookIcon size={20} />
        </label>}
        {!collectionIndex && sources && sources.length > 1 && <select className={styles.shelfSort}
          aria-label="Show books from" value={filters.source} onChange={(e) => update({ source: e.target.value })}>
          {sources.map((s) => <option key={s.value} value={s.value}>{s.label}</option>)}
        </select>}
        {!collectionIndex && !filters.decade && <select className={styles.shelfSort} aria-label="Sort shelf" value={filters.sort}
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
        {!desktop && isSearching ? <ul className={styles.textSearchResults}>
          {data.items.map((book) => <li key={book.id}>
            <a className="t-card-title" href={detailHref(book.id)}>{book.title}</a>
            {(book.authors.length > 0 || book.month) && <p className="t-caption">
              {[book.authors.join(', '), book.month ? coverDate(book) : ''].filter(Boolean).join(' · ')}</p>}
            {book.textMatches?.length ? <ul>
              {book.textMatches.map(({ snippet, locator }, i) => <li key={i}>
                <a href={readerHref(book.id, { locator })}>
                  {book.format === 'pdf' && <span className="t-caption">Page {locator.locations?.position} · </span>}
                  {snippet.before}<mark>{snippet.highlight}</mark>{snippet.after}
                </a>
              </li>)}
            </ul> : null}
          </li>)}
        </ul> : <ul className={styles.grid} style={{ '--cover-w': `${coverWidth}px` } as CSSProperties}>
          {data.items.flatMap((book, i) => [
            ...(grouped && (i === 0 || data.items[i - 1]?.series !== book.series) ? [
              <li key={`series:${book.series ?? ''}:${i}`} className={styles.gridGroup}>
                <h3 className="t-card-title" dir="auto">{book.series || 'Other comics'}</h3>
              </li>] : []),
            <li key={book.id} className={styles.gridItem}>
              <a href={detailHref(book.id)} aria-label={`Details for ${book.title}`}
                title={[book.title, book.month ? coverDate(book) : ''].filter(Boolean).join(' · ')}>
                <BookArt book={book} size="grid" />
              </a>
              {book.state.totalProgression > 0 && <div className={styles.shelfTrack}
                role="progressbar" aria-label={`Progress in ${book.title}`}
                aria-valuenow={Math.round(book.state.totalProgression * 100)}>
                <div className={styles.shelfFill} style={{ width: `${book.state.totalProgression * 100}%` }} />
              </div>}
            </li>,
          ])}
        </ul>}
        {data.nextCursor && !error && <div className={styles.shelfStatus}>
          <button type="button" className={styles.secondaryButton}
            disabled={moreKey === key} onClick={loadMore}>
            {moreKey === key ? 'Loading…' : 'Load more books'}
          </button>
        </div>}
      </>
    ) : !folder && emptyLibrary && home?.total === 0 && !isSearching ? emptyLibrary : <p className={styles.shelfStatus}>{emptyText}</p>)}
  </>
}
