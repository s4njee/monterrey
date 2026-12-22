// A PDF page's lines as running text (backlog B6.7). A PDF only says where its lines are, so paragraphs are worked out
// from them. The app has the same (app/lib/reader/pdf_flow.dart); the cases are in design/pdf-text.json.

/** A list's item, or a numbered one. */
const item = /^([•‣◦▪–—*·]|\(?\d{1,3}[.)]|\(?[a-z][.)])\s/iu
const ends = /[.!?:…。！？]["'”’»)\]]*$/u
/** Written without spaces between words. */
const unspaced = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}、。！？]/u

export function flowText(text: string): string[] {
  const lines = text.split(/\r\n|\r|\n/).map((line) => line.replace(/\s+/gu, ' ').trim())
  const lengths = lines.filter(Boolean).map((line) => line.length).sort((a, b) => a - b)
  // A full line's length: some are longer, and headings and last lines shorter.
  const full = lengths[Math.floor((lengths.length - 1) * 0.75)] ?? 0
  const paragraphs: string[] = []
  let last = ''
  for (const line of lines) {
    if (!line) { last = ''; continue }
    // The next word would have fitted on it: it ended there on purpose.
    const short = last.length + 1 + line.split(' ')[0].length <= full * 0.96
    const starts = !last || item.test(line)
      || (short && ends.test(last))
      // A short line without an end, before a capital or a figure, is a heading.
      || (last.length < full * 0.7 && /^[\p{Lu}\d]/u.test(line) && !last.endsWith('-') && !/[,;]$/u.test(last))
    if (starts) paragraphs.push(line)
    else {
      const at = paragraphs.length - 1
      const before = paragraphs[at]
      if (/\p{L}[-\u00AD\u2010]$/u.test(before)) paragraphs[at] = (/^\p{Ll}/u.test(line) ? before.slice(0, -1) : before) + line
      else paragraphs[at] = before + (unspaced.test(before.slice(-1)) && unspaced.test(line[0]) ? '' : ' ') + line
    }
    last = line
  }
  return paragraphs
}
