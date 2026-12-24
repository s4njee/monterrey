import { useEffect, useEffectEvent, useRef, useState, type ReactNode } from 'react'
import { LookBack } from '../components/LookBack'
import { useLooksBack } from '../reader/lookBack'
import { api, readerHref, type BookList, type BookSummary, type CollectionSummary, type Decades, type Home, type LibrarySummary, type SeriesList, type SeriesSummary, type ShelfStatus } from '../api'
import { desktop, filterScope, onCommand, type LocalFolder } from '../platform'
import { savedFilters, type SavedFilter } from '../personal'
import { coverMax, coverMin, defaultSort, sortOf, sorts, type Sort } from '../libraryAppearance'
import { BookArt } from '../components/BookArt'
import { SeriesItems, ShelfItems, type Selection } from '../components/ShelfItems'
import { Collections } from '../components/Collections'
import { FilterPanel } from '../components/FilterPanel'
import { HomeShelves } from '../components/HomeShelves'
import { SelectionBar } from '../components/SelectionBar'
import { filterChips, noFilters, readBookFilters, shelfHref, writeBookFilters, type BookFilters } from '../filters'
import { layouts, useShelfView, type ShelfLayout } from '../shelfView'
import { TextMatches } from '../components/TextMatches'
import { parts } from '../desktopParts'
import { DecadeRow } from '../components/DecadeRow'
import { isDecade, yearsOf, type DecadeOrder } from '../decades'
import styles from './pages.module.css'
import extra from './library.module.css'

const tabs = { home: 'Home', all: 'All books', reading: 'Reading', want: 'Want to read', finished: 'Finished', collections: 'Collections',
  unread: 'Not started', stopped: 'Stopped reading' }
/** Shelves chosen in the filters; they have a tab only while they're open. */
const extraTabs = ['unread', 'stopped']
type Tab = keyof typeof tabs
type Filters = {
  tab: Tab; sort: Sort; query: string; collection: string; source: string
  /** 'none' for books in no series, or one series by name, in searches saved by an older Monterrey Desktop. */
  series: string
  /** Who made the books, what they're about and what they are (B10.5). */
  book: BookFilters
  /** 'series' or 'books' while a saved filter or a home shelf chooses it. */
  view: '' | 'series' | 'books'
  /** One library's books (its id), like a library's page in Kavita; '' for every library. */
  library: string
  /** Comics from a decade ('1960', 'undated'), a year in it, and their order (C3.2). */
  decade: string; year: string; order: DecadeOrder
}

function readFilters(): Filters {
  const query = new URLSearchParams(location.search)
  // The bare address is the home page; one with anything else is a shelf.
  const tab = query.get('shelf') ?? (query.size ? 'all' : 'home')
  const decade = isDecade(query.get('decade') ?? '') ? query.get('decade') ?? '' : ''
  const year = query.get('year') ?? ''
  return {
    tab: Object.hasOwn(tabs, tab) ? tab as Tab : 'all',
    sort: sortOf(query.get('sort')) ?? defaultSort(),
    query: query.get('q') ?? '',
    collection: tab === 'collections' ? query.get('collection') ?? '' : '',
    source: query.get('source') ?? '',
    library: /^\d+$/.test(query.get('library') ?? '') ? query.get('library') ?? '' : '',
    book: readBookFilters(query),
    view: query.get('view') === 'series' ? 'series' : query.get('view') === 'books' ? 'books' : '',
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
  if (filters.library) query.set('library', filters.library)
  if (filters.tab !== 'home') query.set('shelf', filters.tab)
  if (filters.view) query.set('view', filters.view)
  if (filters.sort !== defaultSort()) query.set('sort', filters.sort)
  if (filters.query) query.set('q', filters.query)
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.source) query.set('source', filters.source)
  if (filters.series) query.set('series', filters.series)
  writeBookFilters(filters.book, query)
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

/** The shelf's scope: folder, library, shelf, collection, source and the desktop's catalog filters. */
function scopeParams(filters: Filters, folder: string, query = new URLSearchParams()) {
  if (folder) query.set('folder', folder)
  if (filters.library) query.set('library', filters.library)
  if (filters.tab !== 'home' && filters.tab !== 'all' && filters.tab !== 'collections') query.set('status', filters.tab satisfies ShelfStatus | 'unread')
  if (filters.tab === 'collections' && filters.collection) query.set('collection', filters.collection)
  if (filters.source) query.set('source', filters.source)
  if (filters.series) query.set('series', filters.series)
  return writeBookFilters(filters.book, query)
}

/** Adds the search, when there is one. */
function searchParams(filters: Filters, query: URLSearchParams) {
  if (!filters.query.trim()) return
  query.set('q', filters.query.trim())
  if (!desktop) query.set('text', '1')
}

function decadesPath(filters: Filters, folder: string) {
  const query = scopeParams(filters, folder)
  searchParams(filters, query)
  return `/api/books/decades${query.size ? `?${query}` : ''}`
}

/** How many books a shelf starts with, how many more come at a time, and the most asked for at once. */
const firstPage = 32
const nextPage = 96
const mostAtOnce = 500

const withLimit = (path: string, limit: number) => path.replace(/([?&]limit=)\d+/, `$1${limit}`)

/** A shelf read again, with what it had further on, so it keeps its place on the screen (B16.12). */
function readAgain<T extends { id: string }>(fresh: T[], had: T[]) {
  const seen = new Set(fresh.map(({ id }) => id))
  return [...fresh, ...had.slice(mostAtOnce).filter(({ id }) => !seen.has(id))]
}

function shelfPath(filters: Filters, folder: string) {
  const sort = !filters.decade ? filters.sort : filters.decade === 'undated' ? 'title' : filters.order
  const query = scopeParams(filters, folder, new URLSearchParams({ sort, limit: String(firstPage) }))
  if (filters.decade) query.set('decade', filters.decade)
  if (filters.decade && filters.year) query.set('year', filters.year)
  searchParams(filters, query)
  return `/api/books?${query}`
}

function seriesShelfPath(filters: Filters, folder: string) {
  const query = scopeParams(filters, folder, new URLSearchParams({ sort: filters.sort, limit: '48' }))
  searchParams(filters, query)
  return `/api/series?${query}`
}

/** The order a decade's comics are read in, for what comes after one (B10.2). */
function readingOrder(filters: Filters, folder: string) {
  if (!filters.decade || filters.decade === 'undated') return
  const query = scopeParams(filters, folder, new URLSearchParams({ decade: filters.decade, sort: filters.order }))
  query.delete('status')
  if (filters.year) query.set('year', filters.year)
  return String(query)
}

function BookIcon({ size }: { size: number }) {
  return <svg width={size} height={size} viewBox="0 0 16 16" aria-hidden="true">
    <rect x="3" y="1.5" width="10" height="13" rx="1.5" fill="none" stroke="currentColor" strokeWidth="1.5" />
    <line x1="5.5" y1="1.5" x2="5.5" y2="14.5" stroke="currentColor" strokeWidth="1.5" />
  </svg>
}

/** What's on the shelf now as a listing's query, to save as a filter (B10.5). */
function savedQuery(filters: Filters, folder: string) {
  const query = scopeParams(filters, folder, new URLSearchParams({ sort: filters.sort }))
  query.delete('source')
  if (filters.query.trim()) query.set('q', filters.query.trim())
  if (filters.decade) query.set('decade', filters.decade)
  if (filters.decade && filters.year) query.set('year', filters.year)
  return String(query)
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
  const [filtering, setFiltering] = useState(false)
  const [chosen, setChosen] = useState<ReadonlyMap<string, BookSummary>>()
  const [notice, setNotice] = useState('')
  const [collections, setCollections] = useState<CollectionSummary[]>([])
  const [libraries, setLibraries] = useState<LibrarySummary[]>([])
  const [librariesFailed, setLibrariesFailed] = useState(false)
  const [revision, setRevision] = useState(0)
  const [shelf, setShelf] = useState<{ key: string; data: BookList & { series?: SeriesSummary[]; others?: number } }>()
  const shelfNow = useRef(shelf)
  useEffect(() => { shelfNow.current = shelf }, [shelf])
  const [failure, setFailure] = useState<{ key: string; message: string }>()
  const [moreKey, setMoreKey] = useState<string>()
  const [decades, setDecades] = useState<{ path: string; data: Decades }>()
  const looksBack = useLooksBack()
  const continueLink = useRef<HTMLAnchorElement>(null)
  const offeredContinue = useRef(false)
  const [saved, setSaved] = useState<{ id: string; value: SavedFilter }[]>([])
  const activeFilter = saved.find(({ id }) => filterScope(id) === folder)?.value
  const activeFolder = localFolders?.find(({ id }) => id === folder)
  const atHome = filters.tab === 'home' && !folder
  const collectionIndex = filters.tab === 'collections' && !filters.collection && !filters.query.trim()
  const activeLibrary = libraries.find(({ id }) => String(id) === filters.library)
  const [view, setView] = useShelfView(folder ? `folder:${folder}` : filters.library, activeLibrary?.kind ?? activeFolder?.kind)
  // Until the library's kind is known, its shelf isn't asked for: it may be of series.
  const undecided = !desktop && Boolean(filters.library) && !activeLibrary && !librariesFailed
  const canShowSeries = !filters.decade && !collectionIndex && (desktop || !filters.query.trim())
  const showSeries = canShowSeries && (filters.view || view.show) === 'series' && !chosen
  const base = showSeries ? seriesShelfPath(filters, folder) : shelfPath(filters, folder)
  const scope = folder ? `?${new URLSearchParams({ folder })}` : ''
  const key = `${atHome ? 'home' : collectionIndex ? 'collections' : base}#${revision}`
  // The same shelf stays while it's read again, as when the window is come back to.
  const data = shelf && (shelf.key === key || (!collectionIndex && shelf.key.startsWith(`${base}#`))) ? shelf.data : undefined
  const error = failure?.key === key ? failure.message : undefined

  function update(change: Partial<Filters>) {
    // Anything looked for from the home page is looked for on the shelf of all books.
    const next = { ...filters, ...(filters.tab === 'home' ? { tab: 'all' as const } : {}), ...change }
    setFilters(next)
    setNotice('')
    writeFilters(next, folder)
  }

  useEffect(() => { rememberLibrary(location.pathname + location.search) }, [])

  /** Opens a shelf by its address, as from the home page or a saved filter. */
  function open(href: string) {
    history.pushState(null, '', href)
    rememberLibrary(href)
    setFilters(readFilters())
    setSearch(Boolean(readFilters().query))
    setFiltering(false)
    setChosen(undefined)
    setNotice('')
    scrollTo(0, 0)
  }
  // Back and forward between shelves.
  useEffect(() => {
    const back = () => { if (location.pathname === '/') { setFilters(readFilters()); setSearch(Boolean(readFilters().query)) } }
    addEventListener('popstate', back)
    return () => removeEventListener('popstate', back)
  }, [])

  /** Reads the shelf again after something was done to its books. */
  function changed(message: string) {
    setNotice(message)
    setChosen(undefined)
    setRevision((n) => n + 1)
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

  // On the desktop, a saved filter can be opened as a library of its own (B17.10).
  useEffect(() => {
    if (!desktop) return
    const controller = new AbortController()
    savedFilters(controller.signal).then(setSaved).catch(() => {})
    return () => controller.abort()
  }, [revision, filtering])

  // A server's libraries, to pick one (Monterrey Desktop's own catalog has none).
  useEffect(() => {
    if (desktop) return
    const controller = new AbortController()
    api<LibrarySummary[]>('GET', '/api/libraries', undefined, { signal: controller.signal }).then(setLibraries)
      .catch(() => { if (!controller.signal.aborted) setLibrariesFailed(true) })
    return () => controller.abort()
  }, [revision])

  useEffect(() => {
    const signal = new AbortController()
    api<Home>('GET', `/api/home${scope}`, undefined, { signal: signal.signal })
      .then(setHome)
      .catch(() => {})
    return () => signal.abort()
  }, [revision, scope])

  useEffect(() => {
    if (undecided || atHome) return
    const controller = new AbortController()
    const options = { signal: controller.signal }
    const had = shelfNow.current?.key.startsWith(`${base}#`) ? shelfNow.current.data : undefined
    const count = (had?.series ?? had?.items ?? []).length
    const again = count > firstPage ? withLimit(base, Math.min(count, mostAtOnce)) : base
    // What was further on than one answer holds stays as it was.
    const cursor = (next: string) => had && count > mostAtOnce ? had.nextCursor : next
    async function load() {
      try {
        if (collectionIndex) {
          const result = await api<CollectionSummary[]>('GET', `/api/collections${scope}`, undefined, options)
          if (controller.signal.aborted) return
          setCollections(result)
          setShelf({ key, data: { items: [], total: 0, nextCursor: '' } })
        } else if (showSeries) {
          const { items, ...rest } = await api<SeriesList>('GET', again, undefined, options)
          if (!controller.signal.aborted) setShelf({ key, data: { items: [], ...rest, series: readAgain(items, had?.series ?? []), nextCursor: cursor(rest.nextCursor) } })
        } else {
          const result = await api<BookList>('GET', again, undefined, options)
          if (!controller.signal.aborted) setShelf({ key, data: { ...result, items: readAgain(result.items, had?.items ?? []), nextCursor: cursor(result.nextCursor) } })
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
  }, [base, key, collectionIndex, filters.query, scope, showSeries, undecided, atHome])

  async function loadMore() {
    if (!data?.nextCursor || moreKey === key) return
    setMoreKey(key)
    setFailure(undefined)
    try {
      if (data.series) {
        const next = await api<SeriesList>('GET', `${withLimit(base, nextPage)}&cursor=${encodeURIComponent(data.nextCursor)}`)
        setShelf((previous) => {
          if (previous?.key !== key) return previous
          const had = previous.data.series ?? []
          const seen = new Set(had.map((s) => s.id))
          return { key, data: { items: [], total: next.total, nextCursor: next.nextCursor, others: previous.data.others, series: [...had, ...next.items.filter((s) => !seen.has(s.id))] } }
        })
        return
      }
      const next = await api<BookList>('GET', `${withLimit(base, nextPage)}&cursor=${encodeURIComponent(data.nextCursor)}`)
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

  // More books come before the end of the shelf is reached; the button is there for when they
  // don't, and for keyboards.
  const more = useRef<HTMLDivElement>(null)
  const loadNext = useEffectEvent(() => { void loadMore() })
  const nextCursor = data?.nextCursor
  useEffect(() => {
    if (!nextCursor || !more.current || error || typeof IntersectionObserver === 'undefined') return
    const observer = new IntersectionObserver((entries) => { if (entries.some((e) => e.isIntersecting)) loadNext() }, { rootMargin: '3000px' })
    observer.observe(more.current)
    return () => observer.disconnect()
  }, [nextCursor, error, key])

  const decadeScope = decadesPath(filters, folder)
  useEffect(() => {
    if (atHome) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      api<Decades>('GET', decadeScope, undefined, { signal: controller.signal })
        .then((data) => setDecades({ path: decadeScope, data }))
        .catch(() => {})
    }, filters.query ? 180 : 0)
    return () => {
      window.clearTimeout(timer)
      controller.abort()
    }
  }, [decadeScope, revision, filters.query, atHome])
  const selection: Selection | undefined = chosen && { ids: new Set(chosen.keys()), toggle: (book) => {
    const now = new Map(chosen)
    if (!now.delete(book.id)) now.set(book.id, book)
    setChosen(now)
  } }
  const grouped = Boolean(filters.decade && filters.decade !== 'undated' && filters.order === 'grouped')

  const resume = home?.continueReading
  const isSearching = Boolean(filters.query.trim())
  // While a search is typed, the last counts stay, so the results don't jump.
  const decadeCounts = decades?.path === decadeScope || isSearching ? decades?.data : undefined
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

  const chips = filterChips(filters.book)
  const seriesChip = filters.series === 'none' ? 'Not in a series' : filters.series
  if (seriesChip) chips.push({ label: seriesChip, without: filters.book })
  const onlyTerm = chips.length === 1 && filters.book.terms.length === 1 ? filters.book.terms[0].name : ''
  // One-offs are in no series: a shelf of series says so, rather than hide them (B10.1).
  const others = data?.series && data.others ? <p className={styles.shelfStatus}>
    <button type="button" className={styles.linkButton} onClick={() => update({ series: 'none', view: 'books' })}>
      {data.others === 1 ? 'One book isn’t in a series' : `${data.others.toLocaleString()} books aren’t in a series`}</button>
  </p> : null
  const emptyText = isSearching ? desktop ? 'No title, author or series matches.' : 'No books match your search.' : chips.length ? 'No books match these filters.' :
    showSeries && filters.tab !== 'all' && filters.tab !== 'reading' ? 'No whole series is here yet. Choose Books to see single ones.' :
    filters.tab === 'unread' ? 'You’ve started every book here.' : filters.tab === 'stopped' ? 'Books you stop reading appear here.' :
    filters.tab === 'reading' ? 'Books you start reading appear here.' :
    filters.tab === 'want' ? 'Mark a book as Want to read to add it here.' :
    filters.tab === 'finished' ? 'Finished books appear here.' :
    activeFilter ? 'No books match this saved filter.' : folder ? 'There are no readable books in this folder yet.' : 'There are no books on this shelf.'

  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title" dir="auto">{activeFolder?.name ?? activeFilter?.name ?? (folder ? 'Library folder' : activeLibrary?.name ?? 'Library')}</h1>
      <nav className={styles.headerActions} aria-label="Library controls">
        <button type="button" className={styles.circleButton} aria-label={search ? 'Close search' : 'Search library'}
          aria-expanded={search} onClick={() => {
            setSearch(!search)
            if (search) { if (filters.query) update({ query: '' }) }
            else if (collectionIndex) update({ tab: 'all' })
          }}>
          {search ? '×' : <span className={styles.searchGlyph} aria-hidden="true" />}
        </button>
        <button type="button" className={extra.small} aria-expanded={filtering} onClick={() => setFiltering(!filtering)}>
          Filters{chips.length ? ` (${chips.length})` : ''}</button>
        {headerActions}
      </nav>
    </header>
    {onFolderChange && (folder || Boolean(localFolders?.length) || saved.length > 0) && <div className={styles.folderControl}>
      <label>
        <span>Browse library</span>
        <select value={folder} className={styles.shelfSort} onChange={(e) => onFolderChange(e.target.value)}>
          <option value="">All books</option>
          {folder && !activeFolder && !activeFilter && <option value={folder}>This folder</option>}
          {localFolders?.map(({ id, name, path }) => <option key={id} value={id} title={path}>{name}</option>)}
          {saved.length > 0 && <optgroup label="Saved filters">
            {saved.map(({ id, value }) => <option key={id} value={filterScope(id)}>{value.name}</option>)}</optgroup>}
        </select>
      </label>
    </div>}
    {search && <input
      className={styles.searchField} type="search" aria-label="Search books"
      placeholder={desktop ? 'Title, author or series' : 'Title, author, series or book text'} autoFocus value={filters.query}
      onChange={(e) => update({ query: e.target.value })}
    />}
    {filtering && <FilterPanel filters={filters.book} status={filters.tab === 'home' || filters.tab === 'collections' ? 'all' : filters.tab}
      query={savedQuery(filters, folder)} series={showSeries}
      onChange={(book) => update({ book, ...(collectionIndex ? { tab: 'all' } : {}) })}
      onStatus={(tab) => update({ tab: tab as Tab, collection: '' })}
      onOpen={(f) => open(shelfHref(`${f.query}&view=${f.series ? 'series' : 'books'}`))} />}
    {chips.length > 0 && <div className={extra.chips} role="group" aria-label="Filters in use">
      {chips.map(({ label, without }, i) => <button key={`${label}:${i}`} type="button" className={extra.chip} aria-label={`Remove filter: ${label}`}
        onClick={() => update({ book: without, ...(label === seriesChip ? { series: '', view: '' } : {}) })}>{label} ×</button>)}
      {chips.length > 1 && <button type="button" className={styles.linkButton} onClick={() => update({ book: noFilters, series: '' })}>Clear all</button>}
    </div>}
    {(libraries.length > 1 || (filters.library && !activeLibrary && libraries.length > 0)) &&
      <nav className={styles.libraryPicker} aria-label="Libraries">
        {[{ id: '', name: 'All libraries', books: libraries.reduce((n, l) => n + l.books, 0), cover: null },
          ...libraries.map((l) => ({ ...l, id: String(l.id) }))].map((l) => <button
          type="button" key={l.id} aria-pressed={filters.library === l.id}
          onClick={() => update({ library: l.id, decade: '', year: '', view: '', tab: l.id || filters.tab !== 'home' ? filters.tab === 'home' ? 'all' : filters.tab : 'home' })}>
          {l.cover && <img className={styles.libraryCover} src={l.cover.small} alt="" />}
          {l.name} <span className={styles.libraryCount}>{l.books.toLocaleString()}</span>
        </button>)}
      </nav>}
    <nav className={styles.shelfTabs} aria-label="Shelves">
      {(Object.keys(tabs) as Tab[]).filter((tab) => (tab !== 'home' || !folder) && (!extraTabs.includes(tab) || filters.tab === tab)).map((tab) => <button
        type="button" key={tab} aria-pressed={filters.tab === tab}
        onClick={() => {
          setChosen(undefined)
          if (tab === 'home') return open('/')
          update({ tab, collection: '', ...(tab === 'collections' ? { query: '' } : {}) })
          if (tab === 'collections') setSearch(false)
        }}
      >{tabs[tab]}</button>)}
    </nav>

    {!atHome && decadeCounts && (decadeCounts.decades.length > 0 || filters.decade) && !collectionIndex &&
      <DecadeRow decades={decadeCounts} decade={filters.decade} year={filters.year} order={isSearching ? undefined : filters.order}
        onChange={(change) => update(change)} />}

    {resume && !isSearching && !filters.decade && !chips.length && !chosen && (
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

    {atHome && looksBack && <LookBack />}
    {atHome && (home?.total === 0 && emptyLibrary ? emptyLibrary
      : <HomeShelves revision={revision} coverWidth={coverWidth} current={resume?.book.id} onOpen={open} />)}
    {!atHome && <>
    <div className={styles.shelfHeader}>
      <h2 className="t-section-title">{collectionIndex ? 'Your collections' :
        filters.collection ? filters.collection : isSearching ? 'Search results' : onlyTerm ? onlyTerm :
        filters.decade === 'undated' ? 'Undated comics' : filters.decade ? `${filters.year || `${filters.decade}s`} comics` : 'On your shelf'}</h2>
      <div className={styles.shelfTools}>
        {canShowSeries && <div className={styles.showChoice} role="group" aria-label="Show">
          {(['series', 'books'] as const).map((show) => <button key={show} type="button" aria-pressed={(filters.view || view.show) === show}
            onClick={() => { setView({ show }); if (filters.view) update({ view: '' }) }}>{show === 'series' ? 'Series' : 'Books'}</button>)}
        </div>}
        {!collectionIndex && (desktop || !isSearching) && <select className={styles.shelfSort} aria-label="Shelf view" value={view.layout}
          onChange={(e) => setView({ layout: e.target.value as ShelfLayout })}>
          {(Object.keys(layouts) as ShelfLayout[]).map((layout) => <option key={layout} value={layout}>{layouts[layout]}</option>)}
        </select>}
        {(desktop || !isSearching) && view.layout !== 'list' && <label className={styles.coverSize} title="Cover size">
          <BookIcon size={12} />
          <input type="range" min={coverMin} max={coverMax} step={5} value={coverWidth} aria-label="Cover size"
            aria-valuetext={`${Math.round((coverWidth - coverMin) / (coverMax - coverMin) * 100)}%`}
            onChange={(e) => setCoverWidth(Number(e.target.value))} />
          <BookIcon size={20} />
        </label>}
        {!collectionIndex && (desktop || !isSearching) && <button type="button" className={extra.small} aria-pressed={Boolean(chosen)}
          onClick={() => setChosen(chosen ? undefined : new Map())}>Choose books…</button>}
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
    {notice && <p role="status" className="t-body">{notice}</p>}
    {error && <div className={styles.shelfStatus} role="alert">
      <p className={styles.error}>{error}</p>
      <button type="button" className={styles.secondaryButton}
        onClick={data?.nextCursor ? loadMore : () => setRevision((n) => n + 1)}>Retry</button>
    </div>}
    {!data && !error && <p className={styles.shelfStatus} role="status">Loading…</p>}
    {data && collectionIndex && (collections.length > 0 ? <Collections collections={collections} whole={!folder} open={(name) => update({ collection: name })}
      changed={(list, message) => { setCollections(list); setNotice(message) }} /> : <p className={styles.shelfStatus}>Add a book to a collection from Book Detail.</p>)}
    {data && !collectionIndex && ((data.series ?? data.items).length > 0 ? (
      <>
        {!desktop && isSearching ? <TextMatches books={data.items} /> : data.series ? <SeriesItems series={data.series} layout={view.layout} coverWidth={coverWidth} />
          : <ShelfItems books={data.items} layout={view.layout} coverWidth={coverWidth} group={grouped} order={readingOrder(filters, folder)} selection={selection} />}
        {others}
        {data.nextCursor && !error && <div ref={more} className={styles.shelfStatus}>
          <button type="button" className={styles.secondaryButton}
            disabled={moreKey === key} onClick={loadMore}>
            {moreKey === key ? 'Loading…' : data.series ? 'Load more series' : 'Load more books'}
          </button>
        </div>}
      </>
    ) : !folder && emptyLibrary && home?.total === 0 && !isSearching ? emptyLibrary : others ?? <p className={styles.shelfStatus}>{emptyText}</p>)}
    {desktop && isSearching && !collectionIndex && !chosen && <parts.InsideBooks query={shelfPath(filters, folder).split('?')[1]} />}
    {chosen && !collectionIndex && data && <SelectionBar books={[...chosen.values()]} shown={data.items} collection={filters.collection}
      choose={(books) => setChosen(new Map(books.map((b) => [b.id, b])))} changed={changed} close={() => setChosen(undefined)} />}
    </>}
  </>
}
