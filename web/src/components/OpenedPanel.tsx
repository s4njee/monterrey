import { useEffect, useRef, useState } from 'react'
import { dismissOpened, OPENED_ANCHOR, OPEN_FAILURE_ANCHOR, type OpenBatch } from '../desktopOpen'
import { folderHref } from '../platform'
import buttons from '../pages/pages.module.css'
import styles from './openedPanel.module.css'

/** Opens can redirect to the library once a PDF inspection finishes. Keep one
 * live region mounted above routing so that the result survives that change. */
export function OpenFailureAnnouncement({ batches }: { batches: OpenBatch[] }) {
  const previous = useRef(new Set<string>())
  const [announcement, setAnnouncement] = useState<{ key: string; message: string }>()
  useEffect(() => {
    const failures = batches.flatMap(({ seq, entries }) => entries.flatMap((entry, index) =>
      entry.kind === 'failed' ? [{ key: `${seq}-${index}`, entry }] : []))
    const fresh = failures.filter(({ key }) => !previous.current.has(key))
    previous.current = new Set(failures.map(({ key }) => key))
    if (fresh.length > 0) {
      const { entry, key } = fresh[0]
      const more = fresh.length > 1 ? ` ${fresh.length - 1} more failed. See Opened files.` : ''
      setAnnouncement({ key, message: `Could not open ${entry.name}. ${entry.error}${more}` })
    } else setAnnouncement(current => current && previous.current.has(current.key) ? current : undefined)
  }, [batches])
  return <div className="visually-hidden" role="alert" aria-atomic="true">
    {announcement && <span key={announcement.key}>{announcement.message}</span>}
  </div>
}

export function OpenedPanel({ batches }: { batches: OpenBatch[] }) {
  const [dismissing, setDismissing] = useState(false)
  const [error, setError] = useState('')
  const panel = useRef<HTMLElement>(null)
  const through = batches.at(-1)?.seq
  const present = through !== undefined
  const latestFailure = batches.at(-1)?.entries.findIndex(entry => entry.kind === 'failed') ?? -1
  const failureKey = through !== undefined && latestFailure >= 0 ? `${through}-${latestFailure}` : undefined
  useEffect(() => {
    if (present && location.hash === `#${OPENED_ANCHOR}`) panel.current?.focus()
  }, [present])
  useEffect(() => {
    if (!failureKey || location.hash !== `#${OPEN_FAILURE_ANCHOR}`) return
    // Wait for the shelf and its accessible tree to land before focusing the
    // recovery action on a navigation requested by a failed open.
    const timer = window.setTimeout(() => {
      if (document.activeElement !== document.body) return
      const reason = document.getElementById(`open-error-${failureKey}`)
      const recovery = reason?.closest('li')?.querySelector('a')
      ;(recovery ?? reason)?.focus()
    }, 100)
    return () => window.clearTimeout(timer)
  }, [failureKey])
  if (!present) return null

  const entries = batches.flatMap(({ seq, entries }) => entries.map((entry, index) => ({ key: `${seq}-${index}`, entry })))
  const failed = entries.filter(({ entry }) => entry.kind === 'failed').length
  const checking = entries.filter(({ entry }) => entry.kind === 'checkingPdf').length
  const opened = entries.length - failed - checking

  async function dismiss() {
    if (through === undefined) return
    setError('')
    setDismissing(true)
    try {
      await dismissOpened(through)
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setDismissing(false)
    }
  }

  return <section className={styles.panel} id={OPENED_ANCHOR} ref={panel} tabIndex={-1} aria-labelledby="opened-title">
    <header className={styles.header}>
      <div>
        <h2 className="t-section-title" id="opened-title">Opened</h2>
        <p role="status">{opened} opened{checking > 0 ? ` · ${checking} checking` : ''}{failed > 0 ? ` · ${failed} couldn’t open` : ''}</p>
      </div>
      <button type="button" className={buttons.secondaryButton} disabled={dismissing} onClick={() => { void dismiss() }}>
        Dismiss
      </button>
    </header>
    {error && <p className={buttons.error} role="alert">{error}</p>}
    <ul>
      {entries.map(({ key, entry }) => <li key={key}>
        <div>
          <span className={styles.name} title={entry.path} dir="auto">{entry.name}</span>
          {entry.kind === 'failed' && <p className={buttons.error} id={`open-error-${key}`}
            tabIndex={-1}>{entry.error}</p>}
          {entry.kind === 'checkingPdf' && <p>Checking PDF…</p>}
          {entry.kind === 'folder' && <p>{entry.added} added, {entry.updated} checked, {entry.removed} removed</p>}
        </div>
        {entry.kind === 'book' && <a href={`/read/${encodeURIComponent(entry.id)}`} className={buttons.linkButton}
          aria-label={`Read ${entry.name}`}>Read</a>}
        {entry.kind === 'failed' && entry.retryId && <a href={`/books/${encodeURIComponent(entry.retryId)}`} className={buttons.linkButton}
          aria-label={`Review and retry ${entry.name}`} aria-describedby={`open-error-${key}`}>Review and retry</a>}
        {entry.kind === 'folder' && <a href={folderHref(entry.id)} className={buttons.linkButton}
          aria-label={`Browse ${entry.name}`}>Browse</a>}
      </li>)}
    </ul>
  </section>
}
