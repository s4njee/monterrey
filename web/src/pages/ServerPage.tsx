// Monterrey Desktop's Server page (desktop D2, PAR-2, PAR-3): find and sign in to a
// Monterrey server, see whether it's syncing, sync now and sign out, change the password,
// sign the account's other devices out, use several servers in turn, set an away address, and manage the download
// queue and the space downloads take. The desktop core does the work
// (desktop/core/src/server.rs); this page only shows it.
import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react'
import { ApiError, type Device } from '../api'
import {
  browserSignIn, cancelDownload, changeServerPassword, discoverServers, joinServer, libraryChanged, pauseDownload, readInvite, removeFinished,
  renameDevice, resumeDownload, serverDevices, serverDownloads, serverProvider, serverStatus, setServerAddresses, setStorageLimit, signIn,
  signOut, signOutDevice, stopBrowserSignIn, switchServer, syncNow, type DownloadProgress, type DownloadQueue, type FoundServer, type ServerStatus,
} from '../platform'
import { DevicesTable } from './DevicesTable'
import { PrivateSection } from '../components/PrivateShelves'
import { PasswordForm } from './PasswordForm'
import { CodeField } from './SignInSection'
import styles from './pages.module.css'

function navigate(path: string) {
  history.pushState(null, '', path)
  dispatchEvent(new PopStateEvent('popstate'))
}

function ago(ms: number, now = Date.now()) {
  if (!ms) return 'not yet'
  const seconds = Math.max(0, Math.round((now - ms) / 1000))
  if (seconds < 45) return 'just now'
  const minutes = Math.round(seconds / 60)
  if (minutes < 60) return `${minutes} min ago`
  const hours = Math.round(minutes / 60)
  if (hours < 24) return `${hours} h ago`
  return new Date(ms).toLocaleDateString()
}

export function ServerPage({ back, onChange }: { back: string; onChange?: (status: ServerStatus) => void }) {
  const [status, setStatus] = useState<ServerStatus>()
  const [error, setError] = useState('')
  const [adding, setAdding] = useState(false)

  function update(next: ServerStatus) {
    setStatus(next)
    onChange?.(next)
  }

  function signedIn(next: ServerStatus) {
    setError('')
    setAdding(false)
    update(next)
    libraryChanged()
  }

  useEffect(() => {
    let live = true
    const load = () => serverStatus()
      .then((s) => { if (live) { setStatus(s); onChange?.(s) } })
      .catch((e) => { if (live) setError((e as Error).message) })
    void load()
    const timer = window.setInterval(() => { void load() }, 5000)
    return () => {
      live = false
      window.clearInterval(timer)
    }
  }, [onChange])

  return <>
    <header className={styles.header}>
      <h1 className="t-screen-title">Server</h1>
      <nav className={styles.headerActions} aria-label="Server controls">
        <a href={back} className={`t-tab ${styles.navLink}`} onClick={(e) => {
          if (!e.ctrlKey && !e.metaKey && !e.shiftKey && !e.altKey) { e.preventDefault(); navigate(back) }
        }}>Library</a>
      </nav>
    </header>
    <div className={styles.rule} />
    <section className={styles.serverPanel}>
      {error && <p className={styles.error} role="alert">{error}</p>}
      {!status ? <p className={styles.shelfStatus} role="status">Loading…</p>
        : status.state === 'signed-out' || status.state === 'expired'
          ? <Connect key={accountKey(status)} status={status} onSignedIn={signedIn} />
          : adding ? <Connect status={status} onSignedIn={signedIn} onCancel={() => setAdding(false)} />
          : <Account key={accountKey(status)} status={status} onChange={update} onSignedOut={setError} />}
      {status && !adding && <Servers status={status} onChange={(s) => { setError(''); update(s); libraryChanged() }}
        onAdd={() => { setError(''); setAdding(true) }} />}
    </section>
  </>
}

const accountKey = ({ account }: ServerStatus) => account ? `${account.username}@${account.address}` : ''

/** The other servers signed in to (B12.5). Each keeps its own books, downloads and unsent changes. */
function Servers({ status, onChange, onAdd }: {
  status: ServerStatus
  onChange: (s: ServerStatus) => void
  onAdd: () => void
}) {
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [sure, setSure] = useState(false)
  if (!status.account) return null

  async function run(action: () => Promise<ServerStatus>) {
    setBusy(true)
    setError('')
    try {
      onChange(await action())
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  return <section className={styles.serverSection} aria-labelledby="server-others">
    <h3 id="server-others" className="t-section-title">Other servers</h3>
    <p className={`t-caption ${styles.tertiary}`}>
      Cafe shows one server’s library at a time. Each keeps its own downloads and shelves, and what you read
      from its downloads is sent to it.
    </p>
    {status.others.length > 0 && <ul className={styles.downloadQueue}>
      {status.others.map((o) => <li key={o.key}>
        <div>
          <span className="t-body">{o.name}</span>
          <span className={`t-caption ${styles.tertiary}`}>
            {o.label === o.name ? '' : `${o.label} · `}{o.username}{o.pending ? ` · ${o.pending} waiting to sync` : ''}
          </span>
        </div>
        <button type="button" className={styles.secondaryButton} disabled={busy} aria-label={`Use ${o.name}`}
          onClick={() => { void run(() => switchServer(o.key)) }}>Use</button>
      </li>)}
    </ul>}
    {error && <p className={styles.error} role="alert">{error}</p>}
    <div className={styles.serverActions}>
      {status.state === 'expired'
        ? <button type="button" className={styles.secondaryButton} disabled={busy}
          onClick={() => { if (status.pending > 0 && !sure) setSure(true); else void run(signOut) }}>
          {sure ? `Forget it and lose ${status.pending} unsent ${status.pending === 1 ? 'change' : 'changes'}`
            : `Forget ${status.account.name}`}</button>
        : <button type="button" className={styles.secondaryButton} disabled={busy} onClick={onAdd}>Add a server…</button>}
    </div>
  </section>
}

function Connect({ status, onSignedIn, onCancel }: {
  status: ServerStatus
  onSignedIn: (s: ServerStatus) => void
  /** Adding a server beside the one in use. */
  onCancel?: () => void
}) {
  const again = status.state === 'expired' ? status.account : null
  const [found, setFound] = useState<FoundServer[]>([])
  const [browseError, setBrowseError] = useState('')
  const [address, setAddress] = useState(again?.address ?? '')
  const [away, setAway] = useState(again?.away ?? '')
  const [name, setName] = useState(again?.name ?? '')
  const [username, setUsername] = useState(again?.username ?? '')
  const [password, setPassword] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [invited, setInvited] = useState(false)
  // The server asked for a code from an authenticator app too (B14.3).
  const [asksCode, setAsksCode] = useState(false)
  const [code, setCode] = useState('')
  const [looked, setLooked] = useState({ at: '', provider: '' })
  const [inBrowser, setInBrowser] = useState(false)

  useEffect(() => {
    let live = true
    if (!address.trim()) return
    const timer = window.setTimeout(() => {
      serverProvider(address, away.trim() || undefined).then((found) => { if (live) setLooked({ at: address, provider: found }) }).catch(() => {})
    }, 600)
    return () => {
      live = false
      window.clearTimeout(timer)
    }
  }, [address, away])

  const provider = looked.at === address ? looked.provider : ''

  async function signInThere() {
    setInBrowser(true)
    setError('')
    try {
      onSignedIn(await browserSignIn({ address, away: away.trim() || undefined, name }))
    } catch (err) {
      // 408: stopped here, or never finished there.
      setError(err instanceof ApiError ? err.message : 'Monterrey couldn’t sign in.')
    } finally {
      setInBrowser(false)
    }
  }

  useEffect(() => {
    let live = true
    const look = () => discoverServers()
      .then((r) => { if (live) { setFound(r.servers); setBrowseError(r.error) } })
      .catch(() => {})
    void look()
    const timer = window.setInterval(() => { void look() }, 2000)
    return () => {
      live = false
      window.clearInterval(timer)
    }
  }, [])

  async function submit(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError('')
    try {
      onSignedIn(await signIn({ address, away: away.trim() || undefined, name, username, password, code: asksCode ? code : undefined }))
    } catch (err) {
      const status = err instanceof ApiError ? err.status : 0
      if (status === 428) setAsksCode(true)
      else setError(err instanceof ApiError ? err.message : 'Monterrey couldn’t sign in.')
      if (status !== 428 && !asksCode) setPassword('')
    } finally {
      setBusy(false)
      setCode('')
    }
  }

  if (inBrowser) return <div className={styles.serverForm}>
    <h2 className="t-section-title">Finish in your browser</h2>
    <p className="t-body" role="status">Sign in with {provider} there. Monterrey carries on by itself when you’re done.</p>
    <button type="button" className={styles.linkButton} onClick={() => { void stopBrowserSignIn() }}>Cancel</button>
  </div>
  if (asksCode) return <form className={styles.serverForm} onSubmit={(e) => { void submit(e) }}>
    <div>
      <h2 className="t-section-title">One more step</h2>
      <p className={`t-body ${styles.secondary}`}>{username}’s account asks for a code as well as the password.</p>
    </div>
    <CodeField value={code} onChange={setCode} focus />
    {error && <p className={styles.error} role="alert">{error}</p>}
    <button className={styles.primary} disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
    <button type="button" className={styles.linkButton} onClick={() => { setAsksCode(false); setPassword(''); setError('') }}>Start again</button>
  </form>
  if (invited) return <Join onSignedIn={onSignedIn} close={() => setInvited(false)} />
  return <form className={styles.serverForm} onSubmit={submit}>
    <div>
      <h2 className="t-section-title">{again ? `Sign in to ${again.name} again` : 'Connect to a Monterrey server'}</h2>
      <p className={`t-body ${styles.secondary}`}>{again
        ? 'The server signed this computer out. Your reading here is kept and syncs once you sign in.'
        : 'Read your server’s library here, download books for offline reading, and keep your place, highlights and settings in sync with your other devices.'}</p>
    </div>
    {!again && <div className={styles.foundServers}>
      <span className={`t-eyebrow ${styles.tertiary}`}>On this network</span>
      {found.length ? <ul>
        {found.map((s) => <li key={s.address}>
          <button type="button" aria-pressed={address === s.address}
            onClick={() => { setAddress(s.address); setName(s.name) }}>
            <span>{s.name}</span><span>{s.label}</span>
          </button>
        </li>)}
      </ul> : <p className={`t-body ${styles.secondary}`} role="status">
        {browseError || 'Looking for servers… You can also type an address below.'}
      </p>}
    </div>}
    <label className={styles.field}>
      <span className="t-label">Server address</span>
      <input value={address} required placeholder="192.168.1.10:8080 or books.example.com"
        autoComplete="url" spellCheck={false} readOnly={Boolean(again)}
        onChange={(e) => { setAddress(e.target.value); setName('') }} />
    </label>
    {!again && <label className={styles.field}>
      <span className="t-label">Away address <span className={styles.tertiary}>(optional)</span></span>
      <input value={away} placeholder="A Tailscale or tunnel address, e.g. books.tail1234.ts.net:8080"
        autoComplete="off" spellCheck={false} onChange={(e) => setAway(e.target.value)} />
      <span className={`t-caption ${styles.tertiary}`}>
        Used when the first address doesn’t answer, such as away from home.
      </span>
    </label>}
    <label className={styles.field}>
      <span className="t-label">Username</span>
      <input value={username} required autoComplete="username" spellCheck={false}
        onChange={(e) => setUsername(e.target.value)} />
    </label>
    <label className={styles.field}>
      <span className="t-label">Password</span>
      <input type="password" value={password} required autoComplete="current-password"
        onChange={(e) => setPassword(e.target.value)} />
    </label>
    {error && <p className={styles.error} role="alert">{error}</p>}
    <button className={styles.primary} disabled={busy}>{busy ? 'Signing in…' : 'Sign in'}</button>
    {provider && <button type="button" className={styles.linkButton} onClick={() => { void signInThere() }}>Sign in with {provider} in your browser</button>}
    {!again && <button type="button" className={styles.linkButton} onClick={() => setInvited(true)}>I have an invite link</button>}
    {onCancel && <button type="button" className={styles.secondaryButton} disabled={busy} onClick={onCancel}>Cancel</button>}
    <p className={`t-caption ${styles.tertiary}`}>
      The sign-in is kept in your system keychain. Books on this computer stay private: only books the server also has are synced.
    </p>
  </form>
}

/** Joining a server from an invite link (B14.2): the link, then a name if it's for someone new, and a password. */
function Join({ onSignedIn, close }: { onSignedIn: (s: ServerStatus) => void; close: () => void }) {
  const [link, setLink] = useState('')
  const [who, setWho] = useState<{ username: string; new: boolean; label: string }>()
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [confirm, setConfirm] = useState('')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (who && password !== confirm) return setError('The passwords don’t match.')
    setBusy(true)
    setError('')
    try {
      if (who) onSignedIn(await joinServer({ link, username, password }))
      else {
        const found = await readInvite(link)
        setWho(found)
        setUsername(found.username)
      }
    } catch (err) {
      setError(err instanceof ApiError ? err.message : 'Monterrey couldn’t reach the server.')
    } finally {
      setBusy(false)
    }
  }

  return <form className={styles.serverForm} onSubmit={(e) => { void submit(e) }}>
    <div>
      <h2 className="t-section-title">{who ? `Join ${who.label}` : 'Join with an invite link'}</h2>
      <p className={`t-body ${styles.secondary}`}>{!who ? 'Paste the link the server’s admin sent you.'
        : who.new ? 'Choose a username and a password for this server.' : `Choose a password. You’ll sign in with it and the name ${who.username}.`}</p>
    </div>
    {!who ? <label className={styles.field}>
      <span className="t-label">Invite link</span>
      <input key="link" value={link} required autoFocus autoComplete="off" spellCheck={false}
        placeholder="https://books.example.com/join#…" onChange={(e) => setLink(e.target.value)} />
    </label> : <>
      {who.new && <label className={styles.field}>
        <span className="t-label">Username</span>
        <input value={username} required autoFocus autoComplete="username" spellCheck={false}
          pattern="[A-Za-z0-9._\-]{2,32}" title="2–32 letters, digits, '.', '_' or '-'" onChange={(e) => setUsername(e.target.value)} />
      </label>}
      <label className={styles.field}>
        <span className="t-label">Password</span>
        <input type="password" value={password} required minLength={10} autoFocus={!who.new} autoComplete="new-password"
          onChange={(e) => setPassword(e.target.value)} />
        <span className={`t-caption ${styles.tertiary}`}>At least 10 characters.</span>
      </label>
      <label className={styles.field}>
        <span className="t-label">Confirm password</span>
        <input type="password" value={confirm} required autoComplete="new-password" onChange={(e) => setConfirm(e.target.value)} />
      </label>
    </>}
    {error && <p className={styles.error} role="alert">{error}</p>}
    <button className={styles.primary} disabled={busy}>{who ? (busy ? 'Joining…' : 'Join') : busy ? 'Checking…' : 'Continue'}</button>
    <button type="button" className={styles.linkButton} onClick={close}>Sign in instead</button>
  </form>
}

function Account({ status, onChange, onSignedOut }: {
  status: ServerStatus
  onChange: (s: ServerStatus) => void
  /** The server signed this computer out while it was being used: why, for above the sign-in. */
  onSignedOut: (message: string) => void
}) {
  const account = status.account!
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')
  const [confirming, setConfirming] = useState(false)

  async function run(action: () => Promise<ServerStatus>) {
    setBusy(true)
    setError('')
    try {
      onChange(await action())
      libraryChanged()
    } catch (e) {
      setError((e as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const state = status.state === 'online' ? `Synced ${ago(status.lastSyncedAt)}`
    : status.state === 'offline' ? 'Offline: changes are kept and sent when the server is back'
    : 'Connecting…'
  return <div className={styles.serverForm}>
    <div>
      <h2 className="t-section-title">{account.name}</h2>
      <p className={`t-body ${styles.secondary}`}>
        {account.using === 'away' ? `${account.awayLabel} (away)` : account.label} · signed in as {account.username}
      </p>
    </div>
    <dl className={styles.bookStats}>
      <div><dt>Books on the server</dt><dd>{status.books.toLocaleString()}</dd></div>
      <div><dt>Downloaded</dt><dd>{status.downloaded.toLocaleString()}</dd></div>
      <div><dt>Waiting to sync</dt><dd>{status.pending.toLocaleString()}</dd></div>
    </dl>
    <p className="t-body" role="status">
      <span className={status.state === 'online' ? styles.secondary : styles.accent}>{state}</span>
    </p>
    {status.error && status.state !== 'online' && <p className={`t-caption ${styles.secondary}`}>{status.error}</p>}
    {status.keychainError && <p className={styles.error}>{status.keychainError}</p>}
    <p className={`t-caption ${styles.tertiary}`}>
      This computer appears as “{account.deviceName}” in your devices on the server.
    </p>
    {error && <p className={styles.error} role="alert">{error}</p>}
    {confirming ? <div className={styles.serverActions}>
      <p className="t-body">
        {status.pending === 1 ? '1 change hasn’t' : `${status.pending} changes haven’t`} reached the server yet and will be lost. Sign out anyway?
      </p>
      <button type="button" className={styles.primaryButton} disabled={busy}
        onClick={() => { void run(signOut) }}>Sign out</button>
      <button type="button" className={styles.secondaryButton} onClick={() => setConfirming(false)}>Cancel</button>
    </div> : <div className={styles.serverActions}>
      <button type="button" className={styles.primaryButton} disabled={busy}
        onClick={() => { void run(syncNow) }}>{busy ? 'Syncing…' : 'Sync now'}</button>
      <button type="button" className={styles.secondaryButton} disabled={busy}
        onClick={() => { if (status.pending > 0) setConfirming(true); else void run(signOut) }}>Sign out</button>
    </div>}
    <p className={`t-caption ${styles.tertiary}`}>
      Signing out keeps downloaded books and your reading on this computer.
    </p>
    <Addresses status={status} onChange={onChange} />
    <Downloads />
    {status.state === 'online' && <AccountSecurity username={account.username} onChange={onChange}
      onSignedOut={onSignedOut} />}
  </div>
}

/** Home and away addresses (PAR-3): the desktop uses whichever answers first. */
function Addresses({ status, onChange }: { status: ServerStatus; onChange: (s: ServerStatus) => void }) {
  const account = status.account!
  const [editing, setEditing] = useState(false)
  const [away, setAway] = useState(account.away ?? '')
  const [busy, setBusy] = useState(false)
  const [error, setError] = useState('')

  async function save(e: FormEvent) {
    e.preventDefault()
    setBusy(true)
    setError('')
    try {
      onChange(await setServerAddresses(away.trim()))
      setEditing(false)
    } catch (err) {
      setError((err as Error).message)
    } finally {
      setBusy(false)
    }
  }

  const inUse = (which: 'home' | 'away') => account.using === which && status.state === 'online'
    ? <span className={styles.accent}> · in use</span> : null
  return <section className={styles.serverSection} aria-labelledby="server-addresses">
    <h3 id="server-addresses" className="t-section-title">Addresses</h3>
    <dl className={styles.serverAddresses}>
      <div><dt>Home</dt><dd>{account.label}{inUse('home')}</dd></div>
      <div><dt>Away</dt><dd>{account.awayLabel ?? 'None'}{account.away ? inUse('away') : null}</dd></div>
    </dl>
    <p className={`t-caption ${styles.tertiary}`}>
      Monterrey tries both and uses whichever answers first, and checks again when this computer changes network.
    </p>
    {editing ? <form className={styles.serverForm} onSubmit={save}>
      <label className={styles.field}>
        <span className="t-label">Away address</span>
        <input value={away} autoFocus spellCheck={false} autoComplete="off"
          placeholder="A Tailscale or tunnel address. Leave empty for none."
          onChange={(e) => setAway(e.target.value)} />
      </label>
      {error && <p className={styles.error} role="alert">{error}</p>}
      <div className={styles.serverActions}>
        <button className={styles.primaryButton} disabled={busy}>{busy ? 'Checking…' : 'Save'}</button>
        <button type="button" className={styles.secondaryButton}
          onClick={() => { setEditing(false); setAway(account.away ?? ''); setError('') }}>Cancel</button>
      </div>
    </form> : <div className={styles.serverActions}>
      <button type="button" className={styles.secondaryButton} onClick={() => setEditing(true)}>
        {account.away ? 'Change away address…' : 'Add an away address…'}
      </button>
    </div>}
  </section>
}

function size(bytes: number) {
  if (bytes < 1e6) return `${Math.ceil(bytes / 1e3).toLocaleString()} kB`
  if (bytes < 1e9) return `${(bytes / 1e6).toLocaleString(undefined, { maximumFractionDigits: 1 })} MB`
  return `${(bytes / 1e9).toLocaleString(undefined, { maximumFractionDigits: 1 })} GB`
}

const limits = [0, 1e9, 2e9, 5e9, 10e9, 20e9, 50e9, 100e9]

function itemState(d: DownloadProgress) {
  const got = d.received != null && d.total ? ` · ${size(d.received)} of ${size(d.total)}` : ''
  switch (d.state) {
    case 'downloading': return d.pausing ? 'Pausing…' : d.cancelling ? 'Cancelling…' : d.finishing ? 'Finishing…' : `Downloading${got}`
    case 'paused': return `Paused${got}`
    case 'failed': return `Stopped: ${d.error}`
    default: return 'Waiting'
  }
}

/** The download queue, the space downloads take, the storage limit, and Remove finished books. */
function Downloads() {
  const [queue, setQueue] = useState<DownloadQueue>()
  const [error, setError] = useState('')
  const [message, setMessage] = useState('')
  const [confirming, setConfirming] = useState(false)
  const moving = queue?.items.some((d) => d.state === 'downloading' || d.state === 'queued') ?? false

  const load = useCallback(() => serverDownloads().then(setQueue).catch((e: Error) => setError(e.message)), [])
  useEffect(() => {
    void load()
    const timer = window.setInterval(() => { void load() }, moving ? 700 : 4000)
    return () => window.clearInterval(timer)
  }, [load, moving])
  // A finished download changes the library; tell the other pages.
  const count = useRef(0)
  useEffect(() => {
    const n = queue?.items.length ?? 0
    if (n < count.current) libraryChanged()
    count.current = n
  }, [queue])

  async function act(action: () => Promise<unknown>) {
    setError('')
    setMessage('')
    try {
      await action()
    } catch (e) {
      setError((e as Error).message)
    }
    await load()
  }

  if (!queue) return null
  const limit = queue.limit
  return <section className={styles.serverSection} aria-labelledby="server-downloads">
    <h3 id="server-downloads" className="t-section-title">Downloads</h3>
    {queue.error && <p className={`t-caption ${styles.accent}`} role="status">
      Downloads are waiting for the server: {queue.error}
    </p>}
    {queue.items.length > 0 ? <ul className={styles.downloadQueue}>
      {queue.items.map((d) => <li key={d.id}>
        <div>
          <span className="t-body">{d.title ?? d.id}</span>
          <span className={`t-caption ${d.state === 'failed' ? styles.accent : styles.tertiary}`}>{itemState(d)}</span>
          {d.state === 'downloading' && <progress aria-label={`Downloading ${d.title ?? ''}`} max={d.total || 1}
            value={d.total && d.received != null ? d.received : undefined} />}
        </div>
        {d.state === 'paused' || d.state === 'failed'
          ? <button type="button" className={styles.secondaryButton} onClick={() => { void act(() => resumeDownload(d.id)) }}>
            {d.state === 'failed' ? 'Try again' : 'Resume'}</button>
          : <button type="button" className={styles.secondaryButton} disabled={d.pausing || d.finishing || d.cancelling}
            onClick={() => { void act(() => pauseDownload(d.id)) }}>Pause</button>}
        <button type="button" className={styles.secondaryButton} disabled={d.cancelling || d.finishing}
          onClick={() => { void act(() => cancelDownload(d.id)) }}>Cancel</button>
      </li>)}
    </ul> : <p className={`t-body ${styles.secondary}`}>Nothing is downloading. Download books from their pages.</p>}
    <p className="t-body">
      Downloaded books take {size(queue.used)}{limit ? ` of the ${size(limit)} limit` : ''}.
    </p>
    <label className={styles.field}>
      <span className="t-label">Storage limit</span>
      <select value={limit} onChange={(e) => {
        const next = Number(e.target.value)
        void act(() => setStorageLimit(next).then((q) => {
          setQueue(q)
          libraryChanged()
        }))
      }}>
        {(limits.includes(limit) ? limits : [...limits, limit].sort((a, b) => a - b)).map((n) =>
          <option key={n} value={n}>{n ? size(n) : 'No limit'}</option>)}
      </select>
      <span className={`t-caption ${styles.tertiary}`}>
        Over the limit, Monterrey removes the downloads of books you’ve finished, oldest finished first.
        Books you haven’t finished are kept.
      </span>
    </label>
    {message && <p className="t-body" role="status">{message}</p>}
    {error && <p className={styles.error} role="alert">{error}</p>}
    {confirming ? <div className={styles.serverActions}>
      <p className="t-body">Delete the downloaded copies of the books you’ve finished? They stay on the server.</p>
      <button type="button" className={styles.primaryButton} onClick={() => {
        setConfirming(false)
        void act(() => removeFinished().then(({ removed }) => {
          setMessage(removed === 0 ? 'No finished books were downloaded.'
            : removed === 1 ? 'Removed 1 finished book.' : `Removed ${removed} finished books.`)
          libraryChanged()
        }))
      }}>Remove finished books</button>
      <button type="button" className={styles.secondaryButton} onClick={() => setConfirming(false)}>Cancel</button>
    </div> : <div className={styles.serverActions}>
      <button type="button" className={styles.secondaryButton} onClick={() => setConfirming(true)}>
        Remove finished books…
      </button>
    </div>}
  </section>
}

/** Password and devices, which need the server. */
function AccountSecurity({ username, onChange, onSignedOut }: {
  username: string
  onChange: (s: ServerStatus) => void
  onSignedOut: (message: string) => void
}) {
  const [devices, setDevices] = useState<Device[]>()
  const [changing, setChanging] = useState(false)
  const [message, setMessage] = useState('')
  const [deviceMessage, setDeviceMessage] = useState('')
  const [error, setError] = useState('')

  /** A 401 means the server signed this computer out: show the sign-in again, with why. */
  const failed = useCallback((e: unknown) => {
    if (e instanceof ApiError && e.status === 401) {
      onSignedOut(e.message)
      void serverStatus().then(onChange)
    }
    return e instanceof ApiError ? e.message : 'Monterrey couldn’t reach the server.'
  }, [onChange, onSignedOut])

  const load = useCallback(() => serverDevices().then(setDevices).catch((e) => setError(failed(e))), [failed])
  useEffect(() => { void load() }, [load])

  async function change(current: string, next: string) {
    try {
      onChange(await changeServerPassword(current, next))
      return true
    } catch (e) {
      failed(e)
      throw e
    }
  }

  async function rename(d: Device, name: string) {
    setDeviceMessage('')
    setError('')
    try {
      setDevices(await renameDevice(d.id, name))
      return true
    } catch (e) {
      setError(failed(e))
      return false
    }
  }

  async function signOutOther(d: Device) {
    setDeviceMessage('')
    setError('')
    try {
      setDevices(await signOutDevice(d.id))
      setDeviceMessage(d.scope ? 'Token revoked.' : `${d.name || 'The device'} was signed out.`)
    } catch (e) {
      setError(failed(e))
    }
  }

  return <>
    <section className={styles.serverSection} aria-labelledby="server-password">
      <h3 id="server-password" className="t-section-title">Password</h3>
      {message && <p className="t-body" role="status">{message}</p>}
      {changing
        ? <PasswordForm username={username} change={change} onChanged={(text) => {
          setChanging(false)
          setMessage(text)
          void load()
        }} />
        : <div className={styles.serverActions}>
          <button type="button" className={styles.secondaryButton} onClick={() => setChanging(true)}>
            Change password…
          </button>
        </div>}
    </section>
    <div className={styles.serverSection}><PrivateSection /></div>
    <section className={styles.serverSection} aria-labelledby="server-devices">
      <h3 id="server-devices" className="t-section-title">Your devices</h3>
      <p className={`t-caption ${styles.tertiary}`}>
        Everything signed in to this account. Signing a device out keeps its downloaded books; it
        needs the password to sync again.
      </p>
      {deviceMessage && <p className="t-body" role="status">{deviceMessage}</p>}
      {error && <p className={styles.error} role="alert">{error}</p>}
      {devices ? <DevicesTable devices={devices} here="this computer" onRename={rename} onSignOut={(d) => { void signOutOther(d) }} />
        : !error && <p className={`t-body ${styles.secondary}`} role="status">Loading…</p>}
    </section>
  </>
}
