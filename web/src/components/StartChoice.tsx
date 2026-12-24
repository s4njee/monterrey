import { useEffect, useState } from 'react'
import { api } from '../api'
import styles from './desktopSettings.module.css'

type Start = 'book' | 'library' | 'gutenberg' | null
const endpoint = '/api/local/start'

/** What Monterrey Desktop opens with (B17.1). */
export function StartChoice() {
  const [start, setStart] = useState<Start>()
  const [error, setError] = useState('')
  useEffect(() => {
    api<{ start: Start }>('GET', endpoint).then((r) => setStart((chosen) => chosen === undefined ? r.start : chosen)).catch((e: Error) => setError(e.message))
  }, [])

  async function choose(next: Start) {
    setError('')
    try { setStart((await api<{ start: Start }>('PUT', endpoint, { start: next })).start) }
    catch (e) { setError((e as Error).message) }
  }

  return <>
    <label className={styles.field}>When Monterrey starts, open
      <select data-setting="start" aria-busy={start === undefined} value={start ?? ''}
        onChange={(event) => void choose((event.target.value || null) as Start)}>
        <option value="">What was open last time</option>
        <option value="book">The last book I read</option>
        <option value="library">My library</option>
        <option value="gutenberg">Project Gutenberg</option>
      </select>
    </label>
    {error && <p role="alert">{error}</p>}
    <p className="t-caption">A book that has been moved or deleted gives way to the library, which says which one it was.
      What was open last time opens Project Gutenberg if that was only the library.
      After an unexpected shutdown, Monterrey always opens the library.</p>
  </>
}
