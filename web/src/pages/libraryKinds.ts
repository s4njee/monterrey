import { every } from './taskText'
import type { AdminLibrary, LibraryFormat, LibraryKind, LibrarySettings } from '../api'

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

/** The formats a library can list, for its settings. */
export const libraryFormats: { value: LibraryFormat; label: string }[] = [
  { value: 'epub', label: 'EPUB' },
  { value: 'pdf', label: 'PDF' },
  { value: 'cbz', label: 'CBZ' },
  { value: 'cbr', label: 'CBR' },
  { value: 'cb7', label: 'CB7' },
  { value: 'cbt', label: 'CBT' },
  { value: 'images', label: 'Folders of images' },
  { value: 'kindle', label: 'Kindle and FB2 (needs Calibre on the server)' },
  { value: 'text', label: 'Text, Markdown and web pages' },
]

/** What a library lists unless its settings say otherwise. Folders of books have notes and web pages that aren't books. */
export const usualFormats = libraryFormats.map((f) => f.value).filter((f) => f !== 'text')

/** Whether one folder holds the other (or they're the same). */
export function overlaps(a: string, b: string) {
  const inside = (parent: string, child: string) =>
    child === parent || child.startsWith(parent.endsWith('/') ? parent : `${parent}/`)
  return inside(a, b) || inside(b, a)
}

/** What's different about a library's settings, for its row in Admin: "CBZ only · Not on Home". */
export function settingsSummary(s: LibrarySettings) {
  const out: string[] = []
  const usual = usualFormats.every((f) => s.formats.includes(f))
  if (s.formats.length > 0 && !usual) {
    out.push(`${libraryFormats.filter((f) => s.formats.includes(f.value)).map((f) => f.label.replace(/ \(.*/, '')).join(', ')} only`)
  } else if (s.formats.includes('text')) out.push('Lists text files')
  if (s.exclude.length > 0) out.push(`${s.exclude.length} exclude pattern${s.exclude.length === 1 ? '' : 's'}`)
  if (!s.watch) out.push('Not watched')
  if (s.scanInterval >= 0) out.push(s.scanInterval ? `Scanned ${every(s.scanInterval)}` : 'No scheduled scans')
  if (!s.onHome) out.push('Not on Home')
  if (!s.inSearch) out.push('Not in search')
  return out.join(' · ')
}

/** Exclude patterns typed one a line, without blanks or repeats. */
export function excludeLines(text: string) {
  return [...new Set(text.split('\n').map((line) => line.trim()).filter(Boolean))]
}

/** A name for a library of these folders: the one folder's, or that of the folder holding them all. */
export function suggestedName(folders: string[]) {
  const split = folders.map((f) => f.split('/').filter(Boolean))
  if (split.length === 0) return ''
  let common = split[0]
  for (const parts of split.slice(1)) {
    let i = 0
    while (i < common.length && i < parts.length && common[i] === parts[i]) i++
    common = common.slice(0, i)
  }
  return common.at(-1) ?? ''
}

/** The address of a library's own cover, as Admin shows it. */
export const libraryCoverPath = (lib: Pick<AdminLibrary, 'id' | 'coverAt'>) =>
  `/api/libraries/${lib.id}/cover?size=sm&v=${lib.coverAt}`
