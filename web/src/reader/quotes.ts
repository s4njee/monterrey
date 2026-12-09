import type { ReadingLocator } from '../api'

export type TextOffset = { item: number; offset: number }
export type PdfQuoteAnchor = { format: 'pdf'; page: number; first: TextOffset; last: TextOffset }
export type QuoteInput = { text: string; anchor: { format: 'epub'; locator: ReadingLocator } | PdfQuoteAnchor }
export type Quote = QuoteInput & { id: string; createdAt: number }
