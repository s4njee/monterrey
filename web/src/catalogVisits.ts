// The shelves of a catalog someone opens most, for its first page (B13.10). They're kept
// in this browser.

export type Shelf = { href: string; title: string }
type Visit = Shelf & { times: number; last: number }

const shown = 4
const kept = 60
const key = (catalog: string) => `monterrey-catalog-shelves:${catalog}`

function visits(catalog: string): Visit[] {
  try {
    const saved: unknown = JSON.parse(localStorage.getItem(key(catalog)) ?? '[]')
    return Array.isArray(saved) ? saved as Visit[] : []
  } catch {
    return []
  }
}

/** Remembers that a shelf was opened. */
export function opened(catalog: string, { href, title }: Shelf, now = Date.now()) {
  const others = visits(catalog).filter((v) => v.href !== href)
  const times = (visits(catalog).find((v) => v.href === href)?.times ?? 0) + 1
  const next = [{ href, title, times, last: now }, ...others].sort((a, b) => b.last - a.last).slice(0, kept)
  try {
    localStorage.setItem(key(catalog), JSON.stringify(next))
  } catch { /* without storage nothing is pinned */ }
}

/** The shelves opened at least three times that aren't on the page already. */
export function oftenOpened(catalog: string, onPage: string[]): Shelf[] {
  return visits(catalog).filter((v) => v.times >= 3 && !onPage.includes(v.href))
    .sort((a, b) => b.times - a.times || b.last - a.last).slice(0, shown)
    .map(({ href, title }) => ({ href, title }))
}
