import { useEffect, useState } from 'react'
import { api, type BookSummary } from '../api'
import { startTextSearch, textState, type TextState } from '../textSearch'
import styles from '../pages/pages.module.css'
import { TextMatches } from './TextMatches'

type Found = { on: boolean; items: BookSummary[]; more: boolean }

/** What a library search finds inside the books on this computer (B17.5). `query` is the shelf's. */
export function InsideBooks({ query }: { query: string }) {
  const [state, setState] = useState<TextState>()
  const [found, setFound] = useState<{ query: string; result: Found }>()
  const [error, setError] = useState('')
  const [starting, setStarting] = useState(false)
  const waiting = state?.on ? state.total - state.ready - state.unread.length : 0

  // While books are still being read, the count and the results keep up with them.
  useEffect(() => {
    if (state && !waiting) return
    const request = new AbortController()
    const timer = window.setTimeout(() => {
      textState(request.signal).then(setState).catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    }, state ? 3000 : 0)
    return () => { clearTimeout(timer); request.abort() }
  }, [state, waiting])

  const on = state?.on
  const ready = state?.on ? state.ready : 0
  useEffect(() => {
    if (!on) return
    const request = new AbortController()
    const timer = window.setTimeout(() => {
      api<Found>('GET', `/api/local/text/search?${query}`, undefined, { signal: request.signal })
        .then((result) => { setFound({ query, result }); setError('') })
        .catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    }, 250)
    return () => { clearTimeout(timer); request.abort() }
  }, [query, on, ready])

  async function start() {
    setStarting(true)
    setError('')
    try { setState(await startTextSearch()) } catch (e) { setError((e as Error).message) } finally { setStarting(false) }
  }

  // The last results stay while the next are looked for, so the page doesn't jump.
  const result = found?.result
  return <section className={styles.insideBooks} aria-labelledby="inside-books">
    <h2 className="t-section-title" id="inside-books">Inside your books</h2>
    {error && <p role="alert" className={styles.error}>{error}</p>}
    {state && !state.on && <>
      <p className="t-body">Monterrey can also look for words inside the EPUBs and PDFs on this computer. It reads them once in the
        background and keeps their words here, never on a server. A long novel takes about 1 MB.</p>
      <button type="button" className={styles.secondaryButton} disabled={starting} onClick={() => void start()}>Search inside books</button>
    </>}
    {state?.on && waiting > 0 && <p role="status" className="t-caption">
      Reading your books: {(state.total - waiting).toLocaleString()} of {state.total.toLocaleString()} so far.</p>}
    {on && result && result.items.length > 0 && <TextMatches books={result.items} />}
    {on && result && result.items.length === 0 && <p className={styles.shelfStatus}>
      {found.query !== query ? 'Searching…' : waiting ? 'Nothing found in the books read so far.' : 'No book on this computer has these words together.'}</p>}
    {on && result?.more && <p className="t-caption">These are the {result.items.length} best matches. Add a word to narrow them.</p>}
    {state?.on && state.unread.length > 0 && <details>
      <summary className="t-caption">{state.unread.length === 1 ? 'One book couldn’t be read' : `${state.unread.length.toLocaleString()} books couldn’t be read`}</summary>
      <ul>{state.unread.map(({ id, title, why }) => <li key={id} className="t-caption"><strong>{title}</strong>: {why}</li>)}</ul>
    </details>}
  </section>
}
