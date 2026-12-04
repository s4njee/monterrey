import type { ReadingLocator } from '../api'

/** The href a PDF's positions use; the server stores PDFs under the same name. */
export const PDF_HREF = 'publication.pdf'

/** Where a reader is in a PDF: the page as the position, as Readium's PDF navigators do. */
export function pdfLocator(index: number, total: number): ReadingLocator {
  const page = index + 1
  return {
    href: PDF_HREF,
    type: 'application/pdf',
    locations: { position: page, fragments: [`page=${page}`], progression: 0, totalProgression: page / total },
  }
}

/** The page index a saved position points at, from any client: position, then #page=, then progress. */
export function restorePdf(total: number, locator: ReadingLocator | undefined) {
  if (!locator || total < 1) return 0
  const clamp = (page: number) => Math.max(0, Math.min(total - 1, Math.round(page) - 1))
  const position = locator.locations?.position
  if (position && position > 0) return clamp(position)
  const fragment = [...(locator.locations?.fragments ?? []), locator.href.split('#')[1] ?? '']
    .map((f) => /^page=(\d+)/.exec(f)?.[1]).find(Boolean)
  if (fragment) return clamp(Number(fragment))
  const progress = locator.locations?.totalProgression
  return progress ? clamp(progress * total) : 0
}
