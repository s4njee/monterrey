import { useEffect, useRef, useState } from 'react'
import { homeShelves, moved, saveShelves, type HomeShelf } from '../personal'
import { shelfHref } from '../filters'
import { ReaderDialog } from '../reader/ReaderDialog'
import { SeriesItems, ShelfItems } from './ShelfItems'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

/** The order of the home page's shelves, and which are shown (B10.3). */
function ArrangeShelves({ shelves, close, saved }: { shelves: HomeShelf[]; close: () => void; saved: () => void }) {
  const [list, setList] = useState(shelves)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const rows = useRef<HTMLUListElement>(null)
  function move(from: number, to: number) {
    setList(moved(list, from, to))
    // Focus stays on the row that moved, so it can be moved again.
    requestAnimationFrame(() => {
      const buttons = rows.current?.children[to]?.querySelectorAll<HTMLButtonElement>('button')
      const wanted = buttons?.[to < from ? 0 : 1]
      ;(wanted?.disabled ? buttons?.[to < from ? 1 : 0] : wanted)?.focus()
    })
  }
  async function save() {
    setBusy(true)
    try {
      await saveShelves({ order: list.map((s) => s.id), hidden: list.filter((s) => s.hidden).map((s) => s.id) })
      saved()
    } catch (e) { setError((e as Error).message); setBusy(false) }
  }
  return <ReaderDialog title="Arrange the home page" close={close}>
    <p className="t-caption">A saved filter gets a shelf here when you pin it.</p>
    <ul className={extra.ordered} ref={rows}>
      {list.map((s, i) => <li key={s.id}>
        <label className={extra.orderedName}><input type="checkbox" checked={!s.hidden}
          onChange={(e) => setList(list.map((x) => x === s ? { ...x, hidden: !e.target.checked } : x))} /> {s.name}</label>
        <button type="button" className={extra.small} disabled={i === 0} aria-label={`Move ${s.name} up`} onClick={() => move(i, i - 1)}>↑</button>
        <button type="button" className={extra.small} disabled={i === list.length - 1} aria-label={`Move ${s.name} down`} onClick={() => move(i, i + 1)}>↓</button>
      </li>)}
    </ul>
    {error && <p role="alert">{error}</p>}
    <button type="button" className={styles.primaryButton} disabled={busy} onClick={() => { void save() }}>Save</button>
  </ReaderDialog>
}

/** `current` is the book on the card above the shelves; it isn't repeated in them. */
export function HomeShelves({ revision, coverWidth, current, onOpen }: {
  revision: number; coverWidth: number; current?: string; onOpen: (href: string) => void
}) {
  const [shelves, setShelves] = useState<HomeShelf[]>()
  const [error, setError] = useState('')
  const [arranging, setArranging] = useState(false)
  const [own, setOwn] = useState(0)
  useEffect(() => {
    const controller = new AbortController()
    homeShelves(controller.signal).then((list) => { setShelves(list); setError('') })
      .catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [revision, own])
  const arrange = arranging && shelves && <ArrangeShelves shelves={shelves} close={() => setArranging(false)}
    saved={() => { setArranging(false); setOwn((n) => n + 1) }} />
  if (!shelves) return error ? <div className={styles.shelfStatus} role="alert"><p className={styles.error}>{error}</p>
    <button type="button" className={styles.secondaryButton} onClick={() => setOwn((n) => n + 1)}>Retry</button></div>
    : <p className={styles.shelfStatus} role="status">Loading…</p>
  const width = Math.min(coverWidth, 170)
  const filled = shelves.map((s) => ({ ...s, books: s.books?.filter((b) => s.id !== 'continue' || b.id !== current) }))
    .filter((s) => !s.hidden && (s.books?.length || s.series?.length))
  return <>
    {filled.map((s) => <section key={s.id} className={extra.homeShelf} aria-label={s.name}>
      <div className={extra.homeHead}>
        <h2 className="t-section-title">{s.id === 'continue' && current ? 'Also reading' : s.name}</h2>
        {s.query && <a href={shelfHref(s.query)} aria-label={`See all of ${s.name}`} onClick={(e) => {
          if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return
          e.preventDefault()
          onOpen(shelfHref(s.query))
        }}>See all</a>}
      </div>
      {s.series ? <SeriesItems row series={s.series} layout="titles" coverWidth={width} />
        : <ShelfItems row books={s.books ?? []} layout="titles" coverWidth={width} />}
    </section>)}
    {!filled.length && <p className={styles.shelfStatus}>Books you add and read show here.</p>}
    <p className={extra.homeFoot}><button type="button" className={extra.small} onClick={() => setArranging(true)}>Arrange this page…</button></p>
    {arrange}
  </>
}
