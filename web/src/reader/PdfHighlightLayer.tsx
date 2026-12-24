import { useContext, useEffect, useRef } from 'react'
import { lineTints, pdfTints } from './highlightTints'
import { PdfMarks } from './pdfQuotes'
import styles from './reader.module.css'

/** The highlights on a PDF page (B6.5), from any client: boxes over the drawing, under the selectable text. */
export function PdfHighlightLayer({ page }: { page: number }) {
  const marks = useContext(PdfMarks)
  const here = marks?.pages.get(page)
  const host = useRef<HTMLDivElement>(null)
  const focused = here?.find(({ record }) => record.id === marks?.focused)?.record.id
  useEffect(() => {
    if (focused) host.current?.querySelector('[data-focused]')?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
  }, [focused])
  if (!here) return null
  return <div className={styles.pdfMatchHost} ref={host} aria-hidden="true">
    {here.flatMap(({ record, rects }) => rects.map(([left, top, right, bottom], i) => <i key={`${record.id}-${i}`}
      data-pdf-highlight={record.id} data-focused={record.id === focused ? '' : undefined} data-note={i === 0 && record.value.note?.trim() ? '' : undefined} style={{
        left: `${left * 100}%`, top: `${top * 100}%`, width: `${(right - left) * 100}%`, height: `${(bottom - top) * 100}%`,
        ...(record.value.style === 'underline'
          ? { borderBlockEnd: `2px solid ${(lineTints[record.value.color ?? 'paper'] ?? lineTints.paper)[marks?.dark ? 1 : 0]}`, borderRadius: 0 }
          : { background: (pdfTints[record.value.color ?? 'paper'] ?? pdfTints.paper)[marks?.dark ? 1 : 0] }),
      }} />))}
  </div>
}
