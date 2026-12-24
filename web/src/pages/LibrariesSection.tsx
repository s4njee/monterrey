import { useState } from 'react'
import { api, type AdminLibrary, type LibraryKind, type ScanProgress } from '../api'
import { LibraryDialog } from './LibraryDialog'
import { libraryCoverPath, libraryKinds, settingsSummary } from './libraryKinds'
import styles from './pages.module.css'

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')

/** "Scanning: 12,000 found", then "Scanning: listed 300 of 23,000" and "Scanning: read 300 of 23,000". */
function scanning(p: ScanProgress) {
  return p.phase === 'finding'
    ? `Scanning: ${p.found.toLocaleString()} found`
    : `Scanning: ${p.phase === 'listing' ? 'listed' : 'read'} ${p.read.toLocaleString()} of ${p.total.toLocaleString()}`
}

/**
 * Admin's libraries (SRV-2), set up like Kavita's: each has a name, a kind, one or more
 * folders in the books folder, and settings, changed in LibraryDialog; and can be
 * rescanned and removed. Libraries set in MONTERREY_LIBRARIES keep their name and folders.
 */
export function LibrariesSection({ libs, act, reload }: {
  libs: AdminLibrary[]
  act: (fn: () => Promise<unknown>, ok?: string) => Promise<void>
  reload: () => void
}) {
  // The dialog: 'new' to add a library, or the library being changed.
  const [editing, setEditing] = useState<AdminLibrary | 'new'>()
  const empty = libs.length === 0

  function rescan(lib?: AdminLibrary) {
    void act(async () => {
      await api('POST', '/api/admin/scan', lib ? { libraryId: lib.id } : {})
      setTimeout(reload, 1500)
    }, lib ? `Rescanning ${lib.name}.` : 'Rescan started.')
  }

  function remove(lib: AdminLibrary) {
    if (!confirm(`Remove ${lib.name}? Its books leave everyone's library, but no files are deleted, and adding the same folder again brings back everyone's reading history.`)) return
    void act(() => api('DELETE', `/api/admin/libraries/${lib.id}`), `Removed ${lib.name}.`)
  }

  return (
    <section>
      <div className={styles.sectionHeader}>
        <h2 className="t-section-title">Libraries</h2>
        <span className={styles.rowActions}>
          {!empty && <button className={styles.secondaryButton} onClick={() => rescan()}>Rescan all</button>}
          {!empty && <button className={styles.secondaryButton} onClick={() => setEditing('new')}>Add library</button>}
        </span>
      </div>
      {empty ? (
        <>
          <p className={styles.hint}>
            Make a library for each kind of book you keep, such as novels, comics and manga. A library can have several
            folders, and you can give it to some readers or all of them.
          </p>
          <button className={styles.primaryButton} onClick={() => setEditing('new')}>Add a library</button>
        </>
      ) : (
        <>
          <table className={`${styles.table} ${styles.librariesTable}`}>
            <thead>
              <tr>
                <th>Name</th>
                <th>Folders</th>
                <th>Kind</th>
                <th>Books</th>
                <th>Missing</th>
                <th>Unreadable</th>
                <th>Last scan</th>
                <th />
              </tr>
            </thead>
            <tbody>
              {libs.map((l) => (
                <tr key={l.id}>
                  <td>
                    {l.coverAt && <img className={styles.libraryCover} src={libraryCoverPath(l)} alt="" />}
                    {l.name}
                    {l.source === 'env' && <div className="t-caption">Set by the environment</div>}
                    {settingsSummary(l) && <div className="t-caption">{settingsSummary(l)}</div>}
                  </td>
                  <td className={styles.mono}>
                    {l.folders.map((f) => <div key={f}>{f}</div>)}
                  </td>
                  <td>
                    <select
                      className={styles.kindSelect}
                      value={l.kind}
                      aria-label={`Kind of library for ${l.name}`}
                      title={libraryKinds.find((k) => k.value === l.kind)?.hint}
                      onChange={(e) => {
                        const kind = e.target.value as LibraryKind
                        void act(() => api('PATCH', `/api/admin/libraries/${l.id}`, { kind }),
                          `${l.name} is now a ${libraryKinds.find((k) => k.value === kind)?.label} library.`)
                      }}
                    >
                      {libraryKinds.map((k) => <option key={k.value} value={k.value}>{k.label}</option>)}
                    </select>
                  </td>
                  <td>
                    {l.books}
                    {l.duplicates > 0 && <div className="t-caption">{l.duplicates} copies listed once</div>}
                  </td>
                  <td>{l.missing}</td>
                  <td>{l.errors}</td>
                  <td>
                    {l.scan ? (
                      <span role="status">{scanning(l.scan)}</span>
                    ) : l.scanError ? (
                      <span className={styles.errorText}>{l.scanError}</span>
                    ) : (
                      when(l.scanFinishedAt)
                    )}
                  </td>
                  <td className={styles.rowActions}>
                    <button className={styles.linkButton} disabled={Boolean(l.scan)} onClick={() => rescan(l)}
                      aria-label={`Rescan ${l.name}`}>Rescan</button>
                    <button className={styles.linkButton} onClick={() => setEditing(l)} aria-label={`Edit ${l.name}`}>Edit</button>
                    {l.source === 'web' && (
                      <button className={styles.linkButton} onClick={() => remove(l)} aria-label={`Remove ${l.name}`}>Remove</button>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        </>
      )}
      {editing && (
        <LibraryDialog lib={editing === 'new' ? undefined : editing} libs={libs} onClose={() => setEditing(undefined)}
          onSaved={(text) => {
            setEditing(undefined)
            void act(async () => {}, text)
          }} />
      )}
    </section>
  )
}
