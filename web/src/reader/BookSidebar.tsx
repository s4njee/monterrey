import { useId, useLayoutEffect, useRef, useState, type ReactNode } from 'react'
import type { NoteRecord } from './notes'
import { placeOf, quoteOf } from './quotes'
import { BookNotes, type ReaderNotes } from './BookNotes'
import { MarksPanel, type ReaderMarks } from './MarksPanel'
import styles from './reader.module.css'

const bookTabs = ['Pages', 'Quotes', 'Notes', 'Bookmarks'] as const
export type BookTab = typeof bookTabs[number]
export type BookSidebarContent = {
  thumbnail?: (page: number) => ReactNode
  pageLabel?: (page: number) => ReactNode
  /** The page's number as the book prints it. */
  printed?: (page: number) => string | undefined
  reflow?: boolean
  quotesAvailable: boolean
  quotes?: NoteRecord[]
  quoteError?: string
  quoteSaved?: number
  removing?: string
  openQuote?: (quote: NoteRecord) => void
  removeQuote?: (quote: NoteRecord) => void
  notes?: ReaderNotes
  /** Whether what's saved here syncs (B7.6). */
  syncs: string
}

export function BookSidebar({ content, tab, setTab, current, total, seek, legacyNotes, marks, afterMark, close, sent }: {
  content: BookSidebarContent; tab: BookTab; setTab: (tab: BookTab) => void
  current: number; total: number; seek: (page: number) => void
  legacyNotes?: () => void; close: () => void
  marks?: ReaderMarks; afterMark: () => void
  /** Changes when a note or quote made on the page chose the tab, instead of the reader. */
  sent: string
}) {
  const id = useId()
  const [confirm, setConfirm] = useState<NoteRecord>()
  const tabs = marks ? bookTabs : bookTabs.slice(0, -1)
  return <aside id="book-sidebar" className={styles.bookSidebar} aria-label="Book sidebar" data-book-sidebar="">
    <div className={styles.bookTabs}>
      {/* Orca takes a change of tab for a move to it, away from a new note's field, and then takes what's
          typed for its own commands (B15.4). New tabs haven't changed. */}
      <div key={sent} role="tablist" aria-label="Book sidebar views" onKeyDown={(event) => {
        const step = event.key === 'ArrowRight' ? 1 : event.key === 'ArrowLeft' ? -1 :
          event.key === 'ArrowDown' ? 2 : event.key === 'ArrowUp' ? -2 : 0
        const index = event.key === 'Home' ? 0 : event.key === 'End' ? tabs.length - 1
          : step ? (tabs.indexOf(tab) + step + tabs.length) % tabs.length : -1
        if (index < 0) return
        event.preventDefault()
        setTab(tabs[index])
        event.currentTarget.querySelectorAll('button')[index]?.focus()
      }}>
        {tabs.map((label) => <button key={label} type="button" className={styles.control}
          role="tab" id={`${id}-${label}`} aria-controls={`${id}-view`} aria-selected={tab === label}
          tabIndex={tab === label ? 0 : -1} onClick={() => setTab(label)}>{label}</button>)}
      </div>
      <button type="button" className={styles.control} aria-label="Hide book sidebar" onClick={close}>×</button>
    </div>
    <div id={`${id}-view`} role="tabpanel" aria-labelledby={`${id}-${tab}`} className={styles.bookTabPane}>
      {tab !== 'Pages' && <p className={styles.pageSidebarHint} data-syncs="">{content.syncs}</p>}
      {tab === 'Pages' && <BookPages content={content} current={current} total={total} seek={seek} />}
      {tab === 'Quotes' && <>
        {!content.quotesAvailable ? <p>Select a book with readable text to save quotes.</p>
          : content.quotes?.length === 0 ? <p>Select some text, then right-click and choose <strong>Quote</strong>.</p>
            : content.quotes === undefined && !content.quoteError ? <p role="status">Loading quotes…</p> : null}
        {content.quoteError && <p role="alert">{content.quoteError}</p>}
        {!!content.quotes?.length && <ul className={styles.quoteList}>
          {content.quotes.map((quote) => <li key={quote.id}>
            <button type="button" className={styles.quoteJump} onClick={() => content.openQuote?.(quote)}
              title="Go to quote"><span>{quoteOf(quote)}</span>
              <small>{placeOf(quote).locations?.position ? `Page ${placeOf(quote).locations?.position}` : 'Go to passage'}{quote.value.note?.trim() && ' · has a note'}</small>
            </button>
            {confirm?.id === quote.id ? <div className={styles.noticeActions}>
              <button type="button" className={styles.control} disabled={content.removing === quote.id}
                onClick={() => { content.removeQuote?.(quote); setConfirm(undefined) }}>{quote.value.note?.trim() ? 'Remove quote and its note' : 'Remove quote'}</button>
              <button type="button" className={styles.control} onClick={() => setConfirm(undefined)}>Cancel</button>
            </div> : <button type="button" className={styles.control} aria-label="Remove this quote"
              onClick={() => setConfirm(quote)}>Remove…</button>}
          </li>)}
        </ul>}
      </>}
      {tab === 'Notes' && content.notes && <BookNotes notes={content.notes} current={current} total={total} legacy={legacyNotes} />}
      {tab === 'Bookmarks' && marks && <MarksPanel marks={marks} afterJump={afterMark} />}
    </div>
  </aside>
}

function BookPages({ content, current, total, seek }: {
  content: BookSidebarContent; current: number; total: number; seek: (page: number) => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  const height = content.thumbnail ? 164 : 52
  const [viewport, setViewport] = useState({ scroll: 0, height: 480 })
  useLayoutEffect(() => {
    const node = ref.current
    if (!node) return
    const resize = new ResizeObserver(() => setViewport({ scroll: node.scrollTop, height: node.clientHeight }))
    resize.observe(node)
    return () => resize.disconnect()
  }, [])
  useLayoutEffect(() => {
    const node = ref.current
    if (!node || current < 1) return
    const y = (current - 1) * height
    if (y < node.scrollTop || y + height > node.scrollTop + node.clientHeight) node.scrollTop = y
    setViewport({ scroll: node.scrollTop, height: node.clientHeight })
  }, [current, height, total])
  const start = Math.max(0, Math.min(total - 1, Math.floor(viewport.scroll / height) - 1))
  const end = Math.min(total, Math.ceil((viewport.scroll + viewport.height) / height) + 2)
  return <>
    {content.reflow && <p className={styles.pageSidebarHint}>Reading positions for this reflowable EPUB.</p>}
    <div ref={ref} className={styles.pageStrip} tabIndex={0} aria-label="Scrollable page list" onScroll={(event) => {
      const node = event.currentTarget
      setViewport({ scroll: node.scrollTop, height: node.clientHeight })
    }}>
      {!total && <p role="status">Loading pages…</p>}
      <ol aria-label="Book pages" style={{ paddingBlockStart: start * height, paddingBlockEnd: (total - end) * height }}>
        {Array.from({ length: Math.max(0, end - start) }, (_, i) => start + i + 1).map((number) =>
          <li key={number} style={{ blockSize: height }}>
            <button type="button" aria-current={number === current ? 'page' : undefined}
              aria-label={`Page ${content.printed?.(number) ?? number}`} onClick={() => seek(number)}>
              {content.thumbnail && <span className={styles.sidebarThumbnail} aria-hidden="true">{content.thumbnail(number)}</span>}
              <span>Page {content.printed?.(number) ?? number}</span>
              {content.pageLabel && <small>{content.pageLabel(number)}</small>}
            </button>
          </li>)}
      </ol>
    </div>
  </>
}
