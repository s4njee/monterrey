// Where the web app is running: the browser (talking to a Monterrey server) or
// Monterrey Desktop, which serves this same app and a local /api over its own
// scheme (desktop/app). Desktop differences live here and in DesktopActions.
import { useEffect, useState } from 'react'
import { api, type Device, type LibraryKind } from './api'

declare global {
  interface Window { __MONTERREY_DESKTOP__?: { version: number; dictionary?: string } }
}

export const desktop = Boolean(window.__MONTERREY_DESKTOP__)
/** The system's own dictionary app, where the desktop can open one (macOS). */
export const systemDictionary = window.__MONTERREY_DESKTOP__?.dictionary
export const gutenbergPage = '/gutenberg'
export const mangaPage = '/manga'
export const catalogsPage = '/catalogs'
export const wordsPage = '/words'
export const notesPage = '/notes'
export const browsePage = '/browse'
export const statsPage = '/stats'
export const joinPage = '/join'

export type LocalFolder = { id: string; name: string; path: string; books: number; available: boolean; unavailableReason?: string | null
  /** What it holds, which sets whether its shelf shows series (B10.1). */
  kind?: LibraryKind }
export type FolderScan = {
  id: string; added: number; updated: number; removed: number; available: boolean; unavailableReason?: string | null
  failed: { path: string; error: string }[]
}

export function folderHref(folder: string) {
  return folder ? `/?${new URLSearchParams({ folder })}` : '/'
}

export function useLocalFolders(watch: boolean) {
  const [folders, setFolders] = useState<LocalFolder[]>()
  useEffect(() => {
    if (!desktop || !watch) return
    let request: AbortController | undefined
    let live = true
    let pending = false
    async function refresh() {
      if (!live || document.hidden) return
      if (request) {
        pending = true
        return
      }
      const current = request = new AbortController()
      try {
        const info = await api<{ folders: LocalFolder[] }>('GET', '/api/local', undefined, { signal: current.signal })
        if (live) setFolders(info.folders)
      } catch {
        // Leave the last known inventory visible while retrying.
      } finally {
        request = undefined
        if (pending) {
          pending = false
          void refresh()
        }
      }
    }
    const load = () => { void refresh() }
    addEventListener('monterrey:library-changed', load)
    addEventListener('focus', load)
    document.addEventListener('visibilitychange', load)
    // Availability only. A passive refresh never scans or changes book records.
    const timer = window.setInterval(load, 5000)
    load()
    return () => {
      live = false
      request?.abort()
      window.clearInterval(timer)
      removeEventListener('monterrey:library-changed', load)
      removeEventListener('focus', load)
      document.removeEventListener('visibilitychange', load)
    }
  }, [watch])
  return folders
}

export const rescanFolder = (id: string) =>
  api<{ folders: FolderScan[] }>('POST', `/api/local/rescan?${new URLSearchParams({ folder: id })}`)
/** Says what a folder holds, or "" to go by its files. Its books are grouped into series again. */
export const setFolderKind = (id: string, kind: LibraryKind | '') =>
  api<{ folders: LocalFolder[] }>('PUT', '/api/local/folders/kind', { id, kind })
export const removeLibraryFolder = (id: string) =>
  api<{ folders: LocalFolder[] }>('DELETE', `/api/local/folders?${new URLSearchParams({ folder: id })}`)

/** Shows the system's Open dialog and adds the chosen books. */
export function pickFiles() {
  return api<void>('POST', '/api/local/pick-files')
}

/** Shows the system's folder dialog and adds the folder as a library folder. */
export function pickFolder() {
  return api<void>('POST', '/api/local/pick-folder')
}

export function pickImageFolder() {
  return api<void>('POST', '/api/local/pick-image-folder')
}

/** Opens a Manga page series on a service, in the default browser. The shell looks up the address. */
export function openManga(id: number, service: string) {
  return api<void>('POST', '/api/local/manga/open', { id, service })
}

/** Opens a free comics shelf's licence or source in the default browser. */
export function openComics(id: string, licence: boolean) {
  return api<void>('POST', '/api/local/comics/open', { id, licence })
}

/** Asks the desktop shell to look a word up: in macOS's Dictionary, or Wiktionary in the user's browser. */
export function openWiktionary(term: string, edition: string) {
  return api<void>('POST', '/api/local/wiktionary', { term, edition })
}

/** Opens a translation service with the text in the user's browser. The shell makes the address. */
export function openTranslation(service: string, text: string, to: string) {
  return api<void>('POST', '/api/local/translate', { service, text, to })
}

/** Shows the native Save dialog for the kept words. Cancellation is not an error. */
export function saveWordsCsv(csv: string) {
  return api<{ saved: boolean }>('POST', '/api/local/words/export', { csv })
}

/** Shows the native Save dialog for the reader's own statistics. */
/** Saves the books a shelf shows, by its query, as a CSV file (B17.10). */
export const saveListCsv = (query: string) => api<{ saved: boolean }>('POST', '/api/local/library/csv', { query })

/** A saved filter opened as a library of its own (B17.10): it stands where a folder's id does. */
export const filterScope = (id: string) => `filter:${id}`

export function saveStatsCsv(of: 'days' | 'finished') {
  return api<{ saved: boolean }>('POST', '/api/local/stats/export', { of })
}

/** Downloads a text made in the page. */
export const downloadText = (name: string, text: string, type: string) =>
  downloadFile(name, new Blob([text], { type: `${type};charset=utf-8` }))

/** Downloads a file made in the page. */
export function downloadFile(name: string, file: Blob) {
  const url = URL.createObjectURL(file)
  const link = document.createElement('a')
  link.href = url
  link.download = name
  link.click()
  setTimeout(() => URL.revokeObjectURL(url), 10_000)
}

/** Shows the native Save dialog for the reading history (B11.8). */
export function saveHistoryCsv(csv: string) {
  return api<{ saved: boolean }>('POST', '/api/local/stats/export', { of: 'history', csv })
}

/** Shows the native Save dialog. Cancellation is not an error. */
export function saveNotesMarkdown(title: string, markdown: string) {
  return api<{ saved: boolean }>('POST', '/api/local/notes/export', { title, markdown })
}

/** Shows the native Save dialog for every book's notes, zipped (B7.1). */
export function saveNotesZip(zip: Blob) {
  return api<{ saved: boolean }>('POST', '/api/local/notes/export-all', zip)
}

/** Shows the native Save dialog for the highlights as Readwise takes them (B7.4). */
export function saveNotesCsv(csv: string) {
  return api<{ saved: boolean }>('POST', '/api/local/notes/export-csv', { csv })
}

/** Shows the native Save dialog for a quote's picture (B7.7). */
export const saveQuotePicture = (picture: File) =>
  api<{ saved: boolean }>('POST', `/api/local/notes/export-picture?${new URLSearchParams({ name: picture.name })}`, picture)

/** The folder the desktop keeps every book's notes in (B7.4), or null. */
export type NotesFolder = { folder: string | null }
export const notesFolder = () => api<NotesFolder>('GET', '/api/local/notes/folder')
/** Asks for a folder. Cancelling leaves the one there was. */
export const pickNotesFolder = () => api<NotesFolder>('POST', '/api/local/notes/folder')
export const stopNotesFolder = () => api<NotesFolder>('DELETE', '/api/local/notes/folder')
export const updateNotesFolder = (files: { id: string; name: string; text: string }[]) =>
  api<NotesFolder>('PUT', '/api/local/notes/folder', files)

/** A menu command for the page (Find, Library, Server, Keyboard Shortcuts), sent by the shell. */
export function onCommand(name: string, handler: () => void) {
  const listener = (e: Event) => { if ((e as CustomEvent<string>).detail === name) handler() }
  window.addEventListener('monterrey:command', listener)
  return () => window.removeEventListener('monterrey:command', listener)
}

/** Opens a page ("/read/<id>"…) in a new window. */
export function openWindow(page: string) {
  return api<void>('POST', '/api/local/windows', { page })
}

// --- Monterrey server (D2) ---------------------------------------------------------

export type ServerAccount = {
  address: string; label: string; name: string; username: string; deviceName: string
  /** The away address (PAR-3), used when home doesn't answer, and which one is in use. */
  away?: string | null; awayLabel?: string | null; using?: 'home' | 'away'
}
export type ServerStatus = {
  state: 'signed-out' | 'connecting' | 'online' | 'offline' | 'expired'
  account: ServerAccount | null
  /** The other accounts signed in to (B12.5), the last one used first. */
  others: { key: string; label: string; name: string; username: string; pending: number }[]
  lastSyncedAt: number
  pending: number
  books: number
  downloaded: number
  error: string
  keychainError: string
}
export type FoundServer = { name: string; address: string; label: string; version?: string }

export const serverStatus = () => api<ServerStatus>('GET', '/api/local/server')
export const discoverServers = () => api<{ servers: FoundServer[]; error: string }>('GET', '/api/local/server/discover')
export const signIn = (body: { address: string; away?: string; name?: string; username: string; password: string; code?: string }) =>
  api<ServerStatus>('POST', '/api/local/server/sign-in', body)
/** The name of a server's single sign-on provider, or '' (B14.3). */
export const serverProvider = (address: string, away?: string) =>
  api<{ singleSignOn: string }>('POST', '/api/local/server/sign-in-options', { address, away }).then((r) => r.singleSignOn)
/** Signs in with the provider in the system's browser; answers once that's done. */
export const browserSignIn = (body: { address: string; away?: string; name?: string }) =>
  api<ServerStatus>('POST', '/api/local/server/browser-sign-in', body)
export const stopBrowserSignIn = () => api('DELETE', '/api/local/server/browser-sign-in')
export const signOut = () => api<ServerStatus>('POST', '/api/local/server/sign-out')
/** Uses another of the accounts signed in to. */
export const switchServer = (key: string) => api<ServerStatus>('POST', '/api/local/server/switch', { key })
export const syncNow = () => api<ServerStatus>('POST', '/api/local/server/sync')
/** Whose invite a link is (B14.2): `new` when the person chooses a username too. */
export const readInvite = (link: string) =>
  api<{ username: string; new: boolean; label: string }>('POST', '/api/local/server/join', { link })
/** Follows an invite link: chooses the password, and signs this computer in. */
export const joinServer = (body: { link: string; username: string; password: string }) =>
  api<ServerStatus>('POST', '/api/local/server/join', body)
/** Changes the account's password; the desktop signs straight back in with the new one. */
export const changeServerPassword = (current: string, next: string) =>
  api<ServerStatus>('POST', '/api/local/server/password', { current, new: next })
export const serverDevices = () => api<Device[]>('GET', '/api/local/server/devices')
/** Renames one of the account's devices, and returns the list. */
export const renameDevice = (id: number, name: string) => api<Device[]>('PATCH', `/api/local/server/devices/${id}`, { name })
/** Signs one of the account's other devices out, and returns the list left. */
export const signOutDevice = (id: number) => api<Device[]>('DELETE', `/api/local/server/devices/${id}`)
/** Sets or clears the away address; the desktop then picks whichever answers. */
export const setServerAddresses = (away: string) => api<ServerStatus>('PUT', '/api/local/server/addresses', { away })

// Downloads (PAR-3): a queue that carries on after a restart.
export type DownloadProgress = {
  id?: string
  /** Not queued ("none"): downloaded, cancelled, or never asked for. */
  state?: 'downloading' | 'queued' | 'paused' | 'failed' | 'none'
  active: boolean; cancelling?: boolean; pausing?: boolean; finishing?: boolean
  received?: number | null; total?: number | null; error?: string
}
export type DownloadQueue = {
  items: (DownloadProgress & { id: string; title: string | null })[]
  /** Bytes the downloaded books take, and the limit (0: none). */
  used: number; limit: number
  /** Why the queue stopped (the server can't be reached), or "". */
  error: string
}
const downloadPath = (id: string) => `/api/local/server/downloads/${encodeURIComponent(id)}`
export const downloadBook = (id: string) => api<DownloadProgress>('POST', '/api/local/server/downloads', { id })
/** Queues the server's books among these; those already on this computer are left out. */
export async function downloadBooks(ids: string[]) {
  const { queued } = await api<{ queued: string[] }>('POST', '/api/local/server/downloads', { ids })
  return queued.length ? `Downloading ${queued.length} ${queued.length === 1 ? 'book' : 'books'}.` : 'These books are already on this computer.'
}
export const removeDownload = (id: string, confirmPath: string) => api<void>('DELETE', downloadPath(id), { confirmPath })
export const downloadProgress = (id: string, signal?: AbortSignal) =>
  api<DownloadProgress>('GET', `${downloadPath(id)}/progress`, undefined, { signal })
export const cancelDownload = (id: string) => api<DownloadProgress>('POST', `${downloadPath(id)}/cancel`)
export const pauseDownload = (id: string) => api<DownloadProgress>('POST', `${downloadPath(id)}/pause`)
export const resumeDownload = (id: string) => api<DownloadProgress>('POST', `${downloadPath(id)}/resume`)
export const serverDownloads = () => api<DownloadQueue>('GET', '/api/local/server/downloads')
/** Queues the next books in a server book's series that aren't finished. */
export const downloadNext = (id: string, count = 3) =>
  api<{ queued: string[] }>('POST', '/api/local/server/downloads/next', { id, count })
export const removeFinished = () => api<{ removed: number }>('POST', '/api/local/server/downloads/remove-finished')
/** Bytes, or 0 for no limit. Over it, finished books go, oldest finished first. */
export const setStorageLimit = (limit: number) => api<DownloadQueue>('PUT', '/api/local/server/downloads/limit', { limit })

/** Tells open pages that the library or reading state changed (sync, downloads). */
export function libraryChanged() {
  dispatchEvent(new Event('monterrey:library-changed'))
}

/** The server's state, kept fresh when sync or the Server page changes it. */
export function useServerStatus() {
  const [status, setStatus] = useState<ServerStatus>()
  useEffect(() => {
    if (!desktop) return
    let live = true
    const load = () => serverStatus().then((s) => { if (live) setStatus(s) }).catch(() => {})
    void load()
    window.addEventListener('monterrey:library-changed', load)
    window.addEventListener('focus', load)
    return () => {
      live = false
      window.removeEventListener('monterrey:library-changed', load)
      window.removeEventListener('focus', load)
    }
  }, [])
  return [status, setStatus] as const
}
