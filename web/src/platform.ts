// Where the web app is running: the browser (talking to a Monterrey server) or
// Monterrey Desktop, which serves this same app and a local /api over its own
// scheme (desktop/app). Desktop differences live here and in DesktopActions.
import { useEffect, useState } from 'react'
import { api } from './api'

declare global {
  interface Window { __MONTERREY_DESKTOP__?: { version: number } }
}

export const desktop = Boolean(window.__MONTERREY_DESKTOP__)

export type Opened = { ids: string[]; failed: { path: string; name?: string; error: string }[]; cancelled?: boolean }
export type FolderScan = { path: string; added: number; updated: number; removed: number; failed: Opened['failed']; cancelled?: boolean }

/** Shows the system's Open dialog and adds the chosen books. */
export function pickFiles() {
  return api<Opened>('POST', '/api/local/pick-files')
}

/** Shows the system's folder dialog and adds the folder as a library folder. */
export function pickFolder() {
  return api<FolderScan>('POST', '/api/local/pick-folder')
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

/** Books dropped on the window or given on the command line (sent by the shell). */
export function onOpened(handler: (opened: Opened) => void) {
  const listener = (e: Event) => handler((e as CustomEvent<Opened>).detail)
  window.addEventListener('monterrey:opened', listener)
  return () => window.removeEventListener('monterrey:opened', listener)
}

// --- Monterrey server (D2) ---------------------------------------------------------

export type ServerAccount = { address: string; label: string; name: string; username: string; deviceName: string }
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
export const signIn = (body: { address: string; name?: string; username: string; password: string }) =>
  api<ServerStatus>('POST', '/api/local/server/sign-in', body)
export const signOut = () => api<ServerStatus>('POST', '/api/local/server/sign-out')
export const syncNow = () => api<ServerStatus>('POST', '/api/local/server/sync')
export const downloadBook = (id: string) => api<{ id: string }>('POST', '/api/local/server/downloads', { id })
export const removeDownload = (id: string) =>
  api<void>('DELETE', `/api/local/server/downloads/${encodeURIComponent(id)}`)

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
