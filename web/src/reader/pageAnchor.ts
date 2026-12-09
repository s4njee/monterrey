import { Locator } from '@readium/shared'

const highlightLength = 40
const contextLength = 60
const unspaced = /[\p{Script=Han}\p{Script=Hiragana}\p{Script=Katakana}\p{Script=Thai}]/u

/** UTF-16 offsets for the DOM Range API, measured at whole code points. */
export function* anchorOffsets(text: string) {
  let start = 0
  let afterSpace = true
  for (const character of text) {
    const end = start + character.length
    const space = /\s/.test(character)
    if (!space && (afterSpace || unspaced.test(character))) yield { start, end }
    afterSpace = space
    start = end
  }
}

/**
 * A locator for the first words on the visible page, with the text around them.
 * ts-toolkit goes to `text.highlight` when a locator has one, so this returns to
 * the same sentence after a reflow (backlog R3.3); its own locators only carry a
 * progression through the chapter, which can land a page away.
 */
export function pageAnchor(locator: Locator, host: HTMLElement | null): Locator | undefined {
  for (const frame of host?.querySelectorAll('iframe') ?? []) {
    const doc = frame.contentDocument
    const win = frame.contentWindow
    const href = frame.dataset.originalHref
    if (frame.style.visibility === 'hidden' || frame.getAttribute('aria-hidden') === 'true' ||
      !doc?.body || !win || (href && href.replace(/^\/+/, '') !== locator.href.replace(/^\/+/, ''))) continue
    const inView = (r: DOMRect | undefined) => !!r && r.width > 0 &&
      r.left >= 0 && r.right <= win.innerWidth && r.top >= 0 && r.bottom <= win.innerHeight
    const overlaps = (r: DOMRect) => r.right > 0 && r.left < win.innerWidth && r.bottom > 0 && r.top < win.innerHeight
    const range = doc.createRange()
    const walker = doc.createTreeWalker(doc.body, NodeFilter.SHOW_TEXT)
    for (let node = walker.nextNode(); node; node = walker.nextNode()) {
      const text = node.textContent ?? ''
      if (!text.trim()) continue
      range.selectNodeContents(node)
      if (!overlaps(range.getBoundingClientRect())) continue
      // Start at a word when the script uses spaces. Japanese and Thai need
      // to be able to anchor on a visible line in the middle of a text node.
      for (const { start: i, end } of anchorOffsets(text)) {
        range.setStart(node, i)
        range.setEnd(node, end)
        if (!inView(range.getClientRects()[0])) continue
        const highlight = text.slice(i, i + highlightLength)
        if (highlight.trim().length < 8) break
        const before = doc.createRange()
        before.selectNodeContents(doc.body)
        before.setEnd(node, i)
        const after = doc.createRange()
        after.selectNodeContents(doc.body)
        after.setStart(node, Math.min(text.length, i + highlight.length))
        return Locator.deserialize({
          ...(locator.serialize() as object),
          text: {
            before: before.toString().slice(-contextLength),
            highlight,
            after: after.toString().slice(0, contextLength),
          },
        }) ?? undefined
      }
    }
  }
  return undefined
}
