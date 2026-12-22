import { useState } from 'react'
import { api, type CollectionSummary } from '../api'
import { moved, saveCollectionOrder } from '../personal'
import extra from '../pages/library.module.css'

/** Your collections, to open, rename, put in order and delete (B10.7). `whole` is false in one folder, where only some show. */
export function Collections({ collections, whole, open, changed }: {
  collections: CollectionSummary[]; whole: boolean; open: (name: string) => void
  changed: (collections: CollectionSummary[], message: string) => void
}) {
  const [renaming, setRenaming] = useState<string>()
  const [name, setName] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  async function run(work: () => Promise<CollectionSummary[]>, message = '') {
    setBusy(true)
    setError('')
    try { changed(await work(), message); setRenaming(undefined) } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }
  const path = (c: string) => `/api/collections/${encodeURIComponent(c)}`
  const move = (from: number, to: number) => run(async () => {
    const next = moved(collections, from, to)
    await saveCollectionOrder(next.map((c) => c.name))
    return next
  })
  const target = name.trim()
  return <>
    <ul className={extra.ordered}>{collections.map((c, i) => <li key={c.name}>
      {renaming === c.name ? <form className={extra.fields} onSubmit={(event) => {
        event.preventDefault()
        const joins = target !== c.name && collections.some((x) => x.name === target)
        if (target && (!joins || confirm(`Put “${c.name}” and “${target}” together? This can't be undone.`))) {
          void run(() => api('PATCH', path(c.name), { name: target }), `Renamed to ${target}.`)
        }
      }}>
        <label>New name<input autoFocus maxLength={80} value={name} onChange={(e) => setName(e.target.value)} /></label>
        <button type="submit" className={extra.small} disabled={busy || !target}>Save</button>
        <button type="button" className={extra.small} onClick={() => setRenaming(undefined)}>Cancel</button>
      </form> : <>
        <span className={extra.orderedName}><a href={`/?${new URLSearchParams({ shelf: 'collections', collection: c.name })}`} onClick={(e) => {
          if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return
          e.preventDefault()
          open(c.name)
        }}>{c.name}</a> <span className={extra.count}>{c.books} {c.books === 1 ? 'book' : 'books'}</span></span>
        {whole && <>
          <button type="button" className={extra.small} disabled={busy || i === 0} aria-label={`Move ${c.name} up`} onClick={() => { void move(i, i - 1) }}>↑</button>
          <button type="button" className={extra.small} disabled={busy || i === collections.length - 1} aria-label={`Move ${c.name} down`} onClick={() => { void move(i, i + 1) }}>↓</button>
          <button type="button" className={extra.small} disabled={busy} aria-label={`Rename ${c.name}`} onClick={() => { setName(c.name); setRenaming(c.name) }}>Rename</button>
          <button type="button" className={extra.small} disabled={busy} aria-label={`Delete ${c.name}`} onClick={() => {
            if (confirm(`Delete the collection “${c.name}”? Its books stay in the library.`)) void run(() => api('DELETE', path(c.name)), `${c.name} deleted.`)
          }}>Delete</button>
        </>}
      </>}
    </li>)}</ul>
    {error && <p role="alert">{error}</p>}
  </>
}
