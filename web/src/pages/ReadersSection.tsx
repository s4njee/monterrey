import { Fragment, useId, useState, type FormEvent } from 'react'
import { api, type Access, type AdminLibrary, type Invite, type User } from '../api'
import { accessText, ageLimits, readerAccess } from '../access'
import { InviteLink } from '../components/InviteLink'
import styles from './pages.module.css'

type Act = (fn: () => Promise<unknown>, ok?: string) => Promise<void>

/** "All libraries", or the names of the ones a reader is limited to. */
function libraryNames(ids: number[], libs: AdminLibrary[]) {
  if (ids.length === 0) return 'All libraries'
  return ids.map((id) => libs.find((l) => l.id === id)?.name ?? `#${id}`).join(', ')
}

const accessOf = (u: User): Access => ({ ...readerAccess, ...u })

/** The readers there are, and links for new ones (B14.2). */
export function ReadersSection({ me, users, invites, libs, act }: {
  me: User; users: User[]; invites: Invite[]; libs: AdminLibrary[]; act: Act
}) {
  const [editing, setEditing] = useState<number>()
  const [link, setLink] = useState<{ user: number; link: string }>()
  return <section>
    <h2 className="t-section-title">Readers</h2>
    <table className={styles.table}>
      <thead>
        <tr>
          <th>Username</th>
          <th>Role</th>
          <th>Status</th>
          <th>Access</th>
          <th />
        </tr>
      </thead>
      <tbody>
        {users.map((u) => <Fragment key={u.id}>
          <tr>
            <td>{u.username}</td>
            <td>{u.isAdmin ? 'Admin' : 'Reader'}</td>
            <td>{u.disabled ? 'Disabled' : u.invited ? 'Invited' : 'Active'}</td>
            <td>
              {[libraryNames(u.libraryIds, libs), !u.isAdmin && accessText(accessOf(u))].filter(Boolean).join(' · ')}{' '}
              <button className={styles.linkButton} aria-expanded={editing === u.id} aria-label={`Change what ${u.username} can do and see`}
                onClick={() => setEditing(editing === u.id ? undefined : u.id)}>Change</button>
            </td>
            <td className={styles.rowActions}>
              {u.id !== me.id && <>
                <button className={styles.linkButton}
                  onClick={() => act(() => api('PATCH', `/api/admin/users/${u.id}`, { disabled: !u.disabled }))}>
                  {u.disabled ? 'Enable' : 'Disable'}</button>
                {!u.twoFactor && <button className={styles.linkButton} aria-label={`Make an invite link for ${u.username}`}
                  onClick={() => act(async () => {
                    const made = await api<{ invite: string }>('POST', `/api/admin/users/${u.id}/invite`)
                    setLink({ user: u.id, link: made.invite })
                  })}>Invite link</button>}
                <button className={styles.linkButton} onClick={() => {
                  const pw = prompt(`New password for ${u.username} (at least 10 characters):`)
                  if (pw) void act(() => api('POST', `/api/admin/users/${u.id}/password`, { password: pw }), 'Password reset.')
                }}>Reset password</button>
                {u.twoFactor && <button className={styles.linkButton} aria-label={`Turn off two-factor sign-in for ${u.username}`} onClick={() => {
                  if (confirm(`Turn off two-factor sign-in for ${u.username}? Do this only if they asked you to, for example after losing their phone.`)) {
                    void act(() => api('PATCH', `/api/admin/users/${u.id}`, { twoFactor: false }), `${u.username} signs in with only a password now.`)
                  }
                }}>Turn off two-factor</button>}
                <button className={styles.linkButton} onClick={() => {
                  if (confirm(`Delete ${u.username} and their reading history? This can't be undone.`)) {
                    void act(() => api('DELETE', `/api/admin/users/${u.id}`), 'Deleted.')
                  }
                }}>Delete</button>
              </>}
            </td>
          </tr>
          {link?.user === u.id && <tr>
            <td colSpan={5}>
              <p>Send {u.username} this link to choose a password. It works once, for 14 days, and isn’t shown again.</p>
              <InviteLink name={u.username} invite={link.link} />{' '}
              <button type="button" className={styles.linkButton} onClick={() => setLink(undefined)}>Close</button>
            </td>
          </tr>}
          {editing === u.id && <tr>
            <td colSpan={5}>
              <AccessForm user={u} self={u.id === me.id} libs={libs} onCancel={() => setEditing(undefined)}
                onSave={(change) => act(async () => {
                  await api('PATCH', `/api/admin/users/${u.id}`, change)
                  setEditing(undefined)
                }, `Saved what ${u.username} can do and see.`)} />
            </td>
          </tr>}
        </Fragment>)}
      </tbody>
    </table>
    <Invites invites={invites} libs={libs} act={act} />
    <NewUserForm libs={libs} onCreate={(body) => act(() => api('POST', '/api/admin/users', body), `Created ${body.username}.`)} />
  </section>
}

/**
 * What a reader may do and see. `only` is null for all libraries; an empty list means
 * "only" with none ticked yet, which can't be saved.
 */
type Choice = Omit<Access, 'libraryIds'> & { only: number[] | null }
const choiceOf = ({ libraryIds, ...rest }: Access): Choice => ({ ...rest, only: libraryIds.length ? libraryIds : null })
const accessFrom = ({ only, canDownload, canUpload, canEdit, maxAge, hideUnrated }: Choice): Access =>
  ({ libraryIds: only ?? [], canDownload, canUpload, canEdit, maxAge, hideUnrated })

function AccessFields({ libs, value, onChange, admin }: {
  libs: AdminLibrary[]; value: Choice; onChange: (next: Choice) => void
  /** Admins may do everything: only their libraries are asked. */
  admin?: boolean
}) {
  const name = useId()
  const { only } = value
  const set = (change: Partial<Choice>) => onChange({ ...value, ...change })
  const tick = (key: 'canDownload' | 'canUpload' | 'canEdit', label: string) => <label>
    <input type="checkbox" checked={value[key]} onChange={(e) => set({ [key]: e.target.checked })} /> {label}</label>
  const ages = value.maxAge == null || ageLimits.some(([age]) => age === value.maxAge)
    ? ageLimits : [...ageLimits, [value.maxAge, `Up to ${value.maxAge}`] as [number, string]].sort((a, b) => a[0] - b[0])
  return <div className={styles.accessFields}>
    {(libs.length > 1 || only !== null) && <fieldset className={styles.libraryChoice}>
      <legend className="t-label">Libraries</legend>
      <label><input type="radio" name={name} checked={only === null} onChange={() => set({ only: null })} /> All libraries</label>
      <label><input type="radio" name={name} checked={only !== null} onChange={() => set({ only: only ?? [] })} /> Only:</label>
      {libs.map((lib) => <label key={lib.id}>
        <input type="checkbox" disabled={only === null} checked={only?.includes(lib.id) ?? false}
          onChange={(e) => set({ only: e.target.checked ? [...(only ?? []), lib.id] : (only ?? []).filter((id) => id !== lib.id) })} />{' '}
        {lib.name}</label>)}
      {only?.length === 0 && <span className={styles.errorText}>Choose at least one library.</span>}
    </fieldset>}
    {!admin && <>
      <fieldset className={styles.libraryChoice}>
        <legend className="t-label">May</legend>
        {tick('canDownload', 'Download books')}
        {tick('canUpload', 'Add books')}
        {tick('canEdit', 'Edit details and covers')}
      </fieldset>
      {!value.canDownload && <p className={`t-caption ${styles.secondary}`}>
        They can read in the browser and Monterrey Desktop. The mobile app opens only comics without a download.</p>}
      <div className={styles.libraryChoice}>
        <label>Age rating{' '}
          <select className={styles.kindSelect} value={value.maxAge ?? ''} onChange={(e) => set({ maxAge: e.target.value === '' ? null : Number(e.target.value) })}>
            <option value="">No limit</option>
            {ages.map(([age, label]) => <option key={age} value={age}>{label}</option>)}
          </select></label>
        {value.maxAge !== null && <label>Books without a rating{' '}
          <select className={styles.kindSelect} value={value.hideUnrated ? 'hide' : 'show'} onChange={(e) => set({ hideUnrated: e.target.value === 'hide' })}>
            <option value="hide">Hide</option>
            <option value="show">Show</option>
          </select></label>}
      </div>
    </>}
  </div>
}

function AccessForm({ user, self, libs, onSave, onCancel }: {
  user: User; self: boolean; libs: AdminLibrary[]
  onSave: (change: Partial<Access> & { isAdmin?: boolean }) => Promise<void>; onCancel: () => void
}) {
  const [admin, setAdmin] = useState(user.isAdmin)
  // Someone who stops being an admin starts with what a new reader gets.
  const [value, setValue] = useState<Choice>(() => choiceOf(user.isAdmin ? { ...readerAccess, libraryIds: user.libraryIds } : accessOf(user)))
  return <form className={styles.accessForm} aria-label={`What ${user.username} can do and see`} onSubmit={(e) => {
    e.preventDefault()
    const access = accessFrom(value)
    void onSave(admin ? { isAdmin: true, libraryIds: access.libraryIds } : { isAdmin: false, ...access })
  }}>
    {!self && <label className={styles.libraryChoice}><span>
      <input type="checkbox" checked={admin} onChange={(e) => setAdmin(e.target.checked)} /> Admin: may do everything, and change this server</span></label>}
    <AccessFields libs={libs} value={value} onChange={setValue} admin={admin} />
    <div className={styles.rowActions}>
      <button className={styles.secondaryButton} disabled={value.only?.length === 0}>Save</button>
      <button type="button" className={styles.linkButton} onClick={onCancel}>Cancel</button>
    </div>
  </form>
}

const lengths: [number, string][] = [[1, '1 day'], [3, '3 days'], [7, '1 week'], [14, '2 weeks'], [30, '30 days'], [90, '90 days']]

/** Links that make a new reader: the person who gets one chooses their own name and password. */
function Invites({ invites, libs, act }: { invites: Invite[]; libs: AdminLibrary[]; act: Act }) {
  const [open, setOpen] = useState(false)
  const [made, setMade] = useState<Invite>()
  const [note, setNote] = useState('')
  const [days, setDays] = useState(14)
  const [value, setValue] = useState<Choice>(() => choiceOf(readerAccess))
  const until = (v: Invite) => new Date(v.expiresAt * 1000).toLocaleDateString()
  const nameOf = (v: Invite) => v.note || 'someone new'
  return <>
    {invites.length > 0 && <>
      <h3 className="t-label">Open invites</h3>
      <ul className={styles.inviteList}>
        {invites.map((v) => <li key={v.id}>
          <span><strong>{v.note || 'No note'}</strong> · until {until(v)} · {[libraryNames(v.libraryIds, libs), accessText(v)].filter(Boolean).join(' · ')}</span>
          <button type="button" className={styles.linkButton} aria-label={`Withdraw the invite for ${nameOf(v)}`} onClick={() => {
            if (made?.id === v.id) setMade(undefined)
            void act(() => api('DELETE', `/api/admin/invites/${v.id}`), 'Invite withdrawn. Its link no longer works.')
          }}>Withdraw</button>
        </li>)}
      </ul>
    </>}
    {made?.invite && <div className={styles.notice}>
      <p>Send this link to {nameOf(made)}. It works once, until {until(made)}, and isn’t shown again.</p>
      <InviteLink name={nameOf(made)} invite={made.invite} />{' '}
      <button type="button" className={styles.linkButton} onClick={() => setMade(undefined)}>Close</button>
    </div>}
    {!open ? <p><button type="button" className={styles.secondaryButton} onClick={() => setOpen(true)}>Invite someone…</button></p>
      : <form className={styles.accessForm} aria-label="Invite someone" onSubmit={(e) => {
        e.preventDefault()
        void act(async () => {
          setMade(await api<Invite>('POST', '/api/admin/invites', { note, days, ...accessFrom(value) }))
          setOpen(false)
          setNote('')
          setValue(choiceOf(readerAccess))
        })
      }}>
        <p className={`t-body ${styles.secondary}`}>Make a link that lets one person choose a username and password.</p>
        <div className={styles.inlineForm}>
          <input value={note} maxLength={100} placeholder="Who it’s for (only admins see this)" aria-label="Who it’s for" onChange={(e) => setNote(e.target.value)} />
          <label className="t-label">Works for{' '}
            <select className={styles.kindSelect} value={days} onChange={(e) => setDays(Number(e.target.value))}>
              {lengths.map(([n, label]) => <option key={n} value={n}>{label}</option>)}
            </select></label>
        </div>
        <AccessFields libs={libs} value={value} onChange={setValue} />
        <div className={styles.rowActions}>
          <button className={styles.secondaryButton} disabled={value.only?.length === 0}>Make the link</button>
          <button type="button" className={styles.linkButton} onClick={() => setOpen(false)}>Cancel</button>
        </div>
      </form>}
  </>
}

type NewUser = Access & { username: string; password: string; isAdmin: boolean }

function NewUserForm({ libs, onCreate }: { libs: AdminLibrary[]; onCreate: (b: NewUser) => Promise<void> }) {
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [isAdmin, setIsAdmin] = useState(false)
  const [value, setValue] = useState<Choice>(() => choiceOf(readerAccess))
  async function submit(e: FormEvent) {
    e.preventDefault()
    await onCreate({ username, password, isAdmin, ...accessFrom(value) })
    setUsername('')
    setPassword('')
    setIsAdmin(false)
    setValue(choiceOf(readerAccess))
  }
  return <details className={styles.details}>
    <summary className="t-label">Add a reader with a password you choose</summary>
    <form className={styles.accessForm} onSubmit={(e) => { void submit(e) }}>
      <div className={styles.inlineForm}>
        <input placeholder="Username" value={username} onChange={(e) => setUsername(e.target.value)} required aria-label="New username" />
        <input placeholder="Password (10+ characters)" type="password" autoComplete="new-password" minLength={10} value={password}
          onChange={(e) => setPassword(e.target.value)} required aria-label="New password" />
        <label className="t-label">
          <input type="checkbox" checked={isAdmin} onChange={(e) => setIsAdmin(e.target.checked)} /> Admin
        </label>
      </div>
      <AccessFields libs={libs} value={value} onChange={setValue} admin={isAdmin} />
      <div className={styles.rowActions}>
        <button className={styles.secondaryButton} disabled={value.only?.length === 0}>Add reader</button>
      </div>
    </form>
  </details>
}
