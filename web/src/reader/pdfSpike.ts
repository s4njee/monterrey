import { PDFWorker, type PDFDocumentProxy } from 'pdfjs-dist'
import { loadPdf, LocalPdfRanges, PDF_RANGE_SIZE as chunkSize, workerUrl } from './pdfDocument'

const bookUrl = (id: string, action = 'file') => `/api/books/${id}/${action}`

function check(condition: unknown, message: string): asserts condition {
  if (!condition) throw new Error(message)
}

async function stats(id: string): Promise<{ size: number; served: number; rssMiB: number }> {
  const response = await fetch(bookUrl(id, 'pdf-spike-stats'))
  check(response.ok, `Reading ${id} stats returned ${response.status}`)
  return response.json()
}

async function readRange(url: string, start: number, end: number, size: number, signal?: AbortSignal) {
  const response = await fetch(url, { headers: { Range: `bytes=${start}-${end - 1}` }, signal })
  check(response.status === 206, `Expected 206 for ${start}-${end - 1}, got ${response.status}`)
  check(response.headers.get('accept-ranges') === 'bytes', 'Missing Accept-Ranges')
  check(response.headers.get('content-range') === `bytes ${start}-${end - 1}/${size}`, 'Wrong Content-Range')
  check(response.headers.get('content-type') === 'application/pdf', 'Wrong PDF MIME type')
  const bytes = new Uint8Array(await response.arrayBuffer())
  check(bytes.length === end - start, 'Truncated PDF range')
  return bytes
}

class SchemeRanges extends LocalPdfRanges {
  private startedRequest!: () => void
  readonly started = new Promise<void>((resolve) => { this.startedRequest = resolve })
  override requestDataRange(start: number, end: number) {
    this.startedRequest()
    return super.requestDataRange(start, end)
  }
}

async function testAssets() {
  const assets = [
    [workerUrl, /javascript/],
    ['/pdfjs/wasm/openjpeg.wasm', /^application\/wasm$/],
    ['/pdfjs/cmaps/Adobe-Japan1-UCS2.bcmap', /^application\/octet-stream$/],
    ['/pdfjs/standard_fonts/LiberationSans-Regular.ttf', /^font\/ttf$/],
    ['/pdfjs/iccs/CGATS001Compat-v2-micro.icc', /^application\/vnd\.iccprofile$/],
  ] as const
  for (const [path, mime] of assets) {
    const response = await fetch(path)
    check(response.ok && mime.test(response.headers.get('content-type') ?? ''), `MIME or load error for ${path}`)
    const data = await response.arrayBuffer()
    check(data.byteLength > 100, `Missing ${path} payload`)
    if (path.endsWith('.wasm')) await WebAssembly.compile(data)
  }
  for (const path of ['/pdfjs/wasm/absent.wasm', '/assets/absent-worker.mjs']) {
    check((await fetch(path)).status === 404, `Missing asset fell back to HTML: ${path}`)
  }
}

async function testRanges(size: number) {
  const url = bookUrl('large')
  const decoder = new TextDecoder()
  check(decoder.decode(await readRange(url, 0, 8, size)) === '%PDF-1.4', 'Wrong first range')
  check(decoder.decode(await readRange(url, size - 6, size, size)) === '%%EOF\n', 'Wrong last range')
  for (const range of [`bytes=${size}-${size + 10}`, 'bytes=9-2', `bytes=0-${chunkSize}`]) {
    const response = await fetch(url, { headers: { Range: range } })
    check(response.status === 416 && response.headers.get('content-range') === `bytes */${size}`, `Accepted ${range}`)
  }
  check((await fetch(bookUrl('unknown'), { headers: { Range: 'bytes=0-7' } })).status === 404, 'Unknown ID resolved')
}

async function draw(doc: PDFDocumentProxy, number: number) {
  const page = await doc.getPage(number)
  const viewport = page.getViewport({ scale: 0.5 })
  const canvas = document.createElement('canvas')
  canvas.width = viewport.width
  canvas.height = viewport.height
  await page.render({ canvas, viewport }).promise
  const pixels = canvas.getContext('2d')!.getImageData(0, 0, canvas.width, canvas.height).data
  check(pixels.some((channel, index) => index % 4 !== 3 && channel < 220), `Blank page ${number}`)
}

async function inspect(doc: PDFDocumentProxy) {
  const start = performance.now()
  const [{ info }, outline] = await Promise.all([doc.getMetadata(), doc.getOutline()])
  const pages = []
  for (let number = 1; number <= doc.numPages; number++) {
    const page = await doc.getPage(number)
    const { width, height, rotation } = page.getViewport({ scale: 1 })
    pages.push({ width, height, rotation })
  }
  return {
    ms: Math.round(performance.now() - start), count: doc.numPages,
    title: (info as { Title?: string }).Title, outline: outline?.map((entry) => ({ title: entry.title, children: entry.items.length })),
    first: pages[0], second: pages[1],
  }
}

async function withDocument<T>(id: string, size: number, mode: 'url' | 'range', worker: PDFWorker,
  work: (doc: PDFDocumentProxy) => Promise<T>) {
  const url = bookUrl(id)
  let rejectTransport!: (error: unknown) => void
  const transportFailure = new Promise<never>((_resolve, reject) => { rejectTransport = reject })
  const range = new SchemeRanges(url, size, rejectTransport)
  const task = loadPdf({ worker, ...(mode === 'range' ? { range } : { url }) })
  try {
    return await Promise.race([transportFailure, task.promise.then((doc) => {
      check(worker.port instanceof Worker, 'PDF.js fell back to a main-thread worker')
      return work(doc)
    })])
  } finally {
    await task.destroy()
  }
}

async function measure(id: string, mode: 'url' | 'range') {
  const { size, served } = await stats(id)
  const start = performance.now()
  const worker = PDFWorker.create({})
  try {
    return await withDocument(id, size, mode, worker, async (doc) => {
      await draw(doc, 1)
      const firstMs = Math.round(performance.now() - start)
      const first = await stats(id)
      const seekStart = performance.now()
      await draw(doc, doc.numPages)
      const seekMs = Math.round(performance.now() - seekStart)
      const seek = await stats(id)
      return {
        id, mode, size, firstMs, firstBytes: first.served - served, firstRssMiB: first.rssMiB,
        seekMs, seekBytes: seek.served - served, seekRssMiB: seek.rssMiB,
      }
    })
  } finally {
    worker.destroy()
  }
}

async function inspectBatch() {
  const worker = PDFWorker.create({})
  const results = []
  let ticks = 0
  const timer = window.setInterval(() => { ticks += 1 }, 1)
  try {
    for (const id of ['field', 'scan', 'large']) {
      const { size, served } = await stats(id)
      const start = performance.now()
      const metadata = await withDocument(id, size, 'range', worker, inspect)
      const ms = Math.round(performance.now() - start)
      const after = await stats(id)
      results.push({ id, ...metadata, totalMs: ms, bytes: after.served - served, rssMiB: after.rssMiB })
    }
    check(ticks > 0, 'The webview event loop stopped during batch metadata inspection')
    return { ticks, results }
  } finally {
    clearInterval(timer)
    worker.destroy()
  }
}

async function testCancellation(size: number) {
  const before = (await stats('large')).served
  const range = new SchemeRanges(bookUrl('large') + '?delay', size, () => { void task.destroy() })
  const task = loadPdf({ range })
  let opened = false
  void task.promise.then(() => { opened = true }, () => {})
  await range.started
  const start = performance.now()
  await task.destroy()
  const ms = Math.round(performance.now() - start)
  check(range.aborted && ms < 350, 'Closing the reader did not promptly cancel the range')
  await new Promise((resolve) => setTimeout(resolve, 400))
  check(!opened, 'The PDF resolved after closing the reader')
  const nativeBytes = (await stats('large')).served - before
  check(nativeBytes <= chunkSize, 'Cancellation allowed another native range read')
  return { ms, nativeBytes }
}

async function run() {
  await testAssets()
  const { size } = await stats('large')
  await testRanges(size)
  const batch = await inspectBatch()
  const [fieldInfo, scanInfo, largeInfo] = batch.results
  check(fieldInfo.title === 'A Small Field Guide' && fieldInfo.count === 12, 'Wrong field-guide metadata')
  check(fieldInfo.outline?.[1]?.children === 2, 'Wrong field-guide outline')
  check(scanInfo.count === 1, 'Wrong scan page count')
  check(largeInfo.count === 48 && largeInfo.second?.rotation === 90 && largeInfo.second.height === 800,
    'Wrong rotated page dimensions')
  const field = await measure('field', 'range')
  const scan = await measure('scan', 'range')
  const large = await measure('large', 'range')
  check(large.firstBytes < size / 4 && large.seekBytes < size / 3, `Opening and seeking read too much: ${JSON.stringify(large)}`)
  const cancellation = await testCancellation(size)
  const url = await measure('large', 'url').catch((error: unknown) => ({ error: String(error) }))
  return { userAgent: navigator.userAgent, batch, field, scan, large, cancellation, url }
}

void run().catch((error: unknown) => ({ error: String(error), stack: error instanceof Error ? error.stack : undefined }))
  .then((result) => fetch('/api/local/pdf-spike/result', { method: 'POST', body: JSON.stringify(result) }))
