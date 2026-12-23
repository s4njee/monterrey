/** The reader's AniList account, and the series whose finished volumes go there (B12.8). */
export type Tracker = {
  /** Where to get a token; empty until an admin sets AniList up. */
  connectPage: string
  /** Their name at AniList, empty when not connected. */
  name: string
  expiresAt: number
  refused: boolean
  series: TrackedSeries[]
}
export type TrackedSeries = {
  seriesId: string; series: string; mediaId: number; title: string; page: string
  volumes: number; chapters: number; sentAt: number; due: number; error: string
}
export type TrackerMatch = { id: number; title: string; year?: number; kind?: string; page: string }

/** "Volume 3 was sent on 23 December 2026.", or what's happening instead. The same words as the app's. */
export function sentText(s: TrackedSeries, day: (at: number) => string) {
  if (s.error) return s.error
  const last = [s.volumes && `volume ${s.volumes}`, s.chapters && `chapter ${s.chapters}`].filter(Boolean).join(' and ')
  if (last) return `AniList has ${last}, since ${day(s.sentAt)}.`
  return s.due ? 'Sending what you’ve finished…' : 'Nothing finished yet.'
}
