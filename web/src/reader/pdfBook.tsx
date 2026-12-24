import { api, bookPath } from '../api'
import { desktop } from '../platform'
import type { ComicManifest } from './comicPages'
import type { PagedBook } from './pagedBook'
import { pdfLocator, restorePdf } from './pdfLocator'
import PdfPage from './PdfPage'
import { openPdfDocument, type LocalPdfFile, type PdfPasswordRequest } from './pdfDocument'
import { readPdfOutline, type PdfOutlineEntry } from './pdfOutline'
import { pdfFinder, pdfText } from './pdfText'
import { pdfGeometry } from './pdfGeometry'
import { findPdfCrop } from './pdfInk'

/**
 * Opens a PDF with the geometry already indexed by the server or desktop library.
 * The renderer requests file ranges as it needs them.
 */
export async function openPdf(id: string, signal: AbortSignal, onReadError: (error: Error) => void,
  onPassword?: PdfPasswordRequest): Promise<PagedBook> {
  const path = bookPath(id)
  const manifest = await api<ComicManifest & { localPdf?: LocalPdfFile; remotePdf?: LocalPdfFile }>('GET', `${path}/pages`, undefined, { signal })
  if (desktop && !manifest.localPdf && !manifest.remotePdf) throw new Error('Open this server PDF in your browser, or open a local PDF file in Monterrey.')
  let monitor: number | undefined
  let closed = false
  const stopMonitor = () => {
    closed = true
    clearTimeout(monitor)
  }
  const report = (error: Error) => {
    if (closed || signal.aborted) return
    stopMonitor()
    onReadError(error)
  }
  const local = manifest.localPdf
  const { doc, close, interrupted } = await openPdfDocument(`${path}/file`, signal, { local: local ?? manifest.remotePdf, onReadError: report, onPassword })
  try {
    if (local?.locked) {
      // Never store decrypted metadata or page geometry in the profile.
      const pages = await Promise.race([pdfGeometry(doc, signal), interrupted])
      manifest.pages = pages.map(({ width, height }, index) => ({ index, width, height, spread: width > height }))
    } else if (doc.numPages !== manifest.pages.length) throw new Error('The PDF pages have changed. Open the file again.')
  } catch (error) {
    await close()
    throw error
  }
  async function verifyFile() {
    if (closed || signal.aborted || !local) return
    try {
      await api('GET', `${path}/file/status?revision=${encodeURIComponent(local.revision)}`, undefined, { signal })
      if (!closed && !signal.aborted) monitor = window.setTimeout(() => { void verifyFile() }, 3000)
    } catch (error) {
      report(error instanceof Error ? error : new Error(String(error)))
      void close()
    }
  }
  // Small PDFs can be fully cached. Check the source even when page turns need no more ranges.
  if (local) monitor = window.setTimeout(() => { void verifyFile() }, 3000)
  const labels = await doc.getPageLabels().catch(() => null)
  let outline: Promise<PdfOutlineEntry[]> | undefined
  return {
    manifest,
    pageLabels: labels ?? undefined,
    outline: () => outline ??= readPdfOutline(doc, signal).catch(() => []),
    find: pdfFinder(doc),
    pageText: async (number) => pdfText(await (await doc.getPage(number)).getTextContent()).value,
    pageRuns: async (number) => pdfText(await (await doc.getPage(number)).getTextContent()),
    findCrop: (stop) => findPdfCrop(doc, AbortSignal.any([signal, stop])),
    renderPage: (page, width, lazy, match) => <PdfPage doc={doc} page={page} width={width} lazy={lazy} match={match} />,
    preview: (page, width = 120) => <PdfPage doc={doc} page={page} width={width} lazy={false} density={1} />,
    prefetch: (page) => { doc.getPage(page.index + 1).catch(() => undefined) },
    locator: (_, index, total) => pdfLocator(index, total),
    restore: (pages, locator) => restorePdf(pages.length, locator),
    close: () => { stopMonitor(); void close() },
  }
}
