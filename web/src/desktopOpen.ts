import { createContext, useEffect, useRef, useState } from 'react'
import { api } from './api'
import { libraryChanged } from './platform'

type Item = { name: string; path: string }
type Entry = Item & (
  { kind: 'book'; id: string } |
  { kind: 'checkingPdf'; id: string } |
  { kind: 'failed'; error: string; retryId?: string } |
  { kind: 'folder'; id: string; added: number; updated: number; removed: number }
)
export type OpenBatch = { seq: number; entries: Entry[] }
type Snapshot = { batches: OpenBatch[]; navigation: { seq: number; page: string } | null }
const endpoint = '/api/local/open-events'
export const OPENED_ANCHOR = 'opened-files'
export const OPEN_FAILURE_ANCHOR = 'open-failure'
export const OpenResultsContext = createContext(false)

/** Results are retained by the desktop shell, not consumed by a page load. */
export function useOpenResults() {
  const [batches, setBatches] = useState<OpenBatch[]>([])
  const applicationSeen = useRef(0)
  const thisDocumentNavigated = useRef(0)

  useEffect(() => {
    const controller = new AbortController()
    let fetching = false
    let pending = false
    async function refresh() {
      pending = true
      if (fetching) return
      fetching = true
      try {
        while (pending && !controller.signal.aborted) {
          pending = false
          const { batches, navigation } = await api<Snapshot>('GET', endpoint, undefined, { signal: controller.signal })
          if (controller.signal.aborted) return
          setBatches(batches)
          const latest = batches.at(-1)?.seq ?? 0
          if (latest > applicationSeen.current) {
            applicationSeen.current = latest
            libraryChanged()
          }
          if (navigation) {
            const { seq, page } = navigation
            if (seq > thisDocumentNavigated.current) {
              thisDocumentNavigated.current = seq
              if (location.pathname + location.search + location.hash !== page) {
                history.pushState(null, '', page)
                dispatchEvent(new PopStateEvent('popstate'))
              }
            }
            // Acknowledge only the navigation. The report stays visible until dismissed.
            void api('POST', endpoint, seq, { keepalive: true }).catch(() => {})
          }
        }
      } catch {
        // Another event or a return to this window can retry the snapshot.
      } finally {
        fetching = false
        if (pending && !controller.signal.aborted) void refresh()
      }
    }
    const load = () => { void refresh() }
    window.addEventListener('monterrey:opened', load)
    window.addEventListener('focus', load)
    load()
    return () => {
      controller.abort()
      window.removeEventListener('monterrey:opened', load)
      window.removeEventListener('focus', load)
    }
  }, [])

  return batches
}

export async function dismissOpened(through: number) {
  await api('DELETE', endpoint, through)
  dispatchEvent(new Event('monterrey:opened'))
}
