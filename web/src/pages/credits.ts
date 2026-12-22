import type { Credits } from '../api'
import type { TermRole } from '../filters'

/** One line of a comic's credits: a label and the names under it. */
export type CreditRow = { label: string; values: string[]
  /** What everything else by or about them is listed by (B10.5). */
  role?: TermRole }

const people: [keyof Credits, string, string][] = [
  ['writers', 'Writer', 'Writers'],
  ['pencillers', 'Pencils', 'Pencils'],
  ['inkers', 'Inks', 'Inks'],
  ['colorists', 'Colors', 'Colors'],
  ['letterers', 'Letters', 'Letters'],
  ['coverArtists', 'Cover', 'Cover'],
  ['editors', 'Editor', 'Editors'],
  ['translators', 'Translator', 'Translators'],
]
const subjects: Partial<Record<keyof Credits, TermRole>> = { storyArcs: 'arc', characters: 'character', teams: 'team', genres: 'genre', tags: 'tag' }
const about: [keyof Credits, string][] = [
  ['storyArcs', 'Story arc'],
  ['characters', 'Characters'],
  ['teams', 'Teams'],
  ['locations', 'Places'],
  ['genres', 'Genre'],
  ['tags', 'Tags'],
]

/**
 * Who made a comic and what it's about, in the order a credits page lists them
 * (B8.13). The same person in several roles is listed in each; an artist who
 * both pencils and inks shows once as "Art".
 */
export function creditRows(credits: Credits | undefined, publisher?: string): CreditRow[] {
  if (!credits && !publisher) return []
  const c = credits ?? {}
  const list = (key: keyof Credits) => (c[key] as string[] | undefined) ?? []
  const rows: CreditRow[] = []
  const pencils = list('pencillers'), inks = list('inkers')
  const sameArt = pencils.length > 0 && pencils.length === inks.length && pencils.every((name, i) => name === inks[i])
  for (const [key, one, many] of people) {
    if (sameArt && key === 'inkers') continue
    const values = list(key)
    if (!values.length) continue
    rows.push({ label: sameArt && key === 'pencillers' ? 'Art' : values.length > 1 ? many : one, values, role: 'person' })
  }
  if (publisher) rows.push({ label: 'Publisher', values: [publisher], role: 'publisher' })
  if (c.imprint && c.imprint !== publisher) rows.push({ label: 'Imprint', values: [c.imprint] })
  for (const [key, label] of about) {
    const values = list(key)
    if (values.length) rows.push({ label, values, role: subjects[key] })
  }
  if (c.ageRating) rows.push({ label: 'Age rating', values: [c.ageRating] })
  return rows
}
