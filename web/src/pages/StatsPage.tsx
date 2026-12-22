import { useEffect, useState, type ReactNode } from 'react'
import { api, detailHref } from '../api'
import { termHref } from '../filters'
import { applyHistory, historyCsv, historyOf, planHistory, readHistory, type HistoryPlan } from '../history'
import { desktop, downloadText, saveHistoryCsv, saveStatsCsv } from '../platform'
import { dayText, duration, goalFor, monthsOf, saveGoal, timeZone, type Stats } from '../personal'
import styles from './pages.module.css'
import extra from './library.module.css'

export const statsPage = '/stats'
const monthName = (m: number, month: 'short' | 'long') => new Date(2024, m, 1).toLocaleDateString(undefined, { month })

/** Time read each month: one measure, so one colour and no legend. */
function MonthBars({ days, year }: { days: Stats['days']; year: number }) {
  const months = monthsOf(days)
  const most = Math.max(...months.map((m) => m.seconds), 1)
  return <>
    <div className={extra.bars} role="group" aria-label={`Time read each month of ${year}`}>
      {months.map((m, i) => {
        const text = `${monthName(i, 'long')}: ${duration(m.seconds)}, ${m.pages.toLocaleString()} pages`
        return <div key={i} tabIndex={0} role="img" aria-label={text}>
          <span style={{ height: m.seconds ? `max(3px, ${m.seconds / most * 100}%)` : 0 }} /><span className={extra.barTip}>{text}</span></div>
      })}
    </div>
    <div className={extra.barNames} aria-hidden="true">{months.map((_, i) => <span key={i}>{monthName(i, 'short')}</span>)}</div>
  </>
}

function Goal({ year, finished, thisYear }: { year: number; finished: number; thisYear: boolean }) {
  const [goal, setGoal] = useState<number>()
  const [draft, setDraft] = useState<string>()
  const [error, setError] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    goalFor(year, controller.signal).then(setGoal).catch(() => {})
    return () => controller.abort()
  }, [year])
  if (goal === undefined || (!goal && !thisYear)) return null
  return <section className={extra.block} aria-label="Goal">
    {goal > 0 && <><h2 className="t-section-title">{finished >= goal ? 'You reached your goal' : 'Your goal'}</h2>
      <p>{finished} of {goal} books in {year}</p>
      <div className={extra.goalTrack} aria-hidden="true"><div style={{ width: `${Math.min(100, finished / goal * 100)}%` }} /></div></>}
    {draft === undefined ? <p><button type="button" className={extra.small} onClick={() => setDraft(goal ? String(goal) : '')}>{goal ? 'Change goal…' : `Set a goal for ${year}…`}</button></p>
      : <form className={extra.fields} onSubmit={(event) => {
        event.preventDefault()
        const books = Math.round(Number(draft)) || 0
        saveGoal(year, books).then(() => { setGoal(books); setDraft(undefined); setError('') }, (e: Error) => setError(e.message))
      }}>
        <label>Books in {year}, or empty for no goal<input type="number" min={0} max={10000} autoFocus value={draft} onChange={(e) => setDraft(e.target.value)} /></label>
        <button type="submit" className={styles.secondaryButton}>Save</button>
        <button type="button" className={styles.linkButton} onClick={() => setDraft(undefined)}>Cancel</button>
        {error && <p role="alert">{error}</p>}
      </form>}
  </section>
}

const some = (n: number, one: string, more: string) => `${n.toLocaleString()} ${n === 1 ? one : more}`

/** Takes your reading history to and from Goodreads, StoryGraph or a spreadsheet (B11.8). */
function HistoryFile() {
  const [plan, setPlan] = useState<HistoryPlan>()
  const [message, setMessage] = useState('')
  const [busy, setBusy] = useState(false)
  const act = (work: () => Promise<void>) => {
    setBusy(true)
    setMessage('')
    work().catch((e: Error) => setMessage(e.message)).finally(() => setBusy(false))
  }
  const save = () => act(async () => {
    const csv = historyCsv(await historyOf())
    if (desktop) await saveHistoryCsv(csv)
    else downloadText('Cafe reading history.csv', csv, 'text/csv')
  })
  const choose = (file: File) => act(async () => {
    setPlan(undefined)
    if (file.size > 50 << 20) throw new Error('This file is too large to be a reading history.')
    const rows = readHistory(await file.text())
    setPlan(planHistory(rows, await historyOf(true)))
  })
  const add = (changes: HistoryPlan['changes']) => act(async () => {
    await applyHistory(changes, (done) => setMessage(`${done} of ${some(changes.length, 'book', 'books')}…`))
    setPlan(undefined)
    setMessage(`Added to ${some(changes.length, 'book', 'books')}.`)
  })
  const count = (has: (c: HistoryPlan['changes'][number]) => unknown) => plan!.changes.filter(has).length
  return <section className={extra.block} aria-label="Reading history">
    <h2 className="t-section-title">Reading history</h2>
    <p>The books you finished, your ratings, notes and dates, as a file Goodreads and StoryGraph understand.</p>
    <div className={extra.actions}>
      <button type="button" className={styles.secondaryButton} disabled={busy} onClick={save}>Save history (CSV)</button>
      <label className={styles.secondaryButton}>Add a history…<input type="file" accept=".csv,text/csv" hidden disabled={busy}
        onChange={(e) => { const file = e.target.files?.[0]; e.target.value = ''; if (file) choose(file) }} /></label>
    </div>
    {message && <p role="status">{message}</p>}
    {plan && <>
      <p>{plan.matched.toLocaleString()} of {some(plan.rows, 'book', 'books')} in the file {plan.matched === 1 ? 'is' : 'are'} in your library. {plan.changes.length
        ? `This would add ${[[count((c) => c.status), 'shelf', 'shelves'], [count((c) => c.review), 'rating or note', 'ratings and notes'],
          [plan.changes.reduce((n, c) => n + c.readings.length, 0), 'date read', 'dates read']].filter(([n]) => n)
          .map(([n, one, more]) => some(n as number, one as string, more as string)).join(', ')}. What you have already stays as it is.`
        : 'There is nothing new to add.'}</p>
      {plan.missing.length > 0 && <details className={styles.details}><summary>{some(plan.missing.length, 'book isn’t', 'books aren’t')} in your library</summary>
        <ul className={extra.plainList}>{plan.missing.map((m, i) => <li key={i}>{m.title}<span className={extra.count}>{m.author}</span></li>)}</ul></details>}
      <div className={extra.actions}>
        {plan.changes.length > 0 && <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => add(plan.changes)}>Add to {some(plan.changes.length, 'book', 'books')}</button>}
        <button type="button" className={styles.linkButton} disabled={busy} onClick={() => setPlan(undefined)}>{plan.changes.length ? 'Cancel' : 'Close'}</button>
      </div>
    </>}
  </section>
}

/** Your reading in numbers, for you only (B10.9). */
export function StatsPage({ actions }: { actions?: ReactNode }) {
  const [thisYear] = useState(() => new Date().getFullYear())
  const [year, setYear] = useState(thisYear)
  const [stats, setStats] = useState<Stats>()
  const [error, setError] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    api<Stats>('GET', `/api/me/stats?${new URLSearchParams({ year: String(year), zone: timeZone() })}`, undefined, { signal: controller.signal })
      .then((s) => { setStats(s); setError('') }).catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [year])
  const years = [...new Set([thisYear, year, ...(stats?.years.map((y) => y.year) ?? [])])].sort((a, b) => b - a)
  const zone = new URLSearchParams({ zone: timeZone() })
  const months = stats ? monthsOf(stats.days) : []
  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title">Your reading</h1>
      <nav className={styles.headerActions} aria-label="Library controls">{actions}</nav>
    </header>
    <div className={extra.fields} style={{ paddingTop: 16 }}>
      <label>Year<select value={year} onChange={(e) => setYear(Number(e.target.value))}>{years.map((y) => <option key={y}>{y}</option>)}</select></label>
    </div>
    {error && <p className={styles.error} role="alert">{error}</p>}
    {!stats && !error && <p className={styles.shelfStatus} role="status">Loading…</p>}
    {stats && <>
      <dl className={extra.tiles}>
        {([['Books finished', stats.total.finished.toLocaleString()], ['Time read', duration(stats.total.seconds)], ['Pages', stats.total.pages.toLocaleString()],
          ['Days in a row', String(stats.currentStreak)], ['Longest run of days', String(stats.longestStreak)]] as const)
          .map(([label, value]) => <div key={label} className={extra.tile}><dt>{label}</dt><dd>{value}</dd></div>)}
      </dl>
      <Goal key={year} year={year} finished={stats.total.finished} thisYear={year === thisYear} />
      <section className={extra.block}><h2 className="t-section-title">Time read in {stats.year}</h2>
        {stats.days.length ? <MonthBars days={stats.days} year={stats.year} /> : <p className={styles.shelfStatus}>Time is counted as you turn pages. Nothing yet for {stats.year}.</p>}
        {stats.days.length > 0 && <details className={styles.details}><summary>As a table</summary>
          <table className={styles.table}><thead><tr><th>Month</th><th>Time</th><th>Pages</th></tr></thead>
            <tbody>{months.map((m, i) => m.seconds > 0 && <tr key={i}><td>{monthName(i, 'long')}</td><td>{duration(m.seconds)}</td><td>{m.pages.toLocaleString()}</td></tr>)}</tbody></table>
          <table className={styles.table}><thead><tr><th>Day</th><th>Time</th><th>Pages</th></tr></thead>
            <tbody>{[...stats.days].reverse().map((d) => <tr key={d.day}><td>{d.day}</td><td>{duration(d.seconds)}</td><td>{d.pages.toLocaleString()}</td></tr>)}</tbody></table>
        </details>}
      </section>
      {stats.years.length > 1 && <section className={extra.block}><h2 className="t-section-title">Year by year</h2>
        <table className={styles.table}><thead><tr><th>Year</th><th>Books</th><th>Time</th><th>Pages</th></tr></thead>
          <tbody>{stats.years.map((y) => <tr key={y.year}><td>{y.year}</td><td>{y.finished}</td><td>{duration(y.seconds)}</td><td>{y.pages.toLocaleString()}</td></tr>)}</tbody></table></section>}
      {stats.authors.length > 0 && <section className={extra.block}><h2 className="t-section-title">Authors you read most</h2>
        <ul className={extra.plainList}>{stats.authors.map((a) => <li key={a.name}><a href={termHref('person', a.name)}>{a.name}</a>
          <span className={extra.count}>{[`${a.books} ${a.books === 1 ? 'book' : 'books'}`, a.seconds ? duration(a.seconds) : ''].filter(Boolean).join(' · ')}</span></li>)}</ul></section>}
      {stats.finished.length > 0 && <section className={extra.block}><h2 className="t-section-title">Finished in {stats.year}</h2>
        <ul className={extra.plainList}>{stats.finished.map((b, i) => <li key={`${b.bookId}:${i}`}><a href={detailHref(b.bookId)}>{b.title}</a>
          <span className={extra.count}>{dayText(b.finishedAt)}</span></li>)}</ul></section>}
      <section className={extra.block}><h2 className="t-section-title">Keep a copy</h2>
        <div className={extra.actions}>
          {([['days', 'Each day (CSV)'], ['finished', 'Books finished (CSV)']] as const).map(([of, label]) => desktop
            ? <button key={of} type="button" className={styles.secondaryButton}
              onClick={() => { saveStatsCsv(of).catch((e: Error) => setError(e.message)) }}>{label}</button>
            : <a key={of} className={styles.secondaryButton} download href={`/api/me/stats/export?of=${of}&${zone}`}>{label}</a>)}
        </div><p className="t-caption">{desktop ? 'Kept on this computer, and in your account when you’re signed in to a server. ' : ''}Nobody else can see this page. {
          !desktop && 'An admin sees only totals for the whole server.'}</p></section>
      <HistoryFile />
    </>}
  </>
}
