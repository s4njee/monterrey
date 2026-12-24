// OPDS catalogs: the list of them, and one catalog's pages. On the desktop they are the
// reader's own (SA-1, desktop/core/src/opds.rs); on the web an admin adds them to the
// server for everyone (B13.9, server/internal/catalogs). Either one fetches every feed,
// cover and book itself, and this page only shows what it returns.
import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { api, ApiError, readerHref } from '../api'
import { GalleryCover } from '../components/GalleryCover'
import { catalogsPage, desktop, onCommand } from '../platform'
import { oftenOpened, opened } from '../catalogVisits'
import { CatalogSignIn, LoginFields, loginBody, noLogin, signInAsk, type Ask } from './CatalogSignIn'
import styles from './catalogs.module.css'
import gallery from './gutenberg.module.css'
import shared from './pages.module.css'

type Catalog = {
  id: string; name: string; user?: string; token?: boolean; address?: string
  /** On the server: whether readers see it, or only admins. */
  shared?: boolean
  passwordUntilQuit?: boolean; addressUntilQuit?: boolean
}
type Suggestion = { name: string; url: string; about: string; user: string; login?: string }
type Listing = { catalogs: Catalog[]; suggestions: Suggestion[]; canAdd?: boolean }
type Link = { title: string; href: string; about?: string; count?: number; active?: boolean }
type Format = { kind: string; href: string; label: string; size?: number }
type Entry = {
  id: string; title: string; authors: string[]; summary?: string; cover?: string; open?: string
  formats: Format[]; otherFormats?: string[]; related?: Link[]; progress?: number; resume?: boolean
  /** Pages to read without downloading the comic (B13.4). */
  pages?: { href: string; count: number; lastRead?: number }
}
type Group = { title: string; href?: string; navigation: Link[]; entries: Entry[] }
type Page = {
  title: string; url: string; navigation: Link[]; entries: Entry[]
  groups?: Group[]; facets?: { title: string; links: Link[] }[]
  next?: string; previous?: string; search?: string; total?: number
  catalog: { id: string; name: string; user?: string }; home: boolean
  /** On the server: whether this reader may add its books to the library. */
  canKeep?: boolean
  canDownload?: boolean
  offline?: boolean; savedAt?: number
}

type Download = { id: string; state: 'downloading' | 'done' | 'failed'; bookId?: string; error?: string }

const endpoint = desktop ? '/api/local/catalogs' : '/api/catalogs'

/** Gets a book into the library and returns its id. The server answers before a download
    ends, since a large one outlasts most reverse proxies. */
async function fetchBook(base: string, entry: Entry, format: Format, signal: AbortSignal) {
  let download = await api<Download>('POST', `${base}/read`, { href: format.href, kind: format.kind, title: entry.title }, { signal })
  if (desktop) return download.id
  while (download.state === 'downloading') {
    await new Promise((resolve) => setTimeout(resolve, 1000))
    signal.throwIfAborted()
    download = await api<Download>('GET', `/api/catalog-downloads/${encodeURIComponent(download.id)}`, undefined, { signal })
  }
  if (!download.bookId) throw new Error(download.error ?? 'The download failed.')
  return download.bookId
}

/** The Catalogs page's address for a catalog, one of its pages, or a search. */
function catalogHref(catalog?: string, page?: { url?: string; q?: string; link?: string }) {
  if (!catalog) return catalogsPage
  const params = new URLSearchParams({ catalog })
  if (page?.url) params.set('url', page.url)
  if (page?.q) params.set('q', page.q)
  if (page?.link) params.set('link', page.link)
  return `${catalogsPage}?${params}`
}

export function CatalogsPage({ actions, query, onNavigate, onRead }: {
  actions: ReactNode
  query: string
  onNavigate: (path: string) => void
  onRead: (path: string) => void
}) {
  const params = new URLSearchParams(query)
  const catalog = params.get('catalog')
  return catalog
    ? <CatalogView key={query} catalog={catalog} url={params.get('url') ?? ''} q={params.get('q') ?? ''}
      link={params.get('link') ?? ''} actions={actions} onNavigate={onNavigate} onRead={onRead} />
    : <CatalogList actions={actions} onNavigate={onNavigate} />
}

function Header({ eyebrow, title, actions }: { eyebrow: string; title: string; actions: ReactNode }) {
  return <header className={shared.header}>
    <div>
      <p className={`t-eyebrow ${gallery.eyebrow}`}>{eyebrow}</p>
      <h1 className="t-screen-title" dir="auto">{title}</h1>
    </div>
    <nav className={shared.headerActions} aria-label={desktop ? 'Desktop controls' : 'Account controls'}>{actions}</nav>
  </header>
}

// ---- The list ---------------------------------------------------------------------------------

function CatalogList({ actions, onNavigate }: { actions: ReactNode; onNavigate: (path: string) => void }) {
  const [listing, setListing] = useState<Listing>()
  const [loadError, setLoadError] = useState('')
  const [form, setForm] = useState({ url: '', name: '', login: noLogin })
  const [ask, setAsk] = useState<Ask>()
  const [userHint, setUserHint] = useState('')
  const [adding, setAdding] = useState(false)
  const [addError, setAddError] = useState('')
  const [moving, setMoving] = useState<string>()
  const [removing, setRemoving] = useState<string>()
  const [notice, setNotice] = useState('')
  const userField = useRef<HTMLInputElement>(null)
  const addressField = useRef<HTMLInputElement>(null)

  useEffect(() => {
    const request = new AbortController()
    api<Listing>('GET', endpoint, undefined, { signal: request.signal })
      .then(setListing)
      .catch((error: Error) => { if (!request.signal.aborted) setLoadError(error.message) })
    return () => request.abort()
  }, [])

  async function add(values: typeof form) {
    if (adding) return
    setAdding(true)
    setAddError('')
    try {
      const added = await api<{ id: string; warning?: string }>('POST', endpoint, {
        url: values.url, name: values.name, ...loginBody(values.login),
      })
      if (added.warning) setNotice(added.warning)
      onNavigate(catalogHref(added.id))
    } catch (error) {
      setForm(values)
      const wanted = signInAsk(error)
      if (wanted) {
        const method = wanted.password ? values.login.method : 'token'
        setAsk(wanted)
        setForm({ ...values, login: { ...values.login, method } })
        setAddError('user' in loginBody(values.login) || 'token' in loginBody(values.login)
          ? `The catalog didn’t accept that ${method === 'token' ? 'token' : 'user name and password'}. Check it and try again.`
          : `This catalog needs ${method === 'token' ? 'a token' : 'a user name and password'}. Enter it below and add the catalog again.`)
        userField.current?.focus()
      } else {
        setAddError((error as Error).message)
      }
    } finally {
      setAdding(false)
    }
  }

  function submit(event: FormEvent) {
    event.preventDefault()
    void add(form)
  }

  function suggest(suggestion: Suggestion) {
    if (!suggestion.user) {
      void add({ url: suggestion.url, name: suggestion.name, login: noLogin })
      return
    }
    setForm({ url: suggestion.url, name: suggestion.name, login: { ...noLogin, user: suggestion.login ?? '' } })
    setAsk(undefined)
    setUserHint(suggestion.user)
    setAddError('')
    userField.current?.focus()
  }

  async function remove(catalog: Catalog) {
    if (removing || !confirm(desktop
      ? `Remove ${catalog.name} from your catalogs? Books you downloaded from it stay in your library.`
      : `Remove ${catalog.name} for everyone on this server? Books added from it stay in the library.`)) return
    setRemoving(catalog.id)
    try {
      setListing(await api<Listing>('DELETE', `${endpoint}/${encodeURIComponent(catalog.id)}`))
    } catch (error) {
      setNotice(`${catalog.name} couldn’t be removed. ${(error as Error).message}`)
    } finally {
      setRemoving(undefined)
    }
  }

  async function share(catalog: Catalog, shared: boolean) {
    try {
      setListing(await api<Listing>('PATCH', `${endpoint}/${encodeURIComponent(catalog.id)}`, { shared }))
    } catch (error) {
      setNotice(`${catalog.name} couldn’t be changed. ${(error as Error).message}`)
    }
  }

  const canAdd = desktop || Boolean(listing?.canAdd)

  return <>
    <Header eyebrow="Discover" title="Catalogs" actions={actions} />
    <p className={gallery.intro}>{desktop
      ? 'Browse online libraries that use OPDS, the standard way reading apps share books, and download what you want to read into your library. Monterrey only goes online when you open a catalog.'
      : 'Browse other book servers and online libraries through this server.'}</p>
    {notice && <p className={gallery.notice} role="status">{notice}</p>}
    {loadError && <p className={shared.error} role="alert">{loadError}</p>}
    {!listing && !loadError && <p role="status">Loading your catalogs…</p>}

    {listing && !listing.catalogs.length && !canAdd && <p>There are no catalogs for your account yet. An admin of this server can add one.</p>}

    {listing && listing.catalogs.length > 0 && <section aria-labelledby="catalogs-yours">
      <h2 id="catalogs-yours" className="t-section-title">{desktop ? 'Your catalogs' : 'On this server'}</h2>
      <ul className={styles.list}>
        {listing.catalogs.map((catalog) => <li key={catalog.id} className={styles.row}>
          <div className={styles.rowEdit}>
            <a className={styles.rowTitle} href={catalogHref(catalog.id)} dir="auto" onClick={(event) => {
              if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
              event.preventDefault()
              onNavigate(catalogHref(catalog.id))
            }}>{catalog.name}</a>
            {catalog.address && <p className={styles.meta}>{catalog.address}{catalog.user ? ` · signed in as ${catalog.user}` : catalog.token ? ' · signed in with a token' : ''}</p>}
            {catalog.shared !== undefined && <label className={styles.share}>
              <input type="checkbox" checked={catalog.shared} onChange={(event) => { void share(catalog, event.target.checked) }} />
              Readers can browse it
            </label>}
            {moving === catalog.id && <ChangeAddress catalog={catalog.id} onDone={(warning) => {
              setMoving(undefined)
              if (warning) setNotice(warning)
              onNavigate(catalogHref(catalog.id))
            }} onCancel={() => setMoving(undefined)} />}
          </div>
          {canAdd && moving !== catalog.id && <div className={styles.rowActions}>
          <button type="button" className={shared.secondaryButton} aria-label={`Change the address of ${catalog.name}`}
            onClick={() => setMoving(catalog.id)}>Change address</button>
          <button type="button" className={shared.secondaryButton} aria-disabled={removing === catalog.id}
            aria-label={`Remove ${catalog.name}`} onClick={() => { void remove(catalog) }}>
            {removing === catalog.id ? 'Removing…' : 'Remove'}
          </button>
          </div>}
        </li>)}
      </ul>
    </section>}

    {canAdd && <section aria-labelledby="catalogs-add">
      <h2 id="catalogs-add" className="t-section-title">Add a catalog</h2>
      <form className={styles.form} onSubmit={submit}>
        <label className={shared.field}>
          <span>Address</span>
          <input ref={addressField} type="text" inputMode="url" required autoComplete="off" spellCheck={false}
            placeholder="https://example.org/opds" value={form.url}
            onChange={(event) => { setForm({ ...form, url: event.target.value }); setAsk(undefined) }} />
        </label>
        <label className={shared.field}>
          <span>Name <small>(optional)</small></span>
          <input type="text" maxLength={120} autoComplete="off" value={form.name}
            onChange={(event) => setForm({ ...form, name: event.target.value })} />
        </label>
        {ask?.title && <p className={styles.rowTitle} dir="auto">{ask.title}</p>}
        {ask?.description && <p className={styles.meta} dir="auto">{ask.description}</p>}
        <LoginFields value={form.login} ask={ask} userHint={userHint} userField={userField}
          onChange={(login) => setForm({ ...form, login })} />
        <p className={styles.meta}>{desktop
          ? 'A password, token or key in the address is kept in your computer’s keychain and sent only to this catalog.'
          : 'Readers never see the address, or a password, token or key. They’re kept in this server’s database, and in its backups.'}</p>
        {addError && <p className={shared.error} role="alert">{addError}</p>}
        <div>
          <button type="submit" className={shared.primaryButton} aria-disabled={adding}>
            {adding ? 'Adding…' : 'Add catalog'}
          </button>
        </div>
      </form>
    </section>}

    {listing && listing.suggestions.length > 0 && <section aria-labelledby="catalogs-suggested">
      <h2 id="catalogs-suggested" className="t-section-title">Suggested catalogs</h2>
      <ul className={styles.list}>
        {listing.suggestions.map((suggestion) => <li key={suggestion.url} className={styles.row}>
          <div>
            <p className={styles.rowTitle}>{suggestion.name}</p>
            <p className={styles.meta}>{suggestion.about}</p>
          </div>
          <button type="button" className={shared.secondaryButton} aria-disabled={adding}
            aria-label={`Add ${suggestion.name}`} onClick={() => suggest(suggestion)}>Add</button>
        </li>)}
      </ul>
    </section>}

    {canAdd && <section aria-labelledby="catalogs-own">
      <h2 id="catalogs-own" className="t-section-title">Your own book server</h2>
      <p className={gallery.intro}>Most book servers have an OPDS address. Add it above:</p>
      <dl className={styles.servers}>
        <dt>Kavita</dt>
        <dd>Copy the OPDS URL from your user settings, under 3rd Party Clients. It looks like{' '}
          <code>http://192.168.1.20:5000/api/opds/your-api-key</code>. It needs no password.
          If you make a new key, use Change address above{desktop ? ': your downloads stay' : ''}.</dd>
        <dt>Komga</dt>
        <dd><code>http://192.168.1.20:25600/opds/v1.2/catalog</code>, with your Komga email and password.</dd>
        <dt>Calibre</dt>
        <dd>Start the content server, then add <code>http://192.168.1.20:8080/opds</code>.</dd>
        <dt>Monterrey</dt>
        <dd>{desktop ? 'Your' : 'The other'} server’s address followed by <code>/opds</code>, with your user name and a catalog token
          (Account → Catalog access) as the password.{desktop && ' To sync your reading too, connect it on the Server page instead.'}</dd>
      </dl>
    </section>}
  </>
}

// ---- One catalog ------------------------------------------------------------------------------

function CatalogView({ catalog, url, q, link, actions, onNavigate, onRead }: {
  catalog: string; url: string; q: string; link: string
  actions: ReactNode
  onNavigate: (path: string) => void
  onRead: (path: string) => void
}) {
  const [page, setPage] = useState<Page>()
  const [saved, setSaved] = useState<Catalog>()
  const [error, setError] = useState<{ message: string; ask?: Ask; address?: boolean }>()
  const [retry, setRetry] = useState(0)
  const [input, setInput] = useState(q)
  const [reading, setReading] = useState<{ entry: Entry; format: Format }>()
  const [readError, setReadError] = useState<{ entry: Entry; format?: Format; message: string; ask?: Ask }>()
  const [notice, setNotice] = useState('')
  const search = useRef<HTMLInputElement>(null)
  const request = useRef<AbortController>(null)
  const base = `${endpoint}/${encodeURIComponent(catalog)}`

  useEffect(() => {
    const controller = new AbortController()
    const path = q
      ? `${base}/search?${new URLSearchParams({ q, ...(link ? { link } : {}) })}`
      : `${base}/page${url ? `?${new URLSearchParams({ url })}` : ''}`
    api<Page>('GET', path, undefined, { signal: controller.signal }).then((loaded) => {
      if (controller.signal.aborted) return
      setPage(loaded)
      window.scrollTo({ top: 0 })
    }).catch((failure: Error) => {
      if (controller.signal.aborted) return
      setError({
        message: failure.message, ask: signInAsk(failure),
        address: failure instanceof ApiError && Boolean((failure.data as { address?: boolean } | undefined)?.address),
      })
    })
    return () => controller.abort()
  }, [base, url, q, link, retry])

  useEffect(() => {
    // The catalog's name and user before its first page arrives (or when it can't).
    const controller = new AbortController()
    api<Listing>('GET', endpoint, undefined, { signal: controller.signal })
      .then((listing) => setSaved(listing.catalogs.find((c) => c.id === catalog)))
      .catch(() => {})
    return () => controller.abort()
  }, [catalog, retry])

  useEffect(() => onCommand('find', () => search.current?.focus()), [])
  useEffect(() => () => request.current?.abort(), [])

  function reload() {
    setPage(undefined)
    setError(undefined)
    setRetry((n) => n + 1)
  }

  function go(href: string, title?: string) {
    if (title) opened(catalog, { href, title })
    onNavigate(catalogHref(catalog, { url: href }))
  }

  /** Opens a comic without downloading it: its pages come as they're read (B13.4). */
  async function stream(entry: Entry) {
    if (request.current) return
    const controller = request.current = new AbortController()
    setReadError(undefined)
    try {
      const { id } = await api<{ id: string }>('POST', `${base}/stream`, {
        title: entry.title, authors: entry.authors, cover: entry.cover, pages: entry.pages,
        format: entry.formats.find((format) => format.kind !== 'epub'), back: location.pathname + location.search,
      }, { signal: controller.signal })
      if (!controller.signal.aborted) onRead(readerHref(id))
    } catch (failure) {
      if (!controller.signal.aborted) setReadError({ entry, message: `${entry.title} couldn’t be opened. ${(failure as Error).message}` })
    } finally {
      if (!controller.signal.aborted) request.current = null
    }
  }

  async function read(entry: Entry, format: Format) {
    if (request.current) return
    const controller = request.current = new AbortController()
    setReading({ entry, format })
    setReadError(undefined)
    try {
      const id = await fetchBook(base, entry, format, controller.signal)
      if (!controller.signal.aborted) onRead(readerHref(id))
    } catch (failure) {
      if (!controller.signal.aborted) {
        setReadError({
          entry, format, ask: signInAsk(failure),
          message: `${entry.title} couldn’t be downloaded. ${(failure as Error).message}`,
        })
      }
    } finally {
      if (!controller.signal.aborted) {
        request.current = null
        setReading(undefined)
      }
    }
  }

  const name = page?.catalog.name ?? saved?.name ?? 'Catalog'
  const home = page ? page.home && !q : !url && !q
  const title = q ? `Search: ${q}` : page?.title || name
  const searchLink = page?.search ?? (link || undefined)
  const shown = page ? [...page.entries, ...(page.groups ?? []).flatMap((group) => group.entries)] : []
  const detail = shown.length <= 2
  // Keeping a book needs a place for it: the desktop always has one.
  const canKeep = desktop || Boolean(page?.canKeep)
  const canDownload = !desktop && Boolean(page?.canDownload)
  const places = page ? [...page.navigation, ...(page.groups ?? []).flatMap((g) => [...g.navigation, ...(g.href ? [{ title: g.title, href: g.href }] : [])])] : []
  const often = home && page ? oftenOpened(catalog, places.map((place) => place.href)) : []

  const fileHref = (entry: Entry, format: Format) =>
    `${base}/file?${new URLSearchParams({ url: format.href, kind: format.kind, title: entry.title })}`

  const renderPlaces = (places: Link[]) => <ul className={styles.places}>
    {places.map((place) => <li key={place.href}>
      <a href={catalogHref(catalog, { url: place.href })} onClick={(event) => {
        if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
        event.preventDefault()
        go(place.href, place.title)
      }}>
        <span className={styles.rowTitle} dir="auto">{place.title}</span>
        {place.about && <span className={styles.meta} dir="auto">{place.about}</span>}
        {place.count != null && <span className={styles.meta}>{place.count.toLocaleString()} {place.count === 1 ? 'title' : 'titles'}</span>}
      </a>
    </li>)}
  </ul>

  const renderEntries = (entries: Entry[]) => <ul className={`${gallery.gallery} ${detail ? styles.detail : ''}`}>
    {entries.map((entry, index) => <li key={`${entry.id}-${index}`} className={`${gallery.card} ${styles.entry}`}>
      <GalleryCover title={entry.title} author={entry.authors[0]}
        lazySrc={entry.cover ? `${base}/cover?${new URLSearchParams({ url: entry.cover })}` : undefined} />
      <div className={gallery.details}>
        {entry.resume && <p className="t-eyebrow">Continue</p>}
        <h3 className="t-card-title" dir="auto">{entry.title}</h3>
        {entry.authors.length > 0 && <p dir="auto">{entry.authors.join(', ')}</p>}
        {entry.progress ? <p className={styles.progress}>
          <progress max={100} value={entry.progress} aria-hidden="true" />
          {entry.progress === 100 ? 'Finished' : `${entry.progress}% read`}
        </p> : null}
        {entry.summary && !detail && <p className={styles.summary} dir="auto">{entry.summary}</p>}
        {entry.formats.length === 0 && !(desktop && entry.pages) && entry.otherFormats?.length
          ? <p>Not in a format Monterrey reads ({entry.otherFormats.join(', ')}).</p> : null}
      </div>
      <div className={styles.actions}>
        {desktop && entry.pages && <button type="button" className={shared.secondaryButton}
          aria-label={`Read ${entry.title}`} onClick={() => { void stream(entry) }}>Read</button>}
        {entry.formats[0] && canKeep && <button type="button" className={shared.secondaryButton} aria-disabled={Boolean(reading)}
          aria-label={`${desktop && entry.pages ? 'Download' : 'Read'} ${entry.title}`} onClick={() => { void read(entry, entry.formats[0]!) }}>
          {reading?.entry === entry ? 'Downloading…' : desktop && entry.pages ? 'Download' : 'Read'}
        </button>}
        {entry.formats[0] && canDownload && <a className={shared.secondaryButton} download
          href={fileHref(entry, entry.formats[0])} aria-label={`Download ${entry.title} to this device`}>Download</a>}
        {entry.open && <button type="button" className={shared.secondaryButton}
          aria-label={`Open ${entry.title}`} onClick={() => go(entry.open!)}>{entry.formats.length ? 'Details' : 'Open'}</button>}
      </div>
      {entry.formats.length > 1 && (canKeep || canDownload) && <details className={styles.formats}>
        <summary>Other formats</summary>
        <ul>
          {entry.formats.slice(1).map((format) => <li key={format.href}>
            {canKeep ? <button type="button" className={shared.linkButton} aria-disabled={Boolean(reading)}
              onClick={() => { void read(entry, format) }}>
              {format.label}{format.size ? ` · ${(format.size / 1048576).toFixed(1)} MB` : ''}
            </button>
              : <a href={fileHref(entry, format)} download>{format.label}{format.size ? ` · ${(format.size / 1048576).toFixed(1)} MB` : ''}</a>}
          </li>)}
        </ul>
      </details>}
      {detail && entry.summary && <p className={styles.summaryFull} dir="auto">{entry.summary}</p>}
      {detail && entry.related && entry.related.length > 0 && <ul className={styles.related}>
        {entry.related.map((related) => <li key={related.href}>
          <button type="button" className={shared.linkButton} onClick={() => go(related.href)}>{related.title || 'More'}</button>
        </li>)}
      </ul>}
      {readError?.entry === entry && !readError.ask && <p className={shared.error} role="alert">{readError.message}</p>}
    </li>)}
  </ul>

  return <>
    <Header eyebrow={home ? 'Catalog' : name} title={page || q || error ? title : 'Loading…'} actions={actions} />
    <nav className={styles.trail} aria-label="Catalog">
      <a href={catalogsPage} className={shared.secondaryButton} onClick={(event) => {
        event.preventDefault()
        onNavigate(catalogsPage)
      }}>All catalogs</a>
      {!home && <>
        <button type="button" className={shared.secondaryButton} onClick={() => history.back()}>Back</button>
        <a href={catalogHref(catalog)} className={shared.secondaryButton} onClick={(event) => {
          event.preventDefault()
          onNavigate(catalogHref(catalog))
        }}>{name} home</a>
      </>}
    </nav>

    {searchLink && <form role="search" aria-label={`Search ${name}`} className={gallery.search} onSubmit={(event) => {
      event.preventDefault()
      const words = input.trim()
      if (words) onNavigate(catalogHref(catalog, { q: words, link: searchLink }))
    }}>
      <label htmlFor="catalog-search">Search {name}</label>
      <div>
        <input ref={search} id="catalog-search" type="search" maxLength={200} value={input}
          onChange={(event) => setInput(event.target.value)} />
        <button type="submit" className={shared.primaryButton}>Search</button>
      </div>
    </form>}

    <div className={gallery.feedback} aria-live="polite">
      {!page && !error && <p>{q ? 'Searching…' : 'Opening the catalog…'}</p>}
      {reading && <p>{desktop ? 'Downloading' : 'Adding to the library:'} <strong>{reading.entry.title}</strong>…</p>}
    </div>

    {notice && <p className={gallery.notice} role="status">{notice}</p>}
    {(saved?.passwordUntilQuit || saved?.addressUntilQuit) && <p className={gallery.notice} role="status">
      Your computer’s keychain isn’t available, so Monterrey will ask for this catalog’s{' '}
      {saved.addressUntilQuit ? 'address' : 'password'} again after you quit.
    </p>}

    {error && (error.ask
      ? <CatalogSignIn key={saved?.user} endpoint={base} url={url || undefined} user={saved?.user ?? ''} message={error.message}
        ask={error.ask} onDone={(warning) => { setNotice(warning ?? ''); reload() }} />
      : <div>
        <p className={shared.error} role="alert">{error.message}</p>
        {error.address
          ? <ChangeAddress catalog={catalog} onDone={(warning) => { setNotice(warning ?? ''); reload() }} />
          : <button type="button" className={shared.secondaryButton} onClick={reload}>Try again</button>}
      </div>)}

    {readError?.ask && <CatalogSignIn endpoint={base} user={saved?.user ?? ''} message={readError.message} ask={readError.ask}
      onDone={(warning) => { setNotice(warning ?? ''); if (readError.format) void read(readError.entry, readError.format) }} />}

    {page?.offline && <p className={gallery.notice} role="status">
      You’re offline, or {name} can’t be reached. This is the copy from {page.savedAt ? new Date(page.savedAt).toLocaleString() : 'earlier'}.
    </p>}

    {readError && !readError.ask && !shown.includes(readError.entry) && <p className={shared.error} role="alert">{readError.message}</p>}

    {page?.facets?.map((facet) => <div key={facet.title} role="group" aria-label={facet.title} className={styles.facet}>
      <span className={styles.meta}>{facet.title}</span>
      {facet.links.map((link) => <button key={link.href} type="button" aria-pressed={Boolean(link.active)}
        onClick={() => go(link.href)}>
        {link.title}{link.count != null && <small> {link.count.toLocaleString()}</small>}
      </button>)}
    </div>)}

    {often.length > 0 && <section aria-labelledby="catalog-often">
      <h2 id="catalog-often" className="t-section-title">Shelves you open most</h2>
      {renderPlaces(often)}
    </section>}

    {page && page.navigation.length > 0 && renderPlaces(page.navigation)}
    {page && page.entries.length > 0 && renderEntries(page.entries)}

    {page?.groups?.map((group, index) => <section key={`${group.title}-${index}`} aria-labelledby={`catalog-group-${index}`}>
      <div className={styles.groupTitle}>
        <h2 id={`catalog-group-${index}`} className="t-section-title" dir="auto">{group.title || 'More books'}</h2>
        {group.href && <button type="button" className={shared.linkButton} aria-label={`More of ${group.title}`}
          onClick={() => go(group.href!, group.title)}>More</button>}
      </div>
      {group.navigation.length > 0 && renderPlaces(group.navigation)}
      {group.entries.length > 0 && renderEntries(group.entries)}
    </section>)}

    {page && !page.navigation.length && !page.entries.length && !page.groups?.length && <p>{q ? 'Nothing matches your search.' : 'This page is empty.'}</p>}

    {page && (page.previous || page.next) && <nav className={styles.trail} aria-label="Pages">
      {page.previous && <button type="button" className={shared.secondaryButton} onClick={() => go(page.previous!)}>Previous page</button>}
      {page.next && <button type="button" className={shared.secondaryButton} onClick={() => go(page.next!)}>Next page</button>}
    </nav>}
  </>
}

/** A new address for a catalog, such as one with a new key. */
function ChangeAddress({ catalog, onDone, onCancel }: {
  catalog: string; onDone: (warning?: string) => void; onCancel?: () => void
}) {
  const [url, setUrl] = useState('')
  const [saving, setSaving] = useState(false)
  const [failure, setFailure] = useState('')

  async function submit(event: FormEvent) {
    event.preventDefault()
    if (saving) return
    setSaving(true)
    setFailure('')
    try {
      const { warning } = await api<{ warning?: string }>('POST', `${endpoint}/${encodeURIComponent(catalog)}/address`, { url })
      onDone(warning)
    } catch (error) {
      setFailure((error as Error).message)
      setSaving(false)
    }
  }

  return <form className={styles.form} onSubmit={(event) => { void submit(event) }}>
    <label className={shared.field}>
      <span>New address</span>
      <input type="text" inputMode="url" required autoFocus autoComplete="off" spellCheck={false} value={url}
        onChange={(event) => setUrl(event.target.value)} />
    </label>
    <p className={styles.meta}>The catalog’s name and the books {desktop ? 'you downloaded' : 'added'} from it stay.</p>
    {failure && <p className={shared.error} role="alert">{failure}</p>}
    <div className={styles.actions}>
      <button type="submit" className={shared.primaryButton} aria-disabled={saving}>{saving ? 'Checking…' : 'Save address'}</button>
      {onCancel && <button type="button" className={shared.secondaryButton} onClick={onCancel}>Cancel</button>}
    </div>
  </form>
}
