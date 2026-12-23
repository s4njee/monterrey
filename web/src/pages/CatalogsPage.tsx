// Monterrey Desktop's OPDS catalogs (SA-1): the reader's list of catalogs, and
// one catalog's pages. The desktop fetches every feed, cover and book itself
// (desktop/core/src/opds.rs); this page only shows what it returns.
import { useEffect, useRef, useState, type FormEvent, type ReactNode } from 'react'
import { api, ApiError, readerHref } from '../api'
import { GalleryCover } from '../components/GalleryCover'
import { catalogsPage, onCommand } from '../platform'
import { CatalogSignIn, LoginFields, loginBody, noLogin, signInAsk, type Ask } from './CatalogSignIn'
import styles from './catalogs.module.css'
import gallery from './gutenberg.module.css'
import shared from './pages.module.css'

type Catalog = {
  id: string; name: string; user?: string; token?: boolean; address: string
  passwordUntilQuit?: boolean; addressUntilQuit?: boolean
}
type Suggestion = { name: string; url: string; about: string; user: string }
type Listing = { catalogs: Catalog[]; suggestions: Suggestion[] }
type Link = { title: string; href: string; about?: string; count?: number }
type Format = { kind: string; href: string; label: string; size?: number }
type Entry = {
  id: string; title: string; authors: string[]; summary?: string; cover?: string; open?: string
  formats: Format[]; otherFormats?: string[]; related?: Link[]; progress?: number; resume?: boolean
}
type Page = {
  title: string; url: string; navigation: Link[]; entries: Entry[]
  next?: string; previous?: string; search?: string; total?: number
  catalog: { id: string; name: string; user: string }; home: boolean
  offline?: boolean; savedAt?: number
}

const endpoint = '/api/local/catalogs'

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
    <nav className={shared.headerActions} aria-label="Desktop controls">{actions}</nav>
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
    setForm({ url: suggestion.url, name: suggestion.name, login: noLogin })
    setAsk(undefined)
    setUserHint(suggestion.user)
    setAddError('')
    userField.current?.focus()
  }

  async function remove(catalog: Catalog) {
    if (removing || !confirm(`Remove ${catalog.name} from your catalogs? Books you downloaded from it stay in your library.`)) return
    setRemoving(catalog.id)
    try {
      setListing(await api<Listing>('DELETE', `${endpoint}/${encodeURIComponent(catalog.id)}`))
    } catch (error) {
      setNotice(`${catalog.name} couldn’t be removed. ${(error as Error).message}`)
    } finally {
      setRemoving(undefined)
    }
  }

  return <>
    <Header eyebrow="Discover" title="Catalogs" actions={actions} />
    <p className={gallery.intro}>
      Browse online libraries that use OPDS, the standard way reading apps share books, and download
      what you want to read into your library. Monterrey only goes online when you open a catalog.
    </p>
    {notice && <p className={gallery.notice} role="status">{notice}</p>}
    {loadError && <p className={shared.error} role="alert">{loadError}</p>}
    {!listing && !loadError && <p role="status">Loading your catalogs…</p>}

    {listing && listing.catalogs.length > 0 && <section aria-labelledby="catalogs-yours">
      <h2 id="catalogs-yours" className="t-section-title">Your catalogs</h2>
      <ul className={styles.list}>
        {listing.catalogs.map((catalog) => <li key={catalog.id} className={styles.row}>
          <div className={styles.rowEdit}>
            <a className={styles.rowTitle} href={catalogHref(catalog.id)} dir="auto" onClick={(event) => {
              if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
              event.preventDefault()
              onNavigate(catalogHref(catalog.id))
            }}>{catalog.name}</a>
            <p className={styles.meta}>{catalog.address}{catalog.user ? ` · signed in as ${catalog.user}` : catalog.token ? ' · signed in with a token' : ''}</p>
            {moving === catalog.id && <ChangeAddress catalog={catalog.id} onDone={(warning) => {
              setMoving(undefined)
              if (warning) setNotice(warning)
              onNavigate(catalogHref(catalog.id))
            }} onCancel={() => setMoving(undefined)} />}
          </div>
          {moving !== catalog.id && <div className={styles.rowActions}>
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

    <section aria-labelledby="catalogs-add">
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
        <p className={styles.meta}>A password, token or key in the address is kept in your computer’s keychain and sent only to this catalog.</p>
        {addError && <p className={shared.error} role="alert">{addError}</p>}
        <div>
          <button type="submit" className={shared.primaryButton} aria-disabled={adding}>
            {adding ? 'Adding…' : 'Add catalog'}
          </button>
        </div>
      </form>
    </section>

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

    <section aria-labelledby="catalogs-own">
      <h2 id="catalogs-own" className="t-section-title">Your own book server</h2>
      <p className={gallery.intro}>Most book servers have an OPDS address. Add it above:</p>
      <dl className={styles.servers}>
        <dt>Kavita</dt>
        <dd>Copy the OPDS URL from your user settings, under 3rd Party Clients. It looks like{' '}
          <code>http://192.168.1.20:5000/api/opds/your-api-key</code>. It needs no password.
          If you make a new key, use Change address above: your downloads stay.</dd>
        <dt>Komga</dt>
        <dd><code>http://192.168.1.20:25600/opds/v1.2/catalog</code>, with your Komga email and password.</dd>
        <dt>Calibre</dt>
        <dd>Start the content server, then add <code>http://192.168.1.20:8080/opds</code>.</dd>
        <dt>Monterrey</dt>
        <dd>Your server’s address followed by <code>/opds</code>, with your user name and a catalog token
          (Account → Catalog access) as the password. To sync your reading too, connect it on the Server page instead.</dd>
      </dl>
    </section>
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
  const [readError, setReadError] = useState<{ entry: Entry; format: Format; message: string; ask?: Ask }>()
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

  function go(href: string) {
    onNavigate(catalogHref(catalog, { url: href }))
  }

  async function read(entry: Entry, format: Format) {
    if (request.current) return
    const controller = request.current = new AbortController()
    setReading({ entry, format })
    setReadError(undefined)
    try {
      const { id } = await api<{ id: string }>('POST', `${base}/read`,
        { href: format.href, kind: format.kind, title: entry.title }, { signal: controller.signal })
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
  const detail = (page?.entries.length ?? 0) <= 2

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
      {reading && <p>Downloading <strong>{reading.entry.title}</strong>…</p>}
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
      onDone={(warning) => { setNotice(warning ?? ''); void read(readError.entry, readError.format) }} />}

    {page?.offline && <p className={gallery.notice} role="status">
      You’re offline, or {name} can’t be reached. This is the copy from {page.savedAt ? new Date(page.savedAt).toLocaleString() : 'earlier'}.
    </p>}

    {readError && !readError.ask && !page?.entries.includes(readError.entry) && <p className={shared.error} role="alert">{readError.message}</p>}

    {page && page.navigation.length > 0 && <ul className={styles.places}>
      {page.navigation.map((place) => <li key={place.href}>
        <a href={catalogHref(catalog, { url: place.href })} onClick={(event) => {
          if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return
          event.preventDefault()
          go(place.href)
        }}>
          <span className={styles.rowTitle} dir="auto">{place.title}</span>
          {place.about && <span className={styles.meta} dir="auto">{place.about}</span>}
          {place.count != null && <span className={styles.meta}>{place.count.toLocaleString()} {place.count === 1 ? 'title' : 'titles'}</span>}
        </a>
      </li>)}
    </ul>}

    {page && page.entries.length > 0 && <ul className={`${gallery.gallery} ${detail ? styles.detail : ''}`}>
      {page.entries.map((entry, index) => <li key={`${entry.id}-${index}`} className={`${gallery.card} ${styles.entry}`}>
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
          {entry.formats.length === 0 && entry.otherFormats?.length
            ? <p>Not in a format Monterrey reads ({entry.otherFormats.join(', ')}).</p> : null}
        </div>
        <div className={styles.actions}>
          {entry.formats[0] && <button type="button" className={shared.secondaryButton} aria-disabled={Boolean(reading)}
            aria-label={`Read ${entry.title}`} onClick={() => { void read(entry, entry.formats[0]!) }}>
            {reading?.entry === entry ? 'Downloading…' : 'Read'}
          </button>}
          {entry.open && <button type="button" className={shared.secondaryButton}
            aria-label={`Open ${entry.title}`} onClick={() => go(entry.open!)}>{entry.formats.length ? 'Details' : 'Open'}</button>}
        </div>
        {entry.formats.length > 1 && <details className={styles.formats}>
          <summary>Other formats</summary>
          <ul>
            {entry.formats.slice(1).map((format) => <li key={format.href}>
              <button type="button" className={shared.linkButton} aria-disabled={Boolean(reading)}
                onClick={() => { void read(entry, format) }}>
                {format.label}{format.size ? ` · ${(format.size / 1048576).toFixed(1)} MB` : ''}
              </button>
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
    </ul>}

    {page && !page.navigation.length && !page.entries.length && <p>{q ? 'Nothing matches your search.' : 'This page is empty.'}</p>}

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
    <p className={styles.meta}>The catalog’s name and the books you downloaded from it stay.</p>
    {failure && <p className={shared.error} role="alert">{failure}</p>}
    <div className={styles.actions}>
      <button type="submit" className={shared.primaryButton} aria-disabled={saving}>{saving ? 'Checking…' : 'Save address'}</button>
      {onCancel && <button type="button" className={shared.secondaryButton} onClick={onCancel}>Cancel</button>}
    </div>
  </form>
}
