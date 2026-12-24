import { useEffect, useRef, useState } from 'react'
import { api } from '../api'
import { startTextSearch } from '../textSearch'
import { formatBytes } from '../pages/uploadFormat'
import styles from './desktopSettings.module.css'

type Item = { id: string; path: string; bytes: number; cache?: boolean }
type Storage = { data: string; cache: string; items: Item[]; cacheLimit: number; downloadLimit: number }
const endpoint = '/api/local/storage'

type Part = { name: string; backup: boolean; what: string; clear?: string }
/** What each part is, and whether Export backup includes it. Those with `clear` can be cleared. */
const parts: Record<string, Part> = {
  library: { name: 'Library and reading records', backup: true,
    what: 'The list of your books, places, shelves, bookmarks and reading settings. For books that are also on your server, places, shelves and bookmarks sync. The server sign-in and window sizes are here too, and stay out of backups.' },
  notes: { name: 'Quotes, notes and words', backup: true,
    what: 'Quotes and notes sync for books that are also on your server. Words you look up stay on this computer.' },
  text: { name: 'Search inside books', backup: false,
    what: 'The words of the EPUBs and PDFs on this computer, so a library search can find them.',
    clear: 'The words go, and library searches look at titles, authors and series only. Your books, places and notes stay. If you turn it on again, Monterrey reads the books again.' },
  covers: { name: 'Covers of your books', backup: true, what: 'Small copies, with any cover you chose yourself.' },
  books: { name: 'Books you downloaded', backup: false,
    what: 'From Project Gutenberg, catalogs, free comics and news feeds. Copy this folder yourself to keep them safe.' },
  downloads: { name: 'Books from your server', backup: false, what: 'Kept for reading offline. The server has the originals.' },
  originals: { name: 'Originals of files you changed', backup: false,
    what: 'Kept when you write edited details into a book’s file, so you can put them back.',
    clear: 'The originals go, and the changed files can’t be put back as they were. The books in your folders stay.' },
  converted: { name: 'Converted books', backup: false,
    what: 'EPUBs made of your MOBI, AZW3 and FB2 files, which stay as they are. Each goes when its book leaves the library.' },
  reading: { name: 'Fonts and dictionaries', backup: false, what: 'The ones you added.' },
  other: { name: 'Everything else', backup: false,
    what: 'Appearance and typography, the AI Upscale engine if you added it, and the log.' },
  pages: { name: 'Comic pages', backup: false, what: 'Pages unpacked or scaled for reading.',
    clear: 'The unpacked and scaled pages of comics go. Your comics, places and notes stay. The next time you open a comic, its first pages take longer.' },
  'web-covers': { name: 'Covers from the web and your server', backup: false, what: 'Covers of books that aren’t on this computer.',
    clear: 'Covers of server books, Project Gutenberg, manga and catalogs go. They load again when you’re online. Your own books’ covers stay.' },
  'gutenberg-catalog': { name: 'Project Gutenberg’s catalog', backup: false, what: 'The list that title search uses.',
    clear: 'The list of titles goes. Searching Project Gutenberg downloads it again. Books you downloaded stay.' },
}

/** Where Monterrey Desktop keeps things, how much room they take, and what can be cleared (B17.3). */
export function StorageOverview() {
  const [storage, setStorage] = useState<Storage>()
  const [asking, setAsking] = useState<string>()
  const [busy, setBusy] = useState(false)
  const [message, setMessage] = useState('')
  const [error, setError] = useState('')
  const heading = useRef<HTMLHeadingElement>(null)

  useEffect(() => {
    const request = new AbortController()
    api<Storage>('GET', endpoint, undefined, { signal: request.signal }).then(setStorage)
      .catch((e: Error) => { if (!request.signal.aborted) setError(e.message) })
    return () => request.abort()
  }, [])

  async function clear({ id, bytes }: Item) {
    setBusy(true)
    setError('')
    setMessage('')
    try {
      setStorage(await api<Storage>('DELETE', `${endpoint}/${id}`))
      setMessage(`Cleared ${formatBytes(bytes)}.`)
    } catch (e) { setError((e as Error).message) } finally {
      setBusy(false)
      setAsking(undefined)
      heading.current?.focus()
    }
  }

  async function turnOn() {
    setBusy(true)
    setError('')
    try {
      await startTextSearch()
      setStorage(await api<Storage>('GET', endpoint))
      setMessage('Your books are being read in the background. Search the library to see how far it is.')
    } catch (e) { setError((e as Error).message) } finally {
      setBusy(false)
      heading.current?.focus()
    }
  }

  const row = (item: Item) => {
    const part = parts[item.id]
    return part && <li key={item.id}>
      <div className={styles.storageLine}><strong>{part.name}</strong><span>{formatBytes(item.bytes)}</span></div>
      <p>{part.what}{item.id === 'downloads' && ` ${storage?.downloadLimit
        ? `They may take up to ${formatBytes(storage.downloadLimit)}.` : 'There’s no limit; you can set one on the Server page.'}`}</p>
      {!item.cache && <p>{part.backup ? 'Included in backups.' : 'Not in backups.'}</p>}
      <p className={styles.path}>{item.path}</p>
      {item.id === 'text' && item.bytes === 0 ? <button type="button" className={styles.button} disabled={busy} data-setting="text-search"
        onClick={() => void turnOn()}>Turn on</button> : part.clear && (asking === item.id
        ? <div role="group" aria-label={item.id === 'text' ? 'Delete the search index' : `Clear ${part.name}`}>
          <p role="alert">{part.clear}</p>
          <button type="button" className={styles.button} disabled={busy} onClick={() => void clear(item)}>{item.id === 'text' ? 'Delete' : 'Clear'} {formatBytes(item.bytes)}</button>
          {' '}<button type="button" className={styles.button} disabled={busy} onClick={() => setAsking(undefined)}>Keep</button>
        </div>
        : <button type="button" className={styles.button} disabled={busy || item.bytes === 0}
          data-setting={item.id === 'text' ? 'text-search' : undefined}
          aria-label={item.id === 'text' ? 'Delete the search index…' : `Clear ${part.name}…`}
          onClick={() => { setMessage(''); setAsking(item.id) }}>{item.id === 'text' ? 'Delete…' : 'Clear…'}</button>)}
    </li>
  }

  return <section>
    <h4 ref={heading} tabIndex={-1} data-setting="storage">What’s kept on this computer</h4>
    {message && <p role="status">{message}</p>}
    {error && <p role="alert">{error}</p>}
    {!storage && !error && <p role="status">Measuring…</p>}
    {storage && <>
      <p>The books in your own folders stay where they are and aren’t counted here. Backups name them but don’t contain them.</p>
      <ul className={styles.storage}>{storage.items.filter((item) => !item.cache).map(row)}</ul>
      <h4 data-setting="caches" tabIndex={-1}>Caches</h4>
      <p>Made again when they’re needed, and never in backups or sync. Pages and covers share {formatBytes(storage.cacheLimit)};
        what you used longest ago makes room.</p>
      <ul className={styles.storage}>{storage.items.filter((item) => item.cache).map(row)}</ul>
    </>}
  </section>
}
