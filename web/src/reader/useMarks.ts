import { useEffect, useMemo, useRef, useState } from 'react'
import { notesChanged } from '../notesFolder'
import { api, bookPath, type ReadingLocator } from '../api'
import { liveMarks, type Mark, type MarkKind, type MarkRecord } from './marks'
import { mergeHighlights, newHighlightId } from './useHighlights'

const changedKey = 'monterrey.marks-revision'

/** A book's bookmarks and page notes (B4.2), read when it opens and when its window comes back. */
export function useMarks(id: string | undefined) {
  const [state, setState] = useState<{ id: string; records: MarkRecord[] }>()
  const [failure, setFailure] = useState<{ id: string; message: string }>()
  const [saving, setSaving] = useState(false)
  const [attempt, setAttempt] = useState(0)
  const working = useRef(false)

  useEffect(() => {
    if (!id) return
    const controller = new AbortController()
    const load = () => {
      void api<MarkRecord[]>('GET', `${bookPath(id)}/marks`, undefined, { signal: controller.signal }).then((remote) => {
        if (controller.signal.aborted) return
        setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], remote) }))
        setFailure(undefined)
      }).catch((reason: Error) => {
        if (!controller.signal.aborted) setFailure({ id, message: reason.message })
      })
    }
    const visible = () => { if (document.visibilityState === 'visible') load() }
    // Another window on the same book.
    const changed = (event: StorageEvent) => { if (event.key === changedKey && event.newValue?.startsWith(id + ':')) load() }
    load()
    document.addEventListener('visibilitychange', visible)
    window.addEventListener('storage', changed)
    return () => {
      controller.abort()
      document.removeEventListener('visibilitychange', visible)
      window.removeEventListener('storage', changed)
    }
  }, [id, attempt])

  async function put(markId: string, after: number, value: object) {
    if (!id || working.current) return false
    working.current = true
    setSaving(true)
    setFailure(undefined)
    try {
      const result = await api<MarkRecord>('PUT', `${bookPath(id)}/marks/${encodeURIComponent(markId)}`,
        { ...value, updatedAt: Math.max(Date.now(), after + 1) })
      setState((old) => ({ id, records: mergeHighlights(old?.id === id ? old.records : [], [result]) }))
      try { localStorage.setItem(changedKey, `${id}:${Date.now()}`) } catch { /* this window has its own result */ }
      dispatchEvent(new Event(notesChanged))
      return true
    } catch (reason) {
      setFailure({ id, message: (reason as Error).message })
      return false
    } finally {
      working.current = false
      setSaving(false)
    }
  }

  const records = state?.id === id ? state?.records : undefined
  return {
    /** Undefined until they have been read. */
    marks: useMemo(() => records && liveMarks(records), [records]),
    records: records ?? none,
    error: failure?.id === id ? failure?.message ?? '' : '',
    saving,
    retry: () => setAttempt((n) => n + 1),
    add: (kind: MarkKind, locator: ReadingLocator, note = '', tags: string[] = []) =>
      put(newHighlightId(), 0, { kind, locator, note: note.trim(), tags, createdAt: Date.now() }),
    /** Changes a page note's text or a bookmark's name. */
    write: (mark: Mark, note: string, tags = mark.tags ?? []) => put(mark.id, mark.updatedAt,
      { kind: mark.kind, locator: mark.locator, note: note.trim(), tags, createdAt: mark.createdAt }),
    remove: (mark: Mark) => put(mark.id, mark.updatedAt, { kind: mark.kind, deleted: true }),
  }
}

const none: MarkRecord[] = []
export type MarksState = ReturnType<typeof useMarks>
