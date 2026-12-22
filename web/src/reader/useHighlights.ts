import { useEffect, useState } from 'react'
import { api, bookPath } from '../api'
import type { NoteRecord } from './notes'

export type HighlightDraft = { id: string; updatedAt: number; locator: unknown; quote: string; color: string; note: string }

/** The newer revision of each highlight. */
export function mergeHighlights<T extends { id: string; updatedAt: number }>(previous: T[], remote: T[]) {
  const records = new Map(previous.map((item) => [item.id, item]))
  for (const item of remote) {
    if ((records.get(item.id)?.updatedAt ?? 0) <= item.updatedAt) records.set(item.id, item)
  }
  return [...records.values()]
}

export const newHighlightId = () => Array.from(crypto.getRandomValues(new Uint8Array(16)),
  (byte) => byte.toString(16).padStart(2, '0')).join('')

export const newDraft = (locator: unknown, quote: string): HighlightDraft =>
  ({ id: newHighlightId(), updatedAt: 0, locator, quote, color: 'paper', note: '' })

export const draftOf = (record: NoteRecord): HighlightDraft => ({
  id: record.id, updatedAt: record.updatedAt, locator: record.value.locator,
  quote: (record.value.locator as { text?: { highlight?: string } } | undefined)?.text?.highlight ?? '',
  color: record.value.color ?? 'paper', note: record.value.note ?? '',
})

/** A book's highlights (backlog B6.5), read when it opens and when its window comes back. */
export function useHighlights(id: string | undefined) {
  const [state, setState] = useState<{ id: string; records: NoteRecord[] }>()
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  useEffect(() => {
    if (!id) return
    const controller = new AbortController()
    const load = () => {
      void api<NoteRecord[]>('GET', `${bookPath(id)}/highlights`, undefined, { signal: controller.signal }).then((remote) => {
        if (!controller.signal.aborted) setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], remote) }))
      }).catch(() => { /* Shown again on the next visit; the page is still readable. */ })
    }
    const visible = () => { if (document.visibilityState === 'visible') load() }
    load()
    document.addEventListener('visibilitychange', visible)
    return () => {
      controller.abort()
      document.removeEventListener('visibilitychange', visible)
    }
  }, [id])

  async function save(draft: HighlightDraft, deleted = false) {
    if (!id || saving) return false
    setSaving(true)
    setError('')
    try {
      const result = await api<NoteRecord>('PUT', `${bookPath(id)}/highlights/${encodeURIComponent(draft.id)}`, {
        ...(deleted ? { deleted: true } : { locator: draft.locator, note: draft.note.trim(), color: draft.color }),
        updatedAt: Math.max(Date.now(), draft.updatedAt + 1),
      })
      setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], [result]) }))
      return true
    } catch (reason) {
      setError((reason as Error).message)
      return false
    } finally { setSaving(false) }
  }
  return { records: state?.id === id ? state?.records ?? [] : [], error, setError, saving, save }
}
