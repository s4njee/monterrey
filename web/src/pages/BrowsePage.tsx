import { browsePage } from '../platform'
import { useEffect, useState, type ReactNode } from 'react'
import { api } from '../api'
import { Link } from '../components/Link'
import { roles, termHref, type Role } from '../filters'
import styles from './pages.module.css'
import extra from './library.module.css'

type Names = { items: { name: string; books: number }[]; total: number }

/** Every author, artist, genre and so on in the library, each leading to its books (B10.5). */
export function BrowsePage({ role, actions }: { role: Role; actions?: ReactNode }) {
  const [find, setFind] = useState('')
  const [limit, setLimit] = useState(200)
  const [names, setNames] = useState<{ role: Role; data: Names }>()
  const [error, setError] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    const timer = setTimeout(() => {
      const query = new URLSearchParams({ limit: String(limit), ...(find.trim() && { find: find.trim() }) })
      api<Names>('GET', `/api/browse/${role}?${query}`, undefined, { signal: controller.signal })
        .then((data) => { setNames({ role, data }); setError('') })
        .catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    }, find ? 150 : 0)
    return () => { clearTimeout(timer); controller.abort() }
  }, [role, find, limit])
  const shown = names?.role === role ? names.data : undefined
  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title">Browse</h1>
      <nav className={styles.headerActions} aria-label="Library controls">{actions}</nav>
    </header>
    <nav className={extra.chips} aria-label="Browse by">
      {(Object.keys(roles) as Role[]).map((r) => <Link key={r} href={`${browsePage}/${r}`} className={extra.chip} current={r === role}>{roles[r]}</Link>)}
    </nav>
    <input className={styles.searchField} type="search" aria-label={`Find in ${roles[role].toLowerCase()}`} placeholder={`Find in ${roles[role].toLowerCase()}`}
      value={find} onChange={(e) => { setFind(e.target.value); setLimit(200) }} />
    {error && <p className={styles.error} role="alert">{error}</p>}
    {!shown && !error && <p className={styles.shelfStatus} role="status">Loading…</p>}
    {shown && (shown.items.length > 0 ? <ul className={extra.terms} aria-label={roles[role]}>
      {shown.items.map(({ name, books }) => <li key={name}><Link href={termHref(role, name)}>
        <span dir="auto">{name}</span><span>{books.toLocaleString()} {books === 1 ? 'book' : 'books'}</span></Link></li>)}
    </ul> : <p className={styles.shelfStatus}>{find ? 'Nothing by that name.' : 'No book in the library says.'}</p>)}
    {shown && shown.items.length < shown.total && limit < 500 && <div className={styles.shelfStatus}>
      <button type="button" className={styles.secondaryButton} onClick={() => setLimit(500)}>Show more</button></div>}
    {shown && shown.total > shown.items.length && limit >= 500 && <p className={styles.shelfStatus}>{(shown.total - shown.items.length).toLocaleString()} more. Type part of a name to find one.</p>}
  </>
}
