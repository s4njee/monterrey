import { Fragment, useEffect, useId, useState, type FormEvent } from 'react'
import { api, ApiError, type AdminLibrary, type Device, type ScanError, type ServerStatus, type User } from '../api'
import { BookUploads } from './BookUploads'
import { PasswordForm } from './PasswordForm'
import styles from './pages.module.css'

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')

/** 1.2 GB, 850 MB: sizes as people read them (powers of 1000, like the server's messages). */
function bytes(n: number) {
  if (n >= 1e12) return `${(n / 1e12).toFixed(1)} TB`
  if (n >= 1e9) return `${(n / 1e9).toFixed(1)} GB`
  if (n >= 1e6) return `${Math.round(n / 1e6)} MB`
  if (n >= 1e3) return `${Math.round(n / 1e3)} KB`
  return `${n} bytes`
}

/** "every day", "every 6 hours": a backup interval in seconds. */
function every(seconds: number) {
  if (seconds % 86400 === 0) return seconds === 86400 ? 'every day' : `every ${seconds / 86400} days`
  if (seconds % 3600 === 0) return seconds === 3600 ? 'every hour' : `every ${seconds / 3600} hours`
  return `every ${Math.round(seconds / 60)} minutes`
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

  const [version, setVersion] = useState(0)
  const reload = () => setVersion((v) => v + 1)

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
        <section>
          <div className={styles.sectionHeader}>
            <h2 className="t-section-title">Libraries</h2>
            <button
              className={styles.secondaryButton}
              onClick={() =>
                act(async () => {
                  await api('POST', '/api/admin/scan', {})
                  setTimeout(reload, 1500)
                }, 'Rescan started.')
              }
            >
              Rescan now
            </button>
          </div>
          <table className={styles.table}>
            <thead>
              <tr>
                <th>Name</th>
                <th>Folder</th>
                <th>Books</th>
                <th>Missing</th>
                <th>Unreadable</th>
                <th>Last scan</th>
              </tr>
            </thead>
            <tbody>
              {libs.map((l) => (
                <tr key={l.id}>
                  <td>{l.name}</td>
                  <td className={styles.mono}>{l.root}</td>
                  <td>{l.books}</td>
                  <td>{l.missing}</td>
                  <td>{l.errors}</td>
                  <td>{l.scanError ? <span className={styles.errorText}>{l.scanError}</span> : when(l.scanFinishedAt)}</td>
                </tr>
              ))}
            </tbody>
          </table>
          {libs.some((lib) => lib.writable) && <BookUploads onComplete={reload} />}
          {errors.length > 0 && (
            <details className={styles.details}>
              <summary className="t-label">{errors.length} file(s) could not be read</summary>
              <ul>
                {errors.map((e) => (
                  <li key={e.library + e.path}>
                    <span className={styles.mono}>
                      {e.library}/{e.path}
                    </span>{' '}
                    — {e.error}
                  </li>
                ))}
              </ul>
            </details>
          )}
        </section>
      )}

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
                  <td>{u.disabled ? 'Disabled' : 'Active'}</td>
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

      <section>
        <h2 className="t-section-title">Password</h2>
        <PasswordForm me={me} onChanged={(text) => {
          setMessage(text)
          reload()
        }} />
      </section>

      <section>
        <h2 className="t-section-title">Your devices</h2>
        <table className={styles.table}>
          <thead>
            <tr>
              <th>Name</th>
              <th>Type</th>
              <th>Last used</th>
              <th />
            </tr>
          </thead>
          <tbody>
            {devices.map((d) => (
              <tr key={d.id}>
                <td>
                  {d.name || 'Unnamed'} {d.current && <span className={styles.badge}>this browser</span>}
                </td>
                <td>{d.kind === 'device' ? `App (${d.platform || 'unknown'})` : 'Web session'}</td>
                <td>{when(d.lastUsedAt)}</td>
                <td className={styles.rowActions}>
                  {!d.current && (
                    <button className={styles.linkButton} onClick={() => act(() => api('DELETE', `/api/me/devices/${d.id}`), 'Signed out.')}>
                      Sign out
                    </button>
                  )}
                </td>
              </tr>
            ))}
          </tbody>
        </table>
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
  return (
    <section>
      <div className={styles.sectionHeader}>
        <h2 className="t-section-title">Server</h2>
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
      </div>
      {status.warnings.map((w) => (
        <p key={w} className={styles.warning} role="alert">
          {w}
        </p>
      ))}
      <dl className={styles.facts}>
        <dt>Version</dt>
        <dd>
          {status.version} · database {bytes(status.databaseSize)} (schema {status.schema}) · running since{' '}
          {when(status.startedAt)}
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
