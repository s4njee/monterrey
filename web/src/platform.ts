// Where the web app is running: the browser (talking to a Monterrey server) or
// Monterrey Desktop, which serves this same app and a local /api over its own
// scheme (desktop/app). Desktop differences live here and in DesktopActions.
import { useEffect, useState } from 'react'
import { api, type Device } from './api'

declare global {
  interface Window { __MONTERREY_DESKTOP__?: { version: number } }
}

export const desktop = Boolean(window.__MONTERREY_DESKTOP__)
export const gutenbergPage = '/gutenberg'
export const mangaPage = '/manga'
export const catalogsPage = '/catalogs'

export type LocalFolder = { id: string; name: string; path: string; books: number; available: boolean; unavailableReason?: string | null }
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

/** Asks the desktop shell to open a Wiktionary search in the user's browser. */
/** Opens a Manga page series on a service, in the default browser. The shell looks up the address. */
export function openManga(id: number, service: string) {
  return api<void>('POST', '/api/local/manga/open', { id, service })
}

export function openWiktionary(term: string, edition: string) {
  return api<void>('POST', '/api/local/wiktionary', { term, edition })
}

/** Shows the native Save dialog. Cancellation is not an error. */
export function saveNotesMarkdown(title: string, markdown: string) {
  return api<{ saved: boolean }>('POST', '/api/local/notes/export', { title, markdown })
}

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
export const signIn = (body: { address: string; away?: string; name?: string; username: string; password: string }) =>
  api<ServerStatus>('POST', '/api/local/server/sign-in', body)
export const signOut = () => api<ServerStatus>('POST', '/api/local/server/sign-out')
export const syncNow = () => api<ServerStatus>('POST', '/api/local/server/sync')
/** Changes the account's password; the desktop signs straight back in with the new one. */
export const changeServerPassword = (current: string, next: string) =>
  api<ServerStatus>('POST', '/api/local/server/password', { current, new: next })
export const serverDevices = () => api<Device[]>('GET', '/api/local/server/devices')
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
