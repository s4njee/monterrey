import { useEffect, useState } from 'react'
import type { Crop } from './comicEdges'
import { comicImageURL, type ComicPage } from './comicPages'

// Gutters are the page's paper, which on an old scan is cream or yellowed and
// not even across the page: any pale, barely coloured pixel; or black.
const black = 36
const light = 150
const paperBrightness = 200
const paperTint = 75
// A gutter row or column: a speck of dust or a scanner line doesn't stop it.
const plainShare = 0.97

/** The panels of a comic page in reading order, as parts of the page (B8.11),
 * found by cutting it along its gutters: across first, then down, then each
 * piece again. A page without at least two clear panels gives none, and is
 * shown whole. Pixels are RGBA, as a canvas gives them. */
export function findPanels(data: Uint8ClampedArray, width: number, height: number, rtl: boolean): Crop[] {
  if (width < 16 || height < 16) return []
  const at = (x: number, y: number) => (y * width + x) * 4
  // Light or dark gutters: whichever the outermost two pixels mostly are.
  let lights = 0, darks = 0
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (x > 1 && x < width - 2 && y > 1 && y < height - 2) continue
      const i = at(x, y)
      if ((data[i] + data[i + 1] + data[i + 2]) / 3 >= light) lights++
      else if (Math.max(data[i], data[i + 1], data[i + 2]) <= black) darks++
    }
  }
  const darkGutters = darks > lights
  const gutter = new Uint8Array(width * height)
  for (let p = 0; p < width * height; p++) {
    const i = p * 4
    const high = Math.max(data[i], data[i + 1], data[i + 2])
    const low = Math.min(data[i], data[i + 1], data[i + 2])
    gutter[p] = darkGutters
      ? Number(high <= black)
      : Number((data[i] + data[i + 1] + data[i + 2]) / 3 >= paperBrightness && high - low <= paperTint)
  }
  type Box = { x0: number; y0: number; x1: number; y1: number }
  const rowPlain = (y: number, b: Box) => {
    let n = 0
    for (let x = b.x0; x < b.x1; x++) n += gutter[y * width + x]
    return n >= plainShare * (b.x1 - b.x0)
  }
  const columnPlain = (x: number, b: Box) => {
    let n = 0
    for (let y = b.y0; y < b.y1; y++) n += gutter[y * width + x]
    return n >= plainShare * (b.y1 - b.y0)
  }
  // Gutters on old comics are thin: 2 px in a 480 px copy.
  const minGap = Math.max(2, Math.round(Math.min(width, height) * 0.004))
  // The stretches between gutters at least minGap wide.
  const stretches = (from: number, to: number, plain: (n: number) => boolean) => {
    const out: [number, number][] = []
    let start = -1, gap = 0
    for (let n = from; n < to; n++) {
      if (plain(n)) {
        gap++
        continue
      }
      if (start < 0) start = n
      else if (gap >= minGap) {
        out.push([start, n - gap])
        start = n
      }
      gap = 0
    }
    if (start >= 0) out.push([start, to - gap])
    return out
  }
  const found: Box[] = []
  // The piece of a box that isn't paper all round.
  const shrink = (box: Box): Box | undefined => {
    const b = { ...box }
    while (b.y0 < b.y1 && rowPlain(b.y0, b)) b.y0++
    while (b.y1 > b.y0 && rowPlain(b.y1 - 1, b)) b.y1--
    while (b.x0 < b.x1 && columnPlain(b.x0, b)) b.x0++
    while (b.x1 > b.x0 && columnPlain(b.x1 - 1, b)) b.x1--
    return b.x1 > b.x0 && b.y1 > b.y0 ? b : undefined
  }
  const paperAt = (x: number, y: number) => gutter[y * width + x] === 1
  const cut = (box: Box, depth: number) => {
    const b = shrink(box)
    if (!b) return
    // A gutter runs between frames, so it's paper at both ends; a row across the
    // white inside of one frame meets the frame's sides.
    const rows = stretches(b.y0, b.y1, (y) => rowPlain(y, b) && paperAt(b.x0, y) && paperAt(b.x1 - 1, y))
    if (rows.length > 1 && depth < 8) {
      for (const [y0, y1] of rows) cut({ ...b, y0, y1 }, depth + 1)
      return
    }
    const columns = stretches(b.x0, b.x1, (x) => columnPlain(x, b) && paperAt(x, b.y0) && paperAt(x, b.y1 - 1))
    if (columns.length > 1 && depth < 8) {
      for (const [x0, x1] of rtl ? columns.reverse() : columns) cut({ ...b, x0, x1 }, depth + 1)
      return
    }
    found.push(b)
  }
  cut({ x0: 0, y0: 0, x1: width, y1: height }, 0)
  // Specks and captions too small to read alone aren't panels.
  const panels = found.filter((b) => (b.x1 - b.x0) >= width * 0.06 && (b.y1 - b.y0) >= height * 0.04 &&
    (b.x1 - b.x0) * (b.y1 - b.y0) >= width * height * 0.01)
  if (panels.length < 2) return []
  const round = (n: number) => Number(n.toFixed(4))
  return panels.map((b) => ({ left: round(b.x0 / width), top: round(b.y0 / height), right: round(b.x1 / width), bottom: round(b.y1 / height) }))
}

const read = new Map<string, Promise<Crop[]>>()

/** Finds a page's panels in a 480 px copy of it, once per page. */
export function loadPanels(page: ComicPage, rtl: boolean): Promise<Crop[]> {
  const url = comicImageURL(page, 480, 1)
  const key = `${rtl ? 'rtl' : 'ltr'} ${url}`
  let job = read.get(key)
  if (!job) {
    job = new Promise<Crop[]>((resolve) => {
      const image = new Image()
      image.decoding = 'async'
      image.onload = () => {
        try {
          const canvas = document.createElement('canvas')
          canvas.width = image.naturalWidth
          canvas.height = image.naturalHeight
          const context = canvas.getContext('2d', { willReadFrequently: true })
          if (!context) return resolve([])
          context.drawImage(image, 0, 0)
          const { data } = context.getImageData(0, 0, canvas.width, canvas.height)
          resolve(findPanels(data, canvas.width, canvas.height, rtl))
          canvas.width = canvas.height = 0
        } catch {
          resolve([])
        }
      }
      image.onerror = () => resolve([])
      image.src = url
    })
    if (read.size > 400) read.delete(read.keys().next().value!)
    read.set(key, job)
  }
  return job
}

/** The panels of the pages near the one being read, as they are found. */
export function usePanels(pages: ComicPage[], index: number, wanted: boolean, rtl: boolean) {
  const [panels, setPanels] = useState<Record<string, Crop[]>>({})
  useEffect(() => {
    if (!wanted) return
    let live = true
    for (const page of pages.slice(Math.max(0, index - 2), index + 4)) {
      if (!page.href && !page.url) continue
      const key = `${rtl ? 'rtl' : 'ltr'} ${page.index}`
      void loadPanels(page, rtl).then((found) => {
        if (live) setPanels((current) => key in current ? current : { ...current, [key]: found })
      })
    }
    return () => { live = false }
  }, [pages, index, wanted, rtl])
  return (page: number) => panels[`${rtl ? 'rtl' : 'ltr'} ${page}`]
}
