import { useEffect, useState } from 'react'
import { TypeSizeControls, type TypographyControlProps } from './TypographyControls'
import { typeMeasure } from './typography'
import styles from './reader.module.css'

/** The text in reading order, independent of the positioning needed to select it on the canvas. */
export function PdfPageText({ page, read, typography }: { page: number; read: (page: number) => Promise<string>; typography?: TypographyControlProps }) {
  const [text, setText] = useState<string>()
  const [failed, setFailed] = useState(false)
  useEffect(() => {
    let active = true
    read(page).then(
      (value) => { if (active) setText(value.trim()) },
      () => { if (active) setFailed(true) },
    )
    return () => { active = false }
  }, [page, read])
  if (failed) return <p role="alert">Could not read the text on page {page}.</p>
  if (text === undefined) return <p role="status">Loading page {page} text…</p>
  if (!text) return <p role="status">Page {page} has no searchable text. Scanned or image-only pages can still be viewed in the PDF.</p>
  const type = typography?.type
  return <div className={styles.pdfTranscript}>
    <label className={styles.pdfTranscript}>
      <span>Text on page {page}</span>
      <textarea readOnly value={text} rows={11} dir="auto" style={type ? {
        fontSize: `${type.size}px`, lineHeight: type.lineHeight,
        maxInlineSize: `min(100%, ${typeMeasure(type)}ch)`, paddingInline: `min(12%, ${type.padding}px)`,
      } : undefined} />
    </label>
    {typography && type && <TypeSizeControls size={type.size} change={typography.change}
      canReset={typography.saved.size !== undefined} />}
  </div>
}
