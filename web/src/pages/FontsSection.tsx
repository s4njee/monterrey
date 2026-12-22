// Fonts for everyone on the server (backlog B3.9): an admin uploads a TTF, OTF
// or WOFF2 file, and it appears in every reader's font list on the web and in
// the app, which keeps a copy for reading offline.
import { useId, useRef, useState } from 'react'
import { ApiError, api, uploadFile } from '../api'
import { refreshServerFonts, serverFontFamily, useServerFonts } from '../reader/serverFonts'
import { formatBytes } from './uploadFormat'
import styles from './pages.module.css'

export function FontsSection() {
  const fonts = useServerFonts() ?? []
  const input = useRef<HTMLInputElement>(null)
  const [family, setFamily] = useState('')
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const familyId = useId()

  async function upload(file: File | undefined) {
    if (!file || busy) return
    setBusy(true)
    setMessage('')
    try {
      const query = new URLSearchParams({ filename: file.name, ...(family.trim() && { family: family.trim() }) })
      const font = await uploadFile<{ family: string }>(`/api/admin/fonts?${query}`, file, () => {})
      setMessage(`${font.family} added. Readers can pick it under Font.`)
      setFamily('')
      await refreshServerFonts()
    } catch (e) {
      setMessage(e instanceof ApiError ? e.message : String(e))
    } finally {
      setBusy(false)
      if (input.current) input.current.value = ''
    }
  }

  async function remove(id: string, name: string) {
    if (!confirm(`Remove ${name}? Readers who chose it will read in Literata.`)) return
    try {
      await api('DELETE', `/api/admin/fonts/${id}`)
      setMessage(`${name} removed.`)
      await refreshServerFonts()
    } catch (e) {
      setMessage(e instanceof ApiError ? e.message : String(e))
    }
  }

  return <section data-section="fonts">
    <h2 className="t-section-title">Fonts</h2>
    <p className="t-caption">
      Add a TTF, OTF or WOFF2 font (up to 10 MB) for everyone on this server. It appears in the reading settings on
      the web and in the app, which keeps a copy for reading offline. Only add fonts whose licence allows it.
    </p>
    {fonts.length > 0 && <ul className={styles.fontList}>
      {fonts.map((f) => <li key={f.id}>
        <span style={{ fontFamily: `"${serverFontFamily(f.id)}", serif` }}>{f.family}</span>
        <span className="t-caption">{f.format.toUpperCase()} · {formatBytes(f.size)}</span>
        <button type="button" className={styles.linkButton} onClick={() => void remove(f.id, f.family)}
          aria-label={`Remove ${f.family}`}>Remove</button>
      </li>)}
    </ul>}
    <div className={styles.fontUpload}>
      <label htmlFor={familyId}>Family name <span className="t-caption">(optional: read from the file)</span></label>
      <input id={familyId} type="text" maxLength={60} value={family} onChange={(e) => setFamily(e.target.value)} />
      <input ref={input} type="file" accept=".ttf,.otf,.woff2,font/ttf,font/otf,font/woff2" hidden data-font-file
        onChange={(e) => void upload(e.target.files?.[0])} />
      <button type="button" className={styles.secondaryButton} disabled={busy} onClick={() => input.current?.click()}>
        {busy ? 'Adding…' : 'Add a font…'}
      </button>
    </div>
    {message && <p role="status" className="t-caption">{message}</p>}
  </section>
}
