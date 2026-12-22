import { useEffect, useId, useState } from 'react'
import { dayToMs, diaryOf, msToDay, newId, readingText, saveReading, saveReview, type DiaryItem, type Reading, type Review } from '../personal'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

function Stars({ value, onChange, disabled }: { value: number; onChange: (rating: number) => void; disabled?: boolean }) {
  const name = useId()
  return <span className={extra.actions}>
    <fieldset className={extra.stars} disabled={disabled}>
      <legend className="visually-hidden">Your rating</legend>
      {[1, 2, 3, 4, 5].map((n) => <label key={n} data-on={n <= value ? '' : undefined}>
        <input type="radio" name={name} value={n} checked={value === n} onChange={() => onChange(n)} aria-label={`${n} ${n === 1 ? 'star' : 'stars'}`} />★</label>)}
    </fieldset>
    {value > 0 && <button type="button" className={styles.linkButton} disabled={disabled} onClick={() => onChange(0)}>Clear rating</button>}
  </span>
}

function Dates({ reading, save, cancel }: { reading: Reading; save: (reading: Reading) => void; cancel: () => void }) {
  const [start, setStart] = useState(msToDay(reading.startedAt))
  const [end, setEnd] = useState(msToDay(reading.finishedAt ?? reading.stoppedAt))
  const [stopped, setStopped] = useState(Boolean(reading.stoppedAt))
  const [today] = useState(() => msToDay(Date.now()))
  const wrong = !start && !end ? 'Give the day it began, ended, or both.' : start && end && end < start ? 'It ends before it begins.' : ''
  /** A day that wasn't changed keeps its time. */
  const at = (day: string, was: number | undefined) => day && day === msToDay(was) ? was : day ? dayToMs(day) : undefined
  return <form className={extra.fields} onSubmit={(event) => {
    event.preventDefault()
    if (wrong) return
    const from = at(start, reading.startedAt), to = at(end, reading.finishedAt ?? reading.stoppedAt)
    const until = to && from ? Math.max(to, from) : to
    save({ startedAt: from, ...(until && (stopped ? { stoppedAt: until } : { finishedAt: until })) })
  }}>
    <label>Started<input type="date" max={today} value={start} onChange={(e) => setStart(e.target.value)} /></label>
    <label>Ended<input type="date" max={today} value={end} onChange={(e) => setEnd(e.target.value)} /></label>
    <label className={extra.checkLabel}><input type="checkbox" checked={stopped} disabled={!end} onChange={(e) => setStopped(e.target.checked)} /> Stopped before the end</label>
    <button type="submit" className={styles.secondaryButton} disabled={Boolean(wrong)}>Save</button>
    <button type="button" className={styles.linkButton} onClick={cancel}>Cancel</button>
    {wrong && (start || end) && <p role="alert" className="t-caption">{wrong}</p>}
  </form>
}

/** Your rating, review and the dates you read a book, seen by nobody else (B10.8). `revision` reads it again. */
export function BookDiary({ book, revision }: { book: string; revision: number }) {
  const [items, setItems] = useState<DiaryItem[]>()
  const [draft, setDraft] = useState<string>()
  const [editing, setEditing] = useState<string>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    diaryOf(book, controller.signal).then(setItems).catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [book, revision])
  const review: Review = items?.find((i) => i.kind === 'review')?.value ?? { rating: 0, text: '' }
  const readings = items?.filter((i) => i.kind === 'reading') ?? []
  async function run(work: () => Promise<unknown>) {
    setBusy(true)
    setError('')
    try { await work(); setItems(await diaryOf(book)); setDraft(undefined); setEditing(undefined) }
    catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const keep = (id: string, reading: Reading) => { void run(() => saveReading(book, id, reading)) }
  if (!items) return error ? <p className={styles.error} role="alert">{error}</p> : null
  return <section className={extra.diary} aria-label="Your diary">
    <h2 className={`t-eyebrow ${styles.tertiary}`}>Your diary</h2>
    <Stars value={review.rating} disabled={busy} onChange={(rating) => { void run(() => saveReview(book, { ...review, rating })) }} />
    {draft === undefined ? <>
      {review.text && <p className={extra.review} dir="auto">{review.text}</p>}
      <div><button type="button" className={extra.small} onClick={() => setDraft(review.text)}>{review.text ? 'Edit review' : 'Write a review…'}</button></div>
    </> : <form className={extra.form} onSubmit={(event) => { event.preventDefault(); void run(() => saveReview(book, { ...review, text: draft })) }}>
      <label>Your review, for you only<textarea rows={6} autoFocus maxLength={12000} value={draft} onChange={(e) => setDraft(e.target.value)} /></label>
      <div className={extra.actions}><button type="submit" className={styles.secondaryButton} disabled={busy}>Save</button>
        <button type="button" className={styles.linkButton} onClick={() => setDraft(undefined)}>Cancel</button></div>
    </form>}
    {readings.length > 0 && <ul className={extra.ordered} aria-label="Times you read it">
      {readings.map((r) => <li key={r.id}>{editing === r.id ? <Dates reading={r.value} save={(value) => keep(r.id, value)} cancel={() => setEditing(undefined)} /> : <>
        <span className={extra.orderedName}>{readingText(r.value)}</span>
        <button type="button" className={extra.small} disabled={busy} aria-label={`Change dates: ${readingText(r.value)}`} onClick={() => setEditing(r.id)}>Change</button>
        <button type="button" className={extra.small} disabled={busy} aria-label={`Remove: ${readingText(r.value)}`}
          onClick={() => { void run(() => saveReading(book, r.id, { deleted: true })) }}>Remove</button>
      </>}</li>)}
    </ul>}
    {editing === 'new' ? <Dates reading={{}} save={(value) => keep(newId(), value)} cancel={() => setEditing(undefined)} />
      : <div><button type="button" className={extra.small} disabled={busy} onClick={() => setEditing('new')}>Add a time you read it…</button></div>}
    {error && <p className={styles.error} role="alert">{error}</p>}
  </section>
}
