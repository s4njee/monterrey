import { useEffect, useState } from 'react'
import type { BookDetail } from '../api'
import {
  downloadBook, libraryChanged, onCommand, onOpened, openWindow, pickFiles, pickFolder, removeDownload,
  type FolderScan, type Opened, type ServerStatus,
} from '../platform'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'

function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

function describe(failed: Opened['failed']) {
  const first = failed[0]
  const name = first.name ?? first.path.split(/[\\/]/).pop()
  return failed.length === 1 ? `${name} couldn't be opened: ${first.error}` : `${failed.length} files couldn't be opened (${name}: ${first.error}).`
}

/** Open… and Add folder, for the library header and the empty library. */
export function DesktopActions({ large = false }: { large?: boolean }) {
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState('')

  async function run(action: () => Promise<Opened | { cancelled?: boolean; failed: Opened['failed']; added?: number }>) {
    setBusy(true)
    setNotice('')
    try {
      const result = await action()
      if (result.cancelled) return
      if (result.failed.length) setNotice(describe(result.failed))
      if ('ids' in result && result.ids.length) navigate(`/read/${encodeURIComponent(result.ids[0])}`)
      else dispatchEvent(new Event('monterrey:library-changed'))
    } catch (e) {
      setNotice((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const button = large ? styles.primaryButton : styles.secondaryButton
  return <>
    <button type="button" className={button} disabled={busy} onClick={() => { void run(pickFiles) }}>Open…</button>
    <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => { void run(pickFolder) }}>Add folder</button>
    {notice && <p className={styles.error} role="alert">{notice}</p>}
  </>
}

/** Shown in place of the shelves when the library is empty. */
export function DesktopWelcome() {
  return <div className={styles.welcome}>
    <p className="t-card-title">Your library is empty</p>
    <p className={`t-body ${styles.secondary}`}>Open an EPUB, CBZ or CBR file, or add a folder of books. You can also drop files on this window.</p>
    <div className={styles.welcomeActions}><DesktopActions large /></div>
    <a href="/server" className={styles.linkButton} onClick={(e) => { e.preventDefault(); navigate('/server') }}>
      Or connect to a Monterrey server
    </a>
  </div>
}

/** The header link to the Server page. */
export function ServerLink({ status }: { status?: ServerStatus }) {
  const label = status?.state === 'expired' ? 'Server · sign in' : 'Server'
  const title = status?.account
    ? `${status.account.name} (${status.account.label}), ${status.state}`
    : 'Connect to a Monterrey server'
  return <a href="/server" className={`t-tab ${styles.navLink} ${styles.accountLink}`} title={title}
    onClick={(e) => { if (!e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) { e.preventDefault(); navigate('/server') } }}>
    {label}
  </a>
}

/** Book detail: download a server book for offline reading, or remove the download. */
export function DesktopBookActions({ book, onChange }: { book: BookDetail; onChange: () => void }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const where = book.desktop
  if (!where?.server) return null

  async function run(action: () => Promise<unknown>) {
    setBusy(true)
    setError('')
    try {
      await action()
      libraryChanged()
      onChange()
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  if (!where.local) return <>
    <button type="button" className={styles.secondaryButton} disabled={busy}
      onClick={() => { void run(() => downloadBook(book.id)) }}>{busy ? 'Downloading…' : 'Download'}</button>
    <p className={`t-caption ${styles.tertiary} ${styles.serverNote}`}>
      {error || `On ${where.serverName}. Download it to read without the server.`}
    </p>
  </>
  if (!where.downloaded) return null
  return <>
    <button type="button" className={styles.secondaryButton} disabled={busy}
      onClick={() => { void run(() => removeDownload(book.id)) }}>Remove download</button>
    {error && <p className={`${styles.error} ${styles.serverNote}`} role="alert">{error}</p>}
  </>
}

const mac = /Mac/.test(navigator.platform)
const mod = mac ? '⌘' : 'Ctrl'
const shortcuts: [string, [string, string][]][] = [
  ['Reading', [
    ['← →', 'Previous and next page'],
    ['Space, Shift+Space', 'Next and previous page'],
    ['Page Up, Page Down', 'Previous and next page'],
    ['T', 'Contents'],
    ['A', 'Reading settings'],
    ['F', 'Full screen (the page)'],
    [`${mod}+F`, 'Search in the book'],
    ['Esc', 'Close a panel'],
  ]],
  ['Library', [
    [`${mod}+O`, 'Open books'],
    [`${mod}+Shift+O`, 'Add a folder'],
    [`${mod}+F`, 'Search the library'],
    [mac ? '⌘+Click' : 'Ctrl+Click, middle click', 'Open a book in a new window'],
  ]],
  ['Windows', [
    [`${mod}+N`, 'New window'],
    [`${mod}+Shift+N`, 'Open this page in a new window'],
    [`${mod}+W`, 'Close the window'],
    [`${mod}+=, ${mod}+−, ${mod}+0`, 'Zoom in, zoom out, actual size'],
    [mac ? 'Ctrl+⌘+F' : 'F11', 'Full screen'],
    [mac ? '⌘+[, ⌘+]' : 'Alt+←, Alt+→', 'Back and forward'],
    [mac ? '' : 'Alt+Home', mac ? '' : 'Library'],
    [`${mod}+/`, 'This list'],
    [`${mod}+Q`, 'Quit'],
  ]],
]

/**
 * Monterrey Desktop's window-level behaviour, on every page: menu commands for
 * the page (Library, Server, Keyboard Shortcuts), books opened from the menu,
 * a drop or another start, and Ctrl/middle click to open a link in a new window.
 */
export function DesktopChrome() {
  const [help, setHelp] = useState(false)
  const [notice, setNotice] = useState('')

  useEffect(() => {
    const stops = [
      onCommand('library', () => navigate('/')),
      onCommand('server', () => navigate('/server')),
      onCommand('shortcuts', () => setHelp((open) => !open)),
      onOpened((opened) => {
        setNotice(opened.failed.length ? describe(opened.failed) : '')
        if (opened.ids.length) navigate(`/read/${encodeURIComponent(opened.ids[0])}`)
        else if (!opened.failed.length) libraryChanged()
      }),
    ]
    const folderAdded = (e: Event) => {
      const scan = (e as CustomEvent<FolderScan & { error?: string }>).detail
      if (scan.cancelled) return
      setNotice(scan.error ?? (scan.failed?.length ? describe(scan.failed) : ''))
      navigate('/')
      libraryChanged()
    }
    // Ctrl/⌘+click or middle click on a link to a page of the app: a new window.
    const click = (e: MouseEvent) => {
      if (!(e.button === 1 || (e.button === 0 && (e.ctrlKey || e.metaKey)))) return
      const link = (e.target as Element | null)?.closest?.('a[href^="/"]')
      if (!link) return
      e.preventDefault()
      void openWindow(link.getAttribute('href') ?? '/')
    }
    window.addEventListener('monterrey:folder-added', folderAdded)
    window.addEventListener('click', click, true)
    window.addEventListener('auxclick', click, true)
    return () => {
      for (const stop of stops) stop()
      window.removeEventListener('monterrey:folder-added', folderAdded)
      window.removeEventListener('click', click, true)
      window.removeEventListener('auxclick', click, true)
    }
  }, [])

  useEffect(() => {
    if (!notice) return
    const timer = window.setTimeout(() => setNotice(''), 8000)
    return () => window.clearTimeout(timer)
  }, [notice])

  return <>
    {notice && <p className={styles.toast} role="alert">{notice}</p>}
    {help && <ReaderDialog title="Keyboard shortcuts" close={() => setHelp(false)}>
      <div className={styles.shortcuts}>
        {shortcuts.map(([group, keys]) => <section key={group}>
          <h3 className="t-eyebrow">{group}</h3>
          <dl>{keys.filter(([k]) => k).map(([k, what]) => <div key={k + what}><dt><kbd>{k}</kbd></dt><dd>{what}</dd></div>)}</dl>
        </section>)}
      </div>
    </ReaderDialog>}
  </>
}
