import { useCallback, useEffect, useState, type ReactNode } from 'react'
import { api } from '../api'
import { GalleryCover } from '../components/GalleryCover'
import { desktop, openComics } from '../platform'
import { fold, type FreeComic, type FreeListing, type FreeShelf } from './manga'
import gallery from './gutenberg.module.css'
import styles from './manga.module.css'
import shared from './pages.module.css'

/** Issues shown of a series before "Show all". */
const firstIssues = 6

function size(bytes: number) {
  return `${Math.max(1, Math.round(bytes / 1_000_000)).toLocaleString()} MB`
}

/**
 * Public-domain and openly licensed comics that download into the library
 * (backlog B9.5, B9.6): each shelf from one source, with its licence.
 */
export function FreeComics({ endpoint, filter, link }: {
  endpoint: string
  filter: string
  /** Opens a book in the library. */
  link: (path: string, label: string, name: string) => ReactNode
}) {
  const [listing, setListing] = useState<FreeListing>()
  const [failed, setFailed] = useState('')
  const [problem, setProblem] = useState<{ id: string; message: string }>()
  const [asked, setAsked] = useState('')
  const [whole, setWhole] = useState<string[]>([])
  const [retry, setRetry] = useState(0)

  useEffect(() => {
    const request = new AbortController()
    api<FreeListing>('GET', endpoint, undefined, { signal: request.signal }).then((found) => {
      if (request.signal.aborted) return
      setListing(found)
      setFailed('')
    }).catch((error: Error) => {
      if (!request.signal.aborted) setFailed(error.message)
    })
    return () => request.abort()
  }, [endpoint, retry])

  // A download runs on its own; ask again until it's done.
  const waiting = listing?.shelves.some((shelf) => shelf.items.some((item) => item.state === 'downloading'))
  useEffect(() => {
    if (!waiting) return
    const timer = setTimeout(() => setRetry((n) => n + 1), 2000)
    return () => clearTimeout(timer)
  }, [waiting, listing])

  const act = useCallback(async (id: string, path: string, body: object) => {
    setAsked(id)
    setProblem(undefined)
    try {
      const found = await api<FreeListing | undefined>('POST', `${endpoint}/${path}`, body)
      if (found?.shelves) setListing(found)
      else setListing(await api<FreeListing>('GET', endpoint))
    } catch (error) {
      setProblem({ id, message: (error as Error).message })
    } finally {
      setAsked('')
    }
  }, [endpoint])

  if (failed && !listing) return <section aria-labelledby="free-comics">
    <h2 id="free-comics" className="t-section-title">Comics to keep</h2>
    <p className={shared.error} role="alert">{failed}</p>
    <button type="button" className={shared.secondaryButton} onClick={() => setRetry((n) => n + 1)}>Try again</button>
  </section>
  if (!listing) return null

  const term = fold(filter.trim())
  const status = (item: FreeComic) => {
    if (item.bookId) return link(`/books/${item.bookId}`, 'In your library', `Open ${item.title}`)
    if (!listing.canDownload) return null
    const busy = item.state === 'downloading' || asked === item.id
    return <button type="button" className={shared.secondaryButton} aria-disabled={busy}
      aria-label={`Download ${item.title}`}
      onClick={() => { if (!busy) void act(item.id, 'download', { id: item.id }) }}>
      {busy ? 'Downloading…' : item.state === 'failed' ? 'Try again' : 'Download'}
    </button>
  }

  /** A link to another site. The desktop's pages can't leave the app, so its shell opens it. */
  const site = (shelf: FreeShelf, licence: boolean) => <a href={licence ? shelf.licence.url : shelf.page}
    target="_blank" rel="noopener noreferrer" onClick={(event) => {
      if (!desktop) return
      event.preventDefault()
      openComics(shelf.id, licence).catch((error: Error) => setProblem({ id: shelf.id, message: error.message }))
    }}>{licence ? shelf.licence.name : shelf.source}</a>

  function shelfOf(shelf: FreeShelf) {
    const matches = shelf.items.filter((item) =>
      !term || [shelf.title, item.title, item.author].some((text) => fold(text).includes(term)))
    if (!matches.length && (term || !shelf.unavailable)) return null
    const shown = term || whole.includes(shelf.id) ? matches
      : matches.filter((item, index) => !shelf.followable || index < firstIssues || item.new)
    const fresh = shelf.items.filter((item) => item.new).length
    return <section key={shelf.id} aria-labelledby={`comics-${shelf.id}`}>
      <div className={gallery.sectionHeader}>
        <h2 id={`comics-${shelf.id}`} className="t-section-title">{shelf.title}</h2>
        {shelf.followable && <div className={styles.shelfActions}>
          {fresh > 0 && <button type="button" className={styles.follow} aria-disabled={Boolean(asked)}
            onClick={() => { void act(shelf.id, 'follow', { id: shelf.id, follow: true }) }}>
            Mark {fresh === 1 ? 'the new issue' : `${fresh} new issues`} as seen
          </button>}
          <button type="button" className={styles.follow} aria-pressed={shelf.followed} aria-disabled={Boolean(asked)}
            aria-label={`Follow ${shelf.title}`}
            onClick={() => { void act(shelf.id, 'follow', { id: shelf.id, follow: !shelf.followed }) }}>
            {shelf.followed ? 'Following' : 'Follow'}
          </button>
        </div>}
      </div>
      <p className={styles.about}>{shelf.about}{' '}
        Licence: {site(shelf, true)}. From {site(shelf, false)}.</p>
      {shelf.unavailable && <p className={gallery.notice} role="status">
        {shelf.items.length ? 'Couldn’t check for new issues.' : 'The list of issues couldn’t be loaded. Try again later.'}</p>}
      {problem?.id === shelf.id && <p className={shared.error} role="alert">{problem.message}</p>}
      <ul className={gallery.gallery}>
        {shown.map((item) => <li key={item.id} className={gallery.card}>
          <GalleryCover title={item.title} author={item.author} lazySrc={`${endpoint}/cover/${encodeURIComponent(item.id)}`} />
          <div className={gallery.details}>
            <h3 className="t-card-title" dir="auto">{item.number ? `${item.number}. ` : ''}{item.title}</h3>
            <p dir="auto">{item.author}</p>
            <p>{[item.year, shelf.licence.name, item.size && size(item.size)].filter(Boolean).join(' · ')}</p>
            {item.new && <p className={gallery.cached}>New issue</p>}
          </div>
          <div className={styles.actions}>{status(item)}</div>
          {(problem?.id === item.id || item.error) && <p className={shared.error} role="alert">
            {problem?.id === item.id ? problem.message : item.error}</p>}
        </li>)}
      </ul>
      {shown.length < matches.length && <button type="button" className={`${shared.secondaryButton} ${styles.all}`}
        onClick={() => setWhole((now) => [...now, shelf.id])}>Show all {matches.length} issues</button>}
    </section>
  }

  return <>
    {listing.shelves.map(shelfOf)}
    {!listing.canDownload && !term && <p className={styles.credit}>Someone who manages this server can download these for everyone.</p>}
  </>
}
