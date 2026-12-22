// Dictionaries for everyone on the server (backlog B4.6): an admin adds a
// StarDict archive, and Look up uses it on the web and in the app, which keeps
// a copy for reading offline.
import { useRef, useState } from 'react'
import { ApiError, api, uploadFile } from '../api'
import { refreshDictionaries, useDictionaries } from '../reader/dictionaries'
import { formatBytes } from './uploadFormat'
import styles from './pages.module.css'

export function DictionariesSection() {
  const list = useDictionaries() ?? []
  const input = useRef<HTMLInputElement>(null)
  const [busy, setBusy] = useState('')
  const [message, setMessage] = useState('')

  async function add(file: File | undefined) {
    if (!file || busy) return
    setBusy('Adding…')
    setMessage('')
    try {
      const added = await uploadFile<{ name: string; entries: number }>(
        `/api/admin/dictionaries?${new URLSearchParams({ filename: file.name })}`, file,
        ({ loaded, total }) => setBusy(loaded < total ? `Adding… ${Math.floor(loaded / total * 100)}%` : 'Reading it…'))
      setMessage(`${added.name} added, with ${added.entries.toLocaleString()} entries.`)
      await refreshDictionaries()
    } catch (e) {
      setMessage(e instanceof ApiError ? e.message : String(e))
    } finally {
      setBusy('')
      if (input.current) input.current.value = ''
    }
  }

  async function remove(id: string, name: string) {
    if (!confirm(`Remove ${name}? Devices drop their copy when they next sync.`)) return
    try {
      await api('DELETE', `/api/admin/dictionaries/${id}`)
      setMessage(`${name} removed.`)
      await refreshDictionaries()
    } catch (e) {
      setMessage(e instanceof ApiError ? e.message : String(e))
    }
  }

  return <section data-section="dictionaries">
    <h2 className="t-section-title">Dictionaries</h2>
    <p className="t-caption">
      Add a StarDict dictionary for everyone on this server: the .zip, .tar.gz, .tar.bz2 or .tar.xz it came in, up to
      512 MB. Look up then shows its meanings over the page, on the web and in the app, which keeps a copy for reading
      offline. Backups don’t include dictionaries, so keep the file.
    </p>
    {list.length > 0 && <ul className={styles.fontList}>
      {list.map((d) => <li key={d.id}>
        <span>{d.name}</span>
        <span className="t-caption">{d.entries.toLocaleString()} entries · {formatBytes(d.size)}</span>
        <button type="button" className={styles.linkButton} onClick={() => void remove(d.id, d.name)}
          aria-label={`Remove ${d.name}`}>Remove</button>
      </li>)}
    </ul>}
    <div className={styles.fontUpload}>
      <input ref={input} type="file" accept=".zip,.tar,.gz,.tgz,.bz2,.tbz2,.xz,.txz" hidden data-dictionary-file
        onChange={(e) => void add(e.target.files?.[0])} />
      <button type="button" className={styles.secondaryButton} disabled={Boolean(busy)} onClick={() => input.current?.click()}>
        {busy || 'Add a dictionary…'}
      </button>
    </div>
    {message && <p role="status" className="t-caption">{message}</p>}
  </section>
}
