import type { LibraryKind } from '../api'

/** What each kind of library sets (backlog-server.md SRV-8). */
export const libraryKinds: { value: LibraryKind; label: string; hint: string }[] = [
  { value: 'books', label: 'Books', hint: 'Books and documents' },
  { value: 'comics', label: 'Comics', hint: 'Comics read left to right' },
  { value: 'manga', label: 'Manga', hint: 'Comics read right to left, unless a file says otherwise' },
]

/** A kind for a folder whose name says what's in it. */
export function guessKind(name: string): LibraryKind {
  if (/manga|manhwa|manhua/i.test(name)) return 'manga'
  if (/comic|graphic novel/i.test(name)) return 'comics'
  return 'books'
}
