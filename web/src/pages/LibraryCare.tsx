// Admin's care for the library: duplicates, hidden books, online sources, notices of new
// books and the server's totals (B10.9–B10.12, B10.14).
import { useEffect, useState } from 'react'
import { api } from '../api'
import type { Source } from '../details'
import { duration } from '../personal'
import { MailSection } from './MailSection'
import { TrackerSettings } from './TrackerSection'
import { formatBytes } from './uploadFormat'
import styles from './pages.module.css'
import extra from './library.module.css'

function useAct() {
  const [message, setMessage] = useState('')
  const [busy, setBusy] = useState(false)
  async function act(work: () => Promise<unknown>, done = '') {
    setBusy(true)
    setMessage('')
    try { await work(); setMessage(done) } catch (e) { setMessage((e as Error).message) } finally { setBusy(false) }
  }
  return { busy, act, note: message && <p role="status" className="t-caption">{message}</p>, setMessage }
}

type Copy = { id: string; title: string; library: string; path: string; format: string; pages: number; size: number; shown: boolean }
type Copies = { groups: Copy[][]; total: number }

function DuplicatesSection() {
  const [copies, setCopies] = useState<Copies>()
  const [settled, setSettled] = useState(false)
  const { busy, act, note } = useAct()
  const load = () => api<Copies>('GET', `/api/admin/books/duplicates${settled ? '?settled=1' : ''}`).then(setCopies)
  useEffect(() => {
    api<Copies>('GET', `/api/admin/books/duplicates${settled ? '?settled=1' : ''}`).then(setCopies).catch(() => {})
  }, [settled])
  const groups = copies?.groups ?? []
  return <section data-section="duplicates">
    <h2 className="t-section-title">Likely duplicates</h2>
    <p className="t-caption">Books that look the same. Choose which copy the library shows. The other files stay where they are.</p>
    <label className={extra.actions}><input type="checkbox" checked={settled} onChange={(e) => setSettled(e.target.checked)} /> Include those you’ve settled</label>
    {copies && groups.length === 0 && <p>None found.</p>}
    {groups.map((group) => {
      const books = group.map((b) => b.id)
      const choose = (shown: string, done: string) => act(async () => { await api('POST', '/api/admin/books/duplicates', { books, shown }); await load() }, done)
      return <div key={books.join()} className={extra.panel}>
        <h3>{group[0].title}</h3>
        <ul className={extra.ordered}>{group.map((b) => <li key={b.id}>
          <span className={extra.orderedName}>{b.library}/{b.path}<br />
            <span className={extra.count}>{[b.format.toUpperCase(), `${b.pages} pages`, formatBytes(b.size), b.shown ? 'shown' : 'not shown'].join(' · ')}</span></span>
          <button type="button" className={extra.small} disabled={busy} aria-label={`Show only ${b.library}/${b.path}`}
            onClick={() => { void choose(b.id, `${b.title}: only that copy shows now.`) }}>Show only this</button>
        </li>)}</ul>
        <div><button type="button" className={extra.small} disabled={busy} onClick={() => { void choose('', 'They all show, as different books.') }}>They’re different books</button></div>
      </div>
    })}
    {copies && copies.total > groups.length && <p className="t-caption">{copies.total - groups.length} more after these.</p>}
    {note}
  </section>
}

function HiddenSection() {
  const [books, setBooks] = useState<{ id: string; title: string; library: string; path: string }[]>([])
  const { busy, act, note } = useAct()
  useEffect(() => { api<typeof books>('GET', '/api/admin/books/hidden').then(setBooks).catch(() => {}) }, [])
  if (!books.length && !note) return null
  return <section data-section="hidden">
    <h2 className="t-section-title">Hidden books</h2>
    <ul className={extra.ordered}>{books.map((b) => <li key={b.id}>
      <span className={extra.orderedName}>{b.title}<br /><span className={extra.count}>{b.library}/{b.path}</span></span>
      <button type="button" className={extra.small} disabled={busy} aria-label={`Show ${b.title} again`} onClick={() => {
        void act(async () => { await api('POST', '/api/admin/books/hide', { books: [b.id], hidden: false }); setBooks(books.filter((x) => x !== b)) }, `${b.title} is back in the library.`)
      }}>Show again</button>
    </li>)}</ul>
    {note}
  </section>
}

function SourcesSection() {
  const [sources, setSources] = useState<Source[]>([])
  const [keys, setKeys] = useState<Record<string, string>>({})
  const { busy, act, note } = useAct()
  useEffect(() => { api<Source[]>('GET', '/api/admin/sources').then(setSources).catch(() => {}) }, [])
  const save = (s: Source, enabled: boolean, done: string) => act(async () => {
    const key = keys[s.name]
    setSources(await api<Source[]>('PUT', `/api/admin/sources/${s.name}`, { enabled, ...(key !== undefined && { key }) }))
    setKeys((all) => Object.fromEntries(Object.entries(all).filter(([name]) => name !== s.name)))
  }, done)
  return <section data-section="sources">
    <h2 className="t-section-title">Details from online sources</h2>
    <p className="t-caption">Each is off until you turn it on, and nothing is sent to it before then. It’s asked only when you look something up, from a book’s or series’ page. You review what it finds before any of it is used.</p>
    <ul className={extra.ordered}>{sources.map((s) => <li key={s.name} style={{ flexWrap: 'wrap' }}>
      <span className={extra.orderedName}><a href={s.site} target="_blank" rel="noreferrer noopener">{s.title}</a> <span className={extra.count}>{s.for}</span>
        <br /><span className={extra.count}>{s.receives}</span></span>
      {s.needsKey && <label className={extra.actions}><span className="t-caption">Your key</span>
        <input type="password" autoComplete="off" className={extra.small} value={keys[s.name] ?? ''} placeholder={s.hasKey ? 'Saved' : 'None'}
          onChange={(e) => setKeys({ ...keys, [s.name]: e.target.value })} /></label>}
      {s.needsKey && s.enabled && keys[s.name] && <button type="button" className={extra.small} disabled={busy} onClick={() => { void save(s, true, 'Key saved.') }}>Save key</button>}
      <button type="button" className={extra.small} disabled={busy || (!s.enabled && s.needsKey && !s.hasKey && !keys[s.name])} aria-pressed={s.enabled}
        onClick={() => { void save(s, !s.enabled, `${s.title} is ${s.enabled ? 'off' : 'on'}.`) }}>{s.enabled ? 'Turn off' : 'Turn on'}</button>
    </li>)}</ul>
    {note}
  </section>
}

function NoticesSection() {
  const [to, setTo] = useState({ webhook: '', ntfy: '' })
  const [saved, setSaved] = useState({ webhook: '', ntfy: '' })
  const { busy, act, note } = useAct()
  useEffect(() => { api<typeof to>('GET', '/api/admin/notices').then((t) => { setTo(t); setSaved(t) }).catch(() => {}) }, [])
  const changed = to.webhook !== saved.webhook || to.ntfy !== saved.ntfy
  return <section data-section="notices">
    <h2 className="t-section-title">When books arrive</h2>
    <p className="t-caption">The server can send new books’ titles, series and library to an address of yours, about half a minute after they arrive. Nothing is sent while both are empty.</p>
    <form className={extra.form} onSubmit={(event) => {
      event.preventDefault()
      void act(async () => { const t = await api<typeof to>('PUT', '/api/admin/notices', to); setTo(t); setSaved(t) }, 'Saved.')
    }}>
      <label>ntfy topic<input type="url" placeholder="https://ntfy.sh/your-topic" value={to.ntfy} onChange={(e) => setTo({ ...to, ntfy: e.target.value })} /></label>
      <label>Webhook, sent as JSON<input type="url" placeholder="https://" value={to.webhook} onChange={(e) => setTo({ ...to, webhook: e.target.value })} /></label>
      <div className={extra.actions}>
        <button type="submit" className={styles.secondaryButton} disabled={busy || !changed}>Save</button>
        <button type="button" className={styles.secondaryButton} disabled={busy || changed || !(saved.webhook || saved.ntfy)}
          onClick={() => { void act(() => api('POST', '/api/admin/notices/test'), 'Test sent.') }}>Send a test</button>
      </div>
    </form>
    {note}
  </section>
}

function TotalsSection() {
  const [total, setTotal] = useState<{ readers: number; seconds: number; pages: number; finished: number }>()
  useEffect(() => { api<NonNullable<typeof total>>('GET', '/api/admin/stats').then(setTotal).catch(() => {}) }, [])
  if (!total) return null
  return <section data-section="totals">
    <h2 className="t-section-title">Reading on this server</h2>
    <dl className={extra.tiles}>{([['Readers in the last 30 days', total.readers.toLocaleString()], ['Time read', duration(total.seconds)],
      ['Pages', total.pages.toLocaleString()], ['Books finished', total.finished.toLocaleString()]] as const)
      .map(([label, value]) => <div key={label} className={extra.tile}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
    <p className="t-caption">Totals only. Who read what stays with each reader.</p>
  </section>
}

export function LibraryCare() {
  return <><DuplicatesSection /><HiddenSection /><SourcesSection /><NoticesSection /><MailSection /><TrackerSettings /><TotalsSection /></>
}
