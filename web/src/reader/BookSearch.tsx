import { useEffect, useState } from 'react'
import { api } from '../api'
import styles from './reader.module.css'

export type SearchResult = {
  chapter?: string
  locator: { href: string; locations: { position?: number }; text: { before?: string; highlight?: string; after?: string } }
}

/** Search-as-you-type over the server's EPUB text search. */
export function BookSearch({ path, open, initial = '' }: { path: string; open: (result: SearchResult) => void; initial?: string }) {
  const [query, setQuery] = useState(initial)
  const [state, setState] = useState<{ query: string; results: SearchResult[]; total: number; error?: string }>()

  useEffect(() => {
    const q = query.trim()
    if (q.length < 2) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      api<{ results: SearchResult[]; total: number }>('GET', `${path}/search?q=${encodeURIComponent(q)}&limit=200`, undefined, { signal: controller.signal })
        .then((r) => setState({ query: q, ...r }))
        .catch((e) => { if (!controller.signal.aborted) setState({ query: q, results: [], total: 0, error: (e as Error).message }) })
    }, 250)
    return () => { window.clearTimeout(timer); controller.abort() }
  }, [path, query])

  const current = state && state.query === query.trim() ? state : undefined
  return <div className={styles.search}>
    <input type="search" value={query} placeholder="Words or a phrase" aria-label="Search in book"
      onChange={(e) => setQuery(e.target.value)} />
    {current?.error && <p role="alert">{current.error}</p>}
    {current && !current.error && <p className={styles.searchCount} role="status">
      {current.total === 0 ? 'No matches.' : current.total > current.results.length
        ? `${current.total.toLocaleString()} matches · showing the first ${current.results.length}`
        : `${current.total.toLocaleString()} ${current.total === 1 ? 'match' : 'matches'}`}
    </p>}
    {current && current.results.length > 0 && <ol className={styles.searchResults}>
      {current.results.map((r, i) => <li key={i}>
        <button type="button" onClick={() => open(r)}>
          <span className={styles.searchMeta}>{[r.chapter, r.locator.locations.position && `Page ${r.locator.locations.position}`].filter(Boolean).join(' · ')}</span>
          <span>…{r.locator.text.before}<mark>{r.locator.text.highlight}</mark>{r.locator.text.after}…</span>
        </button>
      </li>)}
    </ol>}
  </div>
}
