import { useEffect, useRef, useState, type ReactNode } from 'react'
import { api, navigate, readerHref, seriesHref, seriesPath, type BookSummary, type SeriesDetail } from '../api'
import { useMay } from '../access'
import { AdminSeriesActions } from '../components/AdminActions'
import { BookCover } from '../components/BookCover'
import { SelectionBar } from '../components/SelectionBar'
import { ShelfItems, type Selection } from '../components/ShelfItems'
import { TrackSeries } from '../components/TrackSeries'
import { haveText, readCount, sectionsOf, seriesLabel, seriesYears } from '../series'
import styles from './pages.module.css'

/** A series (B10.1): its books in order, what to read next, and how much is read. */
export function SeriesPage({ id, back, actions }: {
  id: string; back: string; actions?: (series: SeriesDetail, refresh: () => void, say: (message: string) => void) => ReactNode
}) {
  const may = useMay()
  const [series, setSeries] = useState<SeriesDetail>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const [notice, setNotice] = useState('')
  const [revision, setRevision] = useState(0)
  const [chosen, setChosen] = useState<ReadonlyMap<string, BookSummary>>()
  const heading = useRef<HTMLHeadingElement>(null)
  const refresh = () => setRevision((n) => n + 1)

  useEffect(() => {
    const controller = new AbortController()
    api<SeriesDetail>('GET', seriesPath(id), undefined, { signal: controller.signal })
      .then((data) => { setSeries(data); setError('') })
      .catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [id, revision])
  useEffect(() => {
    window.addEventListener('focus', refresh)
    window.addEventListener('monterrey:library-changed', refresh)
    return () => {
      window.removeEventListener('focus', refresh)
      window.removeEventListener('monterrey:library-changed', refresh)
    }
  }, [])
  const loaded = series?.id
  useEffect(() => {
    if (loaded && document.activeElement === document.body) heading.current?.focus({ preventScroll: true })
  }, [loaded])

  async function mark(status: 'finished' | '') {
    setBusy(true)
    setNotice('')
    try {
      setSeries(await api<SeriesDetail>('PUT', `${seriesPath(id)}/state`, { status }))
      setNotice(status ? 'All marked as read.' : 'All marked as unread.')
      setError('')
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const nav = <nav className={styles.detailNav} aria-label="Series navigation"><a href={back} className={styles.navLink}>‹ Library</a></nav>
  if (!series) return <article className={styles.bookDetail}>
    {nav}
    {error ? <div className={styles.shelfStatus} role="alert"><p className={styles.error}>{error}</p>
      <button type="button" className={styles.secondaryButton} onClick={refresh}>Retry</button></div>
      : <p className={styles.shelfStatus} role="status">Loading series…</p>}
  </article>

  const selection: Selection | undefined = chosen && { ids: new Set(chosen.keys()), toggle: (book) => {
    const now = new Map(chosen)
    if (!now.delete(book.id)) now.set(book.id, book)
    setChosen(now)
  } }
  const next = series.continue
  const label = next && seriesLabel(next, series.kind)
  const started = series.finished > 0 || series.started > 0
  return <article className={styles.bookDetail}>
    {nav}
    <section className={styles.bookHero}>
      <BookCover key={series.cover?.medium ?? series.id} title={series.name} src={series.cover?.medium} size="hero" />
      <div className={styles.bookInfo}>
        <h1 ref={heading} tabIndex={-1} className="t-detail-title" dir="auto">{series.name}</h1>
        <p className={`t-meta ${styles.secondary}`}>{[seriesYears(series), readCount(series), series.library].filter(Boolean).join(' · ')}</p>
        {series.progression > 0 && <div className={styles.seriesTrack} role="progressbar" aria-label={`Progress in ${series.name}`}
          aria-valuenow={Math.round(series.progression * 100)}>
          <div className={styles.shelfFill} style={{ width: `${series.progression * 100}%` }} />
        </div>}
        <div className={styles.detailButtons}>
          {next && !next.readingUnavailable && <a className={styles.primary} href={readerHref(next.id)}>
            {started ? 'Continue' : 'Start'} · {label}</a>}
          <button type="button" className={styles.secondaryButton} disabled={busy}
            onClick={() => { void mark(series.finished < series.books ? 'finished' : '') }}>
            {series.finished < series.books ? 'Mark all as read' : 'Mark all as unread'}</button>
          {actions?.(series, refresh, setNotice)}
          <button type="button" className={styles.secondaryButton} aria-pressed={Boolean(chosen)}
            onClick={() => setChosen(chosen ? undefined : new Map())}>Choose books…</button>
          {may.edit && <AdminSeriesActions series={series} changed={(message, now) => {
            setNotice(message)
            if (now && now !== id) navigate(seriesHref(now))
            else refresh()
          }} />}
        </div>
        {error && <p className={styles.error} role="alert">{error}</p>}
        {notice && <p className={`t-body ${styles.secondary}`} role="status">{notice}</p>}
        {series.server !== false && <TrackSeries id={series.id} name={series.name} />}
      </div>
    </section>
    {series.description && <section className={styles.bookDescription} aria-label="Description">
      <p className="t-description">{series.description}</p></section>}
    {sectionsOf(series.items, series.kind).map((section) => {
      const have = section.name === 'Specials' ? '' : haveText(section.books.map((b) => b.chapter ?? b.volume ?? b.seriesIndex))
      return <section key={section.name} className={styles.seriesSection} aria-labelledby={`series-${section.name}`}>
        <h2 id={`series-${section.name}`} className="t-section-title">{section.name}</h2>
        {have && <p className={`t-caption ${styles.secondary}`}>{have}</p>}
        <ShelfItems books={section.books} layout="titles" selection={selection} coverWidth={120} label={(b) => seriesLabel(b, series.kind)} />
      </section>
    })}
    {chosen && <SelectionBar books={[...chosen.values()]} shown={series.items}
      choose={(books) => setChosen(new Map(books.map((b) => [b.id, b])))} close={() => setChosen(undefined)}
      changed={(message) => { setNotice(message); setChosen(undefined); refresh() }} />}
  </article>
}
