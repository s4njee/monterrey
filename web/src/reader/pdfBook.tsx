import { getDocument, GlobalWorkerOptions, type PDFDocumentProxy } from 'pdfjs-dist'
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url'
import { api, bookPath } from '../api'
import type { ComicManifest } from './comicPages'
import type { PagedBook } from './pagedBook'
import { pdfLocator, restorePdf } from './pdfLocator'
import PdfPage from './PdfPage'

GlobalWorkerOptions.workerSrc = workerUrl

/**
 * Opens a PDF for the paged reader. Page sizes come from the server, so the layout
 * is ready before pdf.js has read anything; the file is then fetched in ranges as
 * pages are drawn, so a large PDF doesn't have to download first.
 */
export async function openPdf(id: string, signal: AbortSignal): Promise<PagedBook> {
  const manifest = await api<ComicManifest>('GET', `${bookPath(id)}/pages`, undefined, { signal })
  const task = getDocument({
    url: `${bookPath(id)}/file`,
    disableAutoFetch: true,
    disableStream: true,
    // Fewer, larger ranges: each request costs a round trip, which is slow through a tunnel.
    rangeChunkSize: 1 << 20,
    wasmUrl: '/pdfjs/wasm/',
    cMapUrl: '/pdfjs/cmaps/',
    standardFontDataUrl: '/pdfjs/standard_fonts/',
    iccUrl: '/pdfjs/iccs/',
  })
  const abort = () => { void task.destroy() }
  signal.addEventListener('abort', abort)
  let doc: PDFDocumentProxy
  try {
    doc = await task.promise
  } catch (e) {
    void task.destroy()
    throw new Error(`This PDF could not be opened: ${(e as Error).message}`, { cause: e })
  } finally {
    signal.removeEventListener('abort', abort)
  }
  return {
    manifest,
    renderPage: (page, width, lazy) => <PdfPage doc={doc} page={page} width={width} lazy={lazy} />,
    preview: (page) => <PdfPage doc={doc} page={page} width={120} lazy={false} density={1} />,
    prefetch: (page) => { doc.getPage(page.index + 1).catch(() => undefined) },
    locator: (_, index, total) => pdfLocator(index, total),
    restore: (pages, locator) => restorePdf(pages.length, locator),
    close: () => { void task.destroy() },
  }
}
