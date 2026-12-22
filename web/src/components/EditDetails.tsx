import { useEffect, useState, type FormEvent } from 'react'
import { api, bookPath, type SeriesDetail } from '../api'
import { adminBook, changesOf, changesOfMany, fieldLabel, fieldsFor, toForm, type AdminBook, type Field, type FormValue } from '../details'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

type Form = Record<string, FormValue>

function Input({ field, value, hint, disabled, set, end }: {
  field: Field; value: FormValue; hint?: string; disabled?: boolean; set: (value: FormValue) => void; end?: React.ReactNode
}) {
  if (field.type === 'check') return <div className={extra.whole}><label className={extra.checkLabel}>
    <input type="checkbox" checked={value === true} disabled={disabled} onChange={(e) => set(e.target.checked)} /> {field.label}</label>{end}</div>
  const label = field.type === 'names' ? `${field.label}, one per line` : field.label
  const common = { value: String(value), disabled, placeholder: hint, 'aria-label': label }
  return <div className={field.type === 'long' ? extra.whole : undefined}>
    <label><span className={extra.fieldHead}>{label}</span>
      {field.type === 'long' || field.type === 'names'
        ? <textarea {...common} rows={field.type === 'long' ? 5 : 2} onChange={(e) => set(e.target.value)} />
        : <input {...common} type={field.type === 'number' ? 'number' : 'text'} step="any" onChange={(e) => set(e.target.value)} />}
    </label>{end}
  </div>
}

/** Another page of the comic, a picture, or the file's own cover. */
function CoverChoice({ id, book, onChange }: { id: string; book: AdminBook; onChange: (book: AdminBook) => void }) {
  const [page, setPage] = useState(1)
  const [version, setVersion] = useState(() => Date.now())
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function run(work: () => Promise<AdminBook>) {
    setBusy(true)
    setError('')
    try { onChange(await work()); setVersion((n) => n + 1) } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const path = `${adminBook(id)}/cover`
  return <fieldset className={extra.form} disabled={busy}>
    <legend>Cover</legend>
    <div className={extra.coverRow}>
      <figure style={{ margin: 0 }}><img src={`${bookPath(id)}/cover?size=sm&edit=${version}`} alt="The cover now" /></figure>
      {book.comic && book.pages > 0 && <div className={extra.form}>
        <label>Page of the comic, 1 to {book.pages}
          <input type="number" min={1} max={book.pages} value={page} onChange={(e) => setPage(Math.min(book.pages, Math.max(1, Number(e.target.value) || 1)))} /></label>
        <img src={`${bookPath(id)}/pages/${page - 1}?w=320`} alt={`Page ${page}`} />
        <button type="button" className={extra.small} onClick={() => { void run(() => api('PUT', `${path}?page=${page}`)) }}>Use page {page}</button>
      </div>}
      <div className={extra.form}>
        <label>A picture<input type="file" accept="image/jpeg,image/png,image/webp,image/gif" onChange={(e) => {
          const file = e.target.files?.[0]
          if (file) void run(() => api('PUT', path, file))
        }} /></label>
        {book.locked.includes('cover') && <button type="button" className={extra.small}
          onClick={() => { void run(() => api('DELETE', path)) }}>Use the file’s own cover</button>}
      </div>
    </div>
    {error && <p role="alert">{error}</p>}
  </fieldset>
}

/** Edits the details of one book, several, or all of a series (B10.4). Files are never changed. */
export function EditDetails({ books, series, close, saved }: {
  books: string[]; series?: SeriesDetail; close: () => void; saved: (message: string) => void
}) {
  const one = !series && books.length === 1 ? books[0] : undefined
  const [book, setBook] = useState<AdminBook>()
  const [form, setForm] = useState<Form>({})
  const [unlock, setUnlock] = useState<string[]>([])
  const [replace, setReplace] = useState(false)
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const list = fieldsFor(one ? Boolean(book?.comic) : true, !one)
  useEffect(() => {
    if (!one) return
    const controller = new AbortController()
    api<AdminBook>('GET', adminBook(one), undefined, { signal: controller.signal }).then((b) => {
      setBook(b)
      setForm(Object.fromEntries(fieldsFor(b.comic, false).map((f) => [f.name, toForm(f, b.details[f.name])])))
    }).catch((e: Error) => { if (!controller.signal.aborted) setError(e.message) })
    return () => controller.abort()
  }, [one])
  const what = series ? `all ${books.length} in ${series.name}` : `${books.length} books`

  async function submit(event: FormEvent) {
    event.preventDefault()
    setBusy(true)
    setError('')
    try {
      const target = series ? { series: series.id } : { books }
      const change = one && book ? { set: changesOf(form, book.details, list.filter((f) => !unlock.includes(f.name))), add: {} } : changesOfMany(form, list, replace)
      if (!Object.keys(change.set).length && !Object.keys(change.add).length && !unlock.length) return close()
      await api('PATCH', '/api/admin/books', { ...target, ...change, unlock })
      saved(one ? 'Details saved.' : `Details of ${what} saved.`)
    } catch (e) { setError((e as Error).message); setBusy(false) }
  }
  return <ReaderDialog title={one ? 'Edit details' : `Edit ${what}`} wide close={() => { if (!busy) close() }}>
    <div className={extra.scroll}>
      <p className="t-caption">{one ? 'What you change stays through later scans, until you unlock it. The file itself never changes.'
        : 'Only what you fill in changes, and it stays through later scans. The files themselves never change.'}</p>
      {one && !book ? error ? <p role="alert">{error}</p> : <p role="status">Loading…</p> : <>
        {one && book && <CoverChoice id={one} book={book} onChange={setBook} />}
        <form className={extra.form} onSubmit={(event) => { void submit(event) }}>
          {!one && <label className={extra.checkLabel}><input type="checkbox" checked={replace} onChange={(e) => setReplace(e.target.checked)} />
            Replace the names there are, instead of adding to them</label>}
          <div className={extra.formGrid}>
            {list.map((field) => {
              const locked = book?.locked.includes(field.name), freed = unlock.includes(field.name)
              return <Input key={field.name} field={field} value={form[field.name] ?? ''} disabled={busy || freed}
                hint={one ? undefined : 'As it is'} set={(value) => setForm((f) => ({ ...f, [field.name]: value }))}
                end={locked && <span className={extra.fieldHead}><span className="t-caption">{freed ? 'Goes back to what the file says' : 'Edited, and locked'}</span>
                  <button type="button" aria-label={`${freed ? 'Keep' : 'Unlock'} ${fieldLabel(field.name)}`}
                    onClick={() => setUnlock(freed ? unlock.filter((n) => n !== field.name) : [...unlock, field.name])}>{freed ? 'Keep it' : 'Unlock'}</button></span>} />
            })}
          </div>
          {!one && <button type="button" className={extra.small} aria-pressed={unlock.length > 0} style={{ justifySelf: 'start' }}
            onClick={() => setUnlock(unlock.length ? [] : [...list.map((f) => f.name), 'cover'])}>
            {unlock.length ? 'All edits will be undone first' : 'Undo every edit to them'}</button>}
          {error && <p role="alert">{error}</p>}
          <div className={extra.actions}>
            <button type="submit" className={styles.primaryButton} disabled={busy}>{busy ? 'Saving…' : 'Save'}</button>
            <button type="button" className={styles.secondaryButton} disabled={busy} onClick={close}>Cancel</button>
            {book && <span className="t-caption">{book.path}</span>}
          </div>
        </form>
      </>}
    </div>
  </ReaderDialog>
}

/** Edits a series' own record: its name, description, direction and cover. */
export function EditSeries({ series, close, saved }: {
  series: SeriesDetail; close: () => void; saved: (series: SeriesDetail) => void
}) {
  const [name, setName] = useState(series.name)
  const [description, setDescription] = useState(series.description ?? '')
  const [direction, setDirection] = useState<string>()
  const [cover, setCover] = useState<string>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  return <ReaderDialog title="Edit series" close={() => { if (!busy) close() }}>
    <form className={extra.form} onSubmit={(event) => {
      event.preventDefault()
      setBusy(true)
      setError('')
      api<SeriesDetail>('PATCH', `/api/admin/series/${encodeURIComponent(series.id)}`, {
        ...(name.trim() !== series.name && { name: name.trim() }), ...(description.trim() !== (series.description ?? '') && { description: description.trim() }),
        ...(direction !== undefined && { direction }), ...(cover !== undefined && { cover }),
      }).then(saved, (e: Error) => { setError(e.message); setBusy(false) })
    }}>
      <label>Name<input required maxLength={300} value={name} onChange={(e) => setName(e.target.value)} /></label>
      <p className="t-caption">Giving it another series’ name puts the two together.</p>
      <label>Description<textarea rows={5} value={description} onChange={(e) => setDescription(e.target.value)} /></label>
      <label>Reading direction<select value={direction ?? 'now'} onChange={(e) => setDirection(e.target.value === 'now' ? undefined : e.target.value)}>
        <option value="now">As it is ({series.readingDirection === 'rtl' ? 'right to left' : 'left to right'})</option>
        <option value="">What its books say</option><option value="ltr">Left to right</option><option value="rtl">Right to left</option></select></label>
      <label>Cover<select value={cover ?? 'now'} onChange={(e) => setCover(e.target.value === 'now' ? undefined : e.target.value)}>
        <option value="now">As it is</option><option value="">Its first book’s</option>
        {series.items.map((b) => <option key={b.id} value={b.id}>{b.title}</option>)}</select></label>
      {error && <p role="alert">{error}</p>}
      <div><button type="submit" className={styles.primaryButton} disabled={busy || !name.trim()}>Save</button></div>
    </form>
  </ReaderDialog>
}

