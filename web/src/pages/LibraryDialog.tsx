import { useEffect, useId, useLayoutEffect, useRef, useState, type FormEvent } from 'react'
import { api, ApiError, type AdminLibrary, type FolderListing, type LibraryFormat, type LibraryKind } from '../api'
import { scanIntervalLabel, scanIntervals } from './taskText'
import { excludeLines, guessKind, libraryCoverPath, libraryFormats, libraryKinds, overlaps, suggestedName, usualFormats } from './libraryKinds'
import styles from './pages.module.css'

const tabs = ['General', 'Folders', 'Advanced'] as const
type Tab = (typeof tabs)[number]

function message(error: unknown) {
  return error instanceof ApiError || error instanceof Error ? error.message : String(error)
}

/**
 * Adds a library, or changes one, like Kavita's library dialog: its name and kind, its
 * folders in the books folder, and what it lists and where it shows. A library set in
 * MONTERREY_LIBRARIES keeps its name and folders.
 */
export function LibraryDialog({ lib, libs, onClose, onSaved }: {
  /** The library to change; absent to add one. */
  lib?: AdminLibrary
  libs: AdminLibrary[]
  onClose: () => void
  onSaved: (message: string) => void
}) {
  const id = useId()
  const dialog = useRef<HTMLDialogElement>(null)
  const fixed = lib?.source === 'env'
  const [tab, setTab] = useState<Tab>('General')
  const [name, setName] = useState(lib?.name ?? '')
  const [kind, setKind] = useState<LibraryKind>(lib?.kind ?? 'books')
  const [folders, setFolders] = useState<string[]>(lib?.folders ?? [])
  const [formats, setFormats] = useState<LibraryFormat[]>(
    lib?.formats.length ? lib.formats : usualFormats)
  const [exclude, setExclude] = useState((lib?.exclude ?? []).join('\n'))
  const [watch, setWatch] = useState(lib?.watch ?? true)
  const [onHome, setOnHome] = useState(lib?.onHome ?? true)
  const [inSearch, setInSearch] = useState(lib?.inSearch ?? true)
  const [scanInterval, setScanInterval] = useState(lib?.scanInterval ?? -1)
  // A picture chosen as the cover, or null to remove the one it has; sent on Save.
  const [cover, setCover] = useState<File | null>()
  const [preview, setPreview] = useState('')
  const [saving, setSaving] = useState(false)
  const [error, setError] = useState('')
  // A new library's name and kind come from its first folder, unless they were typed.
  const typed = useRef(Boolean(lib))

  useLayoutEffect(() => {
    const element = dialog.current
    if (element && !element.open) element.showModal()
  }, [])

  useEffect(() => () => { if (preview) URL.revokeObjectURL(preview) }, [preview])
  const shownCover = preview || (cover !== null && lib?.coverAt ? libraryCoverPath(lib) : '')
  function chooseCover(file: File | null) {
    setCover(file)
    setPreview(file ? URL.createObjectURL(file) : '')
  }
  /** Sends the cover once the library is saved. The library stands if that fails. */
  async function saveCover(id: number) {
    if (cover === undefined || (cover === null && !lib?.coverAt)) return ''
    try {
      await (cover ? api('PUT', `/api/admin/libraries/${id}/cover`, cover) : api('DELETE', `/api/admin/libraries/${id}/cover`))
      return ''
    } catch (err) {
      return ` Its cover wasn't changed: ${message(err)}.`
    }
  }

  const trimmed = name.trim()
  const taken = libs.some((l) => l.id !== lib?.id && l.name.toLowerCase() === trimmed.toLowerCase())
  const problem = !trimmed ? 'Give the library a name.'
    : taken ? 'A library already has that name.'
      : folders.length === 0 ? 'Choose at least one folder, under Folders.'
        : formats.length === 0 ? 'Choose at least one kind of file, under Advanced.'
          : ''

  // A new library's name and kind follow its folders until they're typed or chosen.
  function changeFolders(next: string[]) {
    setFolders(next)
    if (!typed.current) {
      setName(suggestedName(next))
      setKind(guessKind(next.join(' ')))
    }
  }

  async function submit(e: FormEvent) {
    e.preventDefault()
    if (problem) {
      setError(problem)
      return
    }
    setSaving(true)
    setError('')
    const settings = { kind, formats, exclude: excludeLines(exclude), watch, onHome, inSearch, scanInterval }
    try {
      if (!lib) {
        const added = await api<AdminLibrary>('POST', '/api/admin/libraries', { name: trimmed, folders, ...settings })
        onSaved(`Added ${added.name}. It's being scanned now; its books appear as they're found.${await saveCover(added.id)}`)
        return
      }
      const saved = await api<AdminLibrary>('PATCH', `/api/admin/libraries/${lib.id}`,
        fixed ? settings : { name: trimmed, folders, ...settings })
      const rescan = saved.root !== lib.root || saved.watch !== lib.watch ||
        saved.formats.join() !== lib.formats.join() || saved.exclude.join('\n') !== lib.exclude.join('\n')
      onSaved(`Saved ${saved.name}.${rescan ? ' It is being scanned again.' : ''}${await saveCover(lib.id)}`)
    } catch (err) {
      setError(message(err))
    } finally {
      setSaving(false)
    }
  }

  return <dialog ref={dialog} className={styles.libraryDialog} aria-labelledby={`${id}-title`}
    onCancel={(event) => { event.preventDefault(); onClose() }}>
    <form onSubmit={submit}>
      <header className={styles.libraryDialogHeader}>
        <h2 id={`${id}-title`} className="t-section-title">{lib ? lib.name : 'Add a library'}</h2>
        <button type="button" className={styles.linkButton} aria-label="Close" onClick={onClose}>×</button>
      </header>
      <div role="tablist" aria-label="Library settings" className={styles.libraryTabs} onKeyDown={(event) => {
        const step = event.key === 'ArrowRight' ? 1 : event.key === 'ArrowLeft' ? -1 : 0
        if (!step) return
        event.preventDefault()
        const index = (tabs.indexOf(tab) + step + tabs.length) % tabs.length
        setTab(tabs[index])
        event.currentTarget.querySelectorAll('button')[index]?.focus()
      }}>
        {tabs.map((label) => <button key={label} type="button" role="tab" id={`${id}-${label}`}
          aria-controls={`${id}-panel`} aria-selected={tab === label} tabIndex={tab === label ? 0 : -1}
          onClick={() => setTab(label)}>
          {label}{label === 'Folders' && folders.length > 0 && <span className="t-caption"> {folders.length}</span>}
        </button>)}
      </div>
      <div id={`${id}-panel`} role="tabpanel" aria-labelledby={`${id}-${tab}`} className={styles.libraryPanel}>
        {tab === 'General' && <>
          <label className={styles.field}>
            Name
            <input value={name} required maxLength={64} disabled={fixed} autoFocus={!lib}
              onChange={(e) => { setName(e.target.value); typed.current = true }} />
          </label>
          {fixed && <p className={styles.hint}>This library's name and folders are set in MONTERREY_LIBRARIES.</p>}
          <label className={styles.field}>
            Kind
            <select value={kind} onChange={(e) => { setKind(e.target.value as LibraryKind); typed.current = true }}>
              {libraryKinds.map((k) => <option key={k.value} value={k.value}>{k.label}</option>)}
            </select>
          </label>
          <p className={styles.hint}>{libraryKinds.find((k) => k.value === kind)?.hint}</p>
          <div className={styles.libraryCoverChoice}>
            {shownCover && <img className={styles.libraryCoverNow} src={shownCover} alt="The library's cover" />}
            <label className={styles.field}>
              Cover
              <input type="file" accept="image/jpeg,image/png,image/webp,image/gif"
                onChange={(e) => { const file = e.target.files?.[0]; if (file) chooseCover(file) }} />
            </label>
            {shownCover && <button type="button" className={styles.linkButton} onClick={() => chooseCover(null)}>Remove cover</button>}
          </div>
          <p className={styles.hint}>Optional. It's shown beside the library's name where readers choose one.</p>
        </>}
        {tab === 'Folders' && <>
          <p className={styles.hint}>
            A library can have several folders, such as one per drive. Books in all of them are listed together.
          </p>
          <ul className={styles.chosenFolders} aria-label="Folders in this library">
            {folders.map((path) => <li key={path}>
              <span className={styles.mono}>{path}</span>
              {!fixed && <button type="button" className={styles.linkButton} aria-label={`Remove ${path}`}
                onClick={() => changeFolders(folders.filter((f) => f !== path))}>Remove</button>}
            </li>)}
            {folders.length === 0 && <li className={styles.hint}>No folders yet. Open one below and add it.</li>}
          </ul>
          {!fixed && <FolderPicker chosen={folders} self={lib?.name} onAdd={(path) => changeFolders([...folders, path])} />}
        </>}
        {tab === 'Advanced' && <>
          <fieldset className={styles.libraryChoice}>
            <legend className="t-label">Files to list</legend>
            {libraryFormats.map((f) => <label key={f.value}>
              <input type="checkbox" checked={formats.includes(f.value)} onChange={(e) => setFormats((current) =>
                e.target.checked ? [...current, f.value] : current.filter((v) => v !== f.value))} /> {f.label}
            </label>)}
            {kind === 'books' && formats.includes('images') && <p className={styles.hint}>
              Folders of images are read as comics in Comics and Manga libraries only.</p>}
          </fieldset>
          <label className={styles.field}>
            Exclude
            <textarea className={styles.excludeInput} value={exclude} rows={4} spellCheck={false}
              placeholder={'Extras\n*.tmp.cbz\nMarvel/Previews/*'} onChange={(e) => setExclude(e.target.value)} />
          </label>
          <p className={styles.hint}>
            One pattern a line, case ignored. A name skips any folder or file called that; a pattern with a / matches
            the path from the library folder. * matches any characters, and **/ at the start matches at any depth.
          </p>
          <label className={styles.field}>
            Scan for changes
            <select value={scanInterval} onChange={(e) => setScanInterval(Number(e.target.value))}>
              {scanIntervals(scanInterval).map((s) => <option key={s} value={s}>{scanIntervalLabel(s)}</option>)}
            </select>
          </label>
          <p className={styles.hint}>
            A scheduled scan finds changes that watching misses, as on network drives.
          </p>
          <fieldset className={styles.libraryOptions}>
            <legend className="t-label">Options</legend>
            <label><input type="checkbox" checked={watch} onChange={(e) => setWatch(e.target.checked)} /> Watch the
              folders for changes</label>
            <label><input type="checkbox" checked={onHome} onChange={(e) => setOnHome(e.target.checked)} /> Show its
              books on Home</label>
            <label><input type="checkbox" checked={inSearch} onChange={(e) => setInSearch(e.target.checked)} /> Include
              it when searching every library</label>
          </fieldset>
        </>}
      </div>
      <footer className={styles.libraryDialogFooter}>
        {error ? <p className={styles.errorText} role="alert">{error}</p> : <span className={styles.hint}>{problem}</span>}
        <span className={styles.rowActions}>
          <button type="button" className={styles.secondaryButton} onClick={onClose}>Cancel</button>
          <button className={styles.primaryButton} disabled={saving}>
            {saving ? 'Saving…' : lib ? 'Save' : 'Add library'}
          </button>
        </span>
      </footer>
    </form>
  </dialog>
}

/** Browse the books folder and add the open folder to the library. */
function FolderPicker({ chosen, self, onAdd }: {
  chosen: string[]
  /** The library being changed, whose own folders can be added back. */
  self?: string
  onAdd: (path: string) => void
}) {
  const [listing, setListing] = useState<FolderListing>()
  const [path, setPath] = useState<string>()
  const [error, setError] = useState('')

  useEffect(() => {
    const request = new AbortController()
    const query = path ? `?path=${encodeURIComponent(path)}` : ''
    api<FolderListing>('GET', `/api/admin/folders${query}`, undefined, { signal: request.signal })
      .then((found) => {
        setListing(found)
        setError('')
      })
      .catch((e) => !request.signal.aborted && setError(message(e)))
    return () => request.abort()
  }, [path])

  if (error) return <p className={styles.errorText} role="alert">{error}</p>
  if (!listing) return <p className={styles.hint} role="status">Loading the books folder…</p>
  const at = listing.path
  const other = (library?: string) => (library && library !== self ? library : '')
  const holds = chosen.find((c) => overlaps(c, at))
  const blocked = other(listing.library) ? `This folder is in the ${listing.library} library, or holds it.`
    : holds === at ? 'This folder is in the library.'
      : holds ? `This folder overlaps ${holds}, which is in the library.`
        : ''
  const crumbs = breadcrumbs(listing.root, at)
  return <div className={styles.addLibrary}>
    <nav className={styles.folderCrumbs} aria-label="Folder">
      {crumbs.map((c, i) => <span key={c.path}>
        {i > 0 && <span aria-hidden="true"> / </span>}
        {c.path === at ? <strong aria-current="location">{c.name}</strong>
          : <button type="button" className={styles.linkButton} onClick={() => setPath(c.path)}>{c.name}</button>}
      </span>)}
    </nav>
    <ul className={styles.folderList}>
      {listing.folders.map((f) => <li key={f.path}>
        <button type="button" className={styles.folderButton} onClick={() => setPath(f.path)}>
          <span className={styles.folderName}>{f.name}</span>
          <span className="t-caption">
            {[
              f.books && `${f.books.toLocaleString()} book${f.books === 1 ? '' : 's'}`,
              f.folders && `${f.folders.toLocaleString()} folder${f.folders === 1 ? '' : 's'}`,
              chosen.includes(f.path) ? 'in this library' : f.library && `in ${f.library}`,
            ].filter(Boolean).join(' · ') || 'Empty'}
          </span>
        </button>
      </li>)}
      {listing.folders.length === 0 && <li className={styles.hint}>
        {listing.books ? `No folders in here, and ${listing.books.toLocaleString()} book${listing.books === 1 ? '' : 's'}.`
          : 'No folders or books in here.'}
      </li>}
      {listing.more && <li className={styles.hint}>Only the first 1,000 folders are listed.</li>}
    </ul>
    {at === listing.root && listing.folders.length === 0 && listing.books === 0 && <p className={styles.hint}>
      The books folder, <span className={styles.mono}>{listing.root}</span>, is empty. Mount the folder that holds
      your books there, then come back.
    </p>}
    <div className={styles.folderPickerActions}>
      <button type="button" className={styles.secondaryButton} disabled={Boolean(blocked)} onClick={() => onAdd(at)}>
        {at === listing.root ? 'Add the whole books folder' : `Add ${at.split('/').pop()}`}
      </button>
      {blocked && <span className={styles.hint}>{blocked}</span>}
    </div>
  </div>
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
