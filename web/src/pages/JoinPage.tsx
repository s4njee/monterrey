import { useEffect, useState, type FormEvent } from 'react'
import { api, ApiError, type User } from '../api'
import styles from './pages.module.css'

export const joinPage = '/join'

/** Where an invite link leads (B11.7, B14.2): choose a password, and a username if the invite has none, and you're signed in. */
export function JoinPage({ onDone, signIn }: { onDone: (u: User) => void; signIn: () => void }) {
  // The secret is after the #, which browsers don't send with the page's address.
  const [invite] = useState(() => location.hash.slice(1))
  const [who, setWho] = useState<{ username: string; new?: boolean }>()
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)

  useEffect(() => {
    let left = false
    api<{ username: string; new?: boolean }>('POST', '/api/auth/join', { invite })
      .then((found) => { if (!left) { setWho(found); setUsername(found.username) } })
      .catch((e) => { if (!left) setError(e instanceof ApiError ? e.message : 'Can’t reach the server.') })
    return () => { left = true }
  }, [invite])

  async function submit(event: FormEvent) {
    event.preventDefault()
    if (password !== confirm) return setError('The passwords don’t match.')
    setBusy(true)
    setError('')
    try {
      onDone((await api<{ user: User }>('POST', '/api/auth/join', { invite, username, password, client: 'web' })).user)
    } catch (e) {
      setError(e instanceof ApiError ? e.message : 'Can’t reach the server.')
      setBusy(false)
    }
  }

  return <main className={styles.authPage}>
    <form className={styles.card} onSubmit={(event) => { void submit(event) }}>
      <div className={`t-eyebrow ${styles.accent}`}>Monterrey</div>
      <h1 className="t-detail-title">{!who ? 'Your invite' : who.new ? 'Welcome' : `Welcome, ${who.username}`}</h1>
      {who ? <>
        <p className={`t-body ${styles.secondary}`}>{who.new
          ? 'Choose a username and a password. You’ll sign in with them in the browser, the app and the desktop.'
          : <>Choose a password. You’ll sign in with it and the name {who.username} in the browser, the app and the desktop.</>}</p>
        {who.new ? <label className={styles.field}>
          <span className="t-label">Username</span>
          <input type="text" name="username" autoFocus autoComplete="username" autoCapitalize="none" spellCheck={false} required value={username}
            pattern="[A-Za-z0-9._\-]{2,32}" title="2–32 letters, digits, '.', '_' or '-'" onChange={(e) => setUsername(e.target.value)} />
        </label> : <input type="text" name="username" autoComplete="username" value={username} readOnly hidden />}
        <label className={styles.field}>
          <span className="t-label">Password</span>
          <input type="password" autoFocus={!who.new} autoComplete="new-password" minLength={10} required value={password} onChange={(e) => setPassword(e.target.value)} />
        </label>
        <label className={styles.field}>
          <span className="t-label">Confirm password</span>
          <input type="password" autoComplete="new-password" required value={confirm} onChange={(e) => setConfirm(e.target.value)} />
        </label>
      </> : !error && <p role="status">Checking your invite…</p>}
      {error && <p className={styles.error} role="alert">{error}</p>}
      {who
        ? <button className={styles.primary} disabled={busy}>Start reading</button>
        : error && <button type="button" className={styles.secondaryButton} onClick={signIn}>Sign in instead</button>}
    </form>
  </main>
}
