import { Fragment, useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react'
import {
  api,
  ApiError,
  type AdminLibrary,
  type Device,
  type Invite,
  type ScanError,
  type ServerStatus,
  type UndatedComic,
  type UpdateStatus,
  type User,
} from '../api'
import { mayDo } from '../access'
import { DictionariesSection } from './DictionariesSection'
import { FontsSection } from './FontsSection'
import { BookUploads } from './BookUploads'
import { DevicesTable } from './DevicesTable'
import { KoreaderSection } from './KoreaderSection'
import { KavitaSection } from './KavitaSection'
import { TrackerSection } from './TrackerSection'
import { OfflineSection } from './OfflinePage'
import { EInkSettings } from '../components/EInkSettings'
import { Link } from '../components/Link'
import { LibrariesSection } from './LibrariesSection'
import { LibraryCare } from './LibraryCare'
import { releaseNotes } from './releaseNotes'
import { every } from './taskText'
import { ReadersSection } from './ReadersSection'
import { PrivateSection } from '../components/PrivateShelves'
import { SignInSection } from './SignInSection'
import styles from './pages.module.css'

/** A library's comics with no cover date, loaded when opened (backlog-comics C2.2). */
function UndatedComics({ library }: { library: AdminLibrary }) {
  const [items, setItems] = useState<UndatedComic[] | null>(null)
  const [error, setError] = useState('')
  const load = () => {
    if (items) return
    api<{ items: UndatedComic[] }>('GET', `/api/admin/libraries/${library.id}/undated`)
      .then((res) => setItems(res.items))
      .catch((err) => setError(err instanceof Error ? err.message : String(err)))
  }
  return (
    <details className={styles.details} onToggle={(event) => event.currentTarget.open && load()}>
      <summary className="t-label">
        {library.name}: {library.undated.toLocaleString()} {library.undated === 1 ? 'comic has' : 'comics have'} no date
      </summary>
      {error && <p className={styles.errorText}>{error}</p>}
      {!items && !error && <p className="t-caption">Loading…</p>}
      {items && (
        <ul>
          {items.map((c) => (
            <li key={c.id}>
              {c.title} — <span className={styles.mono}>{c.part ? `${c.path} › ${c.part}` : c.path}</span>
            </li>
          ))}
          {items.length < library.undated && <li className="t-caption">and {library.undated - items.length} more</li>}
        </ul>
      )}
    </details>
  )
}

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')

/** Makes a named token and shows it once. */
function TokenForm({ path, extra, label, placeholder, onCreate, children }: {
  path: string
  extra?: Record<string, string>
  label: string
  placeholder: string
  onCreate: () => void
  children?: ReactNode
}) {
  const [name, setName] = useState('')
  const [token, setToken] = useState('')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  async function create(event: FormEvent) {
    event.preventDefault()
    setSaving(true)
    setError('')
    try {
      const created = await api<{ token: string }>('POST', path, { name: name.trim(), ...extra })
      setToken(created.token)
      setName('')
      onCreate()
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error))
    } finally {
      setSaving(false)
    }
  }

  return token ? <div className={styles.notice}>
    <label className={styles.field}>Copy this token. It won’t be shown again.
      <input className={styles.mono} type="text" readOnly autoComplete="off" spellCheck={false} value={token}
        onFocus={(event) => event.currentTarget.select()} />
    </label>
    <button type="button" className={styles.secondaryButton} onClick={() => setToken('')}>Hide token</button>
  </div> : <form className={styles.inlineForm} onSubmit={(event) => { void create(event) }}>
    <label className={styles.field}>Token name
      <input value={name} maxLength={64} onChange={(event) => setName(event.target.value)}
        placeholder={placeholder} required />
    </label>
    {children}
    <button type="submit" className={styles.secondaryButton} disabled={saving || !name.trim()}>{label}</button>
    {error && <p className={styles.errorText} role="alert">{error}</p>}
  </form>
}

function CatalogAccess({ download, onCreate }: { download: boolean; onCreate: () => void }) {
  return <section>
    <h2 className="t-section-title">Catalog access (OPDS)</h2>
    <p>Add <code>{location.origin}/opds</code> in your reader. Use your Monterrey username and password, or create a catalog token to use as the password instead. With two-factor or single sign-on, only a token works.</p>
    <p>To see how far you’ve read before each title, add <code>{location.origin}/opds/v1/?marks=1</code> instead.</p>
    <p>Catalog tokens can {download ? 'download' : 'list'} books but cannot change your account or reading history. Revoke them under Your devices.</p>
    <TokenForm path="/api/me/opds-tokens" label="Create catalog token" placeholder="For example, my e-reader" onCreate={onCreate} />
  </section>
}

/** Tokens for scripts (B14.5). */
function ScriptTokens({ onCreate }: { onCreate: () => void }) {
  const [access, setAccess] = useState('read')
  return <section>
    <h2 className="t-section-title">Tokens for scripts</h2>
    <p>A script can use the server as you, by sending <code>Authorization: Bearer</code> and a token. It can’t change how you sign in, or manage readers. Revoke tokens under Your devices.</p>
    <TokenForm path="/api/me/api-tokens" extra={{ access }} label="Create token" placeholder="For example, nightly report" onCreate={onCreate}>
      <label className={styles.field}>Access
        <select className={styles.kindSelect} value={access} onChange={(event) => setAccess(event.target.value)}>
          <option value="read">Read only</option>
          <option value="write">Read and write</option>
        </select>
      </label>
    </TokenForm>
  </section>
}

/** Adding books, for a reader who may (B14.2). Not there when the server takes no uploads. */
function ReaderUploads() {
  const [on, setOn] = useState(false)
  const [added, setAdded] = useState(false)
  useEffect(() => { api('GET', '/api/admin/uploads').then(() => setOn(true)).catch(() => {}) }, [])
  const onAdded = useCallback(() => setAdded(true), [])
  if (!on) return null
  return <section>
    <BookUploads onComplete={onAdded} />
    {added && <p><Link href="/" className={styles.linkButton}>See the library</Link></p>}
  </section>
}

/** 1.2 GB, 850 MB: sizes as people read them (powers of 1000, like the server's messages). */
function bytes(n: number) {
  if (n >= 1e12) return `${(n / 1e12).toFixed(1)} TB`
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`
  if (n >= 1e6) return `${Math.round(n / 1e6)} MB`
  if (n >= 1e3) return `${Math.round(n / 1e3)} KB`
  return `${n} bytes`
}

/** "1 book", "1,204 books". */
function count(n: number, one: string, many = `${one}s`) {
  return `${n.toLocaleString()} ${n === 1 ? one : many}`
}

export function AdminPage({ me }: { me: User }) {
  const [libs, setLibs] = useState<AdminLibrary[]>([])
  const [errors, setErrors] = useState<ScanError[]>([])
  const [users, setUsers] = useState<User[]>([])
  const [invites, setInvites] = useState<Invite[]>([])
  const [devices, setDevices] = useState<Device[]>([])
  const [status, setStatus] = useState<ServerStatus>()
  const [message, setMessage] = useState('')

  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)

  // While a library is being scanned, its progress is refreshed every few seconds, and
  // everything else once it finishes.
  const scanRunning = libs.some((l) => l.scan)
  useEffect(() => {
    if (!scanRunning) return
    const timer = setInterval(() => {
      api<AdminLibrary[]>('GET', '/api/admin/libraries')
        .then((l) => (l.some((lib) => lib.scan) ? setLibs(l) : setVersion((v) => v + 1)))
        .catch(() => {})
    }, 3000)
    return () => clearInterval(timer)
  }, [scanRunning])

  useEffect(() => {
    let cancelled = false
    Promise.all([
      me.isAdmin ? api<AdminLibrary[]>('GET', '/api/admin/libraries') : Promise.resolve([]),
      me.isAdmin ? api<ScanError[]>('GET', '/api/admin/errors') : Promise.resolve([]),
      me.isAdmin ? api<User[]>('GET', '/api/admin/users') : Promise.resolve([]),
      api<Device[]>('GET', '/api/me/devices'),
      me.isAdmin ? api<ServerStatus>('GET', '/api/admin/status') : Promise.resolve(undefined),
      me.isAdmin ? api<Invite[]>('GET', '/api/admin/invites') : Promise.resolve([]),
    ])
      .then(([l, e, u, d, st, i]) => {
        if (cancelled) return
        setLibs(l)
        setErrors(e)
        setUsers(u)
        setDevices(d)
        setStatus(st)
        setInvites(i)
      })
      .catch((e) => !cancelled && setMessage(String(e.message ?? e)))
    return () => {
      cancelled = true
    }
  }, [me.isAdmin, version])

  async function act(fn: () => Promise<unknown>, ok?: string) {
    setMessage('')
    try {
      await fn()
      if (ok) setMessage(ok)
      reload()
    } catch (e) {
      setMessage(e instanceof ApiError ? e.message : String(e))
    }
  }

  // Reads unreadable files again: one, or all of them.
  function retry(libraryId?: number, path?: string) {
    const libraries = libraryId === undefined ? [...new Set(errors.map((e) => e.libraryId))] : [libraryId]
    void act(async () => {
      await Promise.all(libraries.map((id) => api('POST', '/api/admin/errors/retry', { libraryId: id, path })))
      setTimeout(reload, 1500)
    }, `Reading ${path ?? 'them'} again. Anything that still can’t be read stays in the list.`)
  }

  return (
    <div className={styles.admin}>
      {message && (
        <p className={styles.notice} role="status">
          {message}
        </p>
      )}

      {me.isAdmin && status && (
        <ServerSection status={status} onBackup={() => act(() => api('POST', '/api/admin/backups'), 'Backup made.')}
          onCheck={(check) => { void act(() => api('PUT', '/api/admin/updates', { check })) }} />
      )}

      {me.isAdmin && (
        <div>
          <LibrariesSection libs={libs} act={act} reload={reload} />
          {libs.some((lib) => lib.writable) && <BookUploads onComplete={reload} />}
          {libs.filter((lib) => lib.undated > 0).map((lib) => (
            <UndatedComics key={lib.id} library={lib} />
          ))}
          {errors.length > 0 && (
            <details className={styles.details}>
              <summary className="t-label">{errors.length} file(s) could not be read</summary>
              <p><button type="button" className={styles.secondaryButton} onClick={() => retry()}>Try them all again</button></p>
              <ul>
                {errors.map((e) => (
                  <li key={e.library + e.path}>
                    <span className={styles.mono}>
                      {e.library}/{e.path}
                    </span>{' '}
                    — {e.error}{' '}
                    <button type="button" className={styles.linkButton} aria-label={`Try ${e.library}/${e.path} again`}
                      onClick={() => retry(e.libraryId, e.path)}>Try again</button>
                  </li>
                ))}
              </ul>
            </details>
          )}
        </div>
      )}

      {!me.isAdmin && mayDo(me).upload && <ReaderUploads />}
      {me.isAdmin && <FontsSection />}
      {me.isAdmin && <DictionariesSection />}
      {me.isAdmin && <LibraryCare />}

      {me.isAdmin && <ReadersSection me={me} users={users} invites={invites} libs={libs} act={act} />}
      {me.isAdmin && <KavitaSection users={users} onMoved={reload} />}

      <SignInSection username={me.username} say={(text) => {
        setMessage(text)
        reload()
      }} />
      <PrivateSection />

      <OfflineSection />
      <section>
        <h2 className="t-section-title">E-ink screen</h2>
        <EInkSettings />
      </section>
      <CatalogAccess download={mayDo(me).download} onCreate={reload} />
      <KoreaderSection />
      <TrackerSection />
      <ScriptTokens onCreate={reload} />
      <section>
        <h2 className="t-section-title">Your devices</h2>
        <DevicesTable devices={devices} here="this browser" onRename={async (d, name) => {
          setMessage('')
          try {
            await api('PATCH', `/api/me/devices/${d.id}`, { name })
            setDevices((list) => list.map((other) => (other.id === d.id ? { ...other, name } : other)))
            return true
          } catch (e) {
            setMessage(e instanceof Error ? e.message : String(e))
            return false
          }
        }} onSignOut={(d) => {
          void act(() => api('DELETE', `/api/me/devices/${d.id}`), d.scope ? 'Token revoked.' : 'Signed out.')
        }} />
      </section>
    </div>
  )
}

/** A release newer than this server, with what changed: breaking changes come first (B1.8). */
function NewerRelease({ newer, version }: { newer: NonNullable<UpdateStatus['newer']>; version: string }) {
  return <div className={`${styles.notice} ${styles.release}`}>
    <strong>Cafe {newer.version} is available.</strong> This server is {version}.{' '}
    <a className={styles.linkButton} href={newer.page} target="_blank" rel="noreferrer">See the release</a>
    {newer.notes && <details>
      <summary>What changed</summary>
      {releaseNotes(newer.notes).map((block, i) => block.kind === 'heading' ? <h3 key={i} className="t-label">{block.text}</h3>
        : block.kind === 'list' ? <ul key={i}>{block.items.map((item, j) => <li key={j}>{item}</li>)}</ul>
        : <p key={i}>{block.text}</p>)}
    </details>}
  </div>
}

/** Version, disk space, the comic page cache and backups, with anything that needs attention first. */
function ServerSection({ status, onBackup, onCheck }: {
  status: ServerStatus
  onBackup: () => Promise<void>
  onCheck: (check: boolean) => void
}) {
  const [busy, setBusy] = useState(false)
  const b = status.backups
  const t = status.totals
  return (
    <section>
      <div className={styles.sectionHeader}>
        <h2 className="t-section-title">Server</h2>
        <span className={styles.rowActions}>
        <Link href="/admin/tasks" className={styles.secondaryButton}>Tasks and log</Link>
        {b && (
          <button
            className={styles.secondaryButton}
            disabled={busy}
            onClick={async () => {
              setBusy(true)
              await onBackup()
              setBusy(false)
            }}
          >
            {busy ? 'Backing up…' : 'Back up now'}
          </button>
        )}
        </span>
      </div>
      {status.warnings.map((w) => (
        <p key={w} className={styles.warning} role="alert">
          {w}
        </p>
      ))}
      {status.update?.newer && <NewerRelease newer={status.update.newer} version={status.version} />}
      <dl className={styles.facts}>
        <dt>Version</dt>
        <dd>
          {status.version}{status.commit && ` (${status.commit})`} · database {bytes(status.databaseSize)} (schema {status.schema}) · running since{' '}
          {when(status.startedAt)}
        </dd>
        <dt>Totals</dt>
        <dd>
          {[count(t.books, 'book'), bytes(t.bytes), count(t.libraries, 'library', 'libraries'), `${count(t.readers, 'reader')}${t.admins ? ` (${count(t.admins, 'admin')})` : ''}`,
            count(t.devices, 'app or token', 'apps and tokens'), count(t.browsers, 'browser')].join(' · ')} signed in
        </dd>
        {status.disks.map((d) => (
          <Fragment key={d.name}>
            <dt>{d.name === 'Data' ? 'Disk' : `${d.name} disk`}</dt>
            <dd>
              {bytes(d.free)} free of {bytes(d.total)} <span className={styles.mono}>{d.path}</span>
              {d.low && <span className={styles.badge}>low</span>}
            </dd>
          </Fragment>
        ))}
        <dt>Comic page cache</dt>
        <dd>
          {status.pageCache.limit > 0
            ? `${bytes(status.pageCache.size)} of ${bytes(status.pageCache.limit)}; the least recently read books are cleared first`
            : 'Off (MONTERREY_PAGE_CACHE=0)'}
        </dd>
        <dt>Backups</dt>
        <dd>
          {!b
            ? 'Not set up'
            : b.last
              ? `Last ${when(b.last.createdAt)} (${bytes(b.last.size)}) · ${b.count} kept of ${b.keep} · ${b.interval ? every(b.interval) : 'scheduled backups off'}`
              : `None yet · ${b.interval ? every(b.interval) : 'scheduled backups off'}`}
          {b && <span className={styles.mono}> {b.dir}</span>}
        </dd>
        {status.copies && <>
          <dt>Copied off this machine</dt>
          <dd>{status.copies.error ? 'The last copy failed' : status.copies.last ? `Last ${when(status.copies.last)}` : 'Not yet'}</dd>
        </>}
      </dl>
      {status.update && (status.update.fixed
        ? <p className={styles.hint}>This server doesn’t check for new releases (MONTERREY_UPDATE_CHECK=false).</p>
        : <label className={styles.checkRow}>
          <input type="checkbox" checked={status.update.check} onChange={(event) => onCheck(event.target.checked)} />
          <span>Check for new releases once a day <span className="t-caption">GitHub sees this server’s address, and nothing about your library.</span></span>
        </label>)}
    </section>
  )
}
