import { useState, type FormEvent } from 'react'
import { ApiError, api } from '../api'
import { usePrivate } from '../private'
import { ReaderDialog } from '../reader/ReaderDialog'
import styles from '../pages/pages.module.css'

const text = (e: unknown) => e instanceof ApiError ? e.message : 'Can’t reach the server.'

/** Asks for the PIN, or the account's password when it's forgotten. */
function PinForm({ action, act, close }: {
  action: string; act: (given: { pin: string } | { password: string }) => Promise<void>; close: () => void
}) {
  const [forgotten, setForgotten] = useState(false)
  const [value, setValue] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError('')
    try {
      await act(forgotten ? { password: value } : { pin: value })
      close()
    } catch (err) {
      setError(text(err))
      setValue('')
      setBusy(false)
    }
  }
  return <form className={styles.passwordForm} aria-label={action} onSubmit={(e) => { void submit(e) }}>
    <label className={styles.field}>
      <span className="t-label">{forgotten ? 'Your account’s password' : 'PIN'}</span>
      <input key={String(forgotten)} type="password" autoFocus required value={value} autoComplete={forgotten ? 'current-password' : 'off'}
        onChange={(e) => setValue(e.target.value)} />
    </label>
    {error && <p className={styles.error} role="alert">{error}</p>}
    <div className={styles.rowActions}>
      <button className={styles.secondaryButton} disabled={busy}>{action}</button>
      <button type="button" className={styles.linkButton} onClick={() => { setForgotten(!forgotten); setValue(''); setError('') }}>
        {forgotten ? 'Use the PIN' : 'Forgot the PIN?'}</button>
      <button type="button" className={styles.linkButton} onClick={close}>Cancel</button>
    </div>
  </form>
}

/** Chooses a PIN, typed twice. */
function NewPin({ action, act, close }: { action: string; act: (pin: string) => Promise<void>; close: () => void }) {
  const [pin, setPin] = useState('')
  const [again, setAgain] = useState('')
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault()
    if (pin !== again) return setError('The two PINs are different.')
    setBusy(true)
    setError('')
    try {
      await act(pin)
      close()
    } catch (err) {
      setError(text(err))
      setBusy(false)
    }
  }
  return <form className={styles.passwordForm} aria-label={action} onSubmit={(e) => { void submit(e) }}>
    <label className={styles.field}>
      <span className="t-label">New PIN</span>
      <input type="password" autoFocus required minLength={4} maxLength={32} autoComplete="off" value={pin} onChange={(e) => setPin(e.target.value)} />
      <span className={styles.hint}>4 to 32 digits or letters.</span>
    </label>
    <label className={styles.field}>
      <span className="t-label">New PIN again</span>
      <input type="password" required autoComplete="off" value={again} onChange={(e) => setAgain(e.target.value)} />
    </label>
    {error && <p className={styles.error} role="alert">{error}</p>}
    <div className={styles.rowActions}>
      <button className={styles.secondaryButton} disabled={busy}>{action}</button>
      <button type="button" className={styles.linkButton} onClick={close}>Cancel</button>
    </div>
  </form>
}

/** The lock beside the other controls, for a reader who keeps something private. */
export function PrivateLock() {
  const shelves = usePrivate()
  const [asking, setAsking] = useState(false)
  if (!shelves.on) return null
  const label = shelves.unlocked ? 'Lock private shelves' : 'Unlock private shelves'
  return <>
    <button type="button" className={styles.circleButton} title={label} aria-label={label} onClick={() => {
      if (shelves.unlocked) void shelves.send('POST', '/lock').catch(() => {})
      else setAsking(true)
    }}>
      <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" strokeWidth="1.8" strokeLinecap="round" aria-hidden="true">
        <rect x="5" y="11" width="14" height="9" rx="2" />
        <path d={shelves.unlocked ? 'M8 11V8a4 4 0 0 1 7.6-1.7' : 'M8 11V8a4 4 0 0 1 8 0v3'} />
      </svg>
    </button>
    {asking && <ReaderDialog title="Unlock private shelves" close={() => setAsking(false)}>
      <PinForm action="Unlock" close={() => setAsking(false)} act={(given) => shelves.send('POST', '/unlock', given)} />
    </ReaderDialog>}
  </>
}

/** Keeps a book private, or stops: nothing until the reader has a PIN. */
export function PrivateBookAction({ books, done, className, disabled }: {
  books: string[]; done: (message: string) => void; className?: string; disabled?: boolean
}) {
  const shelves = usePrivate()
  if (!shelves.on) return null
  const kept = books.length > 0 && books.every((id) => shelves.books?.includes(id))
  return <button type="button" className={className} disabled={disabled} onClick={() => {
    const what = books.length === 1 ? 'The book' : `${books.length} books`
    const verb = books.length === 1 ? 'is' : 'are'
    void shelves.send('PATCH', '', { private: !kept, books })
      .then(() => done(kept ? `${what} ${verb} no longer private.` : `${what} ${verb} private.`), (e) => done(text(e)))
  }}>{kept ? 'Stop keeping private' : 'Make private'}</button>
}

/** Turning private shelves on, their PIN, and which libraries are private (Account). */
export function PrivateSection() {
  const shelves = usePrivate()
  const [step, setStep] = useState<'on' | 'unlock' | 'change' | 'off'>()
  const [proof, setProof] = useState<{ pin: string } | { password: string }>()
  const [error, setError] = useState('')
  const [libraries, setLibraries] = useState<{ id: number; name: string }[]>()
  const close = () => { setStep(undefined); setProof(undefined) }
  const choose = () => {
    setError('')
    api<{ id: number; name: string }[]>('GET', '/api/libraries').then(setLibraries, (e) => setError(text(e)))
  }
  const count = shelves.books?.length ?? 0
  return <section>
    <h2 className="t-section-title">Private shelves</h2>
    <p>Books and libraries you make private stay out of your library, home, search, history and statistics, on every device, until you enter
      your PIN. They’re hidden from someone using your screen; they aren’t encrypted.</p>
    <div className={styles.signIn}>
    {error && <p className={styles.error} role="alert">{error}</p>}
    {step === 'on' ? <NewPin action="Turn on" close={close} act={(pin) => shelves.send('PUT', '', { new: pin })} />
      : step === 'unlock' ? <PinForm key="unlock" action="Unlock" close={close} act={(given) => shelves.send('POST', '/unlock', given)} />
      : step === 'off' ? <PinForm key="off" action="Turn off" close={close} act={(given) => shelves.send('POST', '/off', given)} />
      : step === 'change' && !proof ? <PinForm key="change" action="Continue" close={() => {}} act={async (given) => {
        await shelves.send('POST', '/unlock', given) // Says at once when it's wrong.
        setProof(given)
      }} />
      : step === 'change' ? <NewPin action="Change the PIN" close={close} act={(pin) => shelves.send('PUT', '', { new: pin, ...proof })} />
      : !shelves.on ? <button type="button" className={styles.secondaryButton} onClick={() => setStep('on')}>Choose a PIN…</button>
      : <>
        <p>{shelves.unlocked ? `Unlocked here. ${count === 1 ? '1 book is' : `${count} books are`} private. To add one, choose “Make private” in its menu.`
          : 'On, and locked here.'}</p>
        {shelves.unlocked && libraries && <fieldset className={styles.libraryChoice}>
          <legend className="t-label">Private libraries</legend>
          {libraries.map((library) => <label key={library.id}>
            <input type="checkbox" checked={shelves.libraries?.includes(library.id) ?? false} onChange={(e) => {
              setError('')
              shelves.send('PATCH', '', { private: e.target.checked, libraries: [library.id] }).catch((err) => setError(text(err)))
            }} /> {library.name}
          </label>)}
        </fieldset>}
        <div className={styles.rowActions}>
          {shelves.unlocked ? <>
            <button type="button" className={styles.secondaryButton} onClick={() => { void shelves.send('POST', '/lock').catch((e) => setError(text(e))) }}>Lock now</button>
            {!libraries && <button type="button" className={styles.linkButton} onClick={choose}>Choose libraries…</button>}
          </> : <button type="button" className={styles.secondaryButton} onClick={() => setStep('unlock')}>Unlock…</button>}
          <button type="button" className={styles.linkButton} onClick={() => setStep('change')}>Change the PIN…</button>
          <button type="button" className={styles.linkButton} onClick={() => setStep('off')}>Turn off…</button>
        </div>
      </>}
    </div>
  </section>
}
