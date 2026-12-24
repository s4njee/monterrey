import { useEffect, useState, type FormEvent } from 'react'
import { api, seriesPath } from '../api'
import { desktop } from '../platform'
import { sentText, type Tracker, type TrackerMatch } from '../tracker'
import styles from '../pages/pages.module.css'

const kinds: Record<string, string> = { NOVEL: 'Novel', ONE_SHOT: 'One-shot' }
const day = (at: number) => new Date(at * 1000).toLocaleDateString(undefined, { dateStyle: 'long' })

/** What it is on AniList. The desktop app opens no other sites. */
const onAniList = (title: string, page: string) => desktop ? title : <a href={page} target="_blank" rel="noreferrer">{title}</a>

/** Sends a series' finished volumes to AniList, for readers who connected it (B12.8). */
export function TrackSeries({ id, name }: { id: string; name: string }) {
  const [tracker, setTracker] = useState<Tracker>()
  const [query, setQuery] = useState<string>()
  const [found, setFound] = useState<TrackerMatch[]>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    // Without an answer (offline, an older server) there's nothing to offer.
    api<Tracker>('GET', '/api/me/tracker', undefined, { signal: controller.signal }).then(setTracker).catch(() => {})
    return () => controller.abort()
  }, [])
  if (!tracker?.connectPage || !tracker.name) return null
  const tracked = tracker.series.find((s) => s.seriesId === id)

  async function run(act: () => Promise<void>) {
    setBusy(true)
    setError('')
    try { await act() } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const search = (event: FormEvent) => {
    event.preventDefault()
    void run(async () => setFound(await api<TrackerMatch[]>('GET', `/api/me/tracker/search?${new URLSearchParams({ q: query ?? '' })}`)))
  }
  const close = () => { setQuery(undefined); setFound(undefined); setError('') }

  return <section className={styles.koreader} aria-label="AniList">
    {tracker.refused ? <p className="t-caption">AniList stopped accepting Cafe’s access. Connect again under Account on the web.</p>
      : tracked ? <>
        <p className="t-caption">Finished volumes go to {onAniList(tracked.title, tracked.page)} on
          AniList. {sentText(tracked, day)}</p>
        <button type="button" className={styles.linkButton} disabled={busy}
          onClick={() => { void run(async () => setTracker(await api<Tracker>('DELETE', `${seriesPath(id)}/tracker`))) }}>Stop sending</button>
      </> : query === undefined ? <button type="button" className={styles.linkButton} onClick={() => setQuery(name)}>Send to AniList…</button>
        : <form className={styles.kindleForm} onSubmit={search}>
          <p className="t-caption">Cafe sends <b>{tracker.name}</b> on AniList the number of the last volume or chapter you finish in this
            series, and whether you’re reading it or have completed it. What you’ve finished already is sent too. Others may see it, depending on your settings there.</p>
          <label className={styles.field}>Find it on AniList
            <input type="search" required maxLength={300} value={query} onChange={(event) => setQuery(event.target.value)} /></label>
          <div className={styles.kindleButtons}>
            <button type="submit" className={styles.secondaryButton} disabled={busy}>Search</button>
            <button type="button" className={styles.linkButton} onClick={close}>Cancel</button>
          </div>
          {found && (found.length ? <ul className={styles.trackerMatches}>{found.map((m) => <li key={m.id}>
            <span>{onAniList(m.title, m.page)}</span>
            <span className="t-caption">{[m.year, kinds[m.kind ?? '']].filter(Boolean).join(' · ')}</span>
            <button type="button" className={styles.linkButton} disabled={busy} aria-label={`Send to ${m.title}${m.year ? `, ${m.year}` : ''}`}
              onClick={() => { void run(async () => { setTracker(await api<Tracker>('PUT', `${seriesPath(id)}/tracker`, { mediaId: m.id })); close() }) }}>Send here</button>
          </li>)}</ul> : <p className="t-caption" role="status">AniList has nothing by that name.</p>)}
        </form>}
    {error && <p className={styles.errorText} role="alert">{error}</p>}
  </section>
}
