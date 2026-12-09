import type { ReactNode } from 'react'
import type { ReadingLocator } from '../api'
import type { ComicManifest, ComicPage } from './comicPages'
import type { PdfOutlineEntry } from './pdfOutline'
import type { PdfFind, PdfHit } from './pdfText'

/**
 * A book read page by page: a comic, whose pages are images from the server, or a
 * PDF, whose pages pdf.js draws (backlog F1.1). The paged reader lays out, turns,
 * zooms and saves positions the same way for both.
 */
export type PagedBook = {
  manifest: ComicManifest
  renderPage: (page: ComicPage, width: number, lazy: boolean, match?: PdfHit, enhanced?: string) => ReactNode
  /** A small picture of the page for the page slider. */
  preview: (page: ComicPage) => ReactNode
  /** Starts loading a page that's likely to be shown next. */
  prefetch: (page: ComicPage, width: number) => void
  locator: (page: ComicPage, index: number, total: number) => ReadingLocator
  /** The page index a saved position points at. */
  restore: (pages: ComicPage[], locator: ReadingLocator | undefined) => number
  outline?: () => Promise<PdfOutlineEntry[]>
  find?: PdfFind
  pageText?: (page: number) => Promise<string>
  close: () => void
}
