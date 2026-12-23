import { useRef, useState } from 'react'
import { desktop } from '../platform'
import type { BookNote, NoteTarget } from './bookNotesData'
import type { Mark } from './marks'
import { typedTags, type NoteRecord } from './notes'
import { placeOf, quoteOf, samePassage } from './quotes'
import { draftOf, newDraft, type HighlightsState } from './useHighlights'
import type { MarksState } from './useMarks'

type Draft = { id?: string; target: NoteTarget; body: string; tags: string; pageInput?: string }

const pageNote = (mark: Mark): BookNote => ({
  id: mark.id, body: mark.note, tags: mark.tags, createdAt: mark.createdAt, updatedAt: mark.updatedAt,
  target: { kind: 'page', page: mark.locator.locations?.position ?? 0, locator: mark.locator },
})
const textNote = (record: NoteRecord): BookNote => ({
  id: record.id, body: record.value.note ?? '', tags: record.value.tags, createdAt: record.updatedAt, updatedAt: record.updatedAt,
  target: { kind: 'text', text: quoteOf(record), locator: placeOf(record) },
})

/** The desktop's list of notes: highlights with a note, and notes on pages, which are marks (B4.2). Both sync. */
export function useBookNotes(id: string | undefined, marks: MarksState, highlights: HighlightsState) {
  const [localDraft, setLocalDraft] = useState<{ id: string; draft: Draft }>()
  const [error, setError] = useState('')
  const [notice, setNotice] = useState('')
  const [request, setRequest] = useState(0)
  const working = useRef(false)
  const open = desktop ? id : undefined
  const draft = localDraft?.id === open ? localDraft?.draft : undefined
  const markOf = (noteId?: string) => marks.marks?.find((mark) => mark.id === noteId && mark.kind === 'pageNote')
  const recordOf = (noteId?: string) => highlights.live.find((record) => record.id === noteId)

  function begin(target: NoteTarget, fromExternal = false, note?: BookNote) {
    if (!open || working.current) return
    if (fromExternal) setRequest((previous) => Math.max(Date.now(), previous + 1))
    if (draft && (draft.id || draft.body.trim())) {
      setNotice('Save or cancel the open note before starting another.')
      return
    }
    setError('')
    setNotice('')
    setLocalDraft({ id: open, draft: { id: note?.id, target, body: note?.body ?? '', tags: note?.tags?.join(', ') ?? '' } })
  }
  const change = (next: Partial<Draft>) => { if (open && draft) setLocalDraft({ id: open, draft: { ...draft, ...next } }) }
  function cancel() {
    if (working.current) return
    setLocalDraft(undefined)
    setNotice('')
    setError('')
  }

  /** Runs one change at a time. */
  async function act(work: () => Promise<boolean>) {
    if (working.current) return false
    working.current = true
    setError('')
    try { return await work() } finally { working.current = false }
  }

  function write(at: NoteTarget, { id: noteId, body, tags }: Draft) {
    if (at.kind === 'page') {
      const mark = markOf(noteId)
      if (mark) return marks.write(mark, body, typedTags(tags))
      if (at.locator) return marks.add('pageNote', at.locator, body, typedTags(tags))
      setError('This page is not ready for a note yet.')
      return Promise.resolve(false)
    }
    // A note on words that are quoted already goes on that highlight, unless it has one.
    const record = recordOf(noteId) ?? highlights.live.find((other) => !other.value.note?.trim() && samePassage(placeOf(other), at.locator))
    const kept = record ? draftOf(record) : newDraft(at.locator, at.text)
    // A quote found by its words keeps the tags it had beside those typed.
    return highlights.save({ ...kept, note: body, tags: noteId ? tags : `${kept.tags},${tags}` })
  }

  async function save(target?: NoteTarget) {
    if (!open || !draft?.body.trim()) return
    if (!await act(() => write(target ?? draft.target, draft))) return
    setLocalDraft(undefined)
    setNotice(draft.id ? 'Note updated.' : 'Note saved.')
  }

  /** Removes the note. The words it's on stay highlighted. */
  async function remove(note: BookNote) {
    const mark = markOf(note.id), record = recordOf(note.id)
    const removed = await act(() => mark ? marks.remove(mark)
      : record ? highlights.save({ ...draftOf(record), note: '' }) : Promise.resolve(false))
    if (removed) setNotice(note.target.kind === 'text' ? 'Note removed. The words stay highlighted.' : 'Note removed.')
    return removed
  }

  const items = open && highlights.loaded && marks.marks
    ? [...highlights.live.filter((record) => record.value.note?.trim()).map(textNote),
      ...marks.marks.filter((mark) => mark.kind === 'pageNote').map(pageNote)].sort((a, b) => b.updatedAt - a.updatedAt)
    : undefined
  return { items, draft, busy: highlights.saving || marks.saving, request, error: error || highlights.error || marks.error, notice,
    begin, setBody: (body: string) => change({ body }), setTags: (tags: string) => change({ tags }), setPageInput: (pageInput: string) => change({ pageInput }), save, cancel, remove }
}

export type BookNotesState = ReturnType<typeof useBookNotes>
