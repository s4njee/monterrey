// The recording that came with an EPUB (backlog B15.6): its SMIL files say which part of the sound goes
// with which words. The rules are in design/narration.json, shared with the app.
import { chapterAt, filesOf, followRange, onScreen, openPage, showRange, type EpubPages } from './epubAloud'
import type { AloudSource, Said } from './readAloud'

/** Paths are the book's, unescaped. Without an id it's the whole page, without an end the rest of the sound. */
export type Clip = { href: string; id: string; audio: string; begin: number; end?: number }

const metrics: Record<string, number> = { h: 3600, min: 60, s: 1, ms: 0.001, '': 1 }

/** The seconds of a SMIL clock value, such as 0:01:05.5 or 2345ms. */
export function clockSeconds(text: string | null) {
  const value = (text ?? '').trim().replace(/^npt=/u, '')
  const [, count, metric] = /^(\d+(?:\.\d+)?)(h|min|s|ms|)$/u.exec(value) ?? []
  if (count) return Number(count) * metrics[metric]
  if (!/^\d+(?::\d+){1,2}(?:\.\d+)?$/u.test(value)) return undefined
  return value.split(':').reduce((total, part) => total * 60 + Number(part), 0)
}

const root = 'https://book.invalid/'

/** A path in the book and its fragment, or undefined when it leads out of it. */
function inBook(href: string | null, from: string) {
  if (!href) return
  try {
    // A folder above the book's own would be taken for the top one.
    const depth = from.split('/').length - 1
    if ((/^(?:\.\.\/)*/u.exec(href)![0].length / 3) > depth) return
    const url = new URL(href, new URL(from.split('/').map(encodeURIComponent).join('/'), root))
    if (!url.href.startsWith(root)) return
    return { path: decodeURIComponent(url.pathname.slice(1)), id: decodeURIComponent(url.hash.slice(1)) }
  } catch { return }
}

const OPS = 'http://www.idpf.org/2007/ops'
const unread = new Set(['noteref', 'pagebreak'])

/** The clips of the SMIL file at [path], in reading order. */
export function clipsOf(smil: string, path: string): Clip[] {
  const clips: Clip[] = []
  for (const par of new DOMParser().parseFromString(smil, 'application/xml').getElementsByTagNameNS('*', 'par')) {
    if ((par.getAttributeNS(OPS, 'type') ?? '').split(/\s+/u).some((type) => unread.has(type))) continue
    const child = (name: string) => [...par.children].find((element) => element.localName === name)
    const text = inBook(child('text')?.getAttribute('src') ?? null, path)
    const audio = child('audio')
    const sound = inBook(audio?.getAttribute('src') ?? null, path)
    if (!text || !sound || !audio) continue
    const begin = clockSeconds(audio.getAttribute('clipBegin')) ?? 0, end = clockSeconds(audio.getAttribute('clipEnd'))
    if (end !== undefined && end <= begin) continue
    clips.push({ href: text.path, id: text.id, audio: sound.path, begin, end })
  }
  return clips
}

type Links = { items: { href: string; type?: string; alternates?: Links }[] }

/** The SMIL file of each chapter that has one, from the publication's reading order. */
export function narrationOf(readingOrder: Links) {
  const found = new Map<string, string>()
  for (const { href, alternates } of readingOrder.items) {
    const smil = alternates?.items.find((link) => link.type === 'application/smil+xml')
    if (smil) found.set(plain(href), plain(smil.href))
  }
  return found
}

const plain = (href: string) => {
  try { return decodeURIComponent(href) } catch { return href }
}

export type Narrated = Said & { file: string; index: number; href: string; id: string }

/**
 * An EPUB as its recording reads it. Chapters without any are passed over.
 * [read] answers with a file of the book, [url] with its address.
 */
export function narrationSource(pages: EpubPages, narration: Map<string, string>, book: {
  read: (path: string) => Promise<string>; url: (path: string) => string
}): AloudSource<Narrated> {
  const files = filesOf(pages.positions()).map(plain).filter((file) => narration.has(file))
  const all = filesOf(pages.positions()).map(plain)
  const kept = new Map<string, Promise<Narrated[]>>()
  const clips = (file: string) => {
    const known = kept.get(file)
    if (known) return known
    const smil = narration.get(file)!
    const read = book.read(smil).then((text) => clipsOf(text, smil).map(({ href, id, audio, begin, end }, index) => ({
      text: '', file, index, href, id, clip: { src: book.url(audio), begin, end: end ?? Infinity },
    })))
    kept.set(file, read)
    read.catch(() => kept.delete(file))
    return read
  }
  async function chapterFrom(index: number, step: 1 | -1) {
    for (let i = index; i >= 0 && i < files.length; i += step) {
      const said = (await clips(files[i])).at(step > 0 ? 0 : -1)
      if (said) return said
    }
    return undefined
  }
  const rangeOf = (doc: Document, id: string) => {
    const element = id ? doc.getElementById(id) : doc.body
    if (!element) return
    const range = doc.createRange()
    range.selectNodeContents(element)
    return range
  }
  const shown = (said: Narrated) => {
    const doc = pages.page(said.href)
    return doc && rangeOf(doc, said.id)
  }
  let turned: Narrated | undefined
  return {
    narrated: true,
    language: pages.language,
    first: async () => {
      const here = plain(pages.here()?.href ?? '')
      if (narration.has(here)) {
        await openPage(pages, here)
        const said = await clips(here)
        const ranges = said.map(shown)
        // The first that starts on this page, or the one that runs over it: the last to start before it.
        const first = said.find((_, i) => ranges[i] && onScreen(ranges[i]))
        if (first) return first
        const doc = pages.page(here), corner = doc && firstPlace(doc)
        const over = corner && said.findLast((_, i) => ranges[i] && ranges[i].comparePoint(corner, 0) >= 0)
        if (over ?? said[0]) return over ?? said[0]
      }
      const next = files.findIndex((file) => all.indexOf(file) > all.indexOf(here))
      return next < 0 ? undefined : chapterFrom(next, 1)
    },
    after: async (said) => (await clips(said.file))[said.index + 1] ?? chapterFrom(files.indexOf(said.file) + 1, 1),
    before: async (said) => (await clips(said.file))[said.index - 1] ?? chapterFrom(files.indexOf(said.file) - 1, -1),
    show: async (said) => {
      turned = undefined
      if (!said) return pages.mark(undefined)
      const doc = await openPage(pages, said.href)
      const range = doc && rangeOf(doc, said.id)
      // Words the recording has and the page doesn't are still played.
      if (range) await showRange(pages, said.href, range)
      else pages.mark(undefined)
    },
    reached: (said, through) => {
      const range = turned === said ? undefined : shown(said)
      if (range && followRange(pages, said.href, range, through)) turned = said
    },
    chapter: (said) => {
      const range = shown(said)
      return range ? chapterAt(pages, said.href, range) : said.file
    },
  }
}

/** The text at the top of the screen. */
function firstPlace(doc: Document): Node | undefined {
  const walker = doc.createTreeWalker(doc.body, 4 /* text */)
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    const range = doc.createRange()
    range.selectNodeContents(node)
    const win = doc.defaultView!
    if ([...range.getClientRects()].some((rect) => rect.width > 0 && rect.right > 1 && rect.left < win.innerWidth - 1 &&
      rect.bottom > 1 && rect.top < win.innerHeight - 1)) return node
  }
  return undefined
}

