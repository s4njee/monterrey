// Signing in to a catalog (B13.6): a name and password or a token, with the labels,
// title and logo of the catalog's own sign-in document when it has one.
import { useState, type FormEvent, type Ref } from 'react'
import { api, ApiError } from '../api'
import styles from './catalogs.module.css'
import shared from './pages.module.css'

/** What a catalog asks for (`signIn` in a 403 answer). */
export type Ask = {
  title?: string; description?: string; loginLabel?: string; passwordLabel?: string
  logo?: string; password: boolean; token: boolean
}

export type Login = { method: 'password' | 'token'; user: string; password: string; token: string }

export const noLogin: Login = { method: 'password', user: '', password: '', token: '' }

/** The request fields for what was typed, or none when nothing was. */
export function loginBody({ method, user, password, token }: Login) {
  if (method === 'token') return token.trim() ? { token: token.trim() } : {}
  return user.trim() ? { user: user.trim(), password } : {}
}

/** What the catalog asks for, when a request failed because it wants a sign-in. */
export function signInAsk(error: unknown): Ask | undefined {
  if (!(error instanceof ApiError) || error.status !== 403) return undefined
  return (error.data as { signIn?: Ask } | undefined)?.signIn
}

export function LoginFields({ value, ask, required, userHint, userField, onChange }: {
  value: Login
  ask?: Ask
  required?: boolean
  userHint?: string
  userField?: Ref<HTMLInputElement>
  onChange: (value: Login) => void
}) {
  const choice = !ask || (ask.password && ask.token)
  const optional = required ? null : <> <small>(if the catalog needs one)</small></>
  return <>
    {choice && <label className={shared.field}>
      <span>Sign in with</span>
      <select value={value.method} onChange={(event) => onChange({ ...value, method: event.target.value as Login['method'] })}>
        <option value="password">User name and password</option>
        <option value="token">Token</option>
      </select>
    </label>}
    {value.method === 'token' ? <label className={shared.field}>
      <span>Token{optional}</span>
      <input ref={userField} type="password" required={required} autoComplete="off" value={value.token}
        onChange={(event) => onChange({ ...value, token: event.target.value })} />
    </label> : <>
      <label className={shared.field}>
        <span>{ask?.loginLabel || 'User name'}{optional}</span>
        <input ref={userField} type="text" required={required} autoComplete="off" spellCheck={false} placeholder={userHint}
          value={value.user} onChange={(event) => onChange({ ...value, user: event.target.value })} />
      </label>
      <label className={shared.field}>
        <span>{ask?.passwordLabel || 'Password'}</span>
        <input type="password" autoComplete="off" value={value.password} disabled={!required && !value.user}
          onChange={(event) => onChange({ ...value, password: event.target.value })} />
      </label>
    </>}
  </>
}

/** Asks for a sign-in in place, above whatever the reader was looking at. */
export function CatalogSignIn({ endpoint, url, user, message, ask: first, onDone }: {
  endpoint: string; url?: string; user: string; message: string; ask: Ask
  onDone: (warning?: string) => void
}) {
  const [ask, setAsk] = useState(first)
  const [login, setLogin] = useState<Login>({ ...noLogin, method: first.password ? 'password' : 'token', user })
  const [saving, setSaving] = useState(false)
  const [failure, setFailure] = useState('')

  async function submit(event: FormEvent) {
    event.preventDefault()
    if (saving) return
    setSaving(true)
    setFailure('')
    try {
      const { warning } = await api<{ warning?: string }>('POST', `${endpoint}/sign-in`, { ...loginBody(login), url })
      onDone(warning)
    } catch (error) {
      const again = signInAsk(error)
      if (again) setAsk(again)
      setFailure(again
        ? `The catalog didn’t accept that ${login.method === 'token' ? 'token' : 'user name and password'}. Check it and try again.`
        : (error as Error).message)
      setSaving(false)
    }
  }

  return <form className={styles.form} aria-label="Sign in to the catalog" onSubmit={(event) => { void submit(event) }}>
    {ask.logo && <img className={styles.logo} src={ask.logo} alt="" />}
    <p role="alert">{message}</p>
    {ask.title && <p className={styles.rowTitle} dir="auto">{ask.title}</p>}
    {ask.description && <p className={styles.meta} dir="auto">{ask.description}</p>}
    <LoginFields value={login} ask={ask} required onChange={setLogin} />
    {failure && <p className={shared.error} role="alert">{failure}</p>}
    <div><button type="submit" className={shared.primaryButton} aria-disabled={saving}>{saving ? 'Signing in…' : 'Sign in'}</button></div>
  </form>
}
