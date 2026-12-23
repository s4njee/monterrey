// The account's devices, browsers and catalog tokens, each with Sign out (Account page,
// and the desktop's Server page). The one in use can't be signed out from here.
import type { Device } from '../api'
import styles from './pages.module.css'

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')

const tokenKind = (scope: Device['scope']) =>
  scope && { opds: 'Catalog token', read: 'Script token, read only', write: 'Script token, read and write' }[scope]

export function DevicesTable({ devices, here, onSignOut }: {
  devices: Device[]
  /** What the current one is called: "this browser", "this computer". */
  here: string
  onSignOut: (device: Device) => void
}) {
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
        {devices.map((d) => (
          <tr key={d.id}>
            <td>
              {d.name || 'Unnamed'} {d.current && <span className={styles.badge}>{here}</span>}
            </td>
            <td>{tokenKind(d.scope) ?? (d.kind === 'device' ? `App (${d.platform || 'unknown'})` : 'Web session')}</td>
            <td>{when(d.lastUsedAt)}</td>
            <td className={styles.rowActions}>
              {!d.current && (
                <button className={styles.linkButton} onClick={() => onSignOut(d)}>
                  {d.scope ? 'Revoke' : 'Sign out'}
                </button>
              )}
            </td>
          </tr>
        ))}
      </tbody>
    </table>
  )
}
