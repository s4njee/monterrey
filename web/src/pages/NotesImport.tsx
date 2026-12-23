// Shows what a Kindle's or KOReader's file would bring in, before any of it is saved (B7.4).
import { useEffect, useRef, useState } from 'react'
import { applyImport, planImport, readClippings, type ImportPlan } from '../noteImport'
import styles from './notes.module.css'
import pages from './pages.module.css'

const some = (n: number, one: string, more: string) => `${n.toLocaleString()} ${n === 1 ? one : more}`

export function NotesImport({ file, close, added }: { file: File; close: () => void; added: (message: string) => void }) {
  const [plan, setPlan] = useState<ImportPlan>()
  const [leave, setLeave] = useState<ReadonlySet<string>>(new Set())
  const [progress, setProgress] = useState('Reading the file…')
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  const heading = useRef<HTMLHeadingElement>(null)

  useEffect(() => {
    const controller = new AbortController()
    async function look() {
      if (file.size > 50 << 20) throw new Error('This file is too large to be a list of highlights.')
      const read = readClippings(await file.text())
      setPlan(await planImport(read, (done, all) => {
        if (!controller.signal.aborted) setProgress(`Looking for highlight ${done.toLocaleString()} of ${all.toLocaleString()} in your books…`)
      }, controller.signal))
    }
    look().catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    heading.current?.focus()
    return () => controller.abort()
  }, [file])

  const chosen = plan?.books.filter((b) => b.add.length && !leave.has(b.id)) ?? []
  const count = chosen.reduce((n, b) => n + b.add.length, 0)
  async function add() {
    setSaving(true)
    setError('')
    try {
      await applyImport(chosen, (done) => setProgress(`Adding ${done.toLocaleString()} of ${count.toLocaleString()}…`))
      added(`Added ${some(count, 'highlight', 'highlights')} to ${some(chosen.length, 'book', 'books')}.`)
    } catch (e) {
      // Those already added are found again the next time.
      setError((e as Error).message)
      setSaving(false)
    }
  }

  return <section className={styles.import} aria-labelledby="notes-import">
    <h2 id="notes-import" ref={heading} tabIndex={-1} className="t-section-title">Import highlights</h2>
    {error && <p role="alert" className={pages.error}>{error}</p>}
    {(!plan || saving) && !error && <p role="status">{progress}</p>}
    {plan && <>
      <p>{count || leave.size ? 'Nothing is saved yet. These would be added:' : 'There is nothing new to add from this file.'}</p>
      <ul className={styles.importBooks}>
        {plan.books.map((b) => <li key={b.id}>
          <label>
            <input type="checkbox" disabled={!b.add.length || saving} checked={!!b.add.length && !leave.has(b.id)} onChange={(e) => {
              const next = new Set(leave)
              if (e.target.checked) next.delete(b.id); else next.add(b.id)
              setLeave(next)
            }} />
            <span>{b.title}<small>{[b.authors.join(', '), some(b.add.length, 'highlight', 'highlights'),
              b.have && `${b.have.toLocaleString()} brought in before`].filter(Boolean).join(' · ')}</small></span>
          </label>
          {!!b.add.length && <details><summary>Show them</summary>
            <ul>{b.add.map(({ id, clipping }) => <li key={id}><q>{clipping.text}</q>{clipping.note && <p>{clipping.note}</p>}</li>)}</ul></details>}
          {!!b.lost.length && <details><summary>{some(b.lost.length, 'highlight isn’t', 'highlights aren’t')} in your copy of the book, and will be left out</summary>
            <ul>{b.lost.map((clipping, at) => <li key={at}><q>{clipping.text}</q></li>)}</ul></details>}
        </li>)}
      </ul>
      {!!plan.missing.length && <details><summary>{some(plan.missing.length, 'book isn’t', 'books aren’t')} an EPUB or PDF in your library</summary>
        <ul>{plan.missing.map((b, at) => <li key={at}>{b.title}{b.author && `, ${b.author}`} · {some(b.clippings.length, 'highlight', 'highlights')}</li>)}</ul></details>}
      {!!plan.loose && <p>{some(plan.loose, 'note has', 'notes have')} no highlighted words, and will be left out.</p>}
    </>}
    <div className={styles.files}>
      {!!count && <button type="button" className={pages.secondaryButton} disabled={saving} onClick={() => void add()}>Add {some(count, 'highlight', 'highlights')}</button>}
      <button type="button" className={pages.secondaryButton} disabled={saving} onClick={close}>{count ? 'Cancel' : 'Close'}</button>
    </div>
  </section>
}
