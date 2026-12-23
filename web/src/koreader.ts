// Places from KOReader (B12.2): Cafe's own sync address on the web, or on Monterrey Desktop
// any KOReader sync server, for the books on this computer.
import { api, bookPath, type ReadingLocator } from './api'

export type KoreaderPlace = { device: string; updatedAt: number; percentage: number; locator: ReadingLocator }
/** `server` is the sync server Monterrey Desktop can also send your place to. */
export type KoreaderBook = { place: KoreaderPlace | null; server?: string }
export type KoreaderAccount = { username: string; key: { createdAt: number; lastUsedAt?: number } | null; password?: string }

export const koreaderBook = (id: string, signal?: AbortSignal) =>
  api<KoreaderBook>('GET', `${bookPath(id)}/koreader`, undefined, { signal })
/** Monterrey Desktop: sends your place in a local book to the sync server. */
export const sendKoreader = (id: string) => api<KoreaderBook>('POST', `${bookPath(id)}/koreader`)

export const koreaderAccount = () => api<KoreaderAccount>('GET', '/api/me/koreader')
export const makeKoreaderPassword = () => api<KoreaderAccount>('POST', '/api/me/koreader')
export const removeKoreaderPassword = () => api<KoreaderAccount>('DELETE', '/api/me/koreader')

/** "43% on Kobo, 23 Dec 2026, 18:04". */
export function placeText(place: KoreaderPlace, locale?: string) {
  const when = new Date(place.updatedAt).toLocaleString(locale, { dateStyle: 'medium', timeStyle: 'short' })
  return `${Math.round(place.percentage * 100)}% on ${place.device || 'KOReader'}, ${when}`
}
