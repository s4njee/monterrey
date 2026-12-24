import { useEffect, useState, type CSSProperties, type ReactNode } from 'react'
import { TypeSizeControls, type TypographyControlProps } from './TypographyControls'
import { typeMeasure } from './typography'
import { flowText } from './pdfFlow'
import { marginChars } from './readingDefaults'
import { fontFamily, fontScale, fontStack, type ReadingFont, type ReadingSettings } from './readingSettings'
import styles from './reader.module.css'

export type PdfPageWords = { text: string; recognised?: boolean }

/** A PDF page as flowing text in the reading font (backlog B6.7), without the positions needed to select it on the
 *  page. `scan` is shown under it: what can be done about a page that has no text. */
export function PdfPageText({ page, total, seek, read, reading, typography, scan }: {
  page: number; total: number; seek: (page: number) => void
  read: (page: number) => Promise<PdfPageWords>
  reading: ReadingSettings; typography?: TypographyControlProps; scan?: ReactNode
}) {
  const [words, setWords] = useState<PdfPageWords>()
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    let active = true
    read(page).then(
      (value) => { if (active) setWords(value) },
      () => { if (active) setFailed(true) },
    )
    return () => { active = false }
  }, [page, read])
  const paragraphs = words && flowText(words.text)
  const type = typography?.type
  // A PDF has no font to call its own here: it reads in the default one.
  const family = fontFamily((type?.font ?? reading.font) as ReadingFont) ?? 'Literata'
  const look: CSSProperties = {
    fontFamily: fontStack(family),
    fontSize: type ? `${type.size}px` : `${fontScale(reading.textSize)}rem`,
    lineHeight: type?.lineHeight ?? reading.lineHeight,
    maxInlineSize: `${type ? typeMeasure(type) : marginChars[reading.margins]}ch`,
    textAlign: (type?.justify ?? reading.justify) ? 'justify' : 'start',
    hyphens: (type?.hyphens ?? reading.hyphens) ? 'auto' : 'manual',
    letterSpacing: `${type?.letter ?? reading.letterSpacing}em`,
    wordSpacing: `${type?.word ?? reading.wordSpacing}em`,
    '--paragraph': `${type?.paragraph || reading.paragraphSpacing || 0.8}em`,
  } as CSSProperties
  return <div className={styles.pageText}>
    <div className={styles.pageTextNav}>
      <button type="button" className={styles.control} disabled={page <= 1} onClick={() => seek(page - 1)}>‹ Previous page</button>
      <span>Page {page} of {total}</span>
      <button type="button" className={styles.control} disabled={page >= total} onClick={() => seek(page + 1)}>Next page ›</button>
    </div>
    <div className={styles.pageTextBody} data-page-text={page} tabIndex={0} role="region" aria-label={`Text of page ${page}`}
      onKeyDown={(event) => {
        // All of this page's words, not all of the reader's.
        if (event.key.toLowerCase() !== 'a' || !(event.ctrlKey || event.metaKey) || event.shiftKey || event.altKey) return
        event.preventDefault()
        event.stopPropagation()
        getSelection()?.selectAllChildren(event.currentTarget)
      }}>
      {/* As wide as the text, so what's under it lines up with it. */}
      <div className={styles.pageTextColumn} style={{ fontFamily: look.fontFamily, fontSize: look.fontSize, maxInlineSize: look.maxInlineSize }}>
        {failed ? <p role="alert">Could not read the text on page {page}.</p>
          : !paragraphs ? <p role="status">Loading page {page} text…</p>
          : paragraphs.length ? <div style={look} dir="auto">{paragraphs.map((line, index) => <p key={index}>{line}</p>)}</div>
          : <p role="status">This page has no text: it’s a picture, as in a scan. You can still read it as a page.</p>}
        {words?.recognised && <p className={`t-caption ${styles.pageTextNote}`}>Read from a scan, so some words may be wrong.</p>}
        {scan && <div className={styles.pageTextNote}>{scan}</div>}
      </div>
    </div>
    {typography && type && <TypeSizeControls size={type.size} change={typography.change}
      canReset={typography.saved.size !== undefined} />}
  </div>
}
