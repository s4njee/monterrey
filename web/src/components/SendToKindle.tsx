import { useEffect, useState, type FormEvent } from 'react'
import { api, bookPath } from '../api'
import styles from '../pages/pages.module.css'

type Kindle = { from: string; address: string }

/** Emails an EPUB or PDF to your Kindle, where the server's admin set up mail (B12.3). */
export function SendToKindle({ book }: { book: string }) {
  const [kindle, setKindle] = useState<Kindle>()
  const [editing, setEditing] = useState(false)
  const [address, setAddress] = useState('')
  const [busy, setBusy] = useState(false)
  const [said, setSaid] = useState('')
  useEffect(() => {
    const controller = new AbortController()
    // Without an answer (offline, an older server) there's nothing to offer.
    api<Kindle>('GET', '/api/me/kindle', undefined, { signal: controller.signal })
      .then((k) => { setKindle(k); setAddress(k.address) }).catch(() => {})
    return () => controller.abort()
  }, [])
  if (!kindle?.from) return null

  async function send(to: string) {
    setBusy(true)
    setSaid('Sending…')
    try {
      const answer = await api<{ sending?: boolean } | undefined>('POST', `${bookPath(book)}/kindle`)
      setSaid(answer?.sending ? `Still being sent to ${to}. A large book takes a few minutes.`
        : `Sent to ${to}. It’s on your Kindle in a few minutes.`)
    } catch (e) {
      setSaid((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  async function save(event: FormEvent) {
    event.preventDefault()
    setBusy(true)
    setSaid('')
    try {
      const saved = await api<Kindle>('PUT', '/api/me/kindle', { address })
      setKindle(saved)
      setAddress(saved.address)
      setEditing(false)
      if (saved.address) await send(saved.address)
    } catch (e) {
      setSaid((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  return <section className={styles.koreader} aria-label="Kindle">
    {!editing && <button type="button" className={styles.linkButton} disabled={busy} onClick={() => {
      if (kindle.address) void send(kindle.address)
      else setEditing(true)
    }}>Send to Kindle</button>}
    {!editing && kindle.address && <button type="button" className={styles.linkButton} disabled={busy}
      onClick={() => { setSaid(''); setEditing(true) }}>Change address</button>}
    {editing && <form className={styles.kindleForm} onSubmit={(event) => { void save(event) }}>
      <label className={styles.field}>Your Kindle’s email address
        <input type="email" autoComplete="off" spellCheck={false} placeholder="name@kindle.com" value={address}
          onChange={(event) => setAddress(event.target.value)} />
      </label>
      <p className="t-caption">It’s at Amazon under <b>Manage Your Content and Devices</b>, <b>Preferences</b>, <b>Personal
        Document Settings</b>. Add <b>{kindle.from}</b> to the approved senders there too, or Amazon drops the book.</p>
      <div className={styles.kindleButtons}>
        <button type="submit" className={styles.secondaryButton} disabled={busy || (!address.trim() && !kindle.address)}>
          {address.trim() ? 'Save and send' : 'Forget the address'}</button>
        <button type="button" className={styles.linkButton} disabled={busy}
          onClick={() => { setEditing(false); setAddress(kindle.address); setSaid('') }}>Cancel</button>
      </div>
    </form>}
    <p className="t-caption" role="status">{said}</p>
  </section>
}
