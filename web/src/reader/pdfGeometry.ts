import type { PDFDocumentProxy } from 'pdfjs-dist'

export async function pdfGeometry(doc: PDFDocumentProxy, signal: AbortSignal) {
  if (!doc.numPages) throw new Error('This PDF has no pages. Open a complete copy of the file.')
  const pages = []
  for (let number = 1; number <= doc.numPages; number++) {
    signal.throwIfAborted()
    const page = await doc.getPage(number)
    const { width, height } = page.getViewport({ scale: 1 })
    if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 0 || height <= 0 ||
      width > 0xffffffff || height > 0xffffffff) {
      throw new Error(`Page ${number} has invalid dimensions. Open a valid copy of the PDF.`)
    }
    pages.push({ width: Math.max(1, Math.round(width)), height: Math.max(1, Math.round(height)) })
  }
  signal.throwIfAborted()
  return pages
}
