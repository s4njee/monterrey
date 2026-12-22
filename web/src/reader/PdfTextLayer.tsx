import { useContext, useEffect, useRef, useState } from 'react'
import { TextLayer, type PDFDocumentProxy } from 'pdfjs-dist'
import type { PdfHit } from './pdfText'
import { PdfQuotes, pdfQuoteRange } from './pdfQuotes'
import styles from './reader.module.css'

export function PdfTextLayer({ doc, page, width, match }: {
  doc: PDFDocumentProxy; page: number; width: number; match?: PdfHit
}) {
  const host = useRef<HTMLDivElement>(null)
  const markers = useRef<HTMLDivElement>(null)
  const scrolled = useRef<PdfHit | undefined>(undefined)
  const scrolledQuote = useRef<string | undefined>(undefined)
  const quotes = useContext(PdfQuotes)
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
    function paint(range: Range | undefined, attribute: 'data-pdf-match' | 'data-pdf-quote') {
      let first: HTMLElement | undefined
      for (const rect of range?.getClientRects() ?? []) {
        if (!rect.width || !rect.height) continue
        const mark = document.createElement('span')
        mark.setAttribute(attribute, '')
        mark.style.left = `${rect.left - bounds.left}px`
        mark.style.top = `${rect.top - bounds.top}px`
        mark.style.width = `${rect.width}px`
        mark.style.height = `${rect.height}px`
        root?.append(mark)
        first ??= mark
      }
      return first
    }
    for (const quote of quotes?.pages.get(page) ?? []) {
      if (quote.anchor.format !== 'pdf') continue
      const mark = paint(pdfQuoteRange(layer.textDivs, quote.anchor), 'data-pdf-quote')
      if (mark && quotes?.focused === quote.id && scrolledQuote.current !== quote.id) {
        mark.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        scrolledQuote.current = quote.id
      }
    }
    if (match?.first && match.last) {
      const mark = paint(pdfQuoteRange(layer.textDivs, { format: 'pdf', page, first: match.first, last: match.last }), 'data-pdf-match')
      if (mark && scrolled.current !== match) {
        mark.scrollIntoView({ block: 'nearest', inline: 'nearest' })
        scrolled.current = match
      }
    }
  }, [layer, match, page, quotes])

  return <>
    <div ref={host} className={styles.pdfTextHost} data-pdf-text="" data-quote-page={page} />
    <div ref={markers} className={styles.pdfMatchHost} aria-hidden="true" />
    {scan && <span className={styles.pdfScanNotice}>No searchable text on this page.</span>}
  </>
}
