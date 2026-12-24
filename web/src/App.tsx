import { lazy, startTransition, Suspense, useEffect, useState, type ReactNode } from 'react'
import { api, ApiError, bookPath, navigate, seriesPath, type BookDetail, type User } from './api'
import { Me, mayDo } from './access'
import { retryLocalPdf } from './desktopPdfIndex'
import { Link } from './components/Link'
import { PrivateLock } from './components/PrivateShelves'
import { Private, usePrivateShelves } from './private'
import { roles, type Role } from './filters'
import { listsPage } from './personal'
import type { StartupNotice } from './components/DesktopProfile'
import { parts } from './desktopParts'
import { LibraryPage } from './pages/LibraryPage'
import { KeepForOffline } from './components/KeepForOffline'
import { backOnline, kept, offlinePage, removeAllKept, sendChanges, unsent, useKept } from './offline/kept'
import styles from './pages/pages.module.css'
import { browsePage, catalogsPage, desktop, downloadBooks, folderHref, gutenbergPage, joinPage, mangaPage, notesPage, statsPage, useLocalFolders, useServerStatus, wordsPage } from './platform'
import { useNotesFolder } from './notesFolder'
import { OpenResultsContext, useOpenResults, type OpenBatch } from './desktopOpen'
import { useAppAppearance } from './useAppAppearance'
import { openDesktopSettings } from './desktopSettings'
import { onDemand } from './onDemand'
import { useCoverWidth } from './libraryAppearance'
import { useReducedMotion } from './inputSettings'
import { presentationKind, type PresentationKind } from './reader/typography'

// Each page is a script of its own, loaded when it's first opened; the library is the one that's
// there from the start (B16.12).
const BookReader = onDemand(() => import('./reader/BookReader').then((m) => m.default), <p className={styles.shelfStatus} role="status">Opening book…</p>)
const AdminBookActions = onDemand(() => import('./components/AdminActions').then((m) => m.AdminBookActions), null)
const AdminPage = lazy(() => import('./pages/AdminPage').then((m) => ({ default: m.AdminPage })))
const AuthPage = lazy(() => import('./pages/AuthPage').then((m) => ({ default: m.AuthPage })))
const BookDetailPage = onDemand(() => import('./pages/BookDetailPage').then((m) => m.BookDetailPage), <p className={styles.shelfStatus} role="status">Loading book…</p>)
const BrowsePage = lazy(() => import('./pages/BrowsePage').then((m) => ({ default: m.BrowsePage })))
const CatalogsPage = lazy(() => import('./pages/CatalogsPage').then((m) => ({ default: m.CatalogsPage })))
const GutenbergPage = lazy(() => import('./pages/GutenbergPage').then((m) => ({ default: m.GutenbergPage })))
const JoinPage = lazy(() => import('./pages/JoinPage').then((m) => ({ default: m.JoinPage })))
const KavitaPlace = lazy(() => import('./components/KavitaPlace').then((m) => ({ default: m.KavitaPlace })))
const ListPage = lazy(() => import('./pages/ListsPage').then((m) => ({ default: m.ListPage })))
const ListsPage = lazy(() => import('./pages/ListsPage').then((m) => ({ default: m.ListsPage })))
const MangaPage = lazy(() => import('./pages/MangaPage').then((m) => ({ default: m.MangaPage })))
const NotesPage = lazy(() => import('./pages/NotesPage').then((m) => ({ default: m.NotesPage })))
const OfflinePage = lazy(() => import('./pages/OfflinePage').then((m) => ({ default: m.OfflinePage })))
const SeriesPage = lazy(() => import('./pages/SeriesPage').then((m) => ({ default: m.SeriesPage })))
const ServerPage = lazy(() => import('./pages/ServerPage').then((m) => ({ default: m.ServerPage })))
const StatsPage = lazy(() => import('./pages/StatsPage').then((m) => ({ default: m.StatsPage })))
const TasksPage = lazy(() => import('./pages/TasksPage').then((m) => ({ default: m.TasksPage })))
const WordsPage = lazy(() => import('./pages/WordsPage').then((m) => ({ default: m.WordsPage })))

type Phase = { kind: 'loading' } | { kind: 'setup' } | { kind: 'signin' } |
  { kind: 'ready'; user: User; /** The server can't be reached: only kept books open (B12.1). */ away?: boolean } | { kind: 'offline'; error: string }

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
  const [notice, setNotice] = useState('')
  const back = libraryHref()

  useEffect(() => { void (read ? BookReader : BookDetailPage).load().catch(() => {}) }, [read])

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
      {unavailable && <parts.DesktopActions />}
    </div> : <p className={styles.shelfStatus} role="status">Loading book…</p>}
  </main>

  // Old bookmarks and direct reader URLs should still give useful book details.
  return (read || book.stream) && !book.readingUnavailable
    ? <BookReader book={book} user={user} appDark={appDark} />
    : <main className={styles.page}>
        <BookDetailPage key={`${JSON.stringify(book.desktop)}${desktop ? '' : revision}`} book={book} back={back}
          localActions={desktop && book.desktop?.local ? <parts.LocalBookActions book={book}
            onChange={() => setRevision((n) => n + 1)} onHidden={() => navigate(back)} />
            : !desktop && mayDo(user).edit ? <AdminBookActions book={book} gone={() => navigate(back)}
              changed={(message) => { setNotice(message); setRevision((n) => n + 1) }} /> : undefined}
          notice={notice}
          kavita={book.kavita && <Suspense><KavitaPlace book={book} name={book.kavita} onTaken={() => setRevision((n) => n + 1)} /></Suspense>}
          actions={desktop
          ? <parts.DesktopBookActions book={book} onChange={() => setRevision((n) => n + 1)} />
          : <KeepForOffline book={book} user={user} />} />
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

const opening = <main className={styles.authPage}><p role="status">Opening…</p></main>

/** The app; Monterrey Desktop adds its window-level behaviour (menus, shortcuts). */
export default function App() {
  if (!desktop) return <Suspense fallback={opening}><Routes /></Suspense>
  return <parts.DesktopProfile>
    {(startup) => <Suspense fallback={opening}><DesktopRoutes startup={startup} /></Suspense>}
  </parts.DesktopProfile>
}

function DesktopRoutes({ startup }: { startup: StartupNotice | null }) {
  useNotesFolder()
  const batches = useOpenResults()
  return <OpenResultsContext value={batches.length > 0}>
    <parts.OpenFailureAnnouncement batches={batches} />
    <Routes startup={startup} opened={batches} />
    <parts.DesktopChrome />
  </OpenResultsContext>
}

function Routes({ startup, opened }: { startup?: StartupNotice | null; opened?: OpenBatch[] }) {
  const [readerPresentation, setReaderPresentation] = useState<{ id: string; kind: PresentationKind }>()
  const [phase, setPhase] = useState<Phase>({ kind: 'loading' })
  const [page, setPage] = useState(() => location.pathname + location.search)
  const [path, query] = page.split('?', 2)
  const appearance = useAppAppearance()
  useReducedMotion()
  const { choice: theme, choose: setTheme } = appearance
  const [coverWidth, setCoverWidth] = useCoverWidth()
  const [retry, setRetry] = useState(0)
  const [signingOut, setSigningOut] = useState(false)
  const [signOutError, setSignOutError] = useState('')
  const [server, setServer] = useServerStatus()
  const folders = useLocalFolders(path === '/')
  const shelves = usePrivateShelves(phase.kind !== 'ready' ? undefined : desktop ? server?.account ? `${server.account.address} ${server.account.username}` : undefined : String(phase.user.id))
  const shown = (content: ReactNode) => <Private value={shelves}>{content}</Private>
  const keptBooks = useKept()

  useEffect(() => {
    // The page that's open stays until the next one's script has come.
    const onPop = () => startTransition(() => setPage(location.pathname + location.search))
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
    // With books to go on with, a server that doesn't answer isn't waited for.
    const had = kept()
    const away = had?.books.some((b) => !b.partial) ? had.user : undefined
    let gaveUp = false
    const slow = away && setTimeout(() => { gaveUp = true; controller.abort() }, 6000)
    ;(async () => {
      try {
        const { needsSetup } = await api<{ needsSetup: boolean }>('GET', '/api/setup', undefined, options)
        if (needsSetup) return setPhase({ kind: 'setup' })
        const { user } = await api<{ user: User }>('GET', '/api/me', undefined, options)
        clearTimeout(slow)
        await backOnline(user)
        if (!controller.signal.aborted) setPhase({ kind: 'ready', user })
      } catch (e) {
        if (controller.signal.aborted && !gaveUp) return
        if (e instanceof ApiError && e.status === 401) setPhase({ kind: 'signin' })
        else if (away) setPhase({ kind: 'ready', user: away, away: true })
        else setPhase({ kind: 'offline', error: (e as Error).message })
      }
    })()
    return () => { clearTimeout(slow); controller.abort() }
  }, [retry])

  // Back on the network: who's signed in is asked again, without leaving the page.
  const isAway = phase.kind === 'ready' && Boolean(phase.away)
  useEffect(() => {
    if (desktop) return
    const again = () => { if (isAway) setRetry((n) => n + 1); else void sendChanges() }
    addEventListener('online', again)
    const timer = setInterval(() => { if (!document.hidden && (isAway || unsent() > 0)) again() }, 30_000)
    return () => { removeEventListener('online', again); clearInterval(timer) }
  }, [isAway])

  async function signOut() {
    if (keptBooks.length && !confirm(`Sign out? The ${keptBooks.length === 1 ? 'book' : `${keptBooks.length} books`} kept for offline will be removed from this browser.`)) return
    setSigningOut(true)
    setSignOutError('')
    try {
      await sendChanges()
      if (unsent() > 0) return setSignOutError('Some of your places or notes haven’t reached the server yet. Try again when it can be reached.')
      await api('POST', '/api/auth/logout')
      await removeAllKept()
      setPhase({ kind: 'signin' })
    } catch (error) {
      if (error instanceof ApiError && error.status === 401) {
        await removeAllKept()
        setPhase({ kind: 'signin' })
      } else setSignOutError('Could not sign out. Try again when the server is reachable.')
    } finally {
      setSigningOut(false)
    }
  }

  // An invite is for someone new, even in a browser where another reader is signed in.
  if (!desktop && path === joinPage) return <JoinPage onDone={(user) => { navigate('/'); setPhase({ kind: 'ready', user }) }}
    signIn={() => navigate('/')} />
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
    return <AuthPage mode={phase.kind} onDone={(user) => { void backOnline(user).then(() => setPhase({ kind: 'ready', user })) }} />

  const { user } = phase
  const route = /^\/(books|read)\/([a-zA-Z0-9_-]+)$/.exec(path)
  const book = route && <BookRoute key={path} id={route[2]} read={route[1] === 'read'} user={user} appDark={appearance.dark}
    reportPresentation={desktop ? setReaderPresentation : undefined} />
  const inSeries = /^\/series\/([a-zA-Z0-9_-]+)$/.exec(path)
  const inList = /^\/lists\/([a-zA-Z0-9_-]+)$/.exec(path)
  const role = path.startsWith(`${browsePage}/`) ? path.slice(browsePage.length + 1) : 'author'
  /** The pages of Epic 10, the same on the web and in Monterrey Desktop. */
  const personalPage = (actions: ReactNode) => inList ? <ListPage key={`${path} ${shelves.version}`} id={inList[1]} downloadable={Boolean(server?.account)} />
    : path === listsPage ? <ListsPage key={shelves.version} actions={actions} />
    : path === statsPage ? <StatsPage key={shelves.version} actions={actions} />
    : path === browsePage || path.startsWith(`${browsePage}/`) ? <BrowsePage key={`${role} ${shelves.version}`} role={Object.hasOwn(roles, role) ? role as Role : 'author'} actions={actions} />
    : undefined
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
    const settingsButton = <><PrivateLock /><button className={styles.secondaryButton} type="button"
      onClick={(event) => openDesktopSettings({ trigger: event.currentTarget })}>Settings</button></>
    const personal = personalPage(<><DesktopLink href={libraryHref()}>My library</DesktopLink>{settingsButton}</>)
    return shown(<parts.ReadingPreferencesProvider key={user.id} user={user.id}>
      {book || (path === gutenbergPage ? <main className={styles.page}>
        <GutenbergPage
          actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><parts.DesktopActions />{settingsButton}</>}
          library={<DesktopLink href={libraryHref()}>View library</DesktopLink>}
          onRead={navigate}
        />
      </main> : inSeries ? <main className={styles.page}>
        <SeriesPage key={`${path} ${shelves.version}`} id={inSeries[1]} back={libraryHref()} actions={account ? (series, _, say) => <button type="button" className={styles.secondaryButton}
          onClick={() => { downloadBooks(series.items.map((b) => b.id)).then(say, (e: Error) => say(e.message)) }}>Download</button> : undefined} />
      </main> : personal ? <main className={styles.page}>{personal}</main> : path === mangaPage ? <main className={styles.page}>
        <MangaPage onNavigate={navigate} actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><parts.DesktopActions />{settingsButton}</>} />
      </main> : path === catalogsPage ? <main className={styles.page}>
        <CatalogsPage query={query ?? ''} onNavigate={navigate} onRead={navigate}
          actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink><parts.NewsFeeds /><parts.DesktopActions />{settingsButton}</>} />
      </main> : path === wordsPage ? <main className={styles.page}>
        <WordsPage key={shelves.version} actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink>{settingsButton}</>} />
      </main> : path === notesPage ? <main className={styles.page}>
        <NotesPage key={shelves.version} serverName={account?.name} actions={<><DesktopLink href={libraryHref()}>My library</DesktopLink>{settingsButton}</>} />
      </main> : path === '/server' ? <main className={styles.page}>
        <ServerPage back={libraryHref()} onChange={setServer} />
      </main> : <main className={styles.page}>
        {startup && <parts.DesktopStartupNotice reason={startup} />}
        <parts.UpdateNotice />
        {opened && <parts.OpenedPanel batches={opened} />}
        <parts.DesktopFolders folders={folders} current={folder} onNavigate={(id) => navigate(folderHref(id))} />
        <LibraryPage key={JSON.stringify([folder, account?.address, shelves.version])}
          sources={folder ? undefined : sources} folder={folder} localFolders={folders}
          onFolderChange={(id) => navigate(folderHref(id))}
          coverWidth={coverWidth} setCoverWidth={setCoverWidth}
          headerActions={<><DesktopLink href={gutenbergPage}>Project Gutenberg</DesktopLink>
            <DesktopLink href={mangaPage}>Manga and comics</DesktopLink>
            <DesktopLink href={catalogsPage}>Catalogs</DesktopLink>
            <DesktopLink href={notesPage}>Notes</DesktopLink>
            <DesktopLink href={wordsPage}>Words</DesktopLink>
            <DesktopLink href={browsePage}>Browse</DesktopLink>
            <DesktopLink href={listsPage}>Reading lists</DesktopLink>
            <DesktopLink href={statsPage}>Statistics</DesktopLink>
            <parts.DesktopActions /><parts.LibraryBackup /><parts.ServerLink status={server} />{settingsButton}</>}
          emptyLibrary={<parts.DesktopWelcome />} />
      </main>)}
      <parts.DesktopSettings appearance={appearance} coverWidth={coverWidth} setCoverWidth={setCoverWidth}
        openServer={() => navigate('/server')} readingKind={kind} />
    </parts.ReadingPreferencesProvider>)
  }

  if (book) return <Me value={user}>{shown(book)}</Me>
  if (phase.away || path === offlinePage) return shown(<main className={styles.page}>
    <OfflinePage away={isAway} onRetry={() => setRetry((n) => n + 1)} />
  </main>)
  if (inSeries) return <Me value={user}>{shown(<main className={styles.page}>
    <SeriesPage key={`${path} ${shelves.version}`} id={inSeries[1]} back={libraryHref()} actions={(series) => mayDo(user).download &&
      <a className={styles.secondaryButton} href={`${seriesPath(series.id)}/file`} download>Download</a>} />
  </main>)}</Me>
  const themeButton = <button className={styles.circleButton} type="button" title={`Theme: ${theme}`}
    aria-label="Switch theme"
    onClick={() => setTheme(theme === 'system' ? 'paper-night' : theme === 'paper-night' ? 'paper' : 'system')}>
    {theme === 'system' ? '◐' : theme === 'paper' ? '☀' : '☾'}
  </button>
  const onAdmin = path === '/admin' || path.startsWith('/admin/')
  const onTasks = path === '/admin/tasks' && user.isAdmin
  const onLibrary = path === '/'
  const link = (href: string, name: string, current = path === href || path.startsWith(`${href}/`)) =>
    <Link href={href} className={`t-tab ${styles.navLink} ${styles.accountLink}`} current={current}>{name}</Link>
  const actions = <>
    {!onLibrary && link(libraryHref(), 'Library', false)}
    {link(browsePage, 'Browse')}
    {link(listsPage, 'Lists')}
    {link(statsPage, 'Statistics')}
    {link(notesPage, 'Notes')}
    {link(wordsPage, 'Words')}
    {link(mangaPage, 'Manga')}
    {link(catalogsPage, 'Catalogs')}
    {keptBooks.length > 0 && link(offlinePage, 'Offline')}
    {link('/admin', user.isAdmin ? 'Admin' : 'Account', onAdmin)}
    <PrivateLock />
    {themeButton}
    <button className={`${styles.avatar} t-avatar`} type="button" disabled={signingOut}
      title={`Signed in as ${user.username}. Click to sign out.`}
      aria-label="Sign out" onClick={() => { void signOut() }}>
      {user.username[0]?.toUpperCase()}
    </button>
  </>

  return <Me value={user}>{shown(<main className={styles.page}>
    {signOutError && <p className={styles.error} role="alert">{signOutError}</p>}
    {onAdmin ? <>
      <header className={styles.header}>
        <h1 className="t-screen-title">{onTasks ? 'Tasks and log' : user.isAdmin ? 'Admin' : 'Account'}</h1>
        <nav className={styles.headerActions} aria-label="Account controls">
          {actions}
        </nav>
      </header>
      <div className={styles.rule} />
      {onTasks ? <TasksPage /> : <AdminPage me={user} />}
    </> : path === notesPage ? <NotesPage key={shelves.version} actions={actions} /> : path === wordsPage ? <WordsPage key={shelves.version} actions={actions} /> : path === mangaPage ? <MangaPage onNavigate={navigate} actions={actions} />
      : path === catalogsPage ? <CatalogsPage query={query ?? ''} onNavigate={navigate} onRead={navigate} actions={actions} /> : personalPage(actions) ?? <LibraryPage key={`${user.id} ${shelves.version}`} headerActions={actions} coverWidth={coverWidth} setCoverWidth={setCoverWidth}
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
  </main>)}</Me>
}
