const normalized = (name: string) => name.normalize('NFKD').toLowerCase()
  .replace(/\p{M}/gu, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim()

export type CatalogFont = { id: string; name: string }

/** Ranking is local, works without a connection, and accepts compact spellings
 * such as "opensans" as well as multiple words in any order. */
export function searchGoogleFonts(fonts: readonly CatalogFont[], input: string) {
  const query = normalized(input)
  if (!query) return []
  const compact = query.replaceAll(' ', '')
  const words = query.split(' ')
  return fonts.flatMap((font) => {
    const name = normalized(font.name)
    const spaced = name.split(' ')
    const key = spaced.join('')
    const score = key === compact ? 0
      : name.startsWith(query) || key.startsWith(compact) ? 1
        : words.every((word) => spaced.some((piece) => piece.startsWith(word))) ? 2
          : key.includes(compact) ? 3 : -1
    return score < 0 ? [] : [{ font, score }]
  }).sort((a, b) => a.score - b.score || a.font.name.localeCompare(b.font.name))
    .map(({ font }) => font)
}
