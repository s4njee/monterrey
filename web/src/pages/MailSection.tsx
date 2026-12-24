import { useEffect, useState } from 'react'
import { api } from '../api'
import styles from './pages.module.css'
import extra from './library.module.css'

type Mail = { host: string; port: number; security: string; username: string; from: string; hasPassword: boolean }
const blank: Mail = { host: '', port: 465, security: 'tls', username: '', from: '', hasPassword: false }
const ports: Record<string, number> = { tls: 465, starttls: 587, none: 25 }

/** Admin: the mail server that sends books to Kindles (B12.3). */
export function MailSection() {
  const [saved, setSaved] = useState<Mail>()
  const [mail, setMail] = useState(blank)
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [said, setSaid] = useState('')
  const show = (m: Mail) => { setSaved(m); setMail(m.host ? m : blank); setPassword('') }
  useEffect(() => { api<Mail>('GET', '/api/admin/mail').then(show).catch(() => {}) }, [])
  if (!saved) return null

  async function save(body: object, done: string) {
    setBusy(true)
    setSaid('')
    try { show(await api<Mail>('PUT', '/api/admin/mail', body)); setSaid(done) } catch (e) { setSaid((e as Error).message) } finally { setBusy(false) }
  }
  const set = (change: Partial<Mail>) => setMail({ ...mail, ...change })

  return <section data-section="mail">
    <h2 className="t-section-title">Send to Kindle</h2>
    <p className="t-caption">With a mail server of yours, such as your email provider’s, readers who may download can email an EPUB or PDF
      to their own Kindle from the book’s page. Cafe sends nothing else, and only to addresses at kindle.com.</p>
    <form className={extra.form} onSubmit={(event) => {
      event.preventDefault()
      const { host, port, security, username, from } = mail
      void save({ host, port, security, username, from, ...(password && { password }) }, 'Saved. The mail server let Cafe in.')
    }}>
      <label>Mail server<input required spellCheck={false} placeholder="smtp.example.com" value={mail.host} onChange={(e) => set({ host: e.target.value })} /></label>
      <label>Encryption<select value={mail.security} onChange={(e) => {
        const usual = mail.port === ports[mail.security]
        set({ security: e.target.value, ...(usual && { port: ports[e.target.value] }) })
      }}>
        <option value="tls">TLS</option>
        <option value="starttls">STARTTLS</option>
        <option value="none">None, on your own network</option>
      </select></label>
      <label>Port<input type="number" required min={1} max={65535} value={mail.port || ''} onChange={(e) => set({ port: Number(e.target.value) })} /></label>
      <label>Username<input autoComplete="off" spellCheck={false} value={mail.username} onChange={(e) => set({ username: e.target.value })} /></label>
      <label>Password<input type="password" autoComplete="new-password" value={password} placeholder={saved.hasPassword ? 'Saved' : 'Many providers want an app password'}
        onChange={(e) => setPassword(e.target.value)} /></label>
      <label>Send from<input type="email" required spellCheck={false} placeholder="you@example.com" value={mail.from} onChange={(e) => set({ from: e.target.value })} /></label>
      <div className={extra.actions}>
        <button type="submit" className={styles.secondaryButton} disabled={busy}>{busy ? 'Trying it…' : 'Save'}</button>
        {saved.host && <button type="button" className={styles.linkButton} disabled={busy}
          onClick={() => { void save({ host: '' }, 'Off. Its password is forgotten.') }}>Turn off</button>}
      </div>
    </form>
    {said && <p role="status" className="t-caption">{said}</p>}
  </section>
}
