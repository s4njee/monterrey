import { useEffect, useState } from 'react'
import { comicImageURL, type ComicPage } from './comicPages'

/** The part of a page to show, as fractions of its width and height. */
export type Crop = { left: number; top: number; right: number; bottom: number }
/** A page's edge: its colour (for the background) and its plain border (to trim). */
export type PageEdges = { color: string; crop: Crop }
export type ComicBackground = 'theme' | 'black' | 'white' | 'paper' | 'edge'

const whole: Crop = { left: 0, top: 0, right: 1, bottom: 1 }
// A border row or column is almost all white or almost all black: a few specks
// of dust or a scanner line don't end it, a panel edge does.
const white = 228
const black = 36
const plain = 0.985
// Never trim more than a fifth from one side: a page with a big white sky isn't
// a border.
const most = 0.2

const brightness = (data: Uint8ClampedArray, i: number) => (data[i] + data[i + 1] + data[i + 2]) / 3

/** Reads a page's edge colour and its white or black border from its pixels
 * (RGBA, as a canvas gives them). Trimming only ever hides the border: the file
 * is never changed (B8.7). */
export function pageEdges(data: Uint8ClampedArray, width: number, height: number): PageEdges {
  if (width < 8 || height < 8) return { color: '#000000', crop: whole }
  // The edge colour: the outermost two pixels all round.
  let r = 0, g = 0, b = 0, n = 0, light = 0, dark = 0
  for (let y = 0; y < height; y++) {
    for (let x = 0; x < width; x++) {
      if (x > 1 && x < width - 2 && y > 1 && y < height - 2) {
        x = width - 3
        continue
      }
      const i = (y * width + x) * 4
      r += data[i]; g += data[i + 1]; b += data[i + 2]; n++
      const v = brightness(data, i)
      if (v >= white) light++
      else if (v <= black) dark++
    }
  }
  const hex = (v: number) => Math.round(v / n).toString(16).padStart(2, '0')
  const color = `#${hex(r)}${hex(g)}${hex(b)}`

  // Which border, if any: the one most of the edge is made of (art may run to
  // one side and not the others).
  const isBorder = light >= n / 2 ? (v: number) => v >= white - 12
    : dark >= n / 2 ? (v: number) => v <= black + 12 : undefined
  if (!isBorder) return { color, crop: whole }
  const lineIsPlain = (count: number, at: (k: number) => number) => {
    let hits = 0
    for (let k = 0; k < count; k++) if (isBorder(brightness(data, at(k)))) hits++
    return hits >= count * plain
  }
  const row = (y: number) => lineIsPlain(width, (x) => (y * width + x) * 4)
  const column = (x: number) => lineIsPlain(height, (y) => (y * width + x) * 4)
  // A blank page (plain through the middle both ways) stays whole.
  if (row(Math.floor(height / 2)) && column(Math.floor(width / 2))) return { color, crop: whole }
  const maxY = Math.floor(height * most)
  const maxX = Math.floor(width * most)
  let top = 0
  while (top < maxY && row(top)) top++
  let bottom = 0
  while (bottom < maxY && row(height - 1 - bottom)) bottom++
  let left = 0
  while (left < maxX && column(left)) left++
  let right = 0
  while (right < maxX && column(width - 1 - right)) right++
  // Keep a pixel of the border, so the art isn't cut by rounding.
  const keep = (n: number) => Math.max(0, n - 1)
  const crop = {
    left: keep(left) / width, top: keep(top) / height,
    right: 1 - keep(right) / width, bottom: 1 - keep(bottom) / height,
  }
  return { color, crop }
}

/** The page as trimmed: its size is the part shown, so every fit and spread is
 * worked out from what the reader sees. */
export function trimmed(page: ComicPage, crop: Crop | undefined): ComicPage {
  if (!crop || (crop.left === 0 && crop.top === 0 && crop.right === 1 && crop.bottom === 1)) return page
  return {
    ...page,
    width: page.width * (crop.right - crop.left),
    height: page.height * (crop.bottom - crop.top),
    crop,
  }
}

/** Places a trimmed page's image so the crop fills its box. */
export function cropStyle(crop: Crop | undefined) {
  if (!crop) return undefined
  const w = crop.right - crop.left
  const h = crop.bottom - crop.top
  const percent = (n: number) => `${Number(n.toFixed(4))}%`
  return {
    position: 'absolute' as const, maxWidth: 'none',
    width: percent(100 / w), height: percent(100 / h),
    left: percent(-crop.left / w * 100), top: percent(-crop.top / h * 100),
  }
}

const read = new Map<string, Promise<PageEdges | undefined>>()

/** Reads a page's edges from its smallest picture, once per page. */
export function loadPageEdges(page: ComicPage): Promise<PageEdges | undefined> {
  const url = comicImageURL(page, 160, 1)
  let job = read.get(url)
  if (!job) {
    job = new Promise<PageEdges | undefined>((resolve) => {
      const image = new Image()
      image.decoding = 'async'
      image.onload = () => {
        try {
          const canvas = document.createElement('canvas')
          canvas.width = image.naturalWidth
          canvas.height = image.naturalHeight
          const context = canvas.getContext('2d', { willReadFrequently: true })
          if (!context) return resolve(undefined)
          context.drawImage(image, 0, 0)
          const { data } = context.getImageData(0, 0, canvas.width, canvas.height)
          resolve(pageEdges(data, canvas.width, canvas.height))
          canvas.width = canvas.height = 0
        } catch {
          resolve(undefined)
        }
      }
      image.onerror = () => resolve(undefined)
      image.src = url
    })
    if (read.size > 400) read.delete(read.keys().next().value!)
    read.set(url, job)
  }
  return job
}

/** The edges of the pages near the one being read, as they are worked out. Only
 * read when trimming or matching the edge is on. */
export function usePageEdges(pages: ComicPage[], index: number, wanted: boolean) {
  const [edges, setEdges] = useState<Record<number, PageEdges>>({})
  useEffect(() => {
    if (!wanted) return
    let live = true
    for (const page of pages.slice(Math.max(0, index - 2), index + 5)) {
      if (!page.href && !page.url) continue
      void loadPageEdges(page).then((found) => {
        if (live && found) setEdges((current) => current[page.index] ? current : { ...current, [page.index]: found })
      })
    }
    return () => { live = false }
  }, [pages, index, wanted])
  return edges
}

/** The reader's background for a choice; undefined follows the reading theme. */
export function backgroundColor(choice: ComicBackground, edge: string | undefined, paper: string) {
  switch (choice) {
    case 'black': return '#000000'
    case 'white': return '#ffffff'
    case 'paper': return paper
    case 'edge': return edge
    default: return undefined
  }
}
