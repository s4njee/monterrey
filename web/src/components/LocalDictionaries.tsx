// The desktop's own dictionaries (backlog B4.6), kept on this computer.
import { useState } from 'react'
import { api } from '../api'
import { refreshDictionaries, useDictionaries, type Dictionary } from '../reader/dictionaries'
import styles from './desktopSettings.module.css'

export function LocalDictionaries() {
  const list = useDictionaries() ?? []
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  async function run(action: () => Promise<string>) {
    setBusy(true)
    setMessage('')
    try {
      setMessage(await action())
      await refreshDictionaries()
    } catch (e) { setMessage((e as Error).message) }
    finally { setBusy(false) }
  }
  return <div data-setting="dictionaries" tabIndex={-1}>
    <h4>Dictionaries</h4>
    <p>Add a StarDict dictionary, as a .zip or .tar.gz file or its .ifo file. Look up then shows its meanings over the
      page, without the internet.</p>
    {list.length > 0 && <ul>{list.map((d) => <li key={d.id}>
      {d.name} ({d.entries.toLocaleString()} entries){' '}
      <button type="button" className={styles.button} disabled={busy} aria-label={`Remove ${d.name}`}
        onClick={() => void run(async () => {
          await api('DELETE', `/api/local/dictionaries/${d.id}`)
          return `${d.name} removed.`
        })}>Remove</button>
    </li>)}</ul>}
    <button type="button" className={styles.button} disabled={busy} onClick={() => void run(async () => {
      const added = await api<Dictionary | null>('POST', '/api/local/dictionaries', {})
      return added ? `${added.name} added, with ${added.entries.toLocaleString()} entries.` : ''
    })}>{busy ? 'Working…' : 'Add a dictionary…'}</button>
    {message && <p role="status">{message}</p>}
  </div>
}
