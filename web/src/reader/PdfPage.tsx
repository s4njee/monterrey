import { useEffect, useRef, useState } from 'react'
import { RenderingCancelledException, type PDFDocumentProxy, type RenderTask } from 'pdfjs-dist'
import { pageAspect, type ComicPage } from './comicPages'
import { cropStyle } from './comicEdges'
import { PdfHighlightLayer } from './PdfHighlightLayer'
import { PdfTextLayer } from './PdfTextLayer'
import type { PdfHit } from './pdfText'
import styles from './reader.module.css'

/** Canvas pixels per page at most: enough for a sharp zoomed page, not enough to run out of memory. */
const MAX_PIXELS = 16_000_000

/** One PDF page drawn to a canvas. A new drawing replaces the old one only when it's done, so zooming doesn't flash. */
export default function PdfPage({ doc, page, width, lazy, density, match }: {
  doc: PDFDocumentProxy
  page: ComicPage
  width: number
  lazy: boolean
  density?: number
  match?: PdfHit
}) {
  const box = useRef<HTMLDivElement>(null)
  const [failure, setFailure] = useState('')
  const [retry, setRetry] = useState(0)
  const number = page.index + 1
  // With its margins cropped (B6.4) a page is drawn whole, and its box shows the part that's kept.
  const crop = page.crop
  const drawn = crop ? width / (crop.right - crop.left) : width

  useEffect(() => {
    const target = box.current
    if (!target) return
    // Pages away from the reader give their canvas back: a long scroll would otherwise keep them all.
    if (lazy) {
      target.replaceChildren()
      return
    }
    if (drawn < 1) return
    let task: RenderTask | undefined
    let cancelled = false
    doc.getPage(number).then((pdfPage) => {
      if (cancelled) return
      const natural = pdfPage.getViewport({ scale: 1 })
      let scale = drawn * (density ?? window.devicePixelRatio ?? 1) / natural.width
      const pixels = natural.width * natural.height * scale * scale
      if (pixels > MAX_PIXELS) scale *= Math.sqrt(MAX_PIXELS / pixels)
      const viewport = pdfPage.getViewport({ scale })
      const canvas = document.createElement('canvas')
      canvas.width = Math.ceil(viewport.width)
      canvas.height = Math.ceil(viewport.height)
      task = pdfPage.render({ canvas, viewport })
      return task.promise.then(() => {
        if (!cancelled) target.replaceChildren(canvas)
      })
    }).catch((e: unknown) => {
      if (!cancelled && !(e instanceof RenderingCancelledException)) setFailure((e as Error).message || 'drawing failed')
    })
    return () => {
      cancelled = true
      task?.cancel()
    }
  }, [doc, number, drawn, lazy, density, retry])

  return <div className={`${styles.comicPage} ${styles.pdfPage}`} data-comic-page={number}
    role={!lazy && density === undefined ? 'group' : undefined} aria-label={!lazy && density === undefined ? `PDF page ${number}` : undefined}
    style={{ width, aspectRatio: pageAspect(page) }}>
    <div className={styles.pdfSheet} style={cropStyle(crop)}>
      <div ref={box} className={styles.pdfCanvas} data-pdf-canvas="" aria-hidden="true" />
      {!lazy && !failure && density === undefined && <PdfHighlightLayer page={number} />}
      {!lazy && !failure && density === undefined && <PdfTextLayer doc={doc} page={number} width={drawn} match={match} />}
    </div>
    {failure && <div className={styles.comicPageError}>
      <p role="alert">Could not display PDF page {number}.</p>
      <button className={styles.control} type="button" onClick={() => {
        setFailure('')
        setRetry((n) => n + 1)
      }}>Retry page {number}</button>
    </div>}
  </div>
}
