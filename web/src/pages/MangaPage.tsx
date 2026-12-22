import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api } from '../api'
import { GalleryCover } from '../components/GalleryCover'
import { desktop, onCommand, openManga } from '../platform'
import { FreeComics } from './FreeComics'
import { countryName, elsewhere, mangaShelves, type MangaListing, type MangaSeries } from './manga'
import gallery from './gutenberg.module.css'
import styles from './manga.module.css'
import shared from './pages.module.css'

const base = desktop ? '/api/local' : '/api'
const endpoint = `${base}/manga`

/**
 * Popular manga that publishers offer free (docs/legacy/backlog-desktop.md MNG-2). Each card
 * opens the series on the publisher's own site in the browser: nothing is downloaded or
 * scraped. Below them, comics that may be kept (backlog B9.5).
 */
export function MangaPage({ actions, onNavigate }: {
  /** The page's header buttons on the desktop, where it has its own header. */
  actions?: ReactNode
  onNavigate: (path: string) => void
}) {
  const [listing, setListing] = useState<MangaListing>()
  const [loadError, setLoadError] = useState('')
  const [retry, setRetry] = useState(0)
  const [filter, setFilter] = useState('')
  const [saving, setSaving] = useState(false)
  const [status, setStatus] = useState('')
  const [cardError, setCardError] = useState<{ key: string; message: string }>()
  const search = useRef<HTMLInputElement>(null)

  useEffect(() => {
    const request = new AbortController()
    void api<MangaListing>('GET', endpoint, undefined, { signal: request.signal }).then((found) => {
      if (!request.signal.aborted) {
        setListing(found)
        setLoadError('')
      }
    }).catch((error: Error) => {
      if (!request.signal.aborted) setLoadError(error.message)
    })
    return () => request.abort()
  }, [retry])

  useEffect(() => onCommand('find', () => search.current?.focus()), [])

  async function change(path: string, body: object, key: string) {
    if (saving) return
    setSaving(true)
    setCardError(undefined)
    try {
      setListing(await api<MangaListing>('POST', `${endpoint}/${path}`, body))
    } catch (error) {
      setCardError({ key, message: (error as Error).message })
    } finally {
      setSaving(false)
    }
  }

  async function open(series: MangaSeries, service: string, key: string) {
    setCardError(undefined)
    setStatus('')
    try {
      await openManga(series.id, service)
      setStatus(`Opened ${series.title} on ${service} in your browser.`)
    } catch (error) {
      setCardError({ key, message: `${series.title} couldn’t be opened. ${(error as Error).message}` })
    }
  }

  const shelves = listing ? mangaShelves(listing, filter) : []
  const hidden = listing?.services.filter((service) => !service.available).map((service) => service.name) ?? []

  return <>
    <header className={shared.header}>
      <div>
        <p className={`t-eyebrow ${gallery.eyebrow}`}>Discover</p>
        <h1 className="t-screen-title">Manga and comics</h1>
      </div>
      <nav className={shared.headerActions} aria-label={desktop ? 'Desktop controls' : 'Navigation'}>{actions}</nav>
    </header>
    <p className={`${gallery.intro} ${styles.lead}`}>First, comics that are yours to keep: <strong>Download</strong> adds one
      to {desktop ? 'your library' : 'the library'}. Then popular manga and webtoons that their publishers let you read free,
      grouped by where to read them: <strong>Read free</strong> opens the series on the publisher’s site in your browser.
      Their chapters aren’t downloaded or checked for new ones. <strong>Follow</strong> keeps a series at the top.</p>
    {listing && <div className={styles.controls}>
      <div>
        <label htmlFor="manga-filter">Find a series</label>
        <input ref={search} id="manga-filter" type="search" maxLength={80} value={filter}
          placeholder="Try One Piece or Little Nemo" onChange={(event) => setFilter(event.target.value)} />
      </div>
      <div>
        <label htmlFor="manga-country">Your country</label>
        <select id="manga-country" value={listing.country} aria-describedby="manga-country-help" aria-disabled={saving}
          onChange={(event) => { if (!saving) void change('country', { country: event.target.value }, 'country') }}>
          <option value="">Show every service</option>
          {listing.countries.map((code) => ({ code, name: countryName(code) }))
            .sort((a, b) => a.name.localeCompare(b.name))
            .map(({ code, name }) => <option key={code} value={code}>{name}</option>)}
          <option value={elsewhere}>{countryName(elsewhere)}</option>
        </select>
        <p id="manga-country-help">Some services are free only in certain countries. Monterrey never looks up where you are.</p>
      </div>
    </div>}
    {cardError?.key === 'country' && <p className={shared.error} role="alert">{cardError.message}</p>}
    <div className={gallery.feedback} aria-live="polite">
      {!listing && !loadError && <p>Loading the list…</p>}
      {status && <p>{status}</p>}
    </div>
    {loadError && <div>
      <p className={shared.error} role="alert">{loadError}</p>
      <button type="button" className={shared.secondaryButton} onClick={() => { setLoadError(''); setRetry((n) => n + 1) }}>
        Try again</button>
    </div>}
    {listing && Boolean(listing.country) && hidden.length > 0 && <p className={gallery.notice}>
      {listing.country === elsewhere ? 'Hidden because they’re free only in certain countries' : `Not free in ${countryName(listing.country)}`}: {hidden.join(', ')}.
    </p>}
    <FreeComics endpoint={`${base}/comics`} filter={filter} link={(path, label, name) =>
      <a href={path} aria-label={name} onClick={(event) => {
        if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        onNavigate(path)
      }}>{label}</a>} />
    {listing && !shelves.length && <p role="status">{filter.trim() ? 'No series match.' : 'No services offer free chapters in your country yet.'}</p>}
    {shelves.map((shelf) => <section key={shelf.key} aria-labelledby={`manga-${shelf.key}`}>
      <h2 id={`manga-${shelf.key}`} className="t-section-title">{shelf.title}</h2>
      {shelf.about && <p className={styles.about}>{shelf.about}</p>}
      <ul className={gallery.gallery}>
        {shelf.series.map((series) => {
          const key = `${shelf.key}:${series.id}`
          return <li key={series.id} className={gallery.card}>
            <GalleryCover title={series.title} author={series.publisher}
              lazySrc={series.cover ? `${endpoint}/cover/${series.id}` : undefined} />
            <div className={gallery.details}>
              <h3 className="t-card-title" dir="auto">{series.title}</h3>
              <p dir="auto">{series.publisher}</p>
            </div>
            <div className={styles.actions}>
              {(shelf.service ? [shelf.service] : series.services).map((service) => series.links
                ? <a key={service} className={shared.secondaryButton} href={series.links[service]} target="_blank"
                  rel="noopener noreferrer">Read free on {service}</a>
                : <button key={service} className={shared.secondaryButton} type="button"
                  onClick={() => { void open(series, service, key) }}>
                  Read free on {service}
                </button>)}
              <button className={styles.follow} type="button" aria-pressed={series.followed} aria-disabled={saving}
                aria-label={`Follow ${series.title}`}
                onClick={() => { void change('follow', { id: series.id, follow: !series.followed }, key) }}>
                {series.followed ? 'Following' : 'Follow'}
              </button>
            </div>
            {cardError?.key === key && <p className={shared.error} role="alert">{cardError.message}</p>}
          </li>
        })}
      </ul>
    </section>)}
    {listing && <p className={styles.credit}>Covers from AniList. Each publisher decides which chapters are free and where,
      and can change it.</p>}
  </>
}
