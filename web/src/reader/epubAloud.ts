// The sentences of an EPUB, in reading order, for reading aloud (backlog B15.5).
import type { Locator } from '@readium/shared'
import type { Chapter } from '../api'
import type { AloudSource, Said } from './readAloud'
import { sentencesOf, speakable } from './readAloudRules'
import { rangeAnchor } from './selectionAnchor'

export type EpubSentence = Said & { doc: Document; index: number; range: Range }

const inline = /^(inline|contents|ruby|inline-block)/u
/** Not part of the text: note numbers, page numbers, the reading of a character. */
const skipped = 'script, style, rt, rp, template, audio, video, [hidden], [aria-hidden=true], [role=doc-noteref], [role=doc-pagebreak]'
const unread = new Set(['noteref', 'pagebreak'])
const OPS = 'http://www.idpf.org/2007/ops'

function isSkipped(element: Element) {
  if (element.matches(skipped)) return true
  const types = (element.getAttributeNS(OPS, 'type') ?? element.getAttribute('epub:type') ?? '').split(/\s+/u)
  return types.some((type) => unread.has(type)) || element.ownerDocument.defaultView?.getComputedStyle(element).display === 'none'
}

type Piece = { node: Text; start: number }

/** The text of a chapter's page, a block at a time, with where each part of it is. */
function* blocks(doc: Document): Generator<{ text: string; pieces: Piece[] }> {
  let text = '', pieces: Piece[] = []
  const take = () => {
    const block = { text, pieces }
    text = ''
    pieces = []
    return block
  }
  function* walk(element: Element): Generator<{ text: string; pieces: Piece[] }> {
    for (const node of element.childNodes) {
      if (node.nodeType === 3) {
        pieces.push({ node: node as Text, start: text.length })
        text += (node as Text).data
        continue
      }
      if (node.nodeType !== 1 || isSkipped(node as Element)) continue
      const child = node as Element
      const apart = child.localName === 'br' || !inline.test(doc.defaultView?.getComputedStyle(child).display ?? 'block')
      if (apart && text.trim()) yield take()
      yield* walk(child)
      if (apart && text.trim()) yield take()
    }
  }
  if (doc.body) yield* walk(doc.body)
  if (text.trim()) yield take()
}

function point(pieces: Piece[], at: number, end: boolean): [Text, number] {
  // The end of a sentence stays in the node it's in, rather than at the start of the next one.
  const piece = pieces.findLast(({ start }) => end ? start < at : start <= at) ?? pieces[0]
  return [piece.node, Math.min(at - piece.start, piece.node.length)]
}

const kept = new WeakMap<Document, EpubSentence[]>()

/** Every sentence of a chapter's page. A page that isn't laid out has none. */
export function sentencesIn(doc: Document): EpubSentence[] {
  const known = kept.get(doc)
  if (known) return known
  const found: EpubSentence[] = []
  for (const { text, pieces } of blocks(doc)) {
    for (const { start, end } of sentencesOf(text)) {
      const words = speakable(text.slice(start, end))
      if (!words) continue
      const range = doc.createRange()
      range.setStart(...point(pieces, start, false))
      range.setEnd(...point(pieces, end, true))
      found.push({ text: words, doc, index: found.length, range })
    }
  }
  kept.set(doc, found)
  return found
}

const overlaps = (rect: DOMRect, win: Window) => rect.width > 0 && rect.height > 0 &&
  rect.right > 1 && rect.left < win.innerWidth - 1 && rect.bottom > 1 && rect.top < win.innerHeight - 1

/** Whether the start of it is on the screen, or its end. */
export function onScreen(range: Range, edge: 'start' | 'end' = 'start') {
  const win = range.startContainer.ownerDocument?.defaultView
  const rects = range.getClientRects()
  const rect = rects[edge === 'start' ? 0 : rects.length - 1]
  return !!win && !!rect && overlaps(rect, win)
}

/** The first sentence that starts on the screen, or else the one that goes over it. */
export function firstOnScreen(doc: Document) {
  const all = sentencesIn(doc)
  return all.find(({ range }) => onScreen(range))
    ?? all.find(({ range }) => doc.defaultView && [...range.getClientRects()].some((rect) => overlaps(rect, doc.defaultView!)))
}

/** The last part of a sentence, from [through] of the way in: what's still to be said. */
export function restOf(range: Range, through: number): Range | undefined {
  const doc = range.startContainer.ownerDocument
  if (!doc) return
  const rest = range.cloneRange()
  let left = Math.floor(range.toString().length * through)
  const walker = doc.createTreeWalker(range.commonAncestorContainer, 4 /* text */)
  // A walker leaves its root out, and one text node is often all there is.
  for (let node: Node | null = range.commonAncestorContainer.nodeType === 3 ? range.commonAncestorContainer : walker.nextNode();
    node; node = walker.nextNode()) {
    if (!range.intersectsNode(node)) continue
    const from = node === range.startContainer ? range.startOffset : 0
    const length = (node as Text).length - from
    if (left < length) {
      rest.setStart(node, from + left)
      return rest.collapsed ? undefined : rest
    }
    left -= length
  }
  return undefined
}

export type EpubPages = {
  language?: string
  /** The places of the whole book, in order. */
  positions: () => Locator[]
  here: () => Locator | undefined
  /** The page of a file, when it's on the screen. */
  page: (href: string) => Document | undefined
  go: (to: Locator) => Promise<boolean>
  mark: (at: Locator | undefined) => void
  chapters: Chapter[]
}

const plain = (href: string) => {
  try { return decodeURI(href).replace(/^\/+/u, '') } catch { return href }
}
const wait = (ms: number) => new Promise<void>((resolve) => { setTimeout(resolve, ms) })

/** The files of the book in order. */
export const filesOf = (positions: Locator[]) => [...new Set(positions.map((position) => position.href))]

/** Turns to a file, and answers with its page once it's laid out. */
export async function openPage(pages: EpubPages, href: string) {
  const shown = pages.page(href)
  if (shown) return shown
  const to = pages.positions().find((position) => plain(position.href) === plain(href))
  if (!to || !await pages.go(to)) return
  for (let tries = 0; tries < 100; tries++) {
    const doc = pages.page(href)
    if (doc) {
      await wait(60) // for its columns
      return doc
    }
    await wait(50)
  }
  return
}

/** Shows a range's page unless it's there already, and marks it. */
export async function showRange(pages: EpubPages, href: string, range: Range) {
  const base = pages.positions().find((position) => plain(position.href) === plain(href))
  const at = base && rangeAnchor(base, range, true)
  if (!at) return
  if (!onScreen(range)) await pages.go(at)
  pages.mark(at)
}

/** Turns the page in the middle of a sentence that goes over it, once the voice is there. Whether it did. */
export function followRange(pages: EpubPages, href: string, range: Range, through: number) {
  if (onScreen(range, 'end')) return false
  const rest = restOf(range, through)
  const base = rest && !onScreen(rest) && pages.positions().find((position) => plain(position.href) === plain(href))
  const at = base && rangeAnchor(base, rest, true)
  if (at) void pages.go(at)
  return !!at
}

/** The chapter of a place, by the contents: several can share a file. */
export function chapterAt(pages: EpubPages, href: string, range: Range) {
  const node = range.startContainer, doc = node.ownerDocument
  let found = plain(href)
  for (const chapter of pages.chapters) {
    const [file, id] = chapter.href.split('#')
    if (!id || plain(file) !== plain(href)) continue
    const start = doc?.getElementById(id)
    if (start && (start.contains(node) || start.compareDocumentPosition(node) & 4 /* follows */)) found = chapter.href
  }
  return found
}

export type Spoken = EpubSentence & { href: string }

/** An EPUB as the voices of the device read it. */
export function epubSource(pages: EpubPages): AloudSource<Spoken> {
  const files = filesOf(pages.positions())
  const indexOf = (href: string) => files.findIndex((file) => plain(file) === plain(href))
  const inFile = (doc: Document, href: string) => sentencesIn(doc).map((said) => ({ ...said, href }))
  async function chapterFrom(index: number, step: 1 | -1) {
    for (let i = index; i >= 0 && i < files.length; i += step) {
      const doc = await openPage(pages, files[i])
      const said = doc && inFile(doc, files[i]).at(step > 0 ? 0 : -1)
      if (said) return said
    }
    return undefined
  }
  let turned: Spoken | undefined
  return {
    language: pages.language,
    first: async () => {
      const href = pages.here()?.href
      const doc = href === undefined ? undefined : await openPage(pages, href)
      if (!doc || href === undefined) return
      const said = firstOnScreen(doc)
      return said ? { ...said, href } : chapterFrom(indexOf(href) + 1, 1)
    },
    after: async (said) => {
      const next = sentencesIn(said.doc)[said.index + 1]
      return next ? { ...next, href: said.href } : chapterFrom(indexOf(said.href) + 1, 1)
    },
    before: async (said) => {
      const next = sentencesIn(said.doc)[said.index - 1]
      return next ? { ...next, href: said.href } : chapterFrom(indexOf(said.href) - 1, -1)
    },
    show: async (said) => {
      if (!said) return pages.mark(undefined)
      // The reader may have turned far enough away for its page to be gone.
      if (pages.page(said.href) !== said.doc) {
        const doc = await openPage(pages, said.href)
        const again = doc && sentencesIn(doc)[said.index]
        if (again) Object.assign(said, again)
      }
      turned = undefined
      await showRange(pages, said.href, said.range)
    },
    reached: (said, through) => {
      if (turned === said || onScreen(said.range, 'end')) return
      const rest = restOf(said.range, through)
      if (!rest || onScreen(rest)) return
      turned = said
      followRange(pages, said.href, said.range, through)
    },
    chapter: (said) => chapterAt(pages, said.href, said.range),
  }
}
