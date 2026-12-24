import { useEffect, useState, type FormEvent } from 'react'
import { api, readerHref } from '../api'
import { libraryChanged } from '../platform'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'

type Every = 'day' | 'week'
type Feed = {
  id: string; url: string; title: string; every: Every; keep: number; readAt: number; error: string
  issues: { book: string; title: string; at: number }[]
}
type News = { feeds: Feed[] }

const endpoint = '/api/local/news'

function Schedule({ every, keep, set }: { every: Every; keep: number; set: (every: Every, keep: number) => void }) {
  return <>
    <label>New issue<select value={every} onChange={(e) => set(e.target.value as Every, keep)}>
      <option value="day">Every day</option><option value="week">Every week</option></select></label>
    <label>Issues to keep<select value={keep} onChange={(e) => set(every, Number(e.target.value))}>
      {[...new Set([3, 7, 14, 30, keep])].sort((a, b) => a - b).map((n) => <option key={n} value={n}>{n}</option>)}</select></label>
  </>
}

/** Feeds that become books on a schedule (B17.11). */
export function NewsFeeds() {
  const [open, setOpen] = useState(false)
  return <>
    <button type="button" className={styles.secondaryButton} onClick={() => setOpen(true)}>News feeds…</button>
    {open && <NewsPanel close={() => setOpen(false)} />}
  </>
}

function NewsPanel({ close }: { close: () => void }) {
  const [feeds, setFeeds] = useState<Feed[]>()
  const [url, setUrl] = useState('')
  const [plan, setPlan] = useState<{ every: Every; keep: number }>({ every: 'day', keep: 7 })
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  useEffect(() => {
    const request = new AbortController()
    api<News>('GET', endpoint, undefined, { signal: request.signal }).then((news) => setFeeds(news.feeds))
      .catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    return () => request.abort()
  }, [])

  async function run(work: () => Promise<News>, done: (before: Feed[], after: Feed[]) => string) {
    setBusy(true)
    setMessage('')
    setError('')
    try {
      const { feeds: after } = await work()
      setMessage(done(feeds ?? [], after))
      setFeeds(after)
      libraryChanged()
    } catch (e) {
      setError((e as Error).message)
    } finally { setBusy(false) }
  }
  const path = (feed: Feed) => `${endpoint}/${feed.id}`

  function subscribe(event: FormEvent) {
    event.preventDefault()
    void run(() => api('POST', endpoint, { url, ...plan }), (_, after) => {
      setUrl('')
      return `The first issue of ${after.at(-1)?.title} is in your library.`
    })
  }

  return <ReaderDialog title="News feeds" close={() => { if (!busy) close() }} initialFocus="input">
    <p>Monterrey makes a book of what is new in a feed, while it’s open. Pictures are left out. An issue you’re reading,
      or that has highlights or notes, is never deleted.</p>
    <form className={styles.catalogForm} onSubmit={subscribe}>
      <label>Address of a feed or website<input required value={url} disabled={busy} inputMode="url" autoComplete="off" spellCheck={false}
        placeholder="https://" onChange={(e) => setUrl(e.target.value)} /></label>
      <Schedule {...plan} set={(every, keep) => setPlan({ every, keep })} />
      <div className={styles.detailButtons}><button type="submit" className={styles.primaryButton} disabled={busy}>Subscribe</button></div>
    </form>
    {busy && <p role="status">Reading the feed…</p>}
    {message && <p role="status">{message}</p>}
    {error && <p role="alert">{error}</p>}
    {feeds?.map((feed) => <section key={feed.id} aria-label={feed.title}>
      <h3>{feed.title}</h3>
      <p className="t-caption" style={{ overflowWrap: 'anywhere' }}>{feed.url}</p>
      {feed.error && <p className="t-caption">The last try failed: {feed.error} Monterrey tries again in an hour.</p>}
      {feed.issues.length > 0 && <p><a className={styles.linkButton} href={readerHref(feed.issues[0].book)}>Read {feed.issues[0].title}</a>
        {feed.issues.length > 1 && ` and ${feed.issues.length - 1} earlier in your library`}</p>}
      <div className={styles.catalogForm}>
        <Schedule every={feed.every} keep={feed.keep} set={(every, keep) => {
          void run(() => api('PUT', path(feed), { every, keep }), () => 'Saved.')
        }} />
      </div>
      <div className={styles.detailButtons}>
        <button type="button" className={styles.secondaryButton} disabled={busy} aria-label={`Look for news in ${feed.title}`}
          onClick={() => { void run(() => api('POST', `${path(feed)}/now`), (before, after) => {
            const newest = (list: Feed[]) => list.find((f) => f.id === feed.id)?.issues[0]?.book
            return newest(before) === newest(after) ? 'Nothing new yet.' : 'A new issue is in your library.'
          }) }}>Look now</button>
        <button type="button" className={styles.secondaryButton} disabled={busy} aria-label={`Unsubscribe from ${feed.title}`}
          onClick={() => { void run(() => api('DELETE', path(feed)), () => `No more issues of ${feed.title}. Those you have stay in your library.`) }}>Unsubscribe</button>
      </div>
    </section>)}
  </ReaderDialog>
}
