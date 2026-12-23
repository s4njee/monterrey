import { Fragment, useEffect, useId, useState, type FormEvent } from 'react'
import {
  api,
  ApiError,
  type AdminLibrary,
  type Device,
  type ScanError,
  type ServerStatus,
  type UndatedComic,
  type User,
} from '../api'
import { DictionariesSection } from './DictionariesSection'
import { FontsSection } from './FontsSection'
import { BookUploads } from './BookUploads'
import { DevicesTable } from './DevicesTable'
import { KavitaSection } from './KavitaSection'
import { Link } from '../components/Link'
import { InviteLink } from '../components/InviteLink'
import { LibrariesSection } from './LibrariesSection'
import { LibraryCare } from './LibraryCare'
import { every } from './taskText'
import { PasswordForm } from './PasswordForm'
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

function CatalogAccess({ onCreate }: { onCreate: () => void }) {
  const [name, setName] = useState('')
  const [token, setToken] = useState('')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')

  async function create(event: FormEvent) {
    event.preventDefault()
    setSaving(true)
    setError('')
    try {
      const created = await api<{ token: string }>('POST', '/api/me/opds-tokens', { name: name.trim() })
      setToken(created.token)
      setName('')
      onCreate()
    } catch (error) {
      setError(error instanceof Error ? error.message : String(error))
    } finally {
      setSaving(false)
    }
  }

  return <section>
    <h2 className="t-section-title">Catalog access (OPDS)</h2>
    <p>Add <code>{location.origin}/opds</code> in your reader. Use your Monterrey username and password, or create a catalog token to use as the password instead.</p>
    <p>Catalog tokens can download books but cannot change your account or reading history. Revoke them under Your devices.</p>
    {token ? <div className={styles.notice}>
      <label className={styles.field}>Copy this token. It won’t be shown again.
        <input className={styles.mono} type="text" readOnly autoComplete="off" spellCheck={false} value={token}
          onFocus={(event) => event.currentTarget.select()} />
      </label>
      <button type="button" className={styles.secondaryButton} onClick={() => setToken('')}>Hide token</button>
    </div> : <form className={styles.inlineForm} onSubmit={(event) => { void create(event) }}>
      <label className={styles.field}>Token name
        <input value={name} maxLength={64} onChange={(event) => setName(event.target.value)}
          placeholder="For example, my e-reader" required />
      </label>
      <button type="submit" className={styles.secondaryButton} disabled={saving || !name.trim()}>Create catalog token</button>
      {error && <p className={styles.errorText} role="alert">{error}</p>}
    </form>}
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

/** "All libraries", or the names of the ones a reader is limited to. */
function libraryNames(ids: number[], libs: AdminLibrary[]) {
  if (ids.length === 0) return 'All libraries'
  return ids.map((id) => libs.find((l) => l.id === id)?.name ?? `#${id}`).join(', ')
}

export function AdminPage({ me }: { me: User }) {
  const [libs, setLibs] = useState<AdminLibrary[]>([])
  const [errors, setErrors] = useState<ScanError[]>([])
  const [users, setUsers] = useState<User[]>([])
  const [devices, setDevices] = useState<Device[]>([])
  const [status, setStatus] = useState<ServerStatus>()
  const [message, setMessage] = useState('')
  const [editing, setEditing] = useState<number>()
  const [invite, setInvite] = useState<{ user: number; link: string }>()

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
    ])
      .then(([l, e, u, d, st]) => {
        if (cancelled) return
        setLibs(l)
        setErrors(e)
        setUsers(u)
        setDevices(d)
        setStatus(st)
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
        <ServerSection status={status} onBackup={() => act(() => api('POST', '/api/admin/backups'), 'Backup made.')} />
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

      {me.isAdmin && <FontsSection />}
      {me.isAdmin && <DictionariesSection />}
      {me.isAdmin && <LibraryCare />}

      {me.isAdmin && (
        <section>
          <h2 className="t-section-title">Readers</h2>
          <table className={styles.table}>
            <thead>
              <tr>
                <th>Username</th>
                <th>Role</th>
                <th>Status</th>
                <th>Can see</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {users.map((u) => (
                <Fragment key={u.id}>
                <tr>
                  <td>{u.username}</td>
                  <td>{u.isAdmin ? 'Admin' : 'Reader'}</td>
                  <td>{u.disabled ? 'Disabled' : u.invited ? 'Invited' : 'Active'}</td>
                  <td>
                    {libraryNames(u.libraryIds, libs)}{' '}
                    <button
                      className={styles.linkButton}
                      aria-expanded={editing === u.id}
                      aria-label={`Choose libraries for ${u.username}`}
                      onClick={() => setEditing(editing === u.id ? undefined : u.id)}
                    >
                      Change
                    </button>
                  </td>
                  <td className={styles.rowActions}>
                    {u.id !== me.id && (
                      <>
                        <button
                          className={styles.linkButton}
                          onClick={() => act(() => api('PATCH', `/api/admin/users/${u.id}`, { disabled: !u.disabled }))}
                        >
                          {u.disabled ? 'Enable' : 'Disable'}
                        </button>
                        <button
                          className={styles.linkButton}
                          aria-label={`Make an invite link for ${u.username}`}
                          onClick={() => act(async () => {
                            const made = await api<{ invite: string }>('POST', `/api/admin/users/${u.id}/invite`)
                            setInvite({ user: u.id, link: made.invite })
                          })}
                        >
                          Invite link
                        </button>
                        <button
                          className={styles.linkButton}
                          onClick={() => {
                            const pw = prompt(`New password for ${u.username} (at least 10 characters):`)
                            if (pw) act(() => api('POST', `/api/admin/users/${u.id}/password`, { password: pw }), 'Password reset.')
                          }}
                        >
                          Reset password
                        </button>
                        <button
                          className={styles.linkButton}
                          onClick={() => {
                            if (confirm(`Delete ${u.username} and their reading history? This can't be undone.`))
                              act(() => api('DELETE', `/api/admin/users/${u.id}`), 'Deleted.')
                          }}
                        >
                          Delete
                        </button>
                      </>
                    )}
                  </td>
                </tr>
                {invite?.user === u.id && (
                  <tr>
                    <td colSpan={5}>
                      <p>Send {u.username} this link to choose a password. It works once, for 14 days, and isn’t shown again.</p>
                      <InviteLink name={u.username} invite={invite.link} />{' '}
                      <button type="button" className={styles.linkButton} onClick={() => setInvite(undefined)}>Close</button>
                    </td>
                  </tr>
                )}
                {editing === u.id && (
                  <tr>
                    <td colSpan={5}>
                      <LibraryAccessForm
                        libs={libs}
                        initial={u.libraryIds}
                        label={`Libraries ${u.username} can see`}
                        onCancel={() => setEditing(undefined)}
                        onSave={(libraryIds) =>
                          act(async () => {
                            await api('PATCH', `/api/admin/users/${u.id}`, { libraryIds })
                            setEditing(undefined)
                          }, `${u.username} can now see ${libraryIds.length ? libraryNames(libraryIds, libs) : 'all libraries'}.`)
                        }
                      />
                    </td>
                  </tr>
                )}
                </Fragment>
              ))}
            </tbody>
          </table>
          <NewUserForm libs={libs} onCreate={(body) => act(() => api('POST', '/api/admin/users', body), `Created ${body.username}.`)} />
        </section>
      )}

      {me.isAdmin && <KavitaSection users={users} onMoved={reload} />}

      <section>
        <h2 className="t-section-title">Password</h2>
        <PasswordForm username={me.username} onChanged={(text) => {
          setMessage(text)
          reload()
        }} />
      </section>

      <CatalogAccess onCreate={reload} />
      <section>
        <h2 className="t-section-title">Your devices</h2>
        <DevicesTable devices={devices} here="this browser" onSignOut={(d) => {
          void act(() => api('DELETE', `/api/me/devices/${d.id}`), d.scope === 'opds' ? 'Catalog token revoked.' : 'Signed out.')
        }} />
      </section>
    </div>
  )
}

type NewUser = { username: string; password: string; isAdmin: boolean; libraryIds: number[] }

function NewUserForm({ libs, onCreate }: { libs: AdminLibrary[]; onCreate: (b: NewUser) => Promise<void> }) {
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [isAdmin, setIsAdmin] = useState(false)
  const [only, setOnly] = useState<number[] | null>(null) // null = all libraries
  async function submit(e: FormEvent) {
    e.preventDefault()
    await onCreate({ username, password, isAdmin, libraryIds: only ?? [] })
    setUsername('')
    setPassword('')
    setIsAdmin(false)
    setOnly(null)
  }
  return (
    <form className={styles.inlineForm} onSubmit={submit}>
      <input placeholder="Username" value={username} onChange={(e) => setUsername(e.target.value)} required aria-label="New username" />
      <input
        placeholder="Password (10+ characters)"
        type="password"
        autoComplete="new-password"
        minLength={10}
        value={password}
        onChange={(e) => setPassword(e.target.value)}
        required
        aria-label="New password"
      />
      <label className="t-label">
        <input type="checkbox" checked={isAdmin} onChange={(e) => setIsAdmin(e.target.checked)} /> Admin
      </label>
      <button className={styles.secondaryButton} disabled={only?.length === 0}>Add reader</button>
      {libs.length > 1 && <LibraryChoice libs={libs} only={only} onChange={setOnly} label="Libraries the new reader can see" />}
    </form>
  )
}

/**
 * All libraries, or only the ones ticked. `only` is null for all; an empty list means
 * "only" with nothing ticked yet, which can't be saved.
 */
function LibraryChoice({ libs, only, onChange, label }: {
  libs: AdminLibrary[]
  only: number[] | null
  onChange: (only: number[] | null) => void
  label: string
}) {
  const name = useId()
  return (
    <fieldset className={styles.libraryChoice}>
      <legend className="t-label">{label}</legend>
      <label>
        <input type="radio" name={name} checked={only === null} onChange={() => onChange(null)} /> All libraries
      </label>
      <label>
        <input type="radio" name={name} checked={only !== null} onChange={() => onChange(only ?? [])} /> Only:
      </label>
      {libs.map((lib) => (
        <label key={lib.id}>
          <input
            type="checkbox"
            disabled={only === null}
            checked={only?.includes(lib.id) ?? false}
            onChange={(e) =>
              onChange(e.target.checked ? [...(only ?? []), lib.id] : (only ?? []).filter((id) => id !== lib.id))
            }
          />{' '}
          {lib.name}
        </label>
      ))}
      {only?.length === 0 && <span className={styles.errorText}>Choose at least one library.</span>}
    </fieldset>
  )
}

function LibraryAccessForm({ libs, initial, label, onSave, onCancel }: {
  libs: AdminLibrary[]
  initial: number[]
  label: string
  onSave: (libraryIds: number[]) => Promise<void>
  onCancel: () => void
}) {
  const [only, setOnly] = useState<number[] | null>(initial.length ? initial : null)
  return (
    <form
      className={styles.inlineForm}
      onSubmit={(e) => {
        e.preventDefault()
        void onSave(only ?? [])
      }}
    >
      <LibraryChoice libs={libs} only={only} onChange={setOnly} label={label} />
      <button className={styles.secondaryButton} disabled={only?.length === 0}>Save</button>
      <button type="button" className={styles.linkButton} onClick={onCancel}>Cancel</button>
    </form>
  )
}

/** Version, disk space, the comic page cache and backups, with anything that needs attention first. */
function ServerSection({ status, onBackup }: { status: ServerStatus; onBackup: () => Promise<void> }) {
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
      <dl className={styles.facts}>
        <dt>Version</dt>
        <dd>
          {status.version}{status.commit && ` (${status.commit})`} · database {bytes(status.databaseSize)} (schema {status.schema}) · running since{' '}
          {when(status.startedAt)}
        </dd>
        <dt>Totals</dt>
        <dd>
          {[count(t.books, 'book'), bytes(t.bytes), count(t.libraries, 'library', 'libraries'), `${count(t.readers, 'reader')}${t.admins ? ` (${count(t.admins, 'admin')})` : ''}`,
            count(t.devices, 'app or catalog token', 'apps and catalog tokens'), count(t.browsers, 'browser')].join(' · ')} signed in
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
      </dl>
    </section>
  )
}
