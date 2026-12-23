// Your place in the Kavita a book was downloaded from (B13.8), on the desktop. Nothing moves
// until you've seen both places and chosen one.
import { useState } from 'react'
import { api, bookPath, type BookDetail } from '../api'
import styles from '../pages/pages.module.css'

type Place = { part: number; parts: number; finished: boolean }
type Places = {
  unit: 'page' | 'part'
  here: Place | null
  theirs: (Place & { at: string; locator: unknown; totalProgression: number }) | null
}

/** "page 5 of 8", "finished", or that it isn't started. An EPUB's parts are its files. */
export function placeText(place: Place | null, unit: Places['unit']) {
  if (!place) return 'not started'
  return place.finished ? 'finished' : `${unit} ${place.part.toLocaleString()} of ${place.parts.toLocaleString()}`
}

export function KavitaPlace({ book, name, onTaken }: { book: BookDetail; name: string; onTaken: () => void }) {
  const endpoint = `/api/local/kavita-place/${encodeURIComponent(book.id)}`
  const [places, setPlaces] = useState<Places>()
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [done, setDone] = useState('')

  async function run(act: () => Promise<void>) {
    if (busy) return
    setBusy(true)
    setError('')
    setDone('')
    try {
      await act()
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const look = () => run(async () => setPlaces(await api<Places>('GET', endpoint)))

  const send = () => run(async () => {
    await api('POST', endpoint)
    setPlaces(undefined)
    setDone(`${name} has your place now.`)
  })

  const take = () => run(async () => {
    const theirs = places?.theirs
    if (!theirs) return
    const updatedAt = Date.now()
    await api('PUT', `${bookPath(book.id)}/progress`, { locator: theirs.locator, totalProgression: theirs.totalProgression, updatedAt })
    await api('PUT', `${bookPath(book.id)}/state`, { status: theirs.finished ? 'finished' : 'reading', updatedAt })
    setPlaces(undefined)
    setDone(`You’re at ${name}’s place now.`)
    onTaken()
  })

  const same = places?.here && places.theirs && places.here.part === places.theirs.part && places.here.finished === places.theirs.finished

  return <div className={styles.kavitaPlace}>
    {!places && <button type="button" className={styles.linkButton} aria-disabled={busy} onClick={() => { void look() }}>
      {busy ? `Asking ${name}…` : `Your place in ${name}…`}</button>}
    {places && <>
      <p className="t-body">In {name}: {placeText(places.theirs, places.unit)}
        {places.theirs?.at && <> ({new Date(places.theirs.at).toLocaleDateString(undefined, { dateStyle: 'medium' })})</>}.
        {' '}Here: {placeText(places.here, places.unit)}.</p>
      {places.unit === 'part' && <p className="t-caption">Kavita keeps the part of the book you’re in, not the page.</p>}
      <p className={styles.moveActions}>
        {same ? <span className="t-body">They’re the same.</span> : <>
          {places.here && <button type="button" className={styles.secondaryButton} aria-disabled={busy}
            onClick={() => { void send() }}>Send my place to {name}</button>}
          {places.theirs && <button type="button" className={styles.secondaryButton} aria-disabled={busy}
            onClick={() => { void take() }}>Take {name}’s place</button>}
        </>}
        <button type="button" className={styles.linkButton} onClick={() => setPlaces(undefined)}>Close</button>
      </p>
    </>}
    {error && <p className={styles.error} role="alert">{error}</p>}
    {done && <p className="t-body" role="status">{done}</p>}
  </div>
}
