import { lazy, Suspense, useEffect, useState } from 'react'
import { api, ApiError, bookPath, type BookDetail, type User } from './api'
import { AdminPage } from './pages/AdminPage'
import { AuthPage } from './pages/AuthPage'
import { DesktopActions, DesktopBookActions, DesktopChrome, DesktopWelcome, ServerLink } from './components/DesktopActions'
import { BookDetailPage } from './pages/BookDetailPage'
import { LibraryPage } from './pages/LibraryPage'
import { ServerPage } from './pages/ServerPage'
import styles from './pages/pages.module.css'
import { desktop, useServerStatus } from './platform'
import { applyTheme, loadTheme, type ThemeChoice } from './theme'

const BookReader = lazy(() => import('./reader/BookReader'))

type Phase = { kind: 'loading' } | { kind: 'setup' } | { kind: 'signin' } |
  { kind: 'ready'; user: User } | { kind: 'offline'; error: string }

function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

function BookRoute({ id, read, user, theme, setTheme }: {
  id: string
  read: boolean
  user: User
  theme: ThemeChoice
  setTheme: (theme: ThemeChoice) => void
}) {
  const [book, setBook] = useState<BookDetail>()
  const [error, setError] = useState('')
  const [revision, setRevision] = useState(0)
  const back = libraryHref()

  useEffect(() => {
    const controller = new AbortController()
    api<BookDetail>('GET', bookPath(id), undefined, { signal: controller.signal })
      .then(setBook)
      .catch((e) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [id, revision])

  if (error || !book) return <main className={styles.page}>
    <a className={styles.navLink} href={back}>‹ Library</a>
    {error ? <div className={styles.shelfStatus} role="alert">
      <p className={styles.error}>{error}</p>
      <button type="button" className={styles.secondaryButton} onClick={() => {
        setError('')
        setRevision((n) => n + 1)
      }}>Retry</button>
    </div> : <p className={styles.shelfStatus} role="status">Loading book…</p>}
  </main>

  return read
    ? <Suspense fallback={<p className={styles.shelfStatus} role="status">Opening book…</p>}>
        <BookReader book={book} user={user} theme={theme} setTheme={setTheme} />
      </Suspense>
    : <main className={styles.page}>
        <BookDetailPage key={JSON.stringify(book.desktop)} book={book} back={back} actions={desktop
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
  return <>
    <Routes />
    {desktop && <DesktopChrome />}
  </>
}

function Routes() {
  const [phase, setPhase] = useState<Phase>({ kind: 'loading' })
  const [path, setPath] = useState(location.pathname)
  const [theme, setTheme] = useState<ThemeChoice>(loadTheme)
  const [retry, setRetry] = useState(0)
  const [signingOut, setSigningOut] = useState(false)
  const [signOutError, setSignOutError] = useState('')
  const [server, setServer] = useServerStatus()

  useEffect(() => applyTheme(theme), [theme])
  useEffect(() => {
    const onPop = () => setPath(location.pathname)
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
  if (route) return <BookRoute key={path} id={route[2]} read={route[1] === 'read'} user={user} theme={theme} setTheme={setTheme} />

  const themeButton = <button className={styles.circleButton} type="button" title={`Theme: ${theme}`}
    aria-label="Switch theme"
    onClick={() => setTheme(theme === 'system' ? 'paper-night' : theme === 'paper-night' ? 'paper' : 'system')}>
    {theme === 'system' ? '◐' : theme === 'paper' ? '☀' : '☾'}
  </button>
  // Monterrey Desktop has no accounts of its own: its library is the folders on this
  // computer, plus a Monterrey server's books once signed in on the Server page.
  if (desktop) {
    if (path === '/server') return <main className={styles.page}>
      <ServerPage back={libraryHref()} onChange={setServer} />
    </main>
    const account = server?.account
    const sources = account ? [
      { value: '', label: 'Everywhere' },
      { value: 'computer', label: 'On this computer' },
      { value: 'server', label: `On ${account.name}` },
    ] : undefined
    return <main className={styles.page}>
      <LibraryPage key={account ? `desktop-${account.address}` : 'desktop'} sources={sources}
        headerActions={<><DesktopActions /><ServerLink status={server} />{themeButton}</>}
        emptyLibrary={<DesktopWelcome />} />
    </main>
  }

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
    </> : <LibraryPage key={user.id} headerActions={actions} />}
  </main>
}
