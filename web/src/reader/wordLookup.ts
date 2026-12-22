import { lookupTerm } from './lookup'
import { sentenceOf } from './sentence'

export type LookupHit = { term: string; language?: string; sentence?: string; x: number; y: number; focus?: HTMLElement }
type Bounds = { start: number; end: number }

/** Find a word using the document language, including scripts without spaces. */
function wordCandidates(text: string, offset: number, language?: string): Bounds[] {
  let segmenter: Intl.Segmenter
  try { segmenter = new Intl.Segmenter(language || undefined, { granularity: 'word' }) }
  catch { segmenter = new Intl.Segmenter(undefined, { granularity: 'word' }) }
  const words = segmenter.segment(text)
  const spans: Bounds[] = []
  for (const point of [offset, offset - 1]) {
    const word = words.containing(point)
    if (word?.isWordLike && lookupTerm(word.segment) && !spans.some(({ start }) => start === word.index)) {
      spans.push({ start: word.index, end: word.index + word.segment.length })
    }
  }
  return spans
}

export function wordBounds(text: string, offset: number, language?: string): Bounds | undefined {
  return wordCandidates(text, offset, language)[0]
}

type CaretDocument = Document & {
  caretPositionFromPoint?(x: number, y: number): { offsetNode: Node; offset: number } | null
  caretRangeFromPoint?(x: number, y: number): Range | null
}

const ignored = 'a[href], button, input, textarea, select, [contenteditable], img, audio, video, ruby rt, ruby rp'
const elementOf = (target: EventTarget | null): Element | null =>
  target && 'nodeType' in target && target.nodeType === Node.ELEMENT_NODE ? target as Element : null
const contains = (rect: DOMRect, x: number, y: number) =>
  rect.width > 0 && rect.height > 0 && x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom

function screenPoint(doc: Document, x: number, y: number) {
  const frame = doc.defaultView?.frameElement as HTMLElement | null | undefined
  if (frame) {
    const box = frame.getBoundingClientRect()
    x = box.left + x * box.width / (frame.clientWidth || box.width || 1)
    y = box.top + y * box.height / (frame.clientHeight || box.height || 1)
  }
  return { x, y, focus: frame ?? (document.activeElement as HTMLElement | null) ?? undefined }
}

export function selectedRangeAt(event: MouseEvent, root: Element) {
  const doc = root.ownerDocument
  const selection = doc.getSelection()
  if (!selection || selection.isCollapsed || !selection.rangeCount) return
  const range = selection.getRangeAt(0)
  if (!root.contains(range.commonAncestorContainer)) return
  const rects = Array.from(range.getClientRects()).filter((rect) => rect.width > 0 && rect.height > 0)
  const { clientX: x, clientY: y } = event
  const keyboard = event.button === 0 && x === 0 && y === 0
  const hit = keyboard ? rects[0] : rects.find((rect) => contains(rect, x, y))
  if (!hit || !range.toString().trim()) return
  return { range, hit: screenPoint(doc, keyboard ? hit.left : x, keyboard ? hit.bottom : y) }
}

function languageOf(element: Element | null, doc: Document, fallback?: string) {
  for (let node = element; node; node = node.parentElement) {
    const tag = node.getAttribute('lang') || node.getAttributeNS('http://www.w3.org/XML/1998/namespace', 'lang')
    if (tag) return tag
  }
  return doc.documentElement.lang || fallback
}

export function wordLookupHit(event: MouseEvent, root: Element, fallback?: string): LookupHit | undefined {
  const doc = root.ownerDocument as CaretDocument
  const target = elementOf(event.target)
  if (!target || !root.contains(target) || target.closest(ignored)) return
  const keyboard = event.type === 'contextmenu' && event.button === 0 && event.clientX === 0 && event.clientY === 0
  let { clientX: x, clientY: y } = event
  let term: string | null = null
  let found: Range | undefined
  let language = languageOf(target, doc, fallback)
  if (event.type === 'contextmenu') {
    const selected = doc.getSelection()
    if (selected?.rangeCount && !selected.isCollapsed) {
      const range = selected.getRangeAt(0)
      const selectedNode = range.startContainer.parentElement
      if (root.contains(range.commonAncestorContainer) && !selectedNode?.closest(ignored)) {
        const rects = Array.from(range.getClientRects()).filter((rect) => rect.width > 0 && rect.height > 0)
        if (keyboard || rects.some((rect) => contains(rect, x, y))) {
          term = lookupTerm(selected.toString())
          if (!term) return
          found = range
          if (keyboard && rects[0]) { x = rects[0].left; y = rects[0].bottom }
          language = languageOf(selectedNode, doc, fallback)
        }
      }
    }
  }
  if (!term && !keyboard) {
    const caret = doc.caretPositionFromPoint?.(x, y)
    const range = caret ? null : doc.caretRangeFromPoint?.(x, y)
    const node = caret?.offsetNode ?? range?.startContainer
    const text = node?.nodeType === Node.TEXT_NODE && node.textContent
    if (!node || !text || !root.contains(node) || node.parentElement?.closest(ignored)) return
    language = languageOf(node.parentElement, doc, fallback)
    const word = doc.createRange()
    for (const span of wordCandidates(text, caret?.offset ?? range?.startOffset ?? 0, language)) {
      word.setStart(node, span.start)
      word.setEnd(node, span.end)
      if (Array.from(word.getClientRects()).some((rect) => contains(rect, x, y))) {
        term = lookupTerm(word.toString())
        found = word
        break
      }
    }
  }
  if (!term) return
  return { term, language, sentence: found && sentenceOf(found), ...screenPoint(doc, x, y) }
}

/** The sentence around what's selected in a book's frames. */
export function selectedSentence(host: HTMLElement | null) {
  for (const frame of host?.querySelectorAll('iframe') ?? []) {
    const selection = frame.contentDocument?.getSelection()
    if (selection?.rangeCount && !selection.isCollapsed) return sentenceOf(selection.getRangeAt(0))
  }
}

export function watchEpubWords(host: HTMLElement, context: (event: MouseEvent, root: Element) => void,
  double: (event: MouseEvent, root: Element) => void, dismiss: () => void) {
  const attached = new Map<HTMLIFrameElement, { doc: Document | null; detach: () => void }>()
  function sync() {
    const frames = Array.from(host.querySelectorAll('iframe'))
    for (const [frame, old] of attached) {
      if (!frames.includes(frame) || frame.contentDocument !== old.doc || (old.doc && !old.doc.body)) {
        old.detach()
        attached.delete(frame)
      }
    }
    for (const frame of frames) {
      if (attached.has(frame)) continue
      const doc = frame.contentDocument
      if (!doc?.body) continue
      const active = () => frame.style.visibility !== 'hidden' && frame.getAttribute('aria-hidden') !== 'true'
      const click = (event: MouseEvent) => { if (active() && doc.body) context(event, doc.body) }
      const dblclick = (event: MouseEvent) => { if (active() && doc.body) double(event, doc.body) }
      doc.addEventListener('contextmenu', click, true)
      doc.addEventListener('dblclick', dblclick, true)
      doc.addEventListener('pointerdown', dismiss, true)
      attached.set(frame, { doc, detach: () => {
        doc.removeEventListener('contextmenu', click, true)
        doc.removeEventListener('dblclick', dblclick, true)
        doc.removeEventListener('pointerdown', dismiss, true)
      } })
    }
  }
  const observer = new MutationObserver(sync)
  observer.observe(host, { childList: true, subtree: true })
  host.addEventListener('load', sync, true)
  sync()
  return () => {
    observer.disconnect()
    host.removeEventListener('load', sync, true)
    for (const { detach } of attached.values()) detach()
  }
}
