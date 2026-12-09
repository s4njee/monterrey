import { Locator } from '@readium/shared'

const contextLength = 100

function selector(element: Element, doc: Document): string {
  const chain: string[] = []
  let node: Element | null = element
  while (node && node !== doc.documentElement) {
    if (node.id) {
      const id = '#' + CSS.escape(node.id)
      if (doc.querySelectorAll(id).length === 1) {
        chain.unshift(id)
        break
      }
    }
    const parent: Element | null = node.parentElement
    chain.unshift(CSS.escape(node.localName) + (parent ? `:nth-child(${Array.from(parent.children).indexOf(node) + 1})` : ''))
    node = parent
  }
  return chain.join(' > ') || 'html'
}

function domPoint(node: Node, charOffset: number, doc: Document) {
  const parent = node.parentElement
  if (node.nodeType !== Node.TEXT_NODE || !parent) return
  const textNodes = Array.from(parent.childNodes).filter((child) => child.nodeType === Node.TEXT_NODE)
  return { cssSelector: selector(parent, doc), textNodeIndex: textNodes.indexOf(node as ChildNode), charOffset }
}

export function rangeAnchor(locator: Locator, range: Range, exact = false) {
  const doc = range.startContainer.ownerDocument
  if (!doc?.body || range.collapsed) return undefined
  const common = range.commonAncestorContainer
  const within = exact ? (common.nodeType === Node.ELEMENT_NODE ? common as Element : common.parentElement) : null
  const root = within ?? doc.body
  const preceding = doc.createRange()
  preceding.selectNodeContents(root)
  preceding.setEnd(range.startContainer, range.startOffset)
  const following = doc.createRange()
  following.selectNodeContents(root)
  following.setStart(range.endContainer, range.endOffset)
  const value = locator.serialize()
  const start = exact ? domPoint(range.startContainer, range.startOffset, doc) : undefined
  const end = exact ? domPoint(range.endContainer, range.endOffset, doc) : undefined
  return Locator.deserialize({
    ...value,
    locations: {
      ...value.locations,
      ...(within ? { cssSelector: selector(within, doc) } : {}),
      ...(start && end ? { domRange: { start, end } } : {}),
    },
    text: {
      before: preceding.toString().slice(-contextLength),
      highlight: range.toString(),
      after: following.toString().slice(0, contextLength),
    },
  })
}

// The navigator supplies the publication href and the selected string. Capture
// the surrounding text from the same-origin EPUB frame before focus moves to
// the toolbar, so a different renderer can resolve the same quote.
export function selectionAnchor(locator: Locator, text: string, host: HTMLElement | null, exact = false) {
  const serialized = locator.serialize() as {
    text?: Record<string, unknown>
  }
  for (const frame of host?.querySelectorAll('iframe') ?? []) {
    const doc = frame.contentDocument
    const selection = doc?.getSelection()
    if (!doc?.body || !selection?.rangeCount || selection.toString().trim() !== text.trim()) continue
    return rangeAnchor(locator, selection.getRangeAt(0), exact)
  }
  return Locator.deserialize({
    ...serialized,
    text: { ...serialized.text, highlight: serialized.text?.highlight ?? text },
  })
}
