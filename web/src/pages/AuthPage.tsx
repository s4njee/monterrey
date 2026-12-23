import { useEffect, useState, type FormEvent } from 'react'
import { api, ApiError, type User } from '../api'
import { singleSignOnPath, useSingleSignOnProblem } from '../singleSignOn'
import { CodeField } from './SignInSection'
import styles from './pages.module.css'

/** First-run setup (no users yet) or sign-in, with a password or the server's provider (B14.3). */
export function AuthPage({ mode, onDone }: { mode: 'setup' | 'signin'; onDone: (u: User) => void }) {
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  // The server asked for a code from an authenticator app too.
  const [asksCode, setAsksCode] = useState(false)
  const [code, setCode] = useState('')
  const [provider, setProvider] = useState('')
  const problem = useSingleSignOnProblem()
  const setup = mode === 'setup'

  useEffect(() => {
    if (setup) return
    let left = false
    api<{ singleSignOn?: string }>('GET', '/api/info').then((info) => { if (!left) setProvider(info.singleSignOn ?? '') }).catch(() => {})
    return () => { left = true }
  }, [setup])

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (setup && password !== confirm) {
      setError('The passwords don’t match.')
      return
    }
    setBusy(true)
    setError('')
    try {
      const res = await api<{ user: User }>('POST', setup ? '/api/setup' : '/api/auth/login', {
        username,
        password,
        client: 'web',
        ...(asksCode ? { code } : {}),
      })
      onDone(res.user)
    } catch (err) {
      if (err instanceof ApiError && err.status === 428) setAsksCode(true)
      else setError(err instanceof ApiError ? err.message : 'Can’t reach the server.')
      setCode('')
    } finally {
      setBusy(false)
    }
  }

  return (
    <main className={styles.authPage}>
      <form className={styles.card} onSubmit={submit}>
        <div className={`t-eyebrow ${styles.accent}`}>Monterrey</div>
        <h1 className="t-detail-title">{setup ? 'Welcome' : 'Sign in'}</h1>
        <p className={`t-body ${styles.secondary}`}>
          {setup
            ? 'Create the administrator account for this library. You can add other readers afterwards.'
            : asksCode ? `One more step, ${username}.` : 'Sign in to your library.'}
        </p>
        {asksCode ? <CodeField value={code} onChange={setCode} focus /> : <>
        <label className={styles.field}>
          <span className="t-label">Username</span>
          <input
            autoFocus
            autoComplete="username"
            value={username}
            onChange={(e) => setUsername(e.target.value)}
            required
            pattern="[A-Za-z0-9._\-]{2,32}"
            title="2–32 letters, digits, '.', '_' or '-'"
          />
        </label>
        <label className={styles.field}>
          <span className="t-label">Password</span>
          <input
            type="password"
            autoComplete={setup ? 'new-password' : 'current-password'}
            value={password}
            onChange={(e) => setPassword(e.target.value)}
            required
            minLength={setup ? 10 : undefined}
          />
        </label>
        {setup && (
          <label className={styles.field}>
            <span className="t-label">Confirm password</span>
            <input type="password" autoComplete="new-password" value={confirm} onChange={(e) => setConfirm(e.target.value)} required />
          </label>
        )}
        </>}
        {(error || problem) && (
          <p className={styles.error} role="alert">
            {error || problem}
          </p>
        )}
        <button className={styles.primary} disabled={busy}>
          {setup ? 'Create account' : 'Sign in'}
        </button>
        {asksCode && <button type="button" className={styles.linkButton} onClick={() => { setAsksCode(false); setPassword(''); setError('') }}>Start again</button>}
        {provider && !asksCode && <a className={`${styles.secondaryButton} ${styles.providerButton}`} href={singleSignOnPath}>Sign in with {provider}</a>}
      </form>
    </main>
  )
}
