import { useState } from 'react'
import { importLocalFont, removeLocalFont, type LocalFont } from '../reader/localFonts'
import styles from './desktopSettings.module.css'

export function LocalReadingFonts({ fonts, choose }: { fonts: LocalFont[]; choose: (id: string) => void }) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [status, setStatus] = useState('')
  const [removing, setRemoving] = useState<LocalFont>()
  async function run(action: () => Promise<void>) {
    setBusy(true)
    setError('')
    setStatus('')
    try { await action() } catch (cause) { setError((cause as Error).message) } finally { setBusy(false) }
  }
  return <details>
    <summary data-setting="local-fonts">Local fonts</summary>
    <p>Manage your downloaded fonts or import a single-face TrueType or OpenType font up to 12 MiB. Missing fonts use a bundled fallback.</p>
    <button className={styles.button} type="button" disabled={busy} onClick={() => void run(async () => {
          const added = await importLocalFont()
          if (!added) return
          choose(added.id)
          setStatus(`Imported ${added.name} and selected it as a reading default.`)
    })}>Import font…</button>
    {fonts.map((font) => <div key={font.id}>
      <span>{font.name}{font.source === 'google' ? ' (Google Fonts)' : ''} </span>
      <button className={styles.button} type="button" disabled={busy} onClick={() => setRemoving(font)}>Remove…</button>
    </div>)}
    {removing && <p>Remove {removing.name} from this device?
      <button className={styles.button} type="button" disabled={busy} onClick={() => void run(async () => {
        await removeLocalFont(removing.id)
        setRemoving(undefined)
        setStatus('Removed. Books that used this font will use a fallback.')
      })}>Remove font</button>
      <button className={styles.button} type="button" onClick={() => setRemoving(undefined)}>Cancel</button>
    </p>}
    {status && <p role="status">{status}</p>}
    {error && <p role="alert">{error}</p>}
  </details>
}
