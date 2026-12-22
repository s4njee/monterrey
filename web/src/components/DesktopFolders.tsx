import { useState } from 'react'
import { folderHref, libraryChanged, removeLibraryFolder, rescanFolder, setFolderKind, type FolderScan, type LocalFolder } from '../platform'
import type { LibraryKind } from '../api'
import buttons from '../pages/pages.module.css'
import styles from './desktopFolders.module.css'

type Notice = { message: string; error?: boolean; failures?: FolderScan['failed'] }

export function DesktopFolders({ folders, current, onNavigate }: {
  folders?: LocalFolder[]
  current: string
  onNavigate: (folder: string) => void
}) {
  const [busy, setBusy] = useState<{ id: string; action: 'scan' | 'remove' }>()
  const [notice, setNotice] = useState<Notice>()
  if (!folders?.length && !notice) return null

  async function run(folder: LocalFolder, action: 'scan' | 'remove') {
    setBusy({ id: folder.id, action })
    setNotice(undefined)
    try {
      if (action === 'remove') {
        await removeLibraryFolder(folder.id)
        setNotice({ message: `${folder.name} was removed from the library. Source files and reading history were kept.` })
        if (location.pathname === '/' && new URLSearchParams(location.search).get('folder') === folder.id) onNavigate('')
      } else {
        const { folders: reports } = await rescanFolder(folder.id)
        const scan = reports.find(report => report.id === folder.id)
        if (!scan) throw new Error('The rescan did not return a result.')
        if (!scan.available) {
          setNotice({
            message: `${folder.name} is unavailable. ${scan.unavailableReason ?? 'Reconnect the drive and rescan.'}`,
            error: true, failures: scan.failed,
          })
        } else {
          const skipped = scan.failed.length ? ` · ${scan.failed.length} couldn’t be checked` : ''
          setNotice({ message: `${folder.name} · ${scan.added} added · ${scan.updated} checked · ${scan.removed} removed${skipped}`,
            failures: scan.failed })
        }
      }
    } catch (e) {
      setNotice({ message: (e as Error).message, error: true })
    } finally {
      setBusy(undefined)
      libraryChanged()
    }
  }

  return <section className={styles.section} aria-labelledby="desktop-folders-heading">
    <h2 className="t-section-title" id="desktop-folders-heading">Library folders</h2>
    {folders && folders.length > 0 && <ul className={styles.list}>
      {folders.map(folder => <li key={folder.id}>
        <div>
          <a href={folderHref(folder.id)} dir="auto" title={folder.path} aria-current={folder.id === current ? 'page' : undefined}
            onClick={e => {
              if (e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return
              e.preventDefault()
              onNavigate(folder.id)
            }}>{folder.name}</a>
          <p>{folder.books} {folder.books === 1 ? 'book' : 'books'}
            {!folder.available && <strong className={styles.unavailable}> · Unavailable</strong>}
          </p>
          {!folder.available && <p>{folder.unavailableReason ?? 'Reconnect the source drive and rescan.'}</p>}
        </div>
        <div className={styles.actions}>
          <select className={buttons.secondaryButton} aria-label={`What ${folder.name} holds`} title="Decides how its files group into series"
            disabled={Boolean(busy)} value={folder.kind ?? 'books'} onChange={(e) => {
              setNotice(undefined)
              setFolderKind(folder.id, e.target.value as LibraryKind).catch((error: Error) => setNotice({ message: error.message, error: true })).finally(libraryChanged)
            }}>
            <option value="books">Books</option><option value="comics">Comics</option><option value="manga">Manga</option>
          </select>
          <button type="button" className={buttons.secondaryButton} aria-label={`Rescan ${folder.name}`} disabled={Boolean(busy)}
            onClick={() => { void run(folder, 'scan') }}>{busy?.id === folder.id && busy.action === 'scan' ? 'Scanning…' : 'Rescan'}</button>
          <button type="button" className={buttons.secondaryButton} aria-label={`Remove ${folder.name} from library`}
            title="Remove from the library without deleting files" disabled={Boolean(busy)}
            onClick={() => { void run(folder, 'remove') }}>{busy?.id === folder.id && busy.action === 'remove' ? 'Removing…' : 'Remove'}</button>
        </div>
      </li>)}
    </ul>}
    {notice && <p role={notice.error ? 'alert' : 'status'} className={notice.error ? buttons.error : undefined}>{notice.message}</p>}
    {notice?.failures?.length ? <details>
      <summary>Scan details</summary>
      <ul>{notice.failures.map(({ path, error }, index) => <li key={`${path}-${index}`} className={styles.failure}>{path} — {error}</li>)}</ul>
    </details> : null}
  </section>
}
