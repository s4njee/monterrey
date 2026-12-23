// Footnotes and endnotes shown over the page instead of jumping to them (B4.1). The app has the
// same rules (app/lib/reader/footnotes.dart); their cases are in design/reading-tools.json.

const noteTypes = ['footnote', 'endnote', 'rearnote', 'note', 'annotation']
const noteRoles = ['doc-footnote', 'doc-endnote', 'doc-rearnote']
const blocks = ['p', 'li', 'aside', 'div', 'dd', 'dt', 'section', 'blockquote', 'td', 'footer', 'body']
const backlinkText = ['↩', '↩︎', '↑', '^', 'back', 'return', '⮐']
const longest = 4000
/** A note marker as printed in the text: "1", "[12]", "*", "†", "a", "iv". */
const marker = /^[[(]?([0-9]{1,4}|[a-z]|[ivxlc]{1,6}|[*†‡§¶#]{1,3})[\])]?\.?$/i

const EPUB = 'http://www.idpf.org/2007/ops'

function says(element: Element, types: string[], roles: string[]) {
  const words = (value: string | null) => (value ?? '').split(/\s+/)
  // A file read as HTML keeps the prefix in the attribute's name.
  return words(element.getAttributeNS(EPUB, 'type') ?? element.getAttribute('epub:type')).some((t) => types.includes(t)) ||
    words(element.getAttribute('role')).some((r) => roles.includes(r))
}

function decoded(value: string) {
  try { return decodeURIComponent(value) } catch { return value }
}

/** A link's file and the id in it, decoded. */
export function splitHref(href: string): [file: string, id: string] {
  const at = href.indexOf('#')
  return [decoded(at < 0 ? href : href.slice(0, at)).replace(/^\/+/, ''), at < 0 ? '' : decoded(href.slice(at + 1))]
}

const basename = (path: string) => path.split('/').at(-1)

/** The text with a blank line between paragraphs, without links back to the page. */
function noteText(root: Element) {
  let out = ''
  const walk = (node: Node) => {
    if (node.nodeType === 3 || node.nodeType === 4) { out += node.nodeValue ?? ''; return }
    if (node.nodeType !== 1) return
    const element = node as Element
    const name = element.localName.toLowerCase()
    if (name === 'a' && (says(element, ['backlink'], ['doc-backlink']) ||
      backlinkText.includes((element.textContent ?? '').trim().toLowerCase()))) return
    if (name === 'br') { out += '\n'; return }
    const block = blocks.includes(name) || name === 'h1' || name === 'h2'
    if (block) out += '\n\n'
    element.childNodes.forEach(walk)
    if (block) out += '\n\n'
  }
  walk(root)
  return out.split(/\n\s*\n/).map((p) => p.replace(/\s+/g, ' ').trim()).filter(Boolean).join('\n\n')
}

/** A book's file as a document. One with entities XML doesn't know is read as HTML. */
export function parseMarkup(markup: string) {
  const parser = new DOMParser()
  const doc = parser.parseFromString(markup, 'application/xhtml+xml')
  return doc.querySelector('parsererror') ? parser.parseFromString(markup, 'text/html') : doc
}

/** The element a link's id names. */
export function elementNamed(doc: Document, id: string) {
  return doc.getElementById(id) ?? [...doc.querySelectorAll('[name]')].find((e) => e.getAttribute('name') === id)
}

/**
 * The text of the note that `targetHref` points to in `target`, when it is one. `source` is the
 * document the link was in.
 *
 * A link is a note when its target says so (`epub:type="footnote"`, `role="doc-footnote"`, …),
 * when the link says so (`epub:type="noteref"`), or, for EPUB 2 books, when the link is a
 * marker such as "1", "[2]" or "*" and the target is short.
 */
export function footnoteIn(target: Document, targetHref: string, source?: Document): string | undefined {
  const [file, id] = splitHref(targetHref)
  const element = id ? elementNamed(target, id) : undefined
  if (!element) return

  let semantic = false
  for (let at: Element | null = element, i = 0; at && i < 4 && !semantic; at = at.parentElement, i++) {
    semantic = says(at, noteTypes, noteRoles)
  }
  let noteref = false
  let marked = false
  for (const link of source?.querySelectorAll('a[href]') ?? []) {
    const [path, fragment] = splitHref(link.getAttribute('href') ?? '')
    if (fragment !== id || (path && basename(path) !== basename(file))) continue
    if (says(link, ['noteref'], ['doc-noteref'])) noteref = true
    const words = (link.textContent ?? '').trim()
    const raised = link.parentElement?.localName.toLowerCase() === 'sup' || !!link.querySelector('sup')
    if (marker.test(words) || (raised && words.length <= 6)) marked = true
  }

  // The note's own block: a marker anchor's paragraph, a list item, an aside.
  let block = element
  while (!blocks.includes(block.localName.toLowerCase()) && block.parentElement) block = block.parentElement
  const text = noteText(block)
  if (!text || text.length > longest) return
  return semantic || noteref || (marked && text.length <= 1500) ? text : undefined
}
