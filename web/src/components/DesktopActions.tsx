import { useEffect, useRef, useState } from 'react'
import type { BookDetail } from '../api'
import { startPdfIndex } from '../desktopPdfIndex'
import { settingsShortcut } from '../desktopSettings'
import {
  cancelDownload, downloadBook, downloadNext, downloadProgress, catalogsPage, gutenbergPage, libraryChanged, mangaPage, onCommand, openWindow,
  pauseDownload, pickFiles, pickFolder, pickImageFolder, removeDownload, resumeDownload,
  type DownloadProgress, type ServerStatus,
} from '../platform'
import { ReaderDialog } from '../reader/ReaderDialog'
import { pagedShortcuts } from '../reader/pagedShortcuts'
import styles from '../pages/pages.module.css'

function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

/** Open… and Add folder, for the library header and the empty library. */
export function DesktopActions({ large = false }: { large?: boolean }) {
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState('')

  async function run(action: () => Promise<void>) {
    setBusy(true)
    setNotice('')
    try {
      await action()
      dispatchEvent(new Event('monterrey:opened'))
    } catch (e) {
      setNotice((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const button = large ? styles.primaryButton : styles.secondaryButton
  return <>
    <button type="button" className={button} disabled={busy}
      onClick={() => { void run(pickFiles) }}>{large ? 'Open File…' : 'Open…'}</button>
    <button type="button" className={styles.secondaryButton} disabled={busy}
      onClick={() => { void run(pickFolder) }}>{large ? 'Add Folder…' : 'Add folder'}</button>
    {large && <button type="button" className={styles.secondaryButton} disabled={busy}
      onClick={() => { void run(pickImageFolder) }}>Open Image Folder…</button>}
    {notice && <p className={styles.error} role="alert">{notice}</p>}
  </>
}

/** Shown in place of the shelves when the library is empty. */
export function DesktopWelcome() {
  return <div className={styles.welcome}>
    <p className="t-card-title">Your library is empty</p>
    <p className={`t-body ${styles.secondary}`}>Open an EPUB, PDF, CBZ, CBR, CB7 or CBT, or add a folder of books. You can also drop files or an image folder on this window.</p>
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

function kB(bytes: number) {
  return `${Math.ceil(bytes / 1024).toLocaleString()} kB`
}

/** "120 kB of 3,400 kB", or what's known of it. */
function amount(t?: DownloadProgress) {
  if (t?.received == null) return t?.total ? kB(t.total) : ''
  return t.total ? `${kB(t.received)} of ${kB(t.total)}` : kB(t.received)
}

/**
 * Book detail: download a server book for offline reading (PAR-3: it joins the download
 * queue, which can be paused and carries on after a restart), queue the next books in
 * its series, or remove the download.
 */
export function DesktopBookActions({ book, onChange }: { book: BookDetail; onChange: () => void }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const where = book.desktop
  const [transfer, setTransfer] = useState<DownloadProgress>()
  const [remove, setRemove] = useState(false)
  const moving = transfer?.state === 'downloading' || transfer?.state === 'queued'
  const changed = useRef(onChange)
  useEffect(() => { changed.current = onChange })
  useEffect(() => {
    if (where?.local || !where?.server) return
    const controller = new AbortController()
    let timer: number | undefined
    let wasMoving = false
    async function tick() {
      try {
        const value = await downloadProgress(book.id, controller.signal)
        if (controller.signal.aborted) return
        setTransfer(value)
        const now = value.state === 'downloading' || value.state === 'queued'
        // Downloaded (or cancelled) in the background: show the book as it is now.
        if (wasMoving && value.state === 'none') { libraryChanged(); changed.current() }
        wasMoving = now
        if (now) timer = window.setTimeout(() => { void tick() }, value.state === 'queued' ? 1000 : 300)
      } catch { /* The buttons report their own errors. */ }
    }
    void tick()
    return () => { controller.abort(); clearTimeout(timer) }
    // `moving` restarts the polling after Download or Resume.
  }, [book.id, where?.local, where?.server, moving])
  if (!where?.server || book.readingUnavailable) return null

  async function run(action: () => Promise<unknown>) {
    setBusy(true)
    setError('')
    setNotice('')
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

  async function step(action: (id: string) => Promise<DownloadProgress>) {
    setError('')
    try {
      setTransfer(await action(book.id))
    } catch (e) {
      setError((e as Error).message)
    }
  }

  const series = book.series && book.seriesIndex != null
    ? <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => {
      setError('')
      setNotice('')
      downloadNext(book.id).then(({ queued }) => setNotice(queued.length
        ? `${queued.length === 1 ? '1 book' : `${queued.length} books`} added to the downloads.`
        : 'The next books are already here, or finished.'))
        .catch((e: Error) => setError(e.message))
    }}>Download next 3 in series</button>
    : null

  if (!where.local) {
    const t = transfer
    const cancel = <button type="button" className={styles.secondaryButton}
      disabled={t?.cancelling || t?.finishing} onClick={() => { void step(cancelDownload) }}>
      {t?.cancelling ? 'Cancelling…' : 'Cancel download'}
    </button>
    const note = error || notice || (t?.state === 'failed' ? `The download stopped: ${t.error}`
      : t?.state === 'paused' ? `Paused${amount(t) ? ` at ${amount(t)}` : ''}.`
      : t?.state === 'queued' ? 'Waiting to download. Downloads carry on after Monterrey restarts.'
      : `On ${where.serverName}. Download it to read without the server.`)
    return <>
      {(!t || t.state === 'none') && <button type="button" className={styles.secondaryButton} disabled={busy}
        onClick={() => { setError(''); setNotice(''); void step(downloadBook) }}>Download</button>}
      {(t?.state === 'downloading' || t?.state === 'queued') && <>
        <progress aria-label="Book download" max={t.total || 1} value={t.total && t.received != null ? t.received : undefined} />
        {t.state === 'downloading' && <span aria-live="off">{amount(t)}</span>}
        <button type="button" className={styles.secondaryButton} disabled={t.pausing || t.finishing || t.cancelling}
          onClick={() => { void step(pauseDownload) }}>{t.finishing ? 'Finishing…' : t.pausing ? 'Pausing…' : 'Pause'}</button>
        {cancel}
      </>}
      {(t?.state === 'paused' || t?.state === 'failed') && <>
        <button type="button" className={styles.secondaryButton}
          onClick={() => { void step(resumeDownload) }}>{t.state === 'failed' ? 'Try again' : 'Resume'}</button>
        {cancel}
      </>}
      {series}
      <p className={`t-caption ${error ? styles.error : styles.tertiary} ${styles.serverNote}`}
        role={error ? 'alert' : undefined}>{note}</p>
    </>
  }
  if (!where.downloaded) return series
  return <>
    <button type="button" className={styles.secondaryButton} disabled={busy}
      onClick={() => setRemove(true)}>Remove download…</button>
    {series}
    {remove && <ReaderDialog title="Remove downloaded copy" close={() => { if (!busy) setRemove(false) }}>
      <p>Delete the downloaded file at <strong>{book.file.path ?? book.file.name}</strong>? The server copy and your reading history stay in the library.</p>
      <button type="button" disabled={busy || !book.file.path} className={styles.primaryButton} onClick={() => {
        const path = book.file.path
        if (path) void run(() => removeDownload(book.id, path)).then(() => setRemove(false))
      }}>Remove downloaded copy</button>
    </ReaderDialog>}
    {(error || notice) && <p className={`${error ? styles.error : `t-caption ${styles.tertiary}`} ${styles.serverNote}`}
      role={error ? 'alert' : 'status'}>{error || notice}</p>}
  </>
}

const mac = /Mac/.test(navigator.platform)
const mod = mac ? '⌘' : 'Ctrl'
const shortcuts: [string, [string, string][]][] = [
  ['Reading', [
    ['← →', 'Turn pages (reversed in right-to-left books; Settings can change this), or pan a focused zoomed page'],
    ['Space, Shift+Space', 'Next and previous page'],
    ['Page Up, Page Down', 'Previous and next page'],
    ['T', 'Contents, when available'],
    ['N', 'Notes and highlights in an EPUB'],
    ['B', 'Bookmarks'],
    ['G', 'Go to a page'],
    ['Backspace', 'Back to where you were before a jump'],
    ['S', 'Select a passage in an EPUB, then Shift+arrow keys to select text'],
    ['S (PDF)', 'Read or copy the current page as text'],
    ['R', 'Read aloud, and pause it'],
    ['A', 'Reading settings'],
    ['+ −', 'Larger and smaller text in an EPUB'],
    ['0', 'Text size as in your settings'],
    ['F', 'Full screen (the page)'],
    [`${mod}+F`, 'Search in an EPUB or PDF'],
    ['Esc', 'Close a panel'],
  ]],
  ['Comics and PDFs', pagedShortcuts],
  ['Library', [
    [`${mod}+O`, 'Open books'],
    [`${mod}+Shift+O`, 'Add a folder'],
    [`${mod}+F`, 'Search the library'],
    [mac ? '⌘+Click' : 'Ctrl+Click, middle click', 'Open a book in a new window'],
  ]],
  ['Windows', [
    [settingsShortcut, 'Open Settings'],
    [`${mod}+N`, 'New window'],
    [`${mod}+Shift+N`, 'Open this page in a new window'],
    [`${mod}+W`, 'Close the window'],
    [`${mod}+=, ${mod}+−, ${mod}+0`, 'Zoom the whole window in, out, or back to actual size'],
    [mac ? 'Ctrl+⌘+F' : 'F11', 'Full screen'],
    [mac ? '⌘+[, ⌘+]' : 'Alt+←, Alt+→', 'Back and forward'],
    [mac ? '' : 'Alt+Home', mac ? '' : 'Library'],
    [`${mod}+/`, 'This list'],
    [`${mod}+Q`, 'Quit'],
  ]],
]

/**
 * Monterrey Desktop's window-level behaviour, on every page: menu commands for
 * the page (Library, Server, Keyboard Shortcuts), PDF indexing, and Ctrl/middle
 * click to open a link in a new window.
 */
export function DesktopChrome() {
  const [help, setHelp] = useState(false)
  const [notice, setNotice] = useState('')

  useEffect(() => {
    const stops = [
      startPdfIndex(setNotice),
      onCommand('library', () => navigate('/')),
      onCommand('gutenberg', () => navigate(gutenbergPage)),
      onCommand('manga', () => navigate(mangaPage)),
      onCommand('catalogs', () => navigate(catalogsPage)),
      onCommand('server', () => navigate('/server')),
      onCommand('shortcuts', () => setHelp((open) => !open)),
    ]
    // Ctrl/⌘+click or middle click on a link to a page of the app: a new window.
    const click = (e: MouseEvent) => {
      if (!(e.button === 1 || (e.button === 0 && (e.ctrlKey || e.metaKey)))) return
      const link = (e.target as Element | null)?.closest?.('a[href^="/"]')
      if (!link) return
      e.preventDefault()
      void openWindow(link.getAttribute('href') ?? '/')
    }
    window.addEventListener('click', click, true)
    window.addEventListener('auxclick', click, true)
    return () => {
      for (const stop of stops) stop()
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
