// Highlights and notes in PDFs (backlog B6.5): select text for a small bar of actions, tap a highlight to edit it.
import { useEffect, useMemo, useState, type MouseEvent, type RefObject } from 'react'
import type { Chapter } from '../api'
import { HighlightDialog } from './HighlightDialog'
import { lookupTerm } from './lookup'
import type { NoteRecord } from './notes'
import { NotesPanel } from './NotesPanel'
import { PassageDialog, type Passage } from './PassageDialog'
import { highlightPage, markAt, pageMarks, pdfHighlightAt, unplacedMarks, type PdfHighlightLocator } from './pdfHighlights'
import { sentenceAround } from './sentence'
import { draftOf, newDraft, type HighlightDraft, type HighlightsState } from './useHighlights'
import type { useWordLookup } from './useWordLookup'
import styles from './reader.module.css'

type Selected = { x: number; y: number; at?: PdfHighlightLocator }

const selectedRange = () => {
  const selection = document.getSelection()
  return selection?.rangeCount && !selection.isCollapsed ? selection.getRangeAt(0) : undefined
}
const layerOf = (node: Node) => (node instanceof Element ? node : node.parentElement)?.closest('[data-pdf-text]')
const deselect = () => document.getSelection()?.removeAllRanges()

/** The page's text for the keyboard's Select passage window. */
function passage(root: Element, total: number): Passage<PdfHighlightLocator> | undefined {
  const parts: { node: Text; first: number }[] = []
  let text = ''
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    if (node instanceof HTMLBRElement) text += '\n'
    else if (node instanceof Text) {
      parts.push({ node, first: text.length })
      text += node.data
    }
  }
  if (!text.trim()) return undefined
  return { text, label: `Page ${root.getAttribute('data-quote-page')}`, locatorAt: (start, end) => {
    while (start < end && /\s/.test(text[start])) start++
    while (end > start && /\s/.test(text[end - 1])) end--
    const first = parts.findLast((part) => part.first <= start), last = parts.findLast((part) => part.first < end)
    if (start >= end || !first?.node.isConnected || !last?.node.isConnected) return undefined
    const range = document.createRange()
    range.setStart(first.node, Math.min(first.node.length, start - first.first))
    range.setEnd(last.node, Math.min(last.node.length, end - last.first))
    return pdfHighlightAt(root, range, total)
  } }
}

export function usePdfHighlights({ book, highlights, focused, dark, viewport, wordLookup, search, go }: {
  book?: { id: string; title: string; authors: string[]; pageCount: number; contents?: Chapter[] | null }
  highlights: HighlightsState
  /** The highlight gone to from a list. */
  focused?: string
  dark: boolean
  viewport: RefObject<HTMLElement | null>
  wordLookup: ReturnType<typeof useWordLookup>
  search: (text: string) => void
  go: (page: number) => void
}) {
  const [selected, setSelected] = useState<Selected>()
  const [draft, setDraft] = useState<HighlightDraft>()
  const [passages, setPassages] = useState<Passage<PdfHighlightLocator>[]>()
  const { records, live, place } = highlights
  const total = book?.pageCount ?? 0
  const pages = useMemo(() => ({ pages: pageMarks(records), unplaced: unplacedMarks(records) }), [records])
  const marks = useMemo(() => ({ ...pages, dark, focused, total, place: (record: NoteRecord, at: unknown) => { void place(record, at) } }),
    [pages, dark, focused, total, place])

  useEffect(() => {
    if (!book?.id) return
    let timer: number | undefined
    const read = () => {
      const range = selectedRange()
      const root = range && viewport.current?.contains(range.startContainer) ? layerOf(range.startContainer) : undefined
      if (!range || !root) {
        setSelected(undefined)
        return
      }
      const box = range.getBoundingClientRect()
      setSelected({ at: pdfHighlightAt(root, range, total), x: box.left + box.width / 2, y: box.bottom })
    }
    // Once the pointer rests: a drag changes the selection many times a second.
    const changed = () => { clearTimeout(timer); timer = window.setTimeout(read, 200) }
    document.addEventListener('selectionchange', changed)
    return () => { clearTimeout(timer); document.removeEventListener('selectionchange', changed) }
  }, [book?.id, total, viewport])

  function act(action: 'highlight' | 'note' | 'search' | 'lookup' | 'translate', at: PdfHighlightLocator) {
    const quote = at.text.highlight
    if (action === 'highlight') void highlights.save(newDraft(at, quote)).then((ok) => { if (ok) deselect() })
    else if (action === 'note') {
      highlights.setError('')
      setDraft(newDraft(at, quote))
      deselect()
    } else if (action === 'search') { deselect(); search(quote.replace(/\s+/g, ' ').trim().slice(0, 100)) }
    else if (action === 'translate') wordLookup.translate(quote)
    else wordLookup.lookup(quote, sentenceAround(at.text.before, quote, at.text.after))
  }

  function selectPassage() {
    const view = viewport.current?.getBoundingClientRect()
    if (!view) return
    setPassages([...viewport.current?.querySelectorAll('[data-pdf-text]') ?? []].flatMap((root) => {
      const box = root.getBoundingClientRect()
      const shown = box.bottom > view.top && box.top < view.bottom && box.right > view.left && box.left < view.right
      return (shown && passage(root, total)) || []
    }))
  }

  /** Opens the highlight under a tap; false when there is none. */
  function tap(event: MouseEvent) {
    if (!book || selectedRange() || !(event.target instanceof Element)) return false
    const sheet = event.target.closest('[data-comic-page]')?.querySelector('[data-pdf-text]')
    if (!sheet) return false
    const box = sheet.getBoundingClientRect()
    const mark = markAt(marks.pages.get(Number(sheet.getAttribute('data-quote-page'))),
      (event.clientX - box.left) / box.width, (event.clientY - box.top) / box.height)
    if (!mark) return false
    highlights.setError('')
    setDraft(draftOf(mark.record))
    return true
  }

  const at = selected?.at
  const button = (label: string, action: Parameters<typeof act>[0], disabled = false) =>
    <button type="button" className={styles.control} disabled={disabled} onClick={() => at && act(action, at)}>{label}</button>
  return {
    marks, tap,
    /** The footer's button for selecting with the keyboard. */
    selectButton: book && <button className={styles.control} type="button" title="Select passage"
      onClick={selectPassage}>Select passage</button>,
    selectPassage: book && selectPassage,
    notes: book ? (close: () => void) => <NotesPanel records={live} chapters={book.contents ?? []}
      pageCount={total} title={book.title} authors={book.authors}
      go={(record) => { go(highlightPage(record.value.locator)); close() }}
      edit={(record) => { highlights.setError(''); setDraft(draftOf(record)) }} /> : undefined,
    overlay: book && <>
      {selected && !draft && <div className={styles.pdfSelection} role="toolbar" aria-label="Selected text" data-pdf-selection=""
        style={{ left: `clamp(8rem, ${selected.x}px, calc(100vw - 8rem))`, top: `min(${selected.y + 10}px, calc(100dvh - 4.5rem))` }}
        onPointerDown={(event) => event.preventDefault()} onMouseDown={(event) => event.preventDefault()}>
        {at ? <>
          {button('Highlight', 'highlight', highlights.saving)}
          {button('Note', 'note')}
          {lookupTerm(at.text.highlight) && button('Look up', 'lookup', wordLookup.busy)}
          {button('Translate', 'translate', wordLookup.busy)}
          {button('Search', 'search')}
        </> : <span>Select text on one page at a time.</span>}
        <button className={styles.control} type="button" aria-label="Clear selection" onClick={deselect}>×</button>
        {highlights.error && <span role="alert">{highlights.error}</span>}
      </div>}
      {passages && <PassageDialog passages={passages} close={() => setPassages(undefined)} apply={(action, anchor) => {
        setPassages(undefined)
        act(action, anchor)
      }} />}
      {draft && <HighlightDialog existing={draft.updatedAt > 0} quote={draft.quote} note={draft.note} color={draft.color}
        change={(next) => setDraft({ ...draft, ...next })} close={() => setDraft(undefined)}
        save={() => { void highlights.save(draft).then((ok) => { if (ok) setDraft(undefined) }) }}
        remove={() => { void highlights.save(draft, true).then((ok) => { if (ok) setDraft(undefined) }) }}
        saving={highlights.saving} error={highlights.error} />}
    </>,
  }
}
