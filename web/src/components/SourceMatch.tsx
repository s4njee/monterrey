import { useEffect, useState } from 'react'
import { api, type SeriesDetail } from '../api'
import { adminBook, fieldLabel, matchDetails, reviewMatch, showValue, type AdminBook, type Match, type Source } from '../details'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

export type MatchTarget = { book: string; title: string; author?: string } | { series: SeriesDetail }

/** Looks a book or series up online and reviews what's found before any of it is used (B10.10). */
export function SourceMatch({ target, sources, close, saved }: {
  target: MatchTarget; sources: Source[]; close: () => void; saved: (message: string) => void
}) {
  const series = 'series' in target ? target.series : undefined
  const first = series?.items[0]?.id
  const bookId = 'book' in target ? target.book : first
  const [source, setSource] = useState(sources[0])
  const [query, setQuery] = useState(series ? series.name : 'title' in target ? [target.title, target.author].filter(Boolean).join(' ') : '')
  const [found, setFound] = useState<Match[]>()
  const [book, setBook] = useState<AdminBook>()
  const [match, setMatch] = useState<Match>()
  const [rows, setRows] = useState<ReturnType<typeof reviewMatch>>([])
  const [cover, setCover] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const base = `/api/admin/sources/${source.name}`
  useEffect(() => {
    if (!bookId) return
    api<AdminBook>('GET', adminBook(bookId)).then(setBook).catch((e: Error) => setError(e.message))
  }, [bookId])
  async function run(work: () => Promise<void>) {
    setBusy(true)
    setError('')
    try { await work() } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const locked = book?.locked ?? []
  const review = (id: string) => run(async () => {
    const m = await api<Match>('GET', `${base}/matches/${encodeURIComponent(id)}`)
    const now = { ...book?.details, ...(series && { description: series.description ?? '' }) }
    setRows(reviewMatch(matchDetails(m, Boolean(book?.comic), Boolean(series)), now, series ? [] : locked))
    setCover(false)
    setMatch(m)
  })
  const apply = () => run(async () => {
    if (!match) return
    const set = Object.fromEntries(rows.filter((r) => r.take).map((r) => [r.name, r.value]))
    if (series) {
      const { description, ...rest } = set
      if (description !== undefined) await api('PATCH', `/api/admin/series/${encodeURIComponent(series.id)}`, { description })
      if (Object.keys(rest).length) await api('PATCH', '/api/admin/books', { series: series.id, set: rest, keepLocked: true })
    } else if (bookId) {
      if (Object.keys(set).length) await api('PATCH', '/api/admin/books', { books: [bookId], set, keepLocked: true })
      if (cover) await api('PUT', `${adminBook(bookId)}/cover?${new URLSearchParams({ source: source.name, match: match.id })}`)
    }
    saved(`Details from ${source.title} saved.`)
  })
  return <ReaderDialog title={match ? 'Review what was found' : 'Look up details'} wide close={() => { if (!busy) close() }} initialFocus="input">
    <div className={extra.scroll}>
      {match ? <div className={extra.form}>
        <p className="t-caption">From {source.title}: <a href={match.page} target="_blank" rel="noreferrer noopener">{match.title}</a>. Only what’s ticked is used.
          {series && ` It goes on all ${series.books} books of the series, except where a field is locked.`}</p>
        {rows.length > 0 ? <table className={extra.compare}>
          <thead><tr><th>Use</th><th>Detail</th><th>Now</th><th>Found</th></tr></thead>
          <tbody>{rows.map((r) => <tr key={r.name}>
            <td><input type="checkbox" checked={r.take} disabled={r.locked || busy} aria-label={`Use ${fieldLabel(r.name)}`}
              onChange={(e) => setRows(rows.map((x) => x === r ? { ...x, take: e.target.checked } : x))} /></td>
            <td>{fieldLabel(r.name)}{r.locked && <div className="t-caption">Locked</div>}</td>
            <td><div>{showValue(r.now) || '—'}</div></td><td><div>{showValue(r.value)}</div></td>
          </tr>)}</tbody>
        </table> : <p>It says nothing that isn’t here already.</p>}
        {match.hasCover && !series && <div className={extra.coverRow}>
          <img src={`${base}/matches/${encodeURIComponent(match.id)}/cover`} alt="The cover found" />
          <label className={extra.checkLabel}><input type="checkbox" checked={cover} disabled={locked.includes('cover')}
            onChange={(e) => setCover(e.target.checked)} /> Use this cover{locked.includes('cover') ? ' (locked)' : ''}</label></div>}
        <div className={extra.actions}>
          <button type="button" className={styles.primaryButton} disabled={busy || !(cover || rows.some((r) => r.take))} onClick={() => { void apply() }}>Use what’s ticked</button>
          <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => setMatch(undefined)}>Back to the results</button>
        </div>
      </div> : <>
        <form className={extra.form} onSubmit={(event) => {
          event.preventDefault()
          if (query.trim()) void run(async () => setFound(await api<Match[]>('GET', `${base}/search?${new URLSearchParams({ q: query.trim() })}`)))
        }}>
          <div className={extra.fields}>
            <label>Look in<select value={source.name} onChange={(e) => { setSource(sources.find((s) => s.name === e.target.value) ?? source); setFound(undefined) }}>
              {sources.map((s) => <option key={s.name} value={s.name}>{s.title}</option>)}</select></label>
            <label>For<input value={query} maxLength={200} size={36} onChange={(e) => setQuery(e.target.value)} /></label>
            <button type="submit" className={styles.primaryButton} disabled={busy || !query.trim() || !book}>{busy ? 'Looking…' : 'Search'}</button>
          </div>
          <p className="t-caption">{source.receives}</p>
        </form>
        {found && (found.length ? <ul className={extra.found}>{found.map((m) => <li key={m.id}>
          <button type="button" disabled={busy} onClick={() => { void review(m.id) }}><span>
            <span className="t-card-title">{m.title}</span><br />
            <span className="t-caption">{[m.series && `${m.series}${m.number ? ` #${m.number}` : ''}`, m.authors?.join(', '), m.year, m.publisher].filter(Boolean).join(' · ')}</span>
          </span></button></li>)}</ul> : <p>Nothing found. Try fewer words.</p>)}
      </>}
      {error && <p role="alert">{error}</p>}
    </div>
  </ReaderDialog>
}
