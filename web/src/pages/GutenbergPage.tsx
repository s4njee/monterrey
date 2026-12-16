import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api, readerHref } from '../api'
import { GalleryCover } from '../components/GalleryCover'
import { gutenbergPage, onCommand } from '../platform'
import styles from './gutenberg.module.css'
import shared from './pages.module.css'

type Title = { id: number; title: string; author: string; cached: boolean; cover?: string }
type Listing = {
  items: Title[]
  saved?: Title[]
  total: number
  nextOffset?: number | null
  coverage?: 'full' | 'cached' | 'featured'
}
const endpoint = '/api/local/gutenberg'

async function list(term: string, signal: AbortSignal, offset = 0) {
  const query = new URLSearchParams({ q: term, offset: String(offset) })
  return api<Listing>('GET', `${endpoint}?${query}`, undefined, { signal })
}

export function GutenbergPage({ actions, library, onRead }: {
  actions: ReactNode
  library: ReactNode
  onRead: (path: string) => void
}) {
  const [input, setInput] = useState(() => (new URLSearchParams(location.search).get('q') ?? '').slice(0, 150))
  const [term, setTerm] = useState(input.trim())
  const [retry, setRetry] = useState(0)
  const [result, setResult] = useState<{ term: string; books: Listing }>()
  const [error, setError] = useState<{ term: string; message: string }>()
  const [moreError, setMoreError] = useState('')
  const [loadingMore, setLoadingMore] = useState(false)
  const [opening, setOpening] = useState<Title>()
  const [readError, setReadError] = useState<{ id: number; message: string }>()
  const search = useRef<HTMLInputElement>(null)
  const pagination = useRef<AbortController>(null)
  const reading = useRef<AbortController>(null)
  const books = result?.term === term ? result.books : undefined
  const loadError = error?.term === term ? error.message : undefined
  const searching = term !== input.trim() || (!books && !loadError)
  const visibleReadError = !searching && readError &&
    (books?.items.some((title) => title.id === readError.id) || books?.saved?.some((title) => title.id === readError.id))

  useEffect(() => {
    const timer = window.setTimeout(() => setTerm(input.trim()), 250)
    return () => window.clearTimeout(timer)
  }, [input])

  useEffect(() => {
    const query = term ? `?${new URLSearchParams({ q: term })}` : ''
    // Only while this page is showing: an effect that runs after a quick navigation away
    // must not put the old address back.
    if (location.pathname === gutenbergPage) history.replaceState(history.state, '', gutenbergPage + query)
    const request = new AbortController()
    void list(term, request.signal).then((books) => {
      if (!request.signal.aborted) {
        setResult({ term, books })
        setError(undefined)
      }
    }).catch((error: Error) => {
      if (!request.signal.aborted) setError({ term, message: error.message })
    })
    return () => {
      request.abort()
      pagination.current?.abort()
      pagination.current = null
    }
  }, [term, retry])

  useEffect(() => onCommand('find', () => search.current?.focus()), [])
  useEffect(() => () => reading.current?.abort(), [])

  function submitSearch(value: string) {
    if (value !== term) {
      setLoadingMore(false)
      setMoreError('')
    }
    setTerm(value)
  }

  function reload() {
    setError(undefined)
    setResult(undefined)
    setLoadingMore(false)
    setMoreError('')
    setRetry((current) => current + 1)
  }

  async function more() {
    if (books?.nextOffset == null || pagination.current || searching) return
    const request = pagination.current = new AbortController()
    setMoreError('')
    setLoadingMore(true)
    try {
      const next = await list(term, request.signal, books.nextOffset)
      if (request.signal.aborted) return
      setResult((current) => {
        if (current?.term !== term) return current
        const items = new Map([...current.books.items, ...next.items].map((title) => [title.id, title]))
        return { term, books: { ...next, items: [...items.values()] } }
      })
    } catch (error) {
      if (!request.signal.aborted) setMoreError((error as Error).message)
    } finally {
      if (!request.signal.aborted) {
        pagination.current = null
        setLoadingMore(false)
      }
    }
  }

  async function read(title: Title) {
    if (reading.current) return
    const request = reading.current = new AbortController()
    setOpening(title)
    setReadError(undefined)
    try {
      const { id } = await api<{ id: string }>('POST', `${endpoint}/read`, { id: title.id }, { signal: request.signal })
      if (!request.signal.aborted) onRead(readerHref(id))
    } catch (error) {
      if (!request.signal.aborted) {
        setReadError({ id: title.id, message: `${title.title} couldn’t be opened. ${(error as Error).message}` })
      }
    } finally {
      if (!request.signal.aborted) {
        reading.current = null
        setOpening(undefined)
      }
    }
  }

  function cards(titles: Title[]) {
    return <ul className={styles.gallery}>
      {titles.map((title) => <li key={title.id} className={styles.card}>
        <GalleryCover title={title.title} author={title.author} src={title.cover} lazySrc={`${endpoint}/cover/${title.id}`} />
        <div className={styles.details}>
          <h3 className="t-card-title" dir="auto">{title.title}</h3>
          {title.author && <p dir="auto">{title.author}</p>}
          {title.cached && <p className={styles.cached}>Available offline</p>}
        </div>
        <button className={shared.secondaryButton} type="button" aria-disabled={Boolean(opening)}
          aria-label={`Read ${title.title}`} onClick={() => { void read(title) }}>
          {opening?.id === title.id ? (title.cached ? 'Opening…' : 'Downloading…') : 'Read'}
        </button>
        {readError?.id === title.id && <p className={shared.error} role="alert">{readError.message}</p>}
      </li>)}
    </ul>
  }

  return <>
    <header className={shared.header}>
      <div>
        <p className={`t-eyebrow ${styles.eyebrow}`}>Discover</p>
        <h1 className="t-screen-title">Project Gutenberg</h1>
      </div>
      <nav className={shared.headerActions} aria-label="Desktop controls">{actions}</nav>
    </header>
    <form role="search" aria-label="Project Gutenberg catalog" className={styles.search} onSubmit={(event) => {
      event.preventDefault()
      submitSearch(input.trim())
    }}>
      <label htmlFor="gutenberg-title">Search book titles</label>
      <div>
        <input ref={search} id="gutenberg-title" type="search" maxLength={150} value={input}
          placeholder="Try Frankenstein or Jane Eyre" onChange={(event) => {
            setInput(event.target.value)
            setLoadingMore(false)
            setMoreError('')
          }} />
        <button type="submit" className={shared.primaryButton}>Search</button>
      </div>
    </form>
    <p className={styles.intro}>Browse free ebooks and read them in Monterrey. Open a book once and it stays available offline in your library.</p>
    <div className={styles.feedback} aria-live="polite">
      {opening && <p>{opening.cached ? 'Opening' : 'Downloading'} <strong>{opening.title}</strong>…</p>}
      {!opening && searching && <p>{input.trim() ? 'Searching book titles…' : 'Loading the gallery…'}</p>}
    </div>
    {readError && !visibleReadError && <p className={shared.error} role="alert">{readError.message}</p>}
    {loadError && <div>
      <p className={shared.error} role="alert">{loadError}</p>
      <button type="button" className={shared.secondaryButton} onClick={reload}>Try again</button>
    </div>}
    {books && !searching && (term ? <section aria-labelledby="gutenberg-results">
      <h2 id="gutenberg-results" className="t-section-title">Title search results</h2>
      {books.coverage === 'featured' && <div className={styles.notice}>
        <p>The full catalog is unavailable right now. Showing featured and downloaded titles only.</p>
        <button type="button" className={shared.secondaryButton} onClick={reload}>Try the full catalog again</button>
      </div>}
      {books.coverage === 'cached' && <p className={styles.notice}>Couldn’t refresh the catalog. Searching your saved copy.</p>}
      <p role="status">{books.total ? `${books.total.toLocaleString()} ${books.total === 1 ? 'title' : 'titles'}` : 'No titles match your search.'}</p>
      {cards(books.items)}
      {books.nextOffset != null && <button type="button" className={shared.secondaryButton} aria-disabled={loadingMore}
        onClick={() => { void more() }}>{loadingMore ? 'Loading…' : 'Load more titles'}</button>}
      {moreError && <p className={shared.error} role="alert">{moreError}</p>}
    </section> : <>
      {Boolean(books.saved?.length) && <section aria-labelledby="gutenberg-saved">
        <div className={styles.sectionHeader}>
          <h2 id="gutenberg-saved" className="t-section-title">Available offline</h2>
          {library}
        </div>
        {cards(books.saved ?? [])}
      </section>}
      <section aria-labelledby="gutenberg-featured">
        <h2 id="gutenberg-featured" className="t-section-title">Featured books</h2>
        {cards(books.items.filter((title) => !books.saved?.some((saved) => saved.id === title.id)))}
      </section>
    </>)}
  </>
}
