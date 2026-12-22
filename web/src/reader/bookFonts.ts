// Does a book name a font of its own? (backlog B3.1) If it doesn't, "Book's own"
// is greyed out and reading continues in Literata. Mirrors
// app/lib/reader/book_fonts.dart; the shared cases are design/book-fonts.json.

export type BookResource = { href: string; type?: string }

/** Families that leave the choice to the device, and CSS keywords. */
const generic = new Set([
  'serif', 'sans-serif', 'monospace', 'cursive', 'fantasy', 'math', 'emoji', 'fangsong',
  'system-ui', '-apple-system', 'blinkmacsystemfont', 'ui-serif', 'ui-sans-serif', 'ui-monospace', 'ui-rounded',
  'inherit', 'initial', 'unset', 'revert', 'revert-layer', 'default',
])
const systemFonts = new Set(['caption', 'icon', 'menu', 'message-box', 'small-caption', 'status-bar'])
const namedSizes = 'xx-small|x-small|small|medium|large|x-large|xx-large|xxx-large|smaller|larger'

export const isFontResource = ({ href, type }: BookResource) =>
  /^font\//i.test(type ?? '') || /font|opentype/i.test(type ?? '') || /\.(ttf|otf|woff2?)$/i.test(href.split(/[?#]/)[0])

/** Whether any of the families in a font-family value is named. */
function named(value: string) {
  return value.replace(/!important/i, '').split(',').some((part) => {
    const family = part.trim().replace(/^["']|["']$/g, '').trim().toLowerCase()
    return family !== '' && !generic.has(family) && !family.startsWith('var(')
  })
}

/** The families in a font shorthand: whatever follows its size (and line height). */
function shorthandFamilies(value: string) {
  const clean = value.replace(/!important/i, '').trim()
  if (systemFonts.has(clean.toLowerCase())) return ''
  const size = new RegExp(`(?:^|\\s)(?:[\\d.]+[a-z%]*|${namedSizes})(?:\\s*/\\s*\\S+)?\\s+(.+)$`, 'i').exec(clean)
  return size?.[1] ?? ''
}

export function namesFont(stylesheets: string[], resources: BookResource[]) {
  if (resources.some(isFontResource)) return true
  return stylesheets.some((sheet) => {
    const css = sheet.replace(/\/\*[\s\S]*?\*\//g, '')
    if (/@font-face/i.test(css)) return true
    for (const [, value] of css.matchAll(/font-family\s*:\s*([^;}]+)/gi)) if (named(value)) return true
    for (const [, value] of css.matchAll(/(?<![-\w])font\s*:\s*([^;}]+)/gi)) if (named(shorthandFamilies(value))) return true
    return false
  })
}

type PublicationLike = {
  manifest: { readingOrder: { items: BookResource[] }; resources?: { items: BookResource[] } }
  get(link: never): { readAsString(): Promise<string | undefined> }
}

/** Reads a publication's stylesheets to see whether it names a font. */
export async function publicationNamesFont(publication: PublicationLike) {
  const links = [...publication.manifest.resources?.items ?? [], ...publication.manifest.readingOrder.items]
  if (links.some(isFontResource)) return true
  const sheets = links.filter((link) => /css/i.test(link.type ?? '') || /\.css$/i.test(link.href.split(/[?#]/)[0]))
  const texts = await Promise.all(sheets.slice(0, 50).map((link) =>
    publication.get(link as never).readAsString().catch(() => undefined)))
  return namesFont(texts.filter((text): text is string => !!text), links)
}
