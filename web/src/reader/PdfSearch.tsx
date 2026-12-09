import { useEffect, useState } from 'react'
import type { PdfFind, PdfHit } from './pdfText'
import styles from './reader.module.css'

export function PdfSearch({ find, query, setQuery, visit }: {
  find: PdfFind; query: string; setQuery: (value: string) => void; visit: (hit: PdfHit) => void
}) {
  const [state, setState] = useState<{ term: string; pages?: number; result?: Awaited<ReturnType<PdfFind>>; error?: boolean }>()
  const term = query.trim()
  useEffect(() => {
    if (!term) return
    const controller = new AbortController()
    const timer = window.setTimeout(() => {
      find(term, controller.signal, (pages) => setState({ term, pages })).then(
        (result) => { if (!controller.signal.aborted) setState({ term, result }) },
        () => { if (!controller.signal.aborted) setState({ term, error: true }) },
      )
    }, 180)
    return () => { controller.abort(); clearTimeout(timer) }
  }, [term, find])
  const current = state?.term === term ? state : undefined
  const result = current?.result
  return <div className={styles.search}>
    <input type="search" aria-label="Search in book" placeholder="Words or a phrase" maxLength={160}
      value={query} onChange={(event) => setQuery(event.target.value)} />
    {current?.error ? <p role="alert">Could not search this PDF.</p> : term && <p role="status">
      {!result ? current?.pages ? `Searching… ${current.pages} pages checked.` : 'Searching…'
        : !result.hasText ? 'This PDF has no searchable text. Its pages may be scanned images.'
        : result.limited ? `Showing the first ${result.matches.length} matches.`
        : result.matches.length ? `${result.matches.length} ${result.matches.length === 1 ? 'match' : 'matches'}` : 'No matches.'}
    </p>}
    {!!result?.matches.length && <ol className={styles.searchResults}>
      {result.matches.map((hit, index) => <li key={index}>
        <button type="button" onClick={() => visit(hit)}>
          <span className={styles.searchMeta}>Page {hit.page}</span>
          <span>{hit.before}<mark>{hit.text}</mark>{hit.after}</span>
        </button>
      </li>)}
    </ol>}
  </div>
}
