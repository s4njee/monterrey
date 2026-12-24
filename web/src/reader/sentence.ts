// The sentence a word was found in (backlog B4.7), kept with it. The rule and
// its cases are shared with the app: design/lookup.json.

export const SENTENCE_MAX = 300

/** How a sentence ends. */
export const sentenceStop = String.raw`(?:(?:(?<!\b(?:Mr|Mrs|Ms|Dr|St|Prof|[A-Z]))\.|[!?…])[.!?…]*["'”’»)\]]*(?=\s|$)|[。！？]+[」』”’）]*)`

export function sentenceAround(before: string, word: string, after: string) {
  // The word is between them, so a stop can only be judged with its neighbours.
  let left = before.split(/\n[^\S\n]*\n/).at(-1)!.replace(/\s+/g, ' ')
  let right = after.split(/\n[^\S\n]*\n/, 1)[0].replace(/\s+/g, ' ')
  let start = 0
  for (const match of left.matchAll(new RegExp(sentenceStop, 'gu'))) {
    const end = match.index + match[0].length
    if (end < left.length || /[。！？」』）]$/.test(match[0])) start = end
  }
  left = left.slice(start).trimStart()
  const end = new RegExp(sentenceStop, 'u').exec(right)
  if (end) right = right.slice(0, end.index + end[0].length)
  right = right.trimEnd()
  const room = Math.max(0, Math.floor((SENTENCE_MAX - word.length) / 2) - 1)
  if (left.length + word.length + right.length > SENTENCE_MAX) {
    if (left.length > room) {
      const cut = left.slice(-room)
      const space = cut.indexOf(' ')
      left = '…' + (space < 0 ? cut.replace(/^[\udc00-\udfff]/, '') : cut.slice(space + 1))
    }
    if (right.length > room) {
      const cut = right.slice(0, room)
      const space = cut.lastIndexOf(' ')
      right = (space < 0 ? cut.replace(/[\ud800-\udbff]$/, '') : cut.slice(0, space)) + '…'
    }
  }
  return left + word.replace(/\s+/g, ' ') + right
}

const blocks = 'p, li, blockquote, td, th, dd, dt, h1, h2, h3, h4, h5, h6, figcaption, div'

/** The sentence around [range] in its paragraph. */
export function sentenceOf(range: Range) {
  const node = range.commonAncestorContainer
  const element = node.nodeType === Node.ELEMENT_NODE ? node as Element : node.parentElement
  const block = element?.closest(blocks) ?? element
  const doc = range.startContainer.ownerDocument
  if (!block || !doc) return ''
  const before = doc.createRange(), after = doc.createRange()
  before.selectNodeContents(block)
  before.setEnd(range.startContainer, range.startOffset)
  after.selectNodeContents(block)
  after.setStart(range.endContainer, range.endOffset)
  return sentenceAround(before.toString().slice(-2000), range.toString().trim(), after.toString().slice(0, 2000))
}
