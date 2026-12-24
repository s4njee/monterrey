// A drawing written into the page (inline SVG) as a picture of its own, for the full-screen viewer
// (B3.3). It takes its look from the page's styles, which it leaves behind, so they're written into
// the copy. app/assets/reader/drawings.js does the same in the app.
const SVG = 'http://www.w3.org/2000/svg'
const XLINK = 'http://www.w3.org/1999/xlink'
const looks = ['color', 'display', 'visibility', 'opacity', 'fill', 'fill-opacity', 'fill-rule', 'stroke', 'stroke-width',
  'stroke-opacity', 'stroke-dasharray', 'stroke-dashoffset', 'stroke-linecap', 'stroke-linejoin', 'stroke-miterlimit',
  'stop-color', 'stop-opacity', 'font-family', 'font-size', 'font-style', 'font-weight', 'letter-spacing', 'word-spacing',
  'text-anchor', 'dominant-baseline', 'paint-order', 'marker-start', 'marker-mid', 'marker-end', 'clip-path', 'mask', 'filter']
const longest = 2400 // pixels: as wide as a screen; it's lines, so it stays sharp

/** The outermost drawing around an element. */
export function drawingAt(element: Element | null): SVGSVGElement | undefined {
  let svg = element?.closest('svg') as SVGSVGElement | null | undefined
  while (svg?.ownerSVGElement) svg = svg.ownerSVGElement
  return svg ?? undefined
}

/** The page's own colour behind a drawing, which may have none. */
export function paperBehind(element: Element) {
  const view = element.ownerDocument.defaultView
  for (let at: Element | null = element; at && view; at = at.parentElement) {
    const colour = view.getComputedStyle(at).backgroundColor
    if (colour && !/^(transparent|rgba\(.*, 0\))$/.test(colour)) return colour
  }
  return '#fff'
}

async function inlined(href: string) {
  const blob = await (await fetch(href, { credentials: 'same-origin' })).blob()
  return new Promise<string>((resolve, reject) => {
    const reader = new FileReader()
    reader.onload = () => resolve(reader.result as string)
    reader.onerror = () => reject(reader.error)
    reader.readAsDataURL(blob)
  })
}

/** The drawing as an address an image can show. */
export async function drawnPicture(svg: SVGSVGElement) {
  const doc = svg.ownerDocument, view = doc.defaultView
  const copy = svg.cloneNode(true) as SVGSVGElement
  const from = [svg, ...svg.querySelectorAll('*')], to = [copy, ...copy.querySelectorAll('*')]
  from.forEach((element, i) => {
    const style = view?.getComputedStyle(element)
    const own = (to[i] as SVGElement).style
    if (style && own) for (const look of looks) own.setProperty(look, style.getPropertyValue(look))
  })
  copy.querySelectorAll('script').forEach((script) => script.remove())
  const box = svg.getBoundingClientRect()
  if (!copy.hasAttribute('viewBox')) {
    copy.setAttribute('viewBox', `0 0 ${svg.width?.baseVal.value || box.width} ${svg.height?.baseVal.value || box.height}`)
  }
  const scale = longest / Math.max(box.width, box.height, 1)
  copy.setAttribute('width', String(Math.round(box.width * scale)))
  copy.setAttribute('height', String(Math.round(box.height * scale)))
  copy.setAttribute('xmlns', SVG)
  // An image can't fetch the pictures inside it.
  await Promise.all([...copy.querySelectorAll('image')].map(async (image) => {
    const href = image.getAttribute('href') ?? image.getAttributeNS(XLINK, 'href')
    if (!href || href.startsWith('data:')) return
    image.removeAttributeNS(XLINK, 'href')
    image.setAttribute('href', await inlined(new URL(href, doc.baseURI).href).catch(() => ''))
  }))
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(new XMLSerializer().serializeToString(copy))}`
}
