// The desktop's Quotes and Notes lists show the book's highlights, which sync (B7.6).
import type { BookDetail, ReadingLocator } from '../api'
import type { NoteRecord } from './notes'

/** A passage's words. */
export const quoteOf = (record: NoteRecord) => (record.value.locator as ReadingLocator | undefined)?.text?.highlight ?? ''
export const placeOf = (record: NoteRecord) => record.value.locator as ReadingLocator

/** The same words in the same place, so quoting them again doesn't make a second highlight. */
export function samePassage(a: ReadingLocator, b: ReadingLocator) {
  return a.href === b.href && a.locations?.position === b.locations?.position &&
    a.text?.highlight === b.text?.highlight && (a.text?.before ?? '') === (b.text?.before ?? '')
}

export type TextOffset = { item: number; offset: number }
/** Where a PDF quote made by an earlier desktop version is in its page's text. */
export function textOffsets(locator: unknown): { first: TextOffset; last: TextOffset } | undefined {
  const at = (locator as { locations?: { textOffsets?: { first?: TextOffset; last?: TextOffset } } } | undefined)?.locations?.textOffsets
  const valid = (place?: TextOffset) => Number.isSafeInteger(place?.item) && Number.isSafeInteger(place?.offset)
  return at?.first && at.last && valid(at.first) && valid(at.last) ? { first: at.first, last: at.last } : undefined
}

/** Says whether what's saved in a book on the desktop goes to the server too. */
export const syncsWith = ({ desktop }: BookDetail) => desktop?.server
  ? `These sync with ${desktop.serverName || 'your server'}.` : 'These stay on this computer: the book isn’t on a server you’re signed in to.'
