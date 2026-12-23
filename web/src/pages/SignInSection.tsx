// How you sign in (Account): your password, a code from an authenticator app after it, and
// an account at the server's single sign-on provider (B14.3).
import { useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { api, ApiError, type SignInOptions } from '../api'
import { useSingleSignOnProblem } from '../singleSignOn'
import { PasswordForm } from './PasswordForm'
import styles from './pages.module.css'

const text = (e: unknown) => e instanceof ApiError ? e.message : 'Can’t reach the server.'

export function SignInSection({ username, say }: { username: string; say: (message: string) => void }) {
  const [is, setIs] = useState<SignInOptions>()
  const [error, setError] = useState('')
  const [version, setVersion] = useState(0)
  const problem = useSingleSignOnProblem()
  useEffect(() => {
    let left = false
    api<SignInOptions>('GET', '/api/me/sign-in').then((v) => { if (!left) setIs(v) })
      .catch((e) => { if (!left) setError(text(e)) })
    return () => { left = true }
  }, [version])
  const reload = () => setVersion((v) => v + 1)

  return <section>
    <h2 className="t-section-title">Signing in</h2>
    {(error || problem) && <p className={styles.error} role="alert">{error || problem}</p>}
    {is && <div className={styles.signIn}>
      <div>
        <h3 className="t-label">Password</h3>
        {is.password ? <PasswordForm username={username} onChanged={say} />
          : <p>You sign in with {is.singleSignOn || 'single sign-on'} and have no password here. An admin can set one for you.</p>}
      </div>
      {is.password && <TwoFactor username={username} is={is} reload={reload} />}
      {(is.singleSignOn || is.identities.length > 0) && <SingleSignOn username={username} is={is} reload={reload} />}
    </div>}
  </section>
}

/** Asks who you are again: the password, and a code when the account has them. */
function Confirm({ username, code, action, children, act, onCancel }: {
  username: string; code: boolean; action: string; children?: ReactNode
  act: (password: string, code: string) => Promise<void>; onCancel: () => void
}) {
  const [password, setPassword] = useState('')
  const [typed, setTyped] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError('')
    try {
      await act(password, typed)
    } catch (err) {
      setError(text(err))
      setBusy(false)
    }
  }
  return <form className={styles.passwordForm} aria-label={action} onSubmit={(e) => { void submit(e) }}>
    {children}
    <input type="text" autoComplete="username" value={username} readOnly hidden />
    <label className={styles.field}>
      <span className="t-label">Your password</span>
      <input type="password" autoFocus autoComplete="current-password" required value={password} onChange={(e) => setPassword(e.target.value)} />
    </label>
    {code && <CodeField value={typed} onChange={setTyped} />}
    {error && <p className={styles.error} role="alert">{error}</p>}
    <div className={styles.rowActions}>
      <button className={styles.secondaryButton} disabled={busy}>{action}</button>
      <button type="button" className={styles.linkButton} onClick={onCancel}>Cancel</button>
    </div>
  </form>
}

/** A code from an authenticator app, or a recovery code. */
export function CodeField({ value, onChange, focus }: { value: string; onChange: (code: string) => void; focus?: boolean }) {
  return <label className={styles.field}>
    <span className="t-label">Code</span>
    <input value={value} required autoFocus={focus} autoComplete="one-time-code" autoCapitalize="none" spellCheck={false}
      maxLength={40} onChange={(e) => onChange(e.target.value)} />
    <span className={styles.hint}>From your authenticator app, or a recovery code.</span>
  </label>
}

function TwoFactor({ username, is, reload }: { username: string; is: SignInOptions; reload: () => void }) {
  const [step, setStep] = useState<'start' | 'off' | 'codes'>()
  const [begun, setBegun] = useState<{ secret: string; qr: string; password: string }>()
  const [codes, setCodes] = useState<string[]>()
  const [code, setCode] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const cancel = () => { setStep(undefined); setBegun(undefined); setCode(''); setError('') }

  async function finish(e: FormEvent) {
    e.preventDefault()
    if (!begun) return
    setBusy(true)
    setError('')
    try {
      const { recoveryCodes } = await api<{ recoveryCodes: string[] }>('POST', '/api/me/two-factor',
        { password: begun.password, secret: begun.secret, code })
      cancel()
      setCodes(recoveryCodes)
      reload()
    } catch (err) {
      setError(text(err))
    } finally {
      setBusy(false)
    }
  }

  return <div>
    <h3 className="t-label">Two-factor sign-in</h3>
    {codes ? <RecoveryCodes codes={codes} username={username} close={() => setCodes(undefined)} />
      : begun ? <form className={styles.passwordForm} aria-label="Set up two-factor sign-in" onSubmit={(e) => { void finish(e) }}>
        <p>Scan this with an authenticator app, such as Aegis, Google Authenticator or your password manager.</p>
        <img className={styles.qr} src={begun.qr} alt="QR code for your authenticator app" />
        <p>Or type this key into the app: <code className={styles.secretKey}>{begun.secret.match(/.{1,4}/g)?.join(' ')}</code></p>
        <label className={styles.field}>
          <span className="t-label">Code from the app</span>
          <input value={code} required autoFocus autoComplete="one-time-code" inputMode="numeric" maxLength={12} onChange={(e) => setCode(e.target.value)} />
        </label>
        {error && <p className={styles.error} role="alert">{error}</p>}
        <div className={styles.rowActions}>
          <button className={styles.secondaryButton} disabled={busy}>Turn on</button>
          <button type="button" className={styles.linkButton} onClick={cancel}>Cancel</button>
        </div>
      </form>
      : step === 'start' ? <Confirm username={username} code={false} action="Continue" onCancel={cancel} act={async (password) => {
        setBegun({ ...await api<{ secret: string; qr: string }>('POST', '/api/me/two-factor', { password }), password })
      }} />
      : step === 'off' ? <Confirm username={username} code action="Turn off two-factor" onCancel={cancel} act={async (password, typed) => {
        await api('POST', '/api/me/two-factor/off', { password, code: typed })
        cancel()
        reload()
      }} />
      : step === 'codes' ? <Confirm username={username} code action="Make new recovery codes" onCancel={cancel} act={async (password, typed) => {
        const made = await api<{ recoveryCodes: string[] }>('POST', '/api/me/two-factor/recovery-codes', { password, code: typed })
        cancel()
        setCodes(made.recoveryCodes)
        reload()
      }}><p>Your old recovery codes stop working.</p></Confirm>
      : is.twoFactor ? <>
        <p>On. Signing in asks for a code from your authenticator app. You have {is.recoveryCodes === 1 ? '1 recovery code' : `${is.recoveryCodes} recovery codes`} left.</p>
        <div className={styles.rowActions}>
          <button type="button" className={styles.secondaryButton} onClick={() => setStep('codes')}>New recovery codes…</button>
          <button type="button" className={styles.linkButton} onClick={() => setStep('off')}>Turn off…</button>
        </div>
      </> : <>
        <p>Off. Turn it on to be asked for a code from your phone as well as your password. Devices that are signed in stay signed in.</p>
        <button type="button" className={styles.secondaryButton} onClick={() => setStep('start')}>Set up two-factor sign-in…</button>
      </>}
  </div>
}

function RecoveryCodes({ codes, username, close }: { codes: string[]; username: string; close: () => void }) {
  const [copied, setCopied] = useState(false)
  const all = codes.join('\n')
  return <div className={styles.notice}>
    <p>Keep these recovery codes somewhere safe, apart from your phone. Each signs you in once if you can’t use the app. They aren’t shown again.</p>
    <pre className={styles.recoveryCodes}>{all}</pre>
    <div className={styles.rowActions}>
      <a className={styles.secondaryButton} download={`cafe-recovery-codes-${username}.txt`}
        href={`data:text/plain;charset=utf-8,${encodeURIComponent(`Recovery codes for ${username} at ${location.origin}\n\n${all}\n`)}`}>Save as a file</a>
      {navigator.clipboard && <button type="button" className={styles.linkButton} onClick={() => {
        void navigator.clipboard.writeText(all).then(() => setCopied(true)).catch(() => {})
      }}>{copied ? 'Copied' : 'Copy'}</button>}
      <button type="button" className={styles.linkButton} onClick={close}>I’ve saved them</button>
    </div>
  </div>
}

function SingleSignOn({ username, is, reload }: { username: string; is: SignInOptions; reload: () => void }) {
  const [connecting, setConnecting] = useState(false)
  const [error, setError] = useState('')
  const name = is.singleSignOn || 'Single sign-on'
  return <div>
    <h3 className="t-label">{is.singleSignOn ? `Signing in with ${name}` : name}</h3>
    {is.identities.length > 0 && <ul className={styles.inviteList}>
      {is.identities.map((v) => <li key={v.id}>
        <span>Connected to <strong>{v.name}</strong> since {new Date(v.createdAt * 1000).toLocaleDateString()}</span>
        {is.password && <button type="button" className={styles.linkButton} aria-label={`Disconnect ${v.name}`} onClick={() => {
          setError('')
          api('DELETE', `/api/me/identities/${v.id}`).then(reload, (e) => setError(text(e)))
        }}>Disconnect</button>}
      </li>)}
    </ul>}
    {error && <p className={styles.error} role="alert">{error}</p>}
    {!is.singleSignOn || is.identities.length > 0 ? null
      : connecting ? <Confirm username={username} code={is.twoFactor} action={`Continue to ${name}`} onCancel={() => setConnecting(false)}
        act={async (password, code) => {
          location.assign((await api<{ url: string }>('POST', '/api/me/identities', { password, code })).url)
        }} />
      : <>
        <p>Connect your {name} account to sign in with it, here and in the app and Monterrey Desktop.</p>
        <button type="button" className={styles.secondaryButton} onClick={() => setConnecting(true)}>Connect {name}…</button>
      </>}
  </div>
}
