import { getDocument, GlobalWorkerOptions, PasswordResponses, PDFDataRangeTransport, type PDFWorker } from 'pdfjs-dist'
import workerUrl from 'pdfjs-dist/build/pdf.worker.min.mjs?url'
import { errorMessage } from '../api'

GlobalWorkerOptions.workerSrc = workerUrl

export { workerUrl }

export const PDF_RANGE_SIZE = 1 << 20
export type LocalPdfFile = { size: number; revision: string; locked?: boolean }
export type PdfPasswordRequest = (respond: (value: string | Error) => void, incorrect: boolean) => void

export function loadPdf(source: Parameters<typeof getDocument>[0] & object) {
  return getDocument({
    disableAutoFetch: true,
    disableStream: true,
    enableXfa: false,
    rangeChunkSize: PDF_RANGE_SIZE,
    wasmUrl: '/pdfjs/wasm/',
    cMapUrl: '/pdfjs/cmaps/',
    standardFontDataUrl: '/pdfjs/standard_fonts/',
    iccUrl: '/pdfjs/iccs/',
    ...source,
  })
}

export async function readPdfRange(url: string, start: number, end: number, size: number, signal?: AbortSignal) {
  const response = await fetch(url, { headers: { Range: `bytes=${start}-${end - 1}` }, signal })
  if (!response.ok) {
    const data = await response.json().catch(() => ({}))
    throw new Error(errorMessage(response.status, data, 'This PDF cannot be read. Open the file again.'))
  }
  if (response.status !== 206 || response.headers.get('content-range') !== `bytes ${start}-${end - 1}/${size}`) {
    throw new Error('The app received an unexpected PDF byte range. Open the file again.')
  }
  const bytes = new Uint8Array(await response.arrayBuffer())
  if (bytes.length !== end - start) throw new Error('The PDF ended unexpectedly. Open a complete copy of the file.')
  return bytes
}

export class LocalPdfRanges extends PDFDataRangeTransport {
  private readonly controller = new AbortController()
  private readonly url: string
  private readonly fail: (error: unknown) => void

  constructor(url: string, size: number, fail: (error: unknown) => void) {
    super(size, new Uint8Array(), true)
    this.url = url
    this.fail = fail
  }

  async requestDataRange(start: number, end: number) {
    try {
      const first = await readPdfRange(this.url, start, Math.min(start + PDF_RANGE_SIZE, end), this.length, this.controller.signal)
      if (first.length === end - start) {
        if (!this.aborted) this.onDataRange(start, first)
        return
      }
      const bytes = new Uint8Array(end - start)
      bytes.set(first)
      for (let at = start + first.length; at < end; at += PDF_RANGE_SIZE) {
        const part = await readPdfRange(this.url, at, Math.min(at + PDF_RANGE_SIZE, end), this.length, this.controller.signal)
        bytes.set(part, at - start)
      }
      if (!this.aborted) this.onDataRange(start, bytes)
    } catch (error) {
      if (!this.aborted) this.fail(error)
    }
  }

  get aborted() { return this.controller.signal.aborted }

  abort() { this.controller.abort() }
}

export async function openPdfDocument(url: string, signal: AbortSignal, options: {
  local?: LocalPdfFile
  worker?: PDFWorker
  onReadError?: (error: Error) => void
  onPassword?: PdfPasswordRequest
} = {}) {
  signal.throwIfAborted()
  const { local, worker, onReadError } = options
  let rejectLoad!: (error: unknown) => void
  const interrupted = new Promise<never>((_resolve, reject) => { rejectLoad = reject })
  let opened = false
  const ranges = local && new LocalPdfRanges(`${url}?revision=${encodeURIComponent(local.revision)}`, local.size, (cause) => {
    const error = cause instanceof Error ? cause : new Error(String(cause))
    rejectLoad(error)
    if (opened) onReadError?.(error)
    void close()
  })
  const task = loadPdf({ worker, ...(ranges ? { range: ranges } : { url }) })
  if (options.onPassword) task.onPassword = (respond: (value: string | Error) => void, reason: number) => {
    options.onPassword!(respond, reason === PasswordResponses.INCORRECT_PASSWORD)
  }
  let closing: Promise<void> | undefined
  function close() {
    signal.removeEventListener('abort', abort)
    ranges?.abort()
    return closing ??= task.destroy().catch(() => {})
  }
  function abort() {
    rejectLoad(signal.reason)
    void close()
  }
  signal.addEventListener('abort', abort, { once: true })
  try {
    const doc = await Promise.race([task.promise, interrupted])
    opened = true
    return { doc, close, interrupted }
  } catch (error) {
    await close()
    throw error
  }
}
