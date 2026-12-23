import type { Mark } from './marks'
import styles from './reader.module.css'

/** The sign in the corner of a page with a bookmark or a page note (B4.2). */
export function MarkCorner({ here, open }: { here: Mark[]; open: () => void }) {
  const bookmark = here.some((mark) => mark.kind === 'bookmark')
  const note = here.some((mark) => mark.kind === 'pageNote')
  if (!bookmark && !note) return null
  const label = bookmark && note ? 'This page has a bookmark and a note' : bookmark ? 'This page is bookmarked' : 'This page has a note'
  return <button type="button" className={styles.markCorner} aria-label={label} title={label} onClick={open}
    data-bookmark={bookmark || undefined} data-note={note || undefined}>
    {note && <svg width="16" height="18" viewBox="0 0 16 18" aria-hidden="true">
      <path d="M1.5 1.5h13v10l-4 4h-9z" fill="var(--color-sheet)" stroke="currentColor" strokeWidth="1.3" strokeLinejoin="round" />
      <path d="M4 5.5h8M4 8.5h8M4 11.5h4" stroke="currentColor" strokeWidth="1.2" />
    </svg>}
    {bookmark && <svg width="16" height="26" viewBox="0 0 16 26" aria-hidden="true">
      <path d="M0 0h16v26l-8-6-8 6z" fill="currentColor" />
    </svg>}
  </button>
}
