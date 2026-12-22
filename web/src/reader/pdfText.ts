import { api, type ReadingLocator } from '../api'
import type { PDFDocumentProxy, TextContent } from 'pdfjs-dist/types/src/display/api'

export type PdfTextRun = { item: number; start: number; end: number }
export type PdfHit = {
  page: number; before: string; text: string; after: string
  /** Where it is in the page's text; a scan's page only has the page. */
  first?: { item: number; offset: number }; last?: { item: number; offset: number }
}
export type PdfFind = (query: string, signal: AbortSignal, update: (pages: number) => void) =>
  Promise<{ matches: PdfHit[]; hasText: boolean; limited: boolean }>

export function pdfText(content: TextContent) {
  const parts: string[] = []
  const runs: PdfTextRun[] = []
  let length = 0, item = 0
  for (const entry of content.items) {
    if (!('str' in entry)) continue
    if (entry.str) runs.push({ item, start: length, end: length + entry.str.length })
    parts.push(entry.str)
    length += entry.str.length
    if (entry.hasEOL) { parts.push('\n'); length++ }
    item++
  }
  return { value: parts.join(''), runs }
}

export function pdfMatches(source: ReturnType<typeof pdfText>, query: string, page: number, limit: number): PdfHit[] {
  const { value, runs } = source
  const pattern = query.trim().split(/\s+/).map((text) => text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('\\s+')
  if (!pattern || limit < 1) return []
  const hits: PdfHit[] = []
  let first = 0, last = 0
  for (const match of value.matchAll(new RegExp(pattern, 'giu'))) {
    const start = match.index
    const end = start + match[0].length
    while (runs[first] && runs[first].end <= start) first++
    last = Math.max(last, first)
    while (runs[last + 1] && runs[last + 1].start < end) last++
    const left = runs[first], right = runs[last]
    if (!left || !right) continue
    hits.push({
      page, before: value.slice(Math.max(0, start - 38), start), text: match[0], after: value.slice(end, end + 52),
      first: { item: left.item, offset: start - left.start },
      last: { item: right.item, offset: end - right.start },
    })
    if (hits.length >= limit) break
  }
  return hits
}

const maxMatches = 200

/** Finds words in a scan's text, which the server recognised and searches (B6.8). */
export function serverFinder(path: string): PdfFind {
  return async (query, signal) => {
    const found = await api<{ total: number; results: { locator: ReadingLocator }[] }>('GET',
      `${path}/search?limit=${maxMatches}&q=${encodeURIComponent(query)}`, undefined, { signal })
    const matches = found.results.flatMap(({ locator: { locations, text } }): PdfHit[] => locations?.position
      ? [{ page: locations.position, before: text?.before ?? '', text: text?.highlight ?? '', after: text?.after ?? '' }] : [])
    return { matches, hasText: true, limited: found.total > matches.length }
  }
}

export function pdfFinder(doc: PDFDocumentProxy): PdfFind {
  const recent = new Map<number, ReturnType<typeof pdfText>>()
  return async (query, signal, update) => {
    const matches: PdfHit[] = []
    let hasText = false
    for (let number = 1; number <= doc.numPages; number++) {
      signal.throwIfAborted()
      let source = recent.get(number)
      if (!source) {
        const page = await doc.getPage(number)
        source = pdfText(await page.getTextContent())
      }
      signal.throwIfAborted()
      if (source.value.length <= 100_000) {
        recent.delete(number)
        recent.set(number, source)
        if (recent.size > 24) recent.delete(recent.keys().next().value!)
      }
      if (source.value.trim()) hasText = true
      matches.push(...pdfMatches(source, query, number, maxMatches + 1 - matches.length))
      if (matches.length > maxMatches) return { matches: matches.slice(0, maxMatches), hasText, limited: true }
      if (number % 8 === 0) {
        update(number)
        // Yield even when all pages were in the text cache.
        await new Promise<void>((resolve) => setTimeout(resolve, 0))
      }
    }
    return { matches, hasText, limited: false }
  }
}
