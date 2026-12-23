import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { notesChanged } from '../notesFolder'
import { api, bookPath } from '../api'
import { typedTags, type NoteRecord } from './notes'

export type HighlightDraft = {
  id: string; updatedAt: number; locator: unknown; quote: string; color: string; style: 'highlight' | 'underline'; note: string
  /** As typed, with commas. */
  tags: string
}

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
  ({ id: newHighlightId(), updatedAt: 0, locator, quote, color: 'paper', style: 'highlight', note: '', tags: '' })

export const draftOf = (record: NoteRecord): HighlightDraft => ({
  id: record.id, updatedAt: record.updatedAt, locator: record.value.locator,
  quote: (record.value.locator as { text?: { highlight?: string } } | undefined)?.text?.highlight ?? '',
  color: record.value.color ?? 'paper', style: record.value.style ?? 'highlight', note: record.value.note ?? '',
  tags: record.value.tags?.join(', ') ?? '',
})

const changedKey = 'monterrey.highlights-revision'

/** A book's highlights (backlog B6.5), read when it opens, as it stays open, and when its window comes back. */
export function useHighlights(id: string | undefined) {
  const [state, setState] = useState<{ id: string; records: NoteRecord[] }>()
  const [error, setError] = useState('')
  const [saving, setSaving] = useState(false)
  const working = useRef(false)
  useEffect(() => {
    if (!id) return
    const controller = new AbortController()
    const load = () => {
      void api<NoteRecord[]>('GET', `${bookPath(id)}/highlights`, undefined, { signal: controller.signal }).then((remote) => {
        if (!controller.signal.aborted) setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], remote) }))
      }).catch(() => { /* Asked again soon; the page is still readable. */ })
    }
    const visible = () => { if (document.visibilityState === 'visible') load() }
    // Another window on the same book.
    const changed = (event: StorageEvent) => { if (event.key === changedKey && event.newValue?.startsWith(id + ':')) load() }
    load()
    const poll = window.setInterval(visible, 30_000)
    document.addEventListener('visibilitychange', visible)
    window.addEventListener('storage', changed)
    return () => {
      controller.abort()
      window.clearInterval(poll)
      document.removeEventListener('visibilitychange', visible)
      window.removeEventListener('storage', changed)
    }
  }, [id])

  const put = useCallback(async (highlightId: string, value: object) => {
    if (!id) return
    const result = await api<NoteRecord>('PUT', `${bookPath(id)}/highlights/${encodeURIComponent(highlightId)}`, value)
    setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], [result]) }))
    try { localStorage.setItem(changedKey, `${id}:${Date.now()}`) } catch { /* this window has its own result */ }
    dispatchEvent(new Event(notesChanged))
  }, [id])

  async function save(draft: HighlightDraft, deleted = false) {
    if (!id || working.current) return false
    working.current = true
    setSaving(true)
    setError('')
    try {
      await put(draft.id, {
        ...(deleted ? { deleted: true } : {
          locator: draft.locator, note: draft.note.trim(), color: draft.color, style: draft.style, tags: typedTags(draft.tags),
        }),
        updatedAt: Math.max(Date.now(), draft.updatedAt + 1),
      })
      return true
    } catch (reason) {
      setError((reason as Error).message)
      return false
    } finally {
      working.current = false
      setSaving(false)
    }
  }
  /** Gives a highlight a better place without making it look newly written. */
  const place = useCallback((record: NoteRecord, locator: unknown) =>
    put(record.id, { ...record.value, locator, updatedAt: record.updatedAt + 1 }).catch(() => { /* Tried again next time. */ }), [put])

  const records = state?.id === id ? state?.records : undefined
  return {
    records: records ?? none, live: useMemo(() => records?.filter((record) => !record.value.deleted) ?? none, [records]),
    /** Whether they have been read. A comic has none to read. */
    loaded: !id || !!records,
    error, setError, saving, save, place,
  }
}

const none: NoteRecord[] = []
export type HighlightsState = ReturnType<typeof useHighlights>
