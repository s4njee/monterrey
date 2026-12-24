import { useEffect, useId, useState } from 'react'
import { api } from '../api'
import { desktop, filterScope, folderHref, saveListCsv } from '../platform'
import { formats, kinds, languageName, type BookFilters, type Term, type TermRole } from '../filters'
import { forgetFilter, newId, saveFilter, savedFilters, type SavedFilter } from '../personal'
import styles from '../pages/pages.module.css'
import extra from '../pages/library.module.css'

const termRoles = { person: 'Person', author: 'Author', artist: 'Artist', genre: 'Genre', tag: 'Tag', publisher: 'Publisher',
  character: 'Character', team: 'Team', arc: 'Story arc' } satisfies Partial<Record<TermRole, string>>
const statuses = [['all', 'Any status'], ['unread', 'Not started'], ['reading', 'Reading'], ['want', 'Want to read'],
  ['finished', 'Finished'], ['stopped', 'Stopped reading']] as const

function AddTerm({ add }: { add: (term: Term) => void }) {
  const [role, setRole] = useState<TermRole>('person')
  const [name, setName] = useState('')
  const [known, setKnown] = useState<string[]>([])
  const id = useId()
  useEffect(() => {
    const controller = new AbortController()
    const timer = setTimeout(() => {
      api<{ items: { name: string }[] }>('GET', `/api/browse/${role}?${new URLSearchParams({ find: name.trim(), limit: '30' })}`,
        undefined, { signal: controller.signal }).then((r) => setKnown(r.items.map((i) => i.name))).catch(() => {})
    }, 150)
    return () => { clearTimeout(timer); controller.abort() }
  }, [role, name])
  return <form className={extra.fields} onSubmit={(event) => {
    event.preventDefault()
    const typed = name.trim()
    if (!typed) return
    add({ role, name: known.find((k) => k.toLowerCase() === typed.toLowerCase()) ?? typed })
    setName('')
  }}>
    <label>Made by or about<select value={role} onChange={(e) => setRole(e.target.value as TermRole)}>
      {Object.entries(termRoles).map(([value, label]) => <option key={value} value={value}>{label}</option>)}
    </select></label>
    <label>Name<input value={name} list={id} maxLength={300} onChange={(e) => setName(e.target.value)} /></label>
    <datalist id={id}>{known.map((k) => <option key={k} value={k} />)}</datalist>
    <button type="submit" className={styles.secondaryButton} disabled={!name.trim()}>Add</button>
  </form>
}

/** Filters that combine, and saving them under a name (B10.5). `query` is what's shown now, as a saved filter keeps it. */
export function FilterPanel({ filters, status, query, series, onChange, onStatus, onOpen }: {
  filters: BookFilters; status: string; query: string; series: boolean
  onChange: (filters: BookFilters) => void; onStatus: (status: string) => void; onOpen: (filter: SavedFilter) => void
}) {
  const [saved, setSaved] = useState<{ id: string; value: SavedFilter }[]>([])
  const [languages, setLanguages] = useState<string[]>([])
  const [name, setName] = useState('')
  const [pin, setPin] = useState(false)
  const [message, setMessage] = useState('')
  const load = () => savedFilters().then(setSaved).catch((e: Error) => setMessage(e.message))
  useEffect(() => {
    void load()
    api<{ items: { name: string }[] }>('GET', '/api/browse/language?limit=200').then((r) => setLanguages(r.items.map((i) => i.name))).catch(() => {})
  }, [])
  const set = (change: Partial<BookFilters>) => onChange({ ...filters, ...change })
  async function act(run: () => Promise<unknown>, done: string) {
    setMessage('')
    try { await run(); setMessage(done); await load() } catch (e) { setMessage((e as Error).message) }
  }
  const number = (label: string, field: 'yearFrom' | 'yearTo' | 'pagesMin' | 'pagesMax') => <label>{label}
    <input type="number" min={1} max={999999} value={filters[field]}
      onChange={(e) => set({ [field]: /^[1-9]\d{0,5}$/.test(e.target.value) ? e.target.value : '' })} /></label>
  const same = saved.find((s) => s.value.name.toLowerCase() === name.trim().toLowerCase())
  return <section className={extra.panel} aria-label="Filters">
    <AddTerm add={(term) => {
      if (filters.terms.length < 20 && !filters.terms.some((t) => t.role === term.role && t.name === term.name)) set({ terms: [...filters.terms, term] })
    }} />
    <div className={extra.fields}>
      <label>Status<select value={status} onChange={(e) => onStatus(e.target.value)}>
        {statuses.map(([id, label]) => <option key={id} value={id}>{label}</option>)}</select></label>
      <label>Kind<select value={filters.kind} onChange={(e) => set({ kind: e.target.value as BookFilters['kind'] })}>
        {kinds.map(([id, label]) => <option key={id} value={id}>{label}</option>)}</select></label>
      <label>Format<select value={filters.format} onChange={(e) => set({ format: e.target.value })}>
        {formats.map(([id, label]) => <option key={id} value={id}>{label}</option>)}</select></label>
      <label>Language<select value={filters.language} onChange={(e) => set({ language: e.target.value })}>
        <option value="">Any language</option>
        {[...new Set([...languages, ...(filters.language ? [filters.language] : [])])].map((code) => <option key={code} value={code}>{languageName(code)}</option>)}
      </select></label>
      <label>Your rating<select value={filters.rating} onChange={(e) => set({ rating: e.target.value })}>
        <option value="">Any rating</option>
        {['5', '4', '3', '2', '1'].map((n) => <option key={n} value={n}>{n === '5' ? '5 stars' : `${n} or more`}</option>)}</select></label>
    </div>
    <div className={extra.fields}>
      {number('From year', 'yearFrom')}{number('To year', 'yearTo')}{number('Pages, at least', 'pagesMin')}{number('Pages, at most', 'pagesMax')}
    </div>
    {saved.length > 0 && <div><h3>Saved filters</h3>
      <ul className={extra.ordered}>{saved.map(({ id, value }) => <li key={id}>
        <span className={extra.orderedName}><button type="button" className={styles.linkButton} onClick={() => onOpen(value)}>{value.name}</button></span>
        {desktop && <a className={extra.small} href={folderHref(filterScope(id))} aria-label={`Open ${value.name} as its own library`}>Open as library</a>}
        <button type="button" className={extra.small} aria-pressed={value.pinned}
          onClick={() => { void act(() => saveFilter(id, { ...value, pinned: !value.pinned }), value.pinned ? `${value.name} taken off the home page.` : `${value.name} pinned to the home page.`) }}>
          {value.pinned ? 'Pinned' : 'Pin'}</button>
        <button type="button" className={extra.small} aria-label={`Delete ${value.name}`}
          onClick={() => { void act(() => forgetFilter(id), `${value.name} deleted.`) }}>Delete</button>
      </li>)}</ul></div>}
    <form className={extra.fields} onSubmit={(event) => {
      event.preventDefault()
      const title = name.trim()
      if (title) void act(() => saveFilter(same?.id ?? newId(), { name: title, query, series, pinned: pin }), `${title} saved.`).then(() => setName(''))
    }}>
      <label>Save this filter as<input value={name} maxLength={80} onChange={(e) => setName(e.target.value)} /></label>
      <label className={extra.checkLabel}><input type="checkbox" checked={pin} onChange={(e) => setPin(e.target.checked)} /> Pin to the home page</label>
      <button type="submit" className={styles.secondaryButton} disabled={!name.trim()}>{same ? 'Replace' : 'Save'}</button>
    </form>
    {desktop && <div><button type="button" className={styles.secondaryButton} onClick={() => {
      setMessage('')
      saveListCsv(query).then(({ saved }) => { if (saved) setMessage('List saved.') }, (e: Error) => setMessage(e.message))
    }}>Export this list as CSV…</button></div>}
    {message && <p className="t-caption" role="status">{message}</p>}
  </section>
}

