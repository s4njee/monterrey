// Text recognised on a scanned PDF by the server (backlog B6.8).
import { useCallback, useEffect, useState } from 'react'
import { api, bookPath } from '../api'

export type Recognition = {
  available: boolean
  languages: string[]
  state: 'none' | 'waiting' | 'stopped' | 'done' | 'failed'
  /** The last page looked at, of `pages`. */
  page: number
  pages: number
  /** Pages text was found on. */
  found: number
  language?: string
  error?: string
}

/** How far reading a scan has come, asked again while it goes on. Undefined when the server can't say. */
export function useRecognition(book: string | undefined) {
  const [recognition, setRecognition] = useState<Recognition>()
  const [failed, setFailed] = useState(false)
  const path = book && `${bookPath(book)}/recognition`
  useEffect(() => {
    if (!path) return
    const controller = new AbortController()
    api<Recognition>('GET', path, undefined, { signal: controller.signal }).then(setRecognition, () => {})
    return () => controller.abort()
  }, [path])
  const waiting = recognition?.state === 'waiting'
  useEffect(() => {
    if (!path || !waiting) return
    const timer = window.setInterval(() => {
      api<Recognition>('GET', path).then(setRecognition, () => {})
    }, 2000)
    return () => clearInterval(timer)
  }, [path, waiting])
  const act = useCallback(async (action: 'start' | 'stop' | 'delete', language?: string) => {
    if (!book) return
    setFailed(false)
    const admin = `/api/admin/books/${encodeURIComponent(book)}/recognition`
    try {
      setRecognition(action === 'start' ? await api<Recognition>('POST', admin, { language: language ?? '' })
        : action === 'stop' ? await api<Recognition>('POST', `${admin}/stop`) : await api<Recognition>('DELETE', admin))
    } catch { setFailed(true) }
  }, [book])
  return { recognition, act, failed }
}
