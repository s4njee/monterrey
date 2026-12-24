import { useEffect, useId, useState } from 'react'
import { api } from '../api'
import { deviceSetting, savedObject } from '../deviceSetting'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

type Item = { id: string; title: string; state: 'waiting' | 'working' | 'saved' | 'there' | 'failed' | 'stopped'; file?: string; message?: string }
type Copies = { folder: string | null; calibre: boolean; job: { folder: string; items: Item[]; running: boolean } | null }
type Preview = { names: string[]; needsCalibre: boolean }

const path = '/api/local/copies'
const presets = {
  same: ['As they are', 'Each file is copied unchanged. A folder of pictures, or one issue out of a larger archive, becomes a CBZ.'],
  cbz: ['Comics as CBZ', 'CBR, CB7, CBT and folders of pictures become CBZ, with every page unchanged. Other books are copied as they are.'],
  epub: ['Books as EPUB', 'Text files and Kindle books become EPUBs. Kindle books need Calibre. Comics and PDFs are copied as they are.'],
  'small-epub': ['Books as EPUB for an e-ink reader', 'Calibre makes EPUBs with smaller pictures. Comics and PDFs are copied as they are.'],
  azw3: ['Books for Kindle (AZW3)', 'Calibre converts them. Comics and PDFs are copied as they are.'],
  pdf: ['Books as PDF, A5 pages', 'Calibre lays them out for print. Comics are copied as they are.'],
} as const
type Preset = keyof typeof presets

const patterns = {
  '{author}/{title}': 'Author / Title',
  '{author}/{series}/{number} {title}': 'Author / Series / Number Title',
  '{series}/{series} {number} ({year})': 'Series / Series Number (Year)',
  '{title}': 'Title',
}
type Choice = { preset: Preset; pattern: string }
const choice = deviceSetting<Choice>('monterrey.copies', (saved) => {
  const { preset, pattern } = savedObject(saved)
  return {
    preset: typeof preset === 'string' && Object.hasOwn(presets, preset) ? preset as Preset : 'same',
    pattern: typeof pattern === 'string' && pattern.trim() ? pattern : '{author}/{title}',
  }
}, JSON.stringify)

const count = (n: number) => `${n.toLocaleString()} ${n === 1 ? 'book' : 'books'}`
const states = { waiting: 'Waiting', working: 'Working…', saved: 'Saved', there: 'Already there', failed: 'Not saved', stopped: 'Stopped' }

/** Copies books to a folder or a drive, as they are or converted (B17.6, B17.8). */
export function SaveCopies({ books, close }: { books: string[]; close: () => void }) {
  const [copies, setCopies] = useState<Copies>()
  const [preview, setPreview] = useState<Preview>()
  const [again, setAgain] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const { preset, pattern } = choice.use()
  const id = useId()
  const running = copies?.job?.running

  useEffect(() => {
    if (copies && !running) return
    const request = new AbortController()
    const timer = window.setTimeout(() => {
      api<Copies>('GET', path, undefined, { signal: request.signal }).then((next) => {
        // A job from before says nothing about the books chosen now.
        setCopies(copies || next.job?.running ? next : { ...next, job: null })
      }).catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    }, copies ? 500 : 0)
    return () => { clearTimeout(timer); request.abort() }
  }, [copies, running])

  useEffect(() => {
    if (!pattern.trim()) return
    const request = new AbortController()
    const timer = window.setTimeout(() => {
      api<Preview>('POST', `${path}/preview`, { books, preset, pattern }, { signal: request.signal })
        .then(setPreview).catch(() => { if (!request.signal.aborted) setPreview(undefined) })
    }, 150)
    return () => { clearTimeout(timer); request.abort() }
  }, [books, preset, pattern])

  async function ask(at: string, body?: unknown) {
    setBusy(true)
    setError('')
    try { setCopies(await api<Copies>('POST', at, body)); return true }
    catch (e) { setError((e as Error).message); return false }
    finally { setBusy(false) }
  }

  const job = copies?.job
  if (job && !again) {
    const of = (state: Item['state']) => job.items.filter((item) => item.state === state).length
    const done = job.items.length - of('waiting') - of('working')
    const told = job.items.filter((item) => item.state !== 'waiting' && (item.message || item.state === 'working'))
    return <ReaderDialog title="Save copies" close={close}>
      <p role="status">{job.running ? `${done} of ${count(job.items.length)} done.` : [
        of('saved') && `${count(of('saved'))} saved and checked.`, of('there') && `${count(of('there'))} already there.`,
        of('failed') && `${count(of('failed'))} not saved.`, of('stopped') && `${count(of('stopped'))} stopped.`].filter(Boolean).join(' ')}</p>
      <progress max={job.items.length} value={done} aria-label="Copies made" className={styles.copiesProgress} />
      <p className="t-caption">In {job.folder}</p>
      {told.length > 0 && <ul className={extra.ordered}>{told.map((item, i) => <li key={`${item.id}:${i}`}>
        <span className={extra.orderedName}><strong>{item.title}</strong><br />
          <span className="t-caption">{states[item.state]}{item.message && `. ${item.message}`}</span></span></li>)}</ul>}
      {error && <p role="alert">{error}</p>}
      <div className={styles.detailButtons}>
        {job.running ? <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => void ask(`${path}/stop`)}>Stop</button>
          : <button type="button" className={styles.secondaryButton} onClick={() => setAgain(true)}>Save more copies…</button>}
        <button type="button" className={styles.primaryButton} onClick={close}>{job.running ? 'Go on in the background' : 'Done'}</button>
      </div>
    </ReaderDialog>
  }

  const own = !Object.hasOwn(patterns, pattern)
  const needsCalibre = Boolean(preview?.needsCalibre)
  return <ReaderDialog title={`Save copies of ${count(books.length)}`} close={() => { if (!busy) close() }}>
    <form className={styles.catalogForm} onSubmit={(event) => {
      event.preventDefault()
      void ask(path, { books, preset, pattern }).then((started) => { if (started) setAgain(false) })
    }}>
      <div>
        <p>{copies?.folder ? <>Folder: <strong>{copies.folder}</strong></> : 'Choose a folder on this computer, a drive or an e-reader.'}</p>
        <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => void ask(`${path}/folder`)}>
          {copies?.folder ? 'Change folder…' : 'Choose folder…'}</button>
      </div>
      <label>Save
        <select value={preset} aria-describedby={`${id}-what`} onChange={(e) => choice.set((c) => ({ ...c, preset: e.target.value as Preset }))}>
          {Object.entries(presets).map(([key, [name]]) => <option key={key} value={key}>{name}</option>)}
        </select></label>
      <p className="t-caption" id={`${id}-what`}>{presets[preset][1]}</p>
      {needsCalibre && <p role="alert">This needs Calibre, which isn’t on this computer. Install it from calibre-ebook.com, or save the books another way.</p>}
      <label>Names
        <select value={own ? 'own' : pattern} onChange={(e) => choice.set((c) => ({ ...c, pattern: e.target.value === 'own' ? `${c.pattern} ({year})` : e.target.value }))}>
          {Object.entries(patterns).map(([key, name]) => <option key={key} value={key}>{name}</option>)}
          <option value="own">My own pattern</option>
        </select></label>
      {own && <label>Pattern
        <input value={pattern} maxLength={300} spellCheck={false} aria-describedby={`${id}-fields`}
          onChange={(e) => choice.set((c) => ({ ...c, pattern: e.target.value }))} /></label>}
      {own && <p className="t-caption" id={`${id}-fields`}>Use {'{title}'}, {'{author}'}, {'{series}'}, {'{number}'} and {'{year}'}. A / starts a folder.</p>}
      {preview && preview.names.length > 0 && <div className="t-caption" aria-live="polite">
        For example: {preview.names.map((name) => <div key={name} dir="auto">{name}</div>)}</div>}
      <p className="t-caption">Files that are there already are never replaced, and each copy is checked.</p>
      {error && <p role="alert">{error}</p>}
      <div className={styles.detailButtons}>
        <button type="submit" className={styles.primaryButton} disabled={busy || !copies?.folder || !pattern.trim() || needsCalibre}>Save {count(books.length)}</button>
      </div>
    </form>
  </ReaderDialog>
}
