import { useEffect, useState } from 'react'
import { api, seriesHref, seriesPath } from '../api'
import { sentText, type Tracker } from '../tracker'
import styles from './pages.module.css'
import extra from './library.module.css'

const day = (at: number) => new Date(at * 1000).toLocaleDateString(undefined, { dateStyle: 'long' })

/** Account: the reader's AniList account, where the server's admin set it up (B12.8). */
export function TrackerSection() {
  const [tracker, setTracker] = useState<Tracker>()
  const [token, setToken] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const load = async () => setTracker(await api<Tracker>('GET', '/api/me/tracker'))
  useEffect(() => { load().catch(() => {}) }, []) // an older server
  if (!tracker?.connectPage && !tracker?.name) return null

  async function run(act: () => Promise<void>) {
    setBusy(true)
    setError('')
    try { await act() } catch (e) { setError((e as Error).message) } finally { setBusy(false) }
  }

  return <section data-section="tracker">
    <h2 className="t-section-title">AniList</h2>
    <p>Cafe can keep your manga list on AniList up to date, for the series you choose on their pages. It sends the number of the last
      volume or chapter you finished, and whether you’re reading the series or have completed it. Looking a series up sends the name you search for. Nothing else is sent, and nothing there is lowered. Books you keep private aren’t sent.</p>
    {tracker.name && !tracker.refused && <p>Connected as <b>{tracker.name}</b>{tracker.expiresAt > 0 && ` until ${day(tracker.expiresAt)}`}.
      {!tracker.connectPage && ' An admin has turned sending off.'}</p>}
    {tracker.refused && <p className={styles.errorText}>AniList stopped accepting Cafe’s access. Connect again to go on sending.</p>}
    {(!tracker.name || tracker.refused) && tracker.connectPage && <form className={styles.kindleForm} onSubmit={(event) => {
      event.preventDefault()
      void run(async () => { setTracker(await api<Tracker>('PUT', '/api/me/tracker', { token })); setToken('') })
    }}>
      <p><a href={tracker.connectPage} target="_blank" rel="noreferrer">Open AniList</a>, approve, and paste the token it shows.
        AniList has no narrower access to give: the token can change nearly everything in your account there. It’s kept on this server for a year, or until you disconnect.</p>
      <label className={styles.field}>Token
        <input type="password" required autoComplete="off" spellCheck={false} value={token} onChange={(event) => setToken(event.target.value)} /></label>
      <button type="submit" className={styles.secondaryButton} disabled={busy}>{busy ? 'Asking AniList…' : 'Connect'}</button>
    </form>}
    {tracker.name && <>
      {tracker.series.length ? <ul className={styles.trackerMatches}>{tracker.series.map((s) => <li key={s.seriesId}>
        <a href={seriesHref(s.seriesId)}>{s.series}</a>
        <span className="t-caption">{sentText(s, day)}</span>
        <button type="button" className={styles.linkButton} disabled={busy} aria-label={`Stop sending ${s.series}`}
          onClick={() => { void run(async () => setTracker(await api<Tracker>('DELETE', `${seriesPath(s.seriesId)}/tracker`))) }}>Stop sending</button>
      </li>)}</ul> : <p className="t-caption">No series yet. Open one and choose <b>Send to AniList…</b></p>}
      <button type="button" className={styles.linkButton} disabled={busy}
        onClick={() => { void run(async () => { await api('DELETE', '/api/me/tracker'); await load() }) }}>Disconnect</button>
      <p className="t-caption">Disconnecting forgets the token here. To cancel it at AniList too, remove Cafe’s client there under Settings, Apps.</p>
    </>}
    {error && <p className={styles.errorText} role="alert">{error}</p>}
  </section>
}

/** Admin: the AniList client readers connect through. */
export function TrackerSettings() {
  const [saved, setSaved] = useState<{ clientId: string; redirect: string }>()
  const [clientId, setClientId] = useState('')
  const [busy, setBusy] = useState(false)
  const [said, setSaid] = useState('')
  const show = (s: { clientId: string; redirect: string }) => { setSaved(s); setClientId(s.clientId) }
  useEffect(() => { api<{ clientId: string; redirect: string }>('GET', '/api/admin/tracker').then(show).catch(() => {}) }, [])
  if (!saved) return null

  async function save(id: string, done: string) {
    setBusy(true)
    setSaid('')
    try { show(await api('PUT', '/api/admin/tracker', { clientId: id })); setSaid(done) } catch (e) { setSaid((e as Error).message) } finally { setBusy(false) }
  }

  return <section data-section="tracker-client">
    <h2 className="t-section-title">Finished volumes to AniList</h2>
    <p className="t-caption">Readers can then connect their own AniList account under Account, and choose which series are sent. Make a client
      at <a href="https://anilist.co/settings/developer" target="_blank" rel="noreferrer">AniList, Settings, Developer</a> with the redirect
      URL <code>{saved.redirect}</code>, and enter its ID. Cafe doesn’t need its secret.</p>
    <form className={extra.form} onSubmit={(event) => { event.preventDefault(); void save(clientId, 'Saved. Readers can connect under Account.') }}>
      <label>Client ID<input required inputMode="numeric" pattern=" *[0-9]{1,12} *" autoComplete="off" value={clientId} onChange={(e) => setClientId(e.target.value)} /></label>
      <div className={extra.actions}>
        <button type="submit" className={styles.secondaryButton} disabled={busy}>Save</button>
        {saved.clientId && <button type="button" className={styles.linkButton} disabled={busy}
          onClick={() => { void save('', 'Off. Nothing is sent to AniList.') }}>Turn off</button>}
      </div>
    </form>
    {said && <p role="status" className="t-caption">{said}</p>}
  </section>
}
