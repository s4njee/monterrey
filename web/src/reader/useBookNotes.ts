import { useEffect, useRef, useState } from 'react'
import { api } from '../api'
import { desktop } from '../platform'
import type { BookNote, NoteTarget } from './bookNotesData'

const changedKey = 'monterrey.book-notes-revision'
type Draft = { id?: string; target: NoteTarget; body: string; pageInput?: string }

export function useBookNotes(id?: string) {
  const path = desktop && id ? `/api/local/books/${encodeURIComponent(id)}/notes` : undefined
  const [rows, setRows] = useState<{ path: string; notes: BookNote[] }>()
  const [localDraft, setLocalDraft] = useState<{ path: string; draft: Draft }>()
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [busy, setBusy] = useState(false)
  const [request, setRequest] = useState(0)
  const [revision, reload] = useState(0)
  const working = useRef(false)
  const draft = localDraft?.path === path ? localDraft?.draft : undefined

  useEffect(() => {
    if (!path) return
    const controller = new AbortController()
    const sync = (event: StorageEvent) => {
      if (event.key === changedKey && event.newValue?.startsWith(path + ':')) reload((value) => value + 1)
    }
    window.addEventListener('storage', sync)
    void api<BookNote[]>('GET', path, undefined, { signal: controller.signal }).then((notes) => {
      if (!controller.signal.aborted) setRows({ path, notes })
    }).catch((cause: Error) => { if (!controller.signal.aborted) setError(cause.message) })
    return () => { controller.abort(); window.removeEventListener('storage', sync) }
  }, [path, revision])

  function announce() {
    try { localStorage.setItem(changedKey, path + ':' + Date.now()) } catch { /* current window already has its own result */ }
    reload((value) => value + 1)
  }

  function begin(target: NoteTarget, fromExternal = false, note?: BookNote) {
    if (!path || working.current) return
    if (fromExternal) setRequest((previous) => Math.max(Date.now(), previous + 1))
    if (draft && (draft.id || draft.body.trim())) {
      setNotice('Save or cancel the open note before starting another.')
      return
    }
    setError('')
    setNotice('')
    setLocalDraft({ path, draft: { id: note?.id, target, body: note?.body ?? '' } })
  }
  function setBody(body: string) {
    if (path && draft) setLocalDraft({ path, draft: { ...draft, body } })
  }
  function setPageInput(pageInput: string) {
    if (path && draft) setLocalDraft({ path, draft: { ...draft, pageInput } })
  }
  function cancel() {
    if (working.current) return
    setLocalDraft(undefined)
    setNotice('')
    setError('')
  }
  async function save(target?: NoteTarget) {
    if (!path || !draft?.body.trim() || working.current) return
    working.current = true
    setBusy(true)
    setError('')
    try {
      const reply = draft.id
        ? await api<BookNote>('PUT', `${path}/${draft.id}`, { body: draft.body })
        : await api<BookNote>('POST', path, { body: draft.body, target: target ?? draft.target })
      setRows((old) => ({ path, notes: [reply, ...(old?.path === path ? old.notes : []).filter((note) => note.id !== reply.id)] }))
      setLocalDraft(undefined)
      setNotice(draft.id ? 'Note updated.' : 'Note saved.')
      announce()
    } catch (cause) { setError((cause as Error).message) }
    finally { working.current = false; setBusy(false) }
  }
  async function remove(note: BookNote) {
    if (!path || working.current) return false
    working.current = true
    setBusy(true)
    setError('')
    try {
      await api('DELETE', `${path}/${note.id}`)
      setRows((old) => old?.path === path ? { path, notes: old.notes.filter(({ id }) => id !== note.id) } : old)
      setNotice('Note removed.')
      announce()
      return true
    } catch (cause) { setError((cause as Error).message); return false }
    finally { working.current = false; setBusy(false) }
  }

  return { items: rows?.path === path ? rows?.notes : undefined, draft, busy, request, error, notice,
    begin, setBody, setPageInput, save, cancel, remove }
}

export type BookNotesState = ReturnType<typeof useBookNotes>
