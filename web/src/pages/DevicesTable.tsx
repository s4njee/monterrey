// The account's devices, browsers and catalog tokens, each with Rename and Sign out (Account
// page, and the desktop's Server page). The one in use can't be signed out from here.
import { useState, type FormEvent } from 'react'
import type { Device } from '../api'
import styles from './pages.module.css'

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')
/** The server's limit, in bytes. */
const longestName = 64

const tokenKind = (scope: Device['scope']) =>
  scope && { opds: 'Catalog token', read: 'Script token, read only', write: 'Script token, read and write' }[scope]

export function DevicesTable({ devices, here, onRename, onSignOut }: {
  devices: Device[]
  /** What the current one is called: "this browser", "this computer". */
  here: string
  /** Whether it was renamed; the caller shows why not. */
  onRename: (device: Device, name: string) => Promise<boolean>
  onSignOut: (device: Device) => void
}) {
  const [editing, setEditing] = useState<number>()
  return (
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
        {devices.map((d) => {
          const name = d.name || 'Unnamed'
          return <tr key={d.id}>
            <td>
              {editing === d.id
                ? <DeviceName name={d.name} onCancel={() => setEditing(undefined)} onSave={async (next) => {
                  if (next === d.name || await onRename(d, next)) setEditing(undefined)
                }} />
                : <>{name} {d.current && <span className={styles.badge}>{here}</span>}</>}
            </td>
            <td>{tokenKind(d.scope) ?? (d.kind === 'device' ? `App (${d.platform || 'unknown'})` : 'Web session')}</td>
            <td>{when(d.lastUsedAt)}</td>
            <td className={styles.rowActions}>
              {editing !== d.id && <button type="button" className={styles.linkButton} aria-label={`Rename ${name}`}
                onClick={() => setEditing(d.id)}>Rename</button>}
              {!d.current && (
                <button type="button" className={styles.linkButton} onClick={() => onSignOut(d)}>
                  {d.scope ? 'Revoke' : 'Sign out'}
                </button>
              )}
            </td>
          </tr>
        })}
      </tbody>
    </table>
  )
}

function DeviceName({ name, onSave, onCancel }: {
  name: string
  onSave: (name: string) => Promise<void>
  onCancel: () => void
}) {
  const [text, setText] = useState(name)
  const [saving, setSaving] = useState(false)
  const next = text.trim()
  const fits = next !== '' && new TextEncoder().encode(next).length <= longestName

  async function save(event: FormEvent) {
    event.preventDefault()
    setSaving(true)
    await onSave(next)
    setSaving(false)
  }

  return <form className={styles.deviceName} onSubmit={(event) => { void save(event) }}
    onKeyDown={(event) => { if (event.key === 'Escape') onCancel() }}>
    <input aria-label="Device name" autoFocus maxLength={longestName} value={text} onFocus={(event) => event.target.select()}
      onChange={(event) => setText(event.target.value)} />
    <button className={styles.linkButton} disabled={!fits || saving}>Save</button>
    <button type="button" className={styles.linkButton} onClick={onCancel}>Cancel</button>
  </form>
}
