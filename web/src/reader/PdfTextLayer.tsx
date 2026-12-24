import { useContext, useEffect, useRef, useState } from 'react'
import { TextLayer, type PDFDocumentProxy } from 'pdfjs-dist'
import type { PdfHit } from './pdfText'
import { pdfHighlightAt } from './pdfHighlights'
import { PdfMarks, pdfTextRange } from './pdfQuotes'
import { textOffsets } from './quotes'
import styles from './reader.module.css'

export function PdfTextLayer({ doc, page, width, match }: {
  doc: PDFDocumentProxy; page: number; width: number; match?: PdfHit
}) {
  const host = useRef<HTMLDivElement>(null)
  const markers = useRef<HTMLDivElement>(null)
  const scrolled = useRef<PdfHit | undefined>(undefined)
  const marks = useContext(PdfMarks)
  const [layer, setLayer] = useState<TextLayer>()
  const [scan, setScan] = useState(false)
  useEffect(() => {
    const root = host.current
    if (!root || width < 1) return
    let cancelled = false
    let render: TextLayer | undefined
    const container = document.createElement('div')
    container.className = styles.pdfTextLayer
    root.replaceChildren(container)
    const paint = async () => {
      const source = await doc.getPage(page)
      const content = await source.getTextContent()
      if (cancelled) return
      const hasText = content.items.some((item) => 'str' in item && !!item.str.trim())
      setScan(!hasText)
      if (!hasText) return
      const viewport = source.getViewport({ scale: width / source.getViewport({ scale: 1 }).width })
      const rotated = viewport.rotation % 180 !== 0
      const pageWidth = rotated ? viewport.height : viewport.width
      const pageHeight = rotated ? viewport.width : viewport.height
      const scale = viewport.scale * viewport.userUnit
      render = new TextLayer({ textContentSource: content, container, viewport })
      container.style.width = `${pageWidth}px`
      container.style.height = `${pageHeight}px`
      container.style.setProperty('--total-scale-factor', String(scale))
      await render.render()
      render.textDivs.forEach((span, index) => { span.dataset.quoteItem = String(index) })
      if (!cancelled) setLayer(render)
    }
    void paint().catch(() => { /* A text-layer failure must not hide the rendered page. */ })
    return () => {
      cancelled = true
      render?.cancel()
      container.remove()
    }
  }, [doc, page, width])

  useEffect(() => {
    const root = markers.current
    if (!root) return
    root.replaceChildren()
    if (!layer) return
    const bounds = root.getBoundingClientRect()
    if (match?.first && match.last) {
      let mark: HTMLElement | undefined
      for (const rect of pdfTextRange(layer.textDivs, { first: match.first, last: match.last })?.getClientRects() ?? []) {
        if (!rect.width || !rect.height) continue
        const box = document.createElement('span')
        box.setAttribute('data-pdf-match', '')
        box.style.left = `${rect.left - bounds.left}px`
        box.style.top = `${rect.top - bounds.top}px`
        box.style.width = `${rect.width}px`
        box.style.height = `${rect.height}px`
        root.append(box)
        mark ??= box
      }
      if (mark && scrolled.current !== match) {
        mark.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        scrolled.current = match
      }
    }
  }, [layer, match, page])

  // Quotes from before highlights had boxes get them once their page is drawn, for every client.
  const unplaced = marks?.unplaced.get(page), place = marks?.place, total = marks?.total
  useEffect(() => {
    if (!layer || !unplaced || !place || !total || !host.current) return
    for (const record of unplaced) {
      const offsets = textOffsets(record.value.locator)
      const range = offsets && pdfTextRange(layer.textDivs, offsets)
      const locator = range && pdfHighlightAt(host.current, range, total)
      if (locator) place(record, locator)
    }
  }, [layer, unplaced, place, total])

  return <>
    <div ref={host} className={styles.pdfTextHost} data-pdf-text="" data-quote-page={page} />
    <div ref={markers} className={styles.pdfMatchHost} aria-hidden="true" />
    {scan && <span className={styles.pdfScanNotice}>No searchable text on this page.</span>}
  </>
}
