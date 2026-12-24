// The reading ruler (backlog B3.11): dims an EPUB's page except for a band of one to five lines.
// Each frame draws its own. The app's pages do the same in app/assets/reader/aids.js; the two
// share the tests in ruler.test.ts.

export type Box = { left: number; right: number; top: number; bottom: number }
export type Line = Box & { column: number }

/** The lines the boxes of a page's text make, in reading order. */
export function linesOf(boxes: Box[], width: number, rtl = false): Line[] {
  if (!boxes.length) return []
  const middle = width / 2
  // With two columns, nothing runs across the middle.
  const two = !boxes.some((box) => box.left < middle - 2 && box.right > middle + 2)
  const columnOf = (box: Box) => !two ? 0 : (box.left + box.right) / 2 < middle === rtl ? 1 : 0
  const heights = boxes.map((box) => box.bottom - box.top).sort((a, b) => a - b)
  const tall = heights[heights.length >> 1]! * 1.8
  const lines: Line[] = []
  function put(box: Box, big: boolean) {
    const column = columnOf(box), height = box.bottom - box.top
    const line = lines.find((l) => {
      const shared = Math.min(l.bottom, box.bottom) - Math.max(l.top, box.top)
      return l.column === column && shared > (big ? 0 : Math.min(l.bottom - l.top, height) / 2)
    })
    if (!line) lines.push({ left: box.left, right: box.right, top: box.top, bottom: box.bottom, column })
    // A large first letter reaches down past its line.
    else if (!big) {
      line.left = Math.min(line.left, box.left)
      line.right = Math.max(line.right, box.right)
      line.top = Math.min(line.top, box.top)
      line.bottom = Math.max(line.bottom, box.bottom)
    }
  }
  const small = boxes.filter((box) => box.bottom - box.top <= tall).sort((a, b) => a.top - b.top)
  for (const box of small) put(box, false)
  for (const box of boxes) if (box.bottom - box.top > tall) put(box, true)
  return lines.sort((a, b) => a.column - b.column || a.top - b.top)
}

/** Whether two neighbours can share a band: a picture has one to itself. */
function together(a: Line, b: Line) {
  const one = a.bottom - a.top, other = b.bottom - b.top
  return a.column === b.column && Math.max(one, other) <= 4 * Math.min(one, other)
}

/** The last line of a band of `count` that starts at `start`: it stays in one column. */
export function bandEnd(lines: Line[], start: number, count: number) {
  let end = start
  while (end + 1 < lines.length && end + 1 < start + count && together(lines[end]!, lines[end + 1]!)) end++
  return end
}

/** Where the band starts after a step, or undefined past the page's first or last line. */
export function bandStep(lines: Line[], start: number, count: number, forward: boolean): number | undefined {
  if (forward) {
    const next = bandEnd(lines, start, count) + 1
    return next < lines.length ? next : undefined
  }
  if (start <= 0) return undefined
  let next = start - 1
  while (next > 0 && next > start - count && together(lines[next - 1]!, lines[next]!)) next--
  return next
}

const pictures = 'img, svg, video, canvas, math'
/** What a tap is for already. */
const taken = `a[href], button, input, select, textarea, audio, label, summary, [contenteditable], ${pictures}`

/** The boxes of the text and pictures that are whole on the screen. */
export function boxesOn(win: Window): Box[] {
  const doc = win.document, width = win.innerWidth, height = win.innerHeight
  const boxes: Box[] = []
  const range = doc.createRange()
  const add = (box: DOMRect) => {
    const whole = box.bottom - box.top > height / 2 ? box.bottom > 0 && box.top < height : box.top >= -1 && box.bottom <= height + 1
    if (box.width > 1 && box.height > 1 && whole && box.right > 1 && box.left < width - 1) boxes.push(box)
  }
  function walk(element: Element) {
    for (const node of element.childNodes) {
      if (node.nodeType === 3) {
        if (!node.nodeValue?.trim()) continue
        range.selectNodeContents(node)
        for (const box of range.getClientRects()) add(box)
      } else if (node.nodeType === 1) {
        const child = node as Element, box = child.getBoundingClientRect()
        if (child.matches(pictures)) add(box)
        // Empty for what only its contents take room for.
        else if (!box.width || !box.height || (box.right > 0 && box.left < width && box.bottom > 0 && box.top < height)) walk(child)
      }
    }
  }
  if (doc.body) walk(doc.body)
  return boxes
}

type Look = { lines: number; paper: string; scroll: boolean; rtl: boolean }
const room = 3 // pixels between the band and its lines

export class Ruler {
  private band?: HTMLElement
  private lines: Line[] = []
  private start = 0
  private at = 0
  private timer = 0
  private arrive: 'first' | 'last' = 'first'
  private sizes?: ResizeObserver

  private win: Window & typeof globalThis
  private look: Look

  constructor(win: Window & typeof globalThis, look: Look) {
    this.win = win
    this.look = look
    win.addEventListener('scroll', this.moved, true)
    win.addEventListener('resize', this.again)
    win.document.addEventListener('click', this.tapped)
    // The page flows again as its fonts and settings arrive.
    this.sizes = new win.ResizeObserver(this.again)
    if (win.document.body) this.sizes.observe(win.document.body)
    this.place('first')
  }

  change(look: Look) {
    const same = JSON.stringify(look) === JSON.stringify(this.look)
    this.look = look
    if (!same) this.place('near')
  }

  close() {
    this.win.removeEventListener('scroll', this.moved, true)
    this.win.removeEventListener('resize', this.again)
    this.win.document.removeEventListener('click', this.tapped)
    this.sizes?.disconnect()
    this.win.clearTimeout(this.timer)
    this.band?.remove()
  }

  /** Moves the band by its height. False past the last line, or before the first: the page turns. */
  step(forward: boolean) {
    this.read()
    const next = this.lines.length ? bandStep(this.lines, this.near(), this.look.lines, forward) : undefined
    this.arrive = next === undefined && !forward ? 'last' : 'first'
    if (next === undefined) return false
    this.show(next)
    return true
  }

  place(where: 'first' | 'last' | 'near') {
    this.at = this.win.scrollX
    this.read()
    const { lines } = this
    this.show(where === 'near' ? this.near() : where === 'first' || !lines.length ? 0
      : bandStep(lines, lines.length, this.look.lines, false) ?? 0)
  }

  private read() {
    const { win } = this
    const vertical = win.document.body && win.getComputedStyle(win.document.body).writingMode.startsWith('vertical')
    this.lines = vertical ? [] : linesOf(boxesOn(win), win.innerWidth, this.look.rtl)
  }

  /** The line nearest to where the band is. */
  private near() {
    const box = this.band?.getBoundingClientRect()
    if (!box?.height) return Math.min(this.start, Math.max(0, this.lines.length - 1))
    let best = 0, least = Infinity
    this.lines.forEach((line, i) => {
      const off = Math.abs(line.top - room - box.top) + (line.left >= box.right || line.right <= box.left ? 1e6 : 0)
      if (off < least) { best = i; least = off }
    })
    return best
  }

  private show(start: number) {
    const { win, lines } = this
    this.start = start
    const first = lines[start]
    if (!this.band) {
      this.band = win.document.createElementNS('http://www.w3.org/1999/xhtml', 'div') as HTMLElement
      this.band.setAttribute('aria-hidden', 'true')
      this.band.setAttribute('data-reading-ruler', '')
      win.document.documentElement.append(this.band)
    }
    if (!first) { this.band.style.display = 'none'; return }
    const band = lines.slice(start, bandEnd(lines, start, this.look.lines) + 1)
    const column = lines.filter((line) => line.column === first.column)
    const left = Math.min(...column.map((line) => line.left)) - 6, right = Math.max(...column.map((line) => line.right)) + 6
    const top = Math.min(...band.map((line) => line.top)) - room, bottom = Math.max(...band.map((line) => line.bottom)) + room
    this.band.style.cssText = `position:fixed;display:block;margin:0;padding:0;border:0;pointer-events:none;z-index:2147483647;` +
      `left:${left}px;top:${top}px;width:${right - left}px;height:${bottom - top}px;border-radius:4px;opacity:.8;` +
      `background:none;box-shadow:0 0 0 300vmax ${this.look.paper}`
  }

  private again = () => {
    this.win.clearTimeout(this.timer)
    this.timer = this.win.setTimeout(() => this.place('near'), 120)
  }

  private moved = () => {
    // While text scrolls, the band stays where it is on the screen and then settles on a line.
    if (this.look.scroll) { this.again(); return }
    if (Math.abs(this.win.scrollX - this.at) < this.win.innerWidth / 4) return
    this.place(this.arrive)
    this.arrive = 'first'
  }

  /** A tap outside the band, away from the sides that turn the page, brings it there. */
  private tapped = (event: MouseEvent) => {
    const { win } = this
    const width = win.innerWidth, side = width * 0.12
    if (event.detail > 1 || event.clientX < side || event.clientX > width - side) return
    if ((event.target as Element | null)?.closest?.(taken) || win.getSelection()?.isCollapsed === false) return
    this.read()
    const middle = this.lines.some((line) => line.column === 1) && (event.clientX < width / 2 === this.look.rtl) ? 1 : 0
    let best = -1, least = Infinity
    this.lines.forEach((line, i) => {
      const off = Math.max(line.top - event.clientY, event.clientY - line.bottom, 0)
      if (line.column === middle && off < least) { best = i; least = off }
    })
    if (best >= 0) this.show(best)
  }
}
