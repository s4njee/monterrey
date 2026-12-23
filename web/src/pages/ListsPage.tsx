import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api, detailHref, navigate, readerHref, type BookList, type BookSummary } from '../api'
import { useMay } from '../access'
import { BookArt } from '../components/BookArt'
import { BookCover } from '../components/BookCover'
import { Link } from '../components/Link'
import { desktop, downloadBooks } from '../platform'
import { bookEntry, entryName, listHref, listOrder, listPath, listsPage, moved, readingLists, saveEntries, type ListDetail, type ListSummary } from '../personal'
import styles from './pages.module.css'
import extra from './library.module.css'

function summaryText(l: ListSummary) {
  return [`${l.entries} ${l.entries === 1 ? 'book' : 'books'}`, l.finished ? `${l.finished} read` : '',
    l.entries > l.books ? `${l.entries - l.books} missing` : '', l.mine ? (l.shared ? 'Shared' : '') : `From ${l.owner}`].filter(Boolean).join(' · ')
}

/** Your reading lists, and those an admin shares (B10.6). */
export function ListsPage({ actions }: { actions?: ReactNode }) {
  const [lists, setLists] = useState<ListSummary[]>()
  const [name, setName] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const file = useRef<HTMLInputElement>(null)
  useEffect(() => {
    const controller = new AbortController()
    readingLists(controller.signal).then(setLists).catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [])
  async function open(make: () => Promise<ListDetail>) {
    setBusy(true)
    setError('')
    try { navigate(listHref((await make()).id)) } catch (e) { setError((e as Error).message); setBusy(false) }
  }
  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title">Reading lists</h1>
      <nav className={styles.headerActions} aria-label="Library controls">{actions}</nav>
    </header>
    <form className={`${extra.fields} ${extra.panel}`} style={{ display: 'flex' }} onSubmit={(event) => {
      event.preventDefault()
      if (name.trim()) void open(() => api<ListDetail>('POST', '/api/lists', { name: name.trim(), entries: [] }))
    }}>
      <label>New list<input value={name} maxLength={200} onChange={(e) => setName(e.target.value)} /></label>
      <button type="submit" className={styles.secondaryButton} disabled={busy || !name.trim()}>Make it</button>
      <input ref={file} type="file" accept=".cbl,.xml" hidden data-cbl-file onChange={(e) => {
        const chosen = e.target.files?.[0]
        e.target.value = ''
        if (chosen) void open(() => api<ListDetail>('POST', `/api/lists/import?${new URLSearchParams({ filename: chosen.name })}`, chosen))
      }} />
      <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => file.current?.click()}>Import a CBL file…</button>
    </form>
    {error && <p className={styles.error} role="alert">{error}</p>}
    {!lists && !error && <p className={styles.shelfStatus} role="status">Loading…</p>}
    {lists && (lists.length > 0 ? <ul className={extra.lists}>{lists.map((l) => <li key={l.id}><Link href={listHref(l.id)}>
      <span className={extra.thumb} aria-hidden="true"><BookCover title={l.name} src={l.cover?.small} size="grid" /></span>
      <span className={extra.orderedName}><span className="t-card-title">{l.name}</span><br /><span className={extra.count}>{summaryText(l)}</span></span>
    </Link></li>)}</ul>
      : <p className={styles.shelfStatus}>A reading list puts books and issues from any series in the order you choose.</p>)}
  </>
}

/** Finds the book a missing entry stands for. */
function FixEntry({ name, choose, close }: { name: string; choose: (book: BookSummary) => void; close: () => void }) {
  const [query, setQuery] = useState(name)
  const [found, setFound] = useState<BookSummary[]>()
  useEffect(() => {
    if (!query.trim()) return
    const controller = new AbortController()
    const timer = setTimeout(() => {
      api<BookList>('GET', `/api/books?${new URLSearchParams({ q: query.trim(), limit: '12', sort: 'title' })}`, undefined, { signal: controller.signal })
        .then((r) => setFound(r.items)).catch(() => {})
    }, 180)
    return () => { clearTimeout(timer); controller.abort() }
  }, [query])
  return <div className={extra.panel} style={{ flex: 1 }}>
    <div className={extra.fields}>
      <label>Find it in your library<input type="search" autoFocus value={query} onChange={(e) => setQuery(e.target.value)} /></label>
      <button type="button" className={styles.linkButton} onClick={close}>Cancel</button>
    </div>
    {found && (found.length ? <ul className={extra.found}>{found.map((b) => <li key={b.id}><button type="button" onClick={() => choose(b)}>
      <span>{b.title}<br /><span className={extra.count}>{[b.series, b.year].filter(Boolean).join(' · ')}</span></span></button></li>)}</ul>
      : <p className="t-caption">Nothing matches. Try part of the title or series.</p>)}
  </div>
}

export function ListPage({ id, downloadable }: { id: string
  /** The desktop has a server to download from. */ downloadable?: boolean }) {
  const may = useMay()
  const [list, setList] = useState<ListDetail>()
  const [editing, setEditing] = useState(false)
  const [fixing, setFixing] = useState<number>()
  const [name, setName] = useState('')
  const [description, setDescription] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    const load = () => api<ListDetail>('GET', listPath(id), undefined, { signal: controller.signal })
      .then((l) => { setList(l); setError('') }).catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    void load()
    addEventListener('focus', load)
    return () => { controller.abort(); removeEventListener('focus', load) }
  }, [id])
  async function change(work: () => Promise<ListDetail | void>, done = '') {
    setBusy(true)
    setError('')
    setNotice('')
    try { const next = await work(); if (next) setList(next); if (done) setNotice(done); setFixing(undefined) }
    catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const nav = <nav className={styles.detailNav} aria-label="List navigation"><Link href={listsPage} className={styles.navLink}>‹ Reading lists</Link></nav>
  if (!list) return <article className={styles.bookDetail}>{nav}
    {error ? <p className={styles.error} role="alert">{error}</p> : <p className={styles.shelfStatus} role="status">Loading…</p>}</article>
  const { items } = list
  const missing = items.filter((i) => !i.book).length
  const order = listOrder(id)
  const here = items.flatMap((i) => i.book ? [i.book] : [])
  const put = (next: typeof items) => change(() => saveEntries(id, next))
  return <article className={styles.bookDetail}>
    {nav}
    <div className={styles.bookInfo}>
      <h1 className="t-detail-title" dir="auto">{list.name}</h1>
      <p className={`t-meta ${styles.secondary}`}>{summaryText(list)}</p>
      {list.description && <p className="t-description">{list.description}</p>}
      <div className={styles.detailButtons}>
        {list.continue && !list.continue.readingUnavailable && <a className={styles.primary} href={readerHref(list.continue.id, { order })}>
          {list.finished || list.continue.state.totalProgression > 0 ? 'Continue' : 'Start'} · {list.continue.title}</a>}
        {here.length > 0 && (desktop ? downloadable && <button type="button" className={styles.secondaryButton} disabled={busy}
          onClick={() => { void change(async () => { setNotice(await downloadBooks(here.map((b) => b.id))) }, undefined) }}>Download</button>
          : may.download && here.length <= 300 && <a className={styles.secondaryButton} download href={`/api/books/zip?${new URLSearchParams(here.map((b) => ['book', b.id]))}`}>Download</a>)}
        {list.mine && <button type="button" className={styles.secondaryButton} aria-pressed={editing}
          onClick={() => { setEditing(!editing); setName(list.name); setDescription(list.description ?? '') }}>{editing ? 'Done' : 'Edit'}</button>}
      </div>
      {error && <p className={styles.error} role="alert">{error}</p>}
      {notice && <p role="status">{notice}</p>}
    </div>
    {editing && <form className={extra.panel} onSubmit={(event) => {
      event.preventDefault()
      void change(() => api<ListDetail>('PATCH', listPath(id), { name: name.trim(), description: description.trim() }), 'Saved.')
    }}>
      <div className={extra.form}>
        <label>Name<input required maxLength={200} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <label>Description<textarea rows={3} maxLength={4000} value={description} onChange={(e) => setDescription(e.target.value)} /></label>
        {may.admin && !desktop && <label className={extra.checkLabel}><input type="checkbox" checked={list.shared} disabled={busy}
          onChange={(e) => { const shared = e.target.checked; void change(() => api<ListDetail>('PATCH', listPath(id), { shared })) }} /> Share it with every reader on this server</label>}
        <div className={extra.actions}>
          <button type="submit" className={styles.primaryButton} disabled={busy || !name.trim()}>Save</button>
          <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => {
            if (confirm(`Delete the list “${list.name}”? Its books stay in the library.`)) {
              void change(async () => { await api('DELETE', listPath(id)); navigate(listsPage) })
            }
          }}>Delete list</button>
        </div>
      </div>
    </form>}
    {missing > 0 && <p className={styles.shelfStatus}>{missing === 1 ? 'One entry isn’t' : `${missing} entries aren’t`} in the library.
      {list.mine && ' Each is looked for again after every scan, or you can choose its book here.'}</p>}
    {items.length > 0 ? <ol className={extra.ordered}>{items.map((item, i) => <li key={`${item.bookId}:${entryName(item)}:${i}`}>
      <span className={extra.count}>{i + 1}</span>
      {item.book && <a href={detailHref(item.book.id, order)} className={extra.thumb} tabIndex={-1} aria-hidden="true"><BookArt book={item.book} size="grid" /></a>}
      {fixing === i ? <FixEntry name={item.series} close={() => setFixing(undefined)}
        choose={(book) => { void put(items.map((x, j) => j === i ? { ...x, ...bookEntry(book.id), book } : x)) }} />
        : <span className={`${extra.orderedName} ${item.book ? '' : extra.missing}`}>
          {item.book ? <a href={detailHref(item.book.id, order)}>{item.book.title}</a> : entryName(item)}<br />
          <span className={extra.count}>{item.book ? item.book.state.status === 'finished' ? 'Read'
            : item.book.state.totalProgression > 0 ? `${Math.round(item.book.state.totalProgression * 100)}%` : item.book.series ?? '' : 'Not in the library'}</span></span>}
      {list.mine && fixing !== i && !item.book && <button type="button" className={extra.small} disabled={busy} onClick={() => setFixing(i)}>Choose its book…</button>}
      {editing && fixing !== i && <>
        <button type="button" className={extra.small} disabled={busy || i === 0} aria-label={`Move ${item.book?.title ?? entryName(item)} up`} onClick={() => { void put(moved(items, i, i - 1)) }}>↑</button>
        <button type="button" className={extra.small} disabled={busy || i === items.length - 1} aria-label={`Move ${item.book?.title ?? entryName(item)} down`} onClick={() => { void put(moved(items, i, i + 1)) }}>↓</button>
        <button type="button" className={extra.small} disabled={busy} aria-label={`Remove ${item.book?.title ?? entryName(item)}`} onClick={() => { void put(items.filter((_, j) => j !== i)) }}>Remove</button>
      </>}
    </li>)}</ol> : <p className={styles.shelfStatus}>It’s empty. Add books from their pages, or choose several on a shelf.</p>}
  </article>
}
