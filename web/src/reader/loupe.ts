/** A magnifier over a comic page (B8.10): what part of the page it shows. */
export type Box = { left: number; top: number; width: number; height: number }

export const loupeSize = 200
export const loupeScale = 2.5

/** Where an `object-fit: contain` image is drawn inside its box. */
export function drawnBox(box: Box, natural: { width: number; height: number }, fit: string): Box {
  if (fit !== 'contain' || !natural.width || !natural.height) return box
  const scale = Math.min(box.width / natural.width, box.height / natural.height)
  const width = natural.width * scale
  const height = natural.height * scale
  return { left: box.left + (box.width - width) / 2, top: box.top + (box.height - height) / 2, width, height }
}

/** The background that puts the page's point under the loupe's centre, magnified. */
export function loupeView(drawn: Box, point: { x: number; y: number }, size = loupeSize, scale = loupeScale) {
  return {
    backgroundSize: `${drawn.width * scale}px ${drawn.height * scale}px`,
    backgroundPosition: `${size / 2 - (point.x - drawn.left) * scale}px ${size / 2 - (point.y - drawn.top) * scale}px`,
  }
}

export type Loupe = { x: number; y: number; src: string; backgroundSize: string; backgroundPosition: string; above: boolean }

/** The loupe for a pointer at x, y, or undefined when it isn't over a page. A
 * finger hides what's under it, so for touch the loupe sits above the finger. */
export function loupeAt(x: number, y: number, touch: boolean): Loupe | undefined {
  const img = document.elementsFromPoint(x, y)
    .find((element): element is HTMLImageElement => element instanceof HTMLImageElement && Boolean(element.closest('[data-comic-page]')))
  if (!img?.currentSrc) return undefined
  // A page turned sideways is drawn rotated; the loupe would show it upright.
  const picture = img.closest<HTMLElement>('[data-comic-page] > div')
  if (picture && getComputedStyle(picture).transform !== 'none') return undefined
  const drawn = drawnBox(img.getBoundingClientRect(), { width: img.naturalWidth, height: img.naturalHeight }, getComputedStyle(img).objectFit)
  if (x < drawn.left || x > drawn.left + drawn.width || y < drawn.top || y > drawn.top + drawn.height) return undefined
  return { x, y, src: img.currentSrc, above: touch, ...loupeView(drawn, { x, y }) }
}
