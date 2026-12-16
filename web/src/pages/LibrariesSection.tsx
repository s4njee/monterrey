import { useEffect, useRef, useState, type FormEvent } from 'react'
import { api, ApiError, type AdminLibrary, type FolderListing, type LibraryKind, type ScanProgress } from '../api'
import { guessKind, libraryKinds } from './libraryKinds'
import styles from './pages.module.css'

const when = (unix?: number) => (unix ? new Date(unix * 1000).toLocaleString() : '—')

/** "Scanning: 12,000 found", then "Scanning: read 300 of 23,000". */
function scanning(p: ScanProgress) {
  return p.phase === 'finding'
    ? `Scanning: ${p.found.toLocaleString()} found`
    : `Scanning: read ${p.read.toLocaleString()} of ${p.total.toLocaleString()}`
}

function message(error: unknown) {
  return error instanceof ApiError || error instanceof Error ? error.message : String(error)
}

/**
 * Admin's libraries (SRV-2): add from a folder in the books folder, rename, change kind,
 * rescan and remove. Libraries set in MONTERREY_LIBRARIES can only change kind.
 */
export function LibrariesSection({ libs, act, reload }: {
  libs: AdminLibrary[]
  act: (fn: () => Promise<unknown>, ok?: string) => Promise<void>
  reload: () => void
}) {
  const [adding, setAdding] = useState(false)
  const empty = libs.length === 0

  function rescan(lib?: AdminLibrary) {
    void act(async () => {
      await api('POST', '/api/admin/scan', lib ? { libraryId: lib.id } : {})
      setTimeout(reload, 1500)
    }, lib ? `Rescanning ${lib.name}.` : 'Rescan started.')
  }

  function rename(lib: AdminLibrary) {
    const name = prompt(`New name for ${lib.name}:`, lib.name)?.trim()
    if (name && name !== lib.name) void act(() => api('PATCH', `/api/admin/libraries/${lib.id}`, { name }), `Renamed to ${name}.`)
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
          {!adding && !empty && (
            <button className={styles.secondaryButton} onClick={() => setAdding(true)}>Add library</button>
          )}
        </span>
      </div>
      {empty ? (
        <>
          <p className={styles.hint}>
            Pick the folders that hold your books. Each folder becomes a library that you can give to some readers or
            all of them.
          </p>
          <AddLibrary libs={libs} onCancel={undefined} onAdded={(text) => { void act(async () => {}, text) }} />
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
                    {l.name}
                    {l.source === 'env' && <div className="t-caption">Set by the environment</div>}
                  </td>
                  <td className={styles.mono}>{l.root}</td>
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
                    {l.source === 'web' && (
                      <>
                        <button className={styles.linkButton} onClick={() => rename(l)} aria-label={`Rename ${l.name}`}>Rename</button>
                        <button className={styles.linkButton} onClick={() => remove(l)} aria-label={`Remove ${l.name}`}>Remove</button>
                      </>
                    )}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
          {adding && (
            <AddLibrary libs={libs} onCancel={() => setAdding(false)} onAdded={(text) => {
              setAdding(false)
              void act(async () => {}, text)
            }} />
          )}
        </>
      )}
    </section>
  )
}

/** Pick a folder in the books folder, then name the library and choose its kind. */
function AddLibrary({ libs, onCancel, onAdded }: {
  libs: AdminLibrary[]
  onCancel?: () => void
  onAdded: (message: string) => void
}) {
  const [listing, setListing] = useState<FolderListing>()
  const [path, setPath] = useState<string>()
  const [error, setError] = useState('')
  const [name, setName] = useState('')
  const [kind, setKind] = useState<LibraryKind>('books')
  const [saving, setSaving] = useState(false)
  const at = listing?.path

  // A folder's name and kind are suggested when it's opened, unless they were typed.
  const typed = useRef(false)
  useEffect(() => {
    const request = new AbortController()
    const query = path ? `?path=${encodeURIComponent(path)}` : ''
    api<FolderListing>('GET', `/api/admin/folders${query}`, undefined, { signal: request.signal })
      .then((found) => {
        setListing(found)
        setError('')
        if (!typed.current) {
          setName(found.path === found.root ? '' : found.path.split('/').pop() ?? '')
          setKind(guessKind(found.path.slice(found.root.length)))
        }
      })
      .catch((e) => !request.signal.aborted && setError(message(e)))
    return () => request.abort()
  }, [path])

  const taken = libs.some((l) => l.name.toLowerCase() === name.trim().toLowerCase())
  const blocked = listing?.library ? `This folder is in the ${listing.library} library, or holds it.` : ''

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (!listing) return
    setSaving(true)
    setError('')
    try {
      const lib = await api<AdminLibrary>('POST', '/api/admin/libraries', { name: name.trim(), path: listing.path, kind })
      onAdded(`Added ${lib.name}. It's being scanned now; its books appear as they're found.`)
    } catch (err) {
      setError(message(err))
    } finally {
      setSaving(false)
    }
  }

  const crumbs = listing ? breadcrumbs(listing.root, listing.path) : []
  return (
    <form className={styles.addLibrary} onSubmit={submit} aria-label="Add a library">
      <nav className={styles.folderCrumbs} aria-label="Folder">
        {crumbs.map((c, i) => (
          <span key={c.path}>
            {i > 0 && <span aria-hidden="true"> / </span>}
            {c.path === at ? (
              <strong aria-current="location">{c.name}</strong>
            ) : (
              <button type="button" className={styles.linkButton} onClick={() => setPath(c.path)}>{c.name}</button>
            )}
          </span>
        ))}
      </nav>
      {listing && (
        <ul className={styles.folderList}>
          {listing.folders.map((f) => (
            <li key={f.path}>
              <button type="button" className={styles.folderButton} onClick={() => setPath(f.path)}>
                <span className={styles.folderName}>{f.name}</span>
                <span className="t-caption">
                  {[
                    f.books && `${f.books.toLocaleString()} book${f.books === 1 ? '' : 's'}`,
                    f.folders && `${f.folders.toLocaleString()} folder${f.folders === 1 ? '' : 's'}`,
                    f.library && `in ${f.library}`,
                  ].filter(Boolean).join(' · ') || 'Empty'}
                </span>
              </button>
            </li>
          ))}
          {listing.folders.length === 0 && (
            <li className={styles.hint}>
              {listing.books ? `No folders in here, and ${listing.books.toLocaleString()} book${listing.books === 1 ? '' : 's'}.` : 'No folders or books in here.'}
            </li>
          )}
          {listing.more && <li className={styles.hint}>Only the first 1,000 folders are listed.</li>}
        </ul>
      )}
      {listing && listing.path === listing.root && listing.folders.length === 0 && listing.books === 0 && (
        <p className={styles.hint}>
          The books folder, <span className={styles.mono}>{listing.root}</span>, is empty. Mount the folder that
          holds your books there, then come back.
        </p>
      )}
      {listing && (
        <div className={styles.inlineForm}>
          <input value={name} onChange={(e) => { setName(e.target.value); typed.current = true }} required maxLength={64}
            placeholder="Library name" aria-label="Library name" />
          <select className={styles.kindSelect} value={kind} aria-label="Kind of library"
            onChange={(e) => { setKind(e.target.value as LibraryKind); typed.current = true }}>
            {libraryKinds.map((k) => <option key={k.value} value={k.value}>{k.label}</option>)}
          </select>
          <button className={styles.primaryButton} disabled={saving || Boolean(blocked) || taken || !name.trim()}>
            {saving ? 'Adding…' : `Add ${listing.path === listing.root ? 'the whole books folder' : 'this folder'}`}
          </button>
          {onCancel && <button type="button" className={styles.secondaryButton} onClick={onCancel}>Cancel</button>}
        </div>
      )}
      <p className={styles.hint}>
        {blocked || (taken ? 'A library already has that name.' : libraryKinds.find((k) => k.value === kind)?.hint)}
      </p>
      {error && <p className={styles.errorText} role="alert">{error}</p>}
    </form>
  )
}

function breadcrumbs(root: string, path: string) {
  const out = [{ name: 'Books folder', path: root }]
  if (path === root) return out
  let at = root
  for (const part of path.slice(root.length).split('/').filter(Boolean)) {
    at = `${at === '/' ? '' : at}/${part}`
    out.push({ name: part, path: at })
  }
  return out
}
