import type { PDFDocumentProxy } from 'pdfjs-dist'

export type PdfOutlineEntry = { id: string; title: string; page?: number; children: PdfOutlineEntry[] }
type Outline = NonNullable<Awaited<ReturnType<PDFDocumentProxy['getOutline']>>>
type PdfDestinations = Pick<PDFDocumentProxy, 'numPages' | 'getPageIndex' | 'getDestination' | 'cachedPageNumber'>

/** Resolve only destinations inside this document. Never execute a PDF action or follow its URL. */
export async function pdfDestination(doc: PdfDestinations, dest: string | unknown[] | null): Promise<number | undefined> {
  const value = typeof dest === 'string' ? await doc.getDestination(dest) : dest
  const target: unknown = value?.[0]
  let page: number
  if (typeof target === 'number') page = target + 1
  else if (typeof target === 'object' && target !== null && 'num' in target && 'gen' in target &&
    typeof target.num === 'number' && typeof target.gen === 'number' &&
    Number.isSafeInteger(target.num) && Number.isSafeInteger(target.gen)) {
    const ref = { num: target.num, gen: target.gen }
    page = doc.cachedPageNumber(ref) ?? (await doc.getPageIndex(ref)) + 1
  } else return undefined
  if (Number.isInteger(page) && page > 0 && page <= doc.numPages) return page
}

export async function readPdfOutline(doc: PdfDestinations & Pick<PDFDocumentProxy, 'getOutline'>, signal: AbortSignal) {
  const raw = await doc.getOutline()
  const work: { entry: PdfOutlineEntry; dest: Outline[number]['dest'] }[] = []
  function collect(items: Outline, prefix: string, depth: number): PdfOutlineEntry[] {
    const entries: PdfOutlineEntry[] = []
    if (depth >= 32) return entries
    for (let i = 0; i < items.length && work.length < 4096; i++) {
      const item = items[i]
      const id = `${prefix}${i}`
      const entry: PdfOutlineEntry = { id, title: item.title.trim().slice(0, 512) || 'Untitled section', children: [] }
      work.push({ entry, dest: item.dest })
      entry.children = collect(item.items, `${id}.`, depth + 1)
      entries.push(entry)
    }
    return entries
  }
  const entries = collect(raw ?? [], '', 0)
  const pending = new Map<string, Promise<number | undefined>>()
  for (let i = 0; i < work.length; i += 16) {
    signal.throwIfAborted()
    await Promise.all(work.slice(i, i + 16).map(async ({ entry, dest }) => {
      if (!dest) return
      let page = typeof dest === 'string' ? pending.get(dest) : undefined
      if (!page) {
        page = pdfDestination(doc, dest).catch(() => undefined)
        if (typeof dest === 'string') pending.set(dest, page)
      }
      entry.page = await page
    }))
  }
  function navigable(items: PdfOutlineEntry[]): PdfOutlineEntry[] {
    return items.filter((item) => {
      item.children = navigable(item.children)
      return item.page !== undefined || item.children.length > 0
    })
  }
  return navigable(entries)
}

/** The pages each entry covers, up to the next entry that isn't inside it, by entry id. */
export function outlineLengths(entries: PdfOutlineEntry[], total: number) {
  const lengths = new Map<string, number>()
  const start = (entry: PdfOutlineEntry): number | undefined => entry.page ?? entry.children.map(start).find((page) => page !== undefined)
  const measure = (list: PdfOutlineEntry[], end: number) => list.forEach((entry, i) => {
    const from = start(entry)
    const next = from === undefined ? undefined : list.slice(i + 1).map(start).find((page) => page !== undefined && page > from)
    const until = Math.min(next ?? end, end)
    if (from !== undefined) lengths.set(entry.id, Math.max(0, until - from))
    measure(entry.children, until)
  })
  measure(entries, total + 1)
  return lengths
}
