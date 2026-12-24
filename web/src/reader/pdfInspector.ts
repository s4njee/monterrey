import { InvalidPDFException, PasswordException, PDFWorker, type PDFDocumentProxy } from 'pdfjs-dist'
import { bookPath } from '../api'
import { openPdfDocument, type LocalPdfFile } from './pdfDocument'
import { pdfGeometry } from './pdfGeometry'
import { pdfText } from './pdfText'

export type PdfJob = LocalPdfFile & { id: string; token: number; coverOnly?: boolean; text?: boolean }

export function pdfInspector() {
  const worker = PDFWorker.create({})
  return {
    async inspect(job: PdfJob, signal: AbortSignal) {
      try {
        const { doc, close, interrupted } = await openPdfDocument(`${bookPath(job.id)}/file`, signal, { local: job, worker })
        try {
          return await Promise.race([job.text ? pageTexts(doc, signal) : job.coverOnly ? pdfCover(doc, signal).then((cover) => ({ status: 'cover', cover }))
            : inspectPages(doc, signal), interrupted])
        } finally {
          await close()
        }
      } catch (error) {
        if (signal.aborted) throw error
        if (job.coverOnly) return { status: 'cover' }
        if (error instanceof PasswordException) return { status: 'locked' }
        const message = error instanceof InvalidPDFException
            ? 'This PDF is damaged or has no readable pages. Open a complete copy of the file.'
            : error instanceof Error ? error.message : 'This PDF could not be read. Open a complete copy of the file.'
        return { status: 'failed', message }
      }
    },
    close: () => worker.destroy(),
  }
}

/** The most text kept of one book, as the core and the server have it. */
const mostText = 8 << 20

/** Each page's text, for the search inside books (B17.5). */
async function pageTexts(doc: PDFDocumentProxy, signal: AbortSignal) {
  const pages: string[] = []
  let length = 0
  for (let number = 1; number <= doc.numPages && length < mostText; number++) {
    signal.throwIfAborted()
    const page = await doc.getPage(number)
    const { value } = pdfText(await page.getTextContent())
    page.cleanup()
    length += value.length
    pages.push(value)
  }
  return { status: 'text', pages }
}

async function inspectPages(doc: PDFDocumentProxy, signal: AbortSignal) {
  const metadata = await doc.getMetadata().catch(() => undefined)
  const pages = await pdfGeometry(doc, signal)
  const title = (metadata?.info as { Title?: unknown } | undefined)?.Title
  return { status: 'ready', title: typeof title === 'string' ? title : undefined, pages, cover: await pdfCover(doc, signal) }
}

async function pdfCover(doc: PDFDocumentProxy, signal: AbortSignal) {
  try {
    signal.throwIfAborted()
    const page = await doc.getPage(1)
    const natural = page.getViewport({ scale: 1 })
    const viewport = page.getViewport({ scale: Math.min(480 / natural.width, 640 / natural.height, 1) })
    const canvas = document.createElement('canvas')
    canvas.width = Math.max(1, Math.min(480, Math.ceil(viewport.width)))
    canvas.height = Math.max(1, Math.min(640, Math.ceil(viewport.height)))
    signal.throwIfAborted()
    const render = page.render({ canvas, viewport, background: '#fff' })
    const cancel = () => render.cancel()
    signal.addEventListener('abort', cancel, { once: true })
    try {
      await render.promise
      signal.throwIfAborted()
      const value = canvas.toDataURL('image/jpeg', .82).split(',')[1]
      return value?.length <= 400_000 ? value : undefined
    } finally {
      signal.removeEventListener('abort', cancel)
      canvas.width = canvas.height = 0
    }
  } catch {
    signal.throwIfAborted()
    // A missing thumbnail must not stop a readable PDF from opening.
    return undefined
  }
}
