// Change your own password (Account/Admin page, and the desktop's Server page). The
// server signs out every session and device when the password changes, so this browser
// signs straight back in with the new one; only the user's other devices and browsers have
// to sign in again. The desktop passes `change`, which does both through its core.
import { useId, useState, type FormEvent } from 'react'
import { api, ApiError } from '../api'
import styles from './pages.module.css'

export const minPasswordLength = 10

/** The browser's way: change it, then sign this browser back in. */
async function changeHere(username: string, current: string, next: string) {
  await api('POST', '/api/me/password', { current, new: next })
  try {
    await api('POST', '/api/auth/login', { username, password: next, client: 'web' })
  } catch {
    // Changed, but this browser is signed out too: show the sign-in page.
    window.dispatchEvent(new Event('monterrey:session-expired'))
    return false
  }
  return true
}

export function PasswordForm({ username, change, onChanged }: {
  username: string
  /** Changes the password and signs back in; false when it couldn't sign back in. */
  change?: (current: string, next: string) => Promise<boolean>
  onChanged: (message: string) => void
}) {
  const [current, setCurrent] = useState('')
  const [next, setNext] = useState('')
  const [confirm, setConfirm] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const id = useId()

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (next.length < minPasswordLength) {
      setError(`The new password must be at least ${minPasswordLength} characters.`)
      return
    }
    if (next !== confirm) {
      setError('The new passwords don’t match.')
      return
    }
    setBusy(true)
    setError('')
    try {
      if (!await (change ?? ((c, n) => changeHere(username, c, n)))(current, next)) return
    } catch (err) {
      setError(err instanceof ApiError ? sentence(err.message) : 'Can’t reach the server.')
      setBusy(false)
      return
    }
    setCurrent('')
    setNext('')
    setConfirm('')
    setBusy(false)
    onChanged('Password changed. Your other devices and browsers were signed out.')
  }

  return (
    <form className={styles.passwordForm} onSubmit={submit} aria-label="Change password">
      {/* Lets password managers file the new password under the right account. */}
      <input type="text" autoComplete="username" value={username} readOnly hidden />
      <label className={styles.field}>
        <span className="t-label">Current password</span>
        <input type="password" autoComplete="current-password" value={current} required
          onChange={(e) => setCurrent(e.target.value)} disabled={busy} />
      </label>
      <div className={styles.field}>
        <label className="t-label" htmlFor={`${id}-new`}>New password</label>
        <input id={`${id}-new`} type="password" autoComplete="new-password" value={next} required
          minLength={minPasswordLength} aria-describedby={`${id}-hint`} onChange={(e) => setNext(e.target.value)}
          disabled={busy} />
        <span id={`${id}-hint`} className={styles.hint}>At least {minPasswordLength} characters.</span>
      </div>
      <label className={styles.field}>
        <span className="t-label">Confirm new password</span>
        <input type="password" autoComplete="new-password" value={confirm} required
          onChange={(e) => setConfirm(e.target.value)} disabled={busy} />
      </label>
      {error && <p className={styles.error} role="alert">{error}</p>}
      <div>
        <button className={styles.secondaryButton} disabled={busy}>{busy ? 'Changing…' : 'Change password'}</button>
      </div>
    </form>
  )
}

/** "current password is wrong" → "Current password is wrong." */
function sentence(message: string) {
  const text = message.charAt(0).toUpperCase() + message.slice(1)
  return /[.!?]$/.test(text) ? text : text + '.'
}
