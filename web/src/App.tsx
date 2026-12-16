import { lazy, Suspense, useEffect, useState } from 'react'
import { api, ApiError, bookPath, type BookDetail, type User } from './api'
import { retryLocalPdf } from './desktopPdfIndex'
import { AdminPage } from './pages/AdminPage'
import { AuthPage } from './pages/AuthPage'
import { DesktopActions, DesktopBookActions, DesktopChrome, DesktopWelcome, ServerLink } from './components/DesktopActions'
import { DesktopSettings } from './components/DesktopSettings'
import { DesktopProfile, DesktopStartupNotice, type StartupNotice } from './components/DesktopProfile'
import { DesktopFolders } from './components/DesktopFolders'
import { LibraryBackup, LocalBookActions } from './components/DesktopCatalog'
import { OpenedPanel, OpenFailureAnnouncement } from './components/OpenedPanel'
import { BookDetailPage } from './pages/BookDetailPage'
import { CatalogsPage } from './pages/CatalogsPage'
import { GutenbergPage } from './pages/GutenbergPage'
import { MangaPage } from './pages/MangaPage'
import { LibraryPage } from './pages/LibraryPage'
import { ServerPage } from './pages/ServerPage'
import styles from './pages/pages.module.css'
import { catalogsPage, desktop, folderHref, gutenbergPage, mangaPage, useLocalFolders, useServerStatus } from './platform'
import { OpenResultsContext, useOpenResults, type OpenBatch } from './desktopOpen'
import { useAppAppearance } from './useAppAppearance'
import { openDesktopSettings } from './desktopSettings'
import { useCoverWidth } from './libraryAppearance'
import { ReadingPreferencesProvider } from './reader/ReadingPreferences'
import { presentationKind, type PresentationKind } from './reader/typography'

const BookReader = lazy(() => import('./reader/BookReader'))

type Phase = { kind: 'loading' } | { kind: 'setup' } | { kind: 'signin' } |
  { kind: 'ready'; user: User } | { kind: 'offline'; error: string }

function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

function DesktopLink({ href, children }: { href: string; children: string }) {
  return <a href={href} className={styles.secondaryButton} onClick={(event) => {
    if (!event.ctrlKey && !event.metaKey && !event.altKey && !event.shiftKey) {
      event.preventDefault()
      navigate(href)
    }
  }}>{children}</a>
}

function BookRoute({ id, read, user, appDark, reportPresentation }: {
  id: string
  read: boolean
  user: User
  appDark: boolean
  reportPresentation?: (value: { id: string; kind: PresentationKind }) => void
}) {
  const [book, setBook] = useState<BookDetail>()
  const [error, setError] = useState('')
  const [unavailable, setUnavailable] = useState(false)
  const [revision, setRevision] = useState(0)
  const [retrying, setRetrying] = useState(false)
  const back = libraryHref()

  useEffect(() => {
    let request: AbortController | undefined
    let waiting = desktop
    function load() {
      request?.abort()
      const controller = request = new AbortController()
      void api<BookDetail>('GET', bookPath(id), undefined, { signal: controller.signal })
        .then((detail) => {
          if (controller.signal.aborted) return
          waiting = detail.pdfImport?.state === 'pending' ||
            (!read && detail.format === 'pdf' && !detail.pdfImport && !detail.pdfLocked && !detail.cover && !detail.readingUnavailable)
          setError('')
          setUnavailable(false)
          setBook(detail)
          if (read) reportPresentation?.({ id, kind: presentationKind(detail) })
        })
        .catch((e: Error) => {
          if (controller.signal.aborted) return
          setBook(undefined)
          setUnavailable(desktop && e instanceof ApiError && e.status === 404)
          setError(e.message)
        })
    }
    const refreshPending = () => { if (waiting || !read) load() }
    if (desktop) addEventListener('monterrey:library-changed', refreshPending)
    load()
    return () => {
      request?.abort()
      removeEventListener('monterrey:library-changed', refreshPending)
    }
  }, [id, read, revision, reportPresentation])

  async function retryImport() {
    setRetrying(true)
    setError('')
    try {
      const result = await retryLocalPdf(id)
      if (result.id !== id) navigate(`/${read ? 'read' : 'books'}/${encodeURIComponent(result.id)}${location.search}`)
      else {
        setBook((current) => current && { ...current, pdfImport: { state: 'pending' } })
        setRevision((n) => n + 1)
        dispatchEvent(new Event('monterrey:library-changed'))
      }
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setRetrying(false)
    }
  }

  if (book?.pdfImport) return <main className={styles.page}>
    <a className={styles.navLink} href={back}>‹ Library</a>
    <h1 className="t-screen-title">{book.title}</h1>
    {book.pdfImport.state === 'pending' && !error
      ? <p className={styles.shelfStatus} role="status">Checking PDF…</p>
      : <div className={styles.shelfStatus} role="alert">
        <p className={styles.error}>{error || (book.pdfImport.state === 'failed' && book.pdfImport.message)}</p>
        <button type="button" className={styles.secondaryButton} disabled={retrying}
          onClick={() => { void retryImport() }}>Retry PDF</button>
      </div>}
  </main>

  if (error || !book) return <main className={styles.page}>
    <a className={styles.navLink} href={back}>‹ Library</a>
    {unavailable && <h1 className="t-screen-title">Book unavailable</h1>}
    {error ? <div className={styles.shelfStatus} role="alert">
      <p className={styles.error}>{error}</p>
      <button type="button" className={styles.secondaryButton} onClick={() => {
        setError('')
        setRevision((n) => n + 1)
      }}>Retry</button>
      {unavailable && <DesktopActions />}
    </div> : <p className={styles.shelfStatus} role="status">Loading book…</p>}
  </main>

  // Old bookmarks and direct reader URLs should still give useful book details.
  return read && !book.readingUnavailable
    ? <Suspense fallback={<p className={styles.shelfStatus} role="status">Opening book…</p>}>
        <BookReader book={book} user={user} appDark={appDark} />
      </Suspense>
    : <main className={styles.page}>
        <BookDetailPage key={JSON.stringify(book.desktop)} book={book} back={back}
          localActions={desktop && book.desktop?.local ? <LocalBookActions book={book}
            onChange={() => setRevision((n) => n + 1)} onHidden={() => navigate(back)} /> : undefined}
          actions={desktop
          ? <DesktopBookActions book={book} onChange={() => setRevision((n) => n + 1)} />
          : undefined} />
      </main>
}

function libraryHref() {
  try {
    const value = sessionStorage.getItem('monterrey.shelf')
    if (value?.startsWith('/?')) return value
  } catch {
    // Browsing still works without web storage.
  }
  return '/'
}

/** The app; Monterrey Desktop adds its window-level behaviour (menus, shortcuts). */
export default function App() {
  if (!desktop) return <Routes />
  return <DesktopProfile>
    {(startup) => <DesktopRoutes startup={startup} />}
  </DesktopProfile>
}

function DesktopRoutes({ startup }: { startup: StartupNotice | null }) {
  const batches = useOpenResults()
  return <OpenResultsContext value={batches.length > 0}>
    <OpenFailureAnnouncement batches={batches} />
    <Routes startup={startup} opened={batches} />
    <DesktopChrome />
  </OpenResultsContext>
}

function Routes({ startup, opened }: { startup?: StartupNotice | null; opened?: OpenBatch[] }) {
  const [readerPresentation, setReaderPresentation] = useState<{ id: string; kind: PresentationKind }>()
  const [phase, setPhase] = useState<Phase>({ kind: 'loading' })
  const [page, setPage] = useState(() => location.pathname + location.search)
  const [path, query] = page.split('?', 2)
  const appearance = useAppAppearance()
  const { choice: theme, choose: setTheme } = appearance
  const [coverWidth, setCoverWidth] = useCoverWidth()
  const [retry, setRetry] = useState(0)
  const [signingOut, setSigningOut] = useState(false)
  const [signOutError, setSignOutError] = useState('')
  const [server, setServer] = useServerStatus()
  const folders = useLocalFolders(path === '/')

  useEffect(() => {
    const onPop = () => setPage(location.pathname + location.search)
    const expired = () => setPhase((current) => current.kind === 'ready' ? { kind: 'signin' } : current)
    addEventListener('popstate', onPop)
    addEventListener('monterrey:session-expired', expired)
    return () => {
      removeEventListener('popstate', onPop)
      removeEventListener('monterrey:session-expired', expired)
    }
  }, [])

  useEffect(() => {
    const controller = new AbortController()
    const options = { signal: controller.signal }
    ;(async () => {
      try {
        const { needsSetup } = await api<{ needsSetup: boolean }>('GET', '/api/setup', undefined, options)
        if (needsSetup) return setPhase({ kind: 'setup' })
        const { user } = await api<{ user: User }>('GET', '/api/me', undefined, options)
        setPhase({ kind: 'ready', user })
      } catch (e) {
        if (controller.signal.aborted) return
        if (e instanceof ApiError && e.status === 401) setPhase({ kind: 'signin' })
        else setPhase({ kind: 'offline', error: (e as Error).message })
      }
    })()
    return () => controller.abort()
  }, [retry])

  async function signOut() {
    setSigningOut(true)
    setSignOutError('')
    try {
      await api('POST', '/api/auth/logout')
      setPhase({ kind: 'signin' })
    } catch (error) {
      if (error instanceof ApiError && error.status === 401) setPhase({ kind: 'signin' })
      else setSignOutError('Could not sign out. Try again when the server is reachable.')
    } finally {
      setSigningOut(false)
    }
  }

  if (phase.kind === 'loading') return <main className={styles.authPage}><p role="status">Connecting…</p></main>
  if (phase.kind === 'offline') return <main className={styles.authPage}>
    <div className={styles.card}>
      <p className={styles.error} role="alert">The server could not be reached. {phase.error}</p>
      <button type="button" className={styles.secondaryButton} onClick={() => {
        setPhase({ kind: 'loading' })
        setRetry((n) => n + 1)
      }}>Retry</button>
    </div>
  </main>
  if (phase.kind === 'setup' || phase.kind === 'signin')
    return <AuthPage mode={phase.kind} onDone={(user) => setPhase({ kind: 'ready', user })} />

  const { user } = phase
  const route = /^\/(books|read)\/([a-zA-Z0-9_-]+)$/.exec(path)
  const book = route && <BookRoute key={path} id={route[2]} read={route[1] === 'read'} user={user} appDark={appearance.dark}
    reportPresentation={desktop ? setReaderPresentation : undefined} />
  const kind = route?.[1] === 'read' && readerPresentation?.id === route[2] ? readerPresentation.kind : 'defaults'
  // Monterrey Desktop has no accounts of its own: its library is the folders on this
  // computer, plus a Monterrey server's books once signed in on the Server page.
  if (desktop) {
    const account = server?.account
    const folder = new URLSearchParams(query).get('folder') ?? ''
    const sources = account ? [
      { value: '', label: 'Everywhere' },
      { value: 'computer', label: 'On this computer' },
      { value: 'server', label: `On ${account.name}` },
    ] : undefined
    const settingsButton = <button className={styles.secondaryButton} type="button"
      onClick={(event) => openDesktopSettings({ trigger: event.currentTarget })}>Settings</button>
    return <ReadingPreferencesProvider key={user.id} user={user.id}>
      {book || (path === gutenbergPage ? <main className={styles.page}>
        <GutenbergPage
          actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><DesktopActions />{settingsButton}</>}
          library={<DesktopLink href={libraryHref()}>View library</DesktopLink>}
          onRead={navigate}
        />
      </main> : path === mangaPage ? <main className={styles.page}>
        <MangaPage actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><DesktopActions />{settingsButton}</>} />
      </main> : path === catalogsPage ? <main className={styles.page}>
        <CatalogsPage query={query ?? ''} onNavigate={navigate} onRead={navigate}
          actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><DesktopActions />{settingsButton}</>} />
      </main> : path === '/server' ? <main className={styles.page}>
        <ServerPage back={libraryHref()} onChange={setServer} />
      </main> : <main className={styles.page}>
        {startup && <DesktopStartupNotice reason={startup} />}
        {opened && <OpenedPanel batches={opened} />}
        <DesktopFolders folders={folders} current={folder} onNavigate={(id) => navigate(folderHref(id))} />
        <LibraryPage key={JSON.stringify([folder, account?.address])}
          sources={folder ? undefined : sources} folder={folder} localFolders={folders}
          onFolderChange={(id) => navigate(folderHref(id))}
          coverWidth={coverWidth} setCoverWidth={setCoverWidth}
          headerActions={<><DesktopLink href={gutenbergPage}>Project Gutenberg</DesktopLink>
            <DesktopLink href={mangaPage}>Manga</DesktopLink>
            <DesktopLink href={catalogsPage}>Catalogs</DesktopLink>
            <DesktopActions /><LibraryBackup /><ServerLink status={server} />{settingsButton}</>}
          emptyLibrary={<DesktopWelcome />} />
      </main>)}
      <DesktopSettings appearance={appearance} coverWidth={coverWidth} setCoverWidth={setCoverWidth}
        openServer={() => navigate('/server')} readingKind={kind} />
    </ReadingPreferencesProvider>
  }

  if (book) return book
  const themeButton = <button className={styles.circleButton} type="button" title={`Theme: ${theme}`}
    aria-label="Switch theme"
    onClick={() => setTheme(theme === 'system' ? 'paper-night' : theme === 'paper-night' ? 'paper' : 'system')}>
    {theme === 'system' ? '◐' : theme === 'paper' ? '☀' : '☾'}
  </button>
  const onAdmin = path === '/admin' || path.startsWith('/admin/')
  const actions = <>
    <a href="/admin" className={`t-tab ${styles.navLink} ${styles.accountLink}`}
      aria-current={onAdmin ? 'page' : undefined}
      onClick={(e) => { if (!e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) { e.preventDefault(); navigate('/admin') } }}
    >{user.isAdmin ? 'Admin' : 'Account'}</a>
    {themeButton}
    <button className={`${styles.avatar} t-avatar`} type="button" disabled={signingOut}
      title={`Signed in as ${user.username}. Click to sign out.`}
      aria-label="Sign out" onClick={() => { void signOut() }}>
      {user.username[0]?.toUpperCase()}
    </button>
  </>

  return <main className={styles.page}>
    {signOutError && <p className={styles.error} role="alert">{signOutError}</p>}
    {onAdmin ? <>
      <header className={styles.header}>
        <h1 className="t-screen-title">{user.isAdmin ? 'Admin' : 'Account'}</h1>
        <nav className={styles.headerActions} aria-label="Account controls">
          <a href={libraryHref()} className={`t-tab ${styles.navLink}`}
            onClick={(e) => { if (!e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) { e.preventDefault(); navigate(libraryHref()) } }}
          >Library</a>
          {actions}
        </nav>
      </header>
      <div className={styles.rule} />
      <AdminPage me={user} />
    </> : <LibraryPage key={user.id} headerActions={actions} coverWidth={coverWidth} setCoverWidth={setCoverWidth}
      emptyLibrary={<div className={styles.welcome}>
        <p className="t-card-title">No books yet</p>
        {user.isAdmin ? <>
          <p className={`t-body ${styles.secondary}`}>Choose the folders that hold your books, and each becomes a library.</p>
          <div className={styles.welcomeActions}>
            <a href="/admin" className={styles.primaryButton}
              onClick={(e) => { if (!e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) { e.preventDefault(); navigate('/admin') } }}>
              Add a library
            </a>
          </div>
        </> : <p className={`t-body ${styles.secondary}`}>An admin of this server hasn't added a library you can see yet.</p>}
      </div>} />}
  </main>
}
