import { useContext } from 'react'
import { pdfTints } from './highlightTints'
import { PdfMarks } from './pdfQuotes'
import styles from './reader.module.css'

/** The highlights on a PDF page (B6.5), from any client: boxes over the drawing, under the selectable text. */
export function PdfHighlightLayer({ page }: { page: number }) {
  const marks = useContext(PdfMarks)
  const here = marks?.pages.get(page)
  if (!here) return null
  return <div className={styles.pdfMatchHost} aria-hidden="true">
    {here.flatMap(({ record, rects }) => rects.map(([left, top, right, bottom], i) => <i key={`${record.id}-${i}`}
      data-pdf-highlight={record.id} data-note={i === 0 && record.value.note?.trim() ? '' : undefined} style={{
        left: `${left * 100}%`, top: `${top * 100}%`, width: `${(right - left) * 100}%`, height: `${(bottom - top) * 100}%`,
        background: (pdfTints[record.value.color ?? 'paper'] ?? pdfTints.paper)[marks?.dark ? 1 : 0],
      }} />))}
  </div>
}
