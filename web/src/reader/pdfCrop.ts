import type { Crop } from './comicEdges'

/** What's shown of a PDF's pages when its margins are cropped (backlog B6.4): the odd and the even pages' own part,
 * and the pages left whole. Only the view changes, never the file. The app has the same (app/lib/reader/pdf_crop.dart);
 * the cases are in design/pdf-crop.json. */
export type PdfCrop = { odd: Crop; even: Crop; whole: number[] }
/** Where a page's ink is; 'whole' when it runs to the edges, undefined when the page is blank. */
export type InkBox = Crop | 'whole' | undefined

export const uncropped: Crop = { left: 0, top: 0, right: 1, bottom: 1 }
/** How wide a page is drawn to be read, in pixels. */
export const cropReadWidth = 200
/** The least that stays of a page's width or height, by hand or by itself. */
export const cropLeast = 0.3
/** Kept around the text, of the page's width or height. */
const air = 0.015

/** The pages read to find a book's text area: all of a short one, else pairs spread through it. */
export function cropSample(count: number): number[] {
  if (count <= 24) return Array.from({ length: count }, (_, i) => i + 1)
  const step = Math.ceil(count / 24) * 2
  return Array.from({ length: 12 }, (_, i) => [i * step + 1, i * step + 2]).flat().filter((page) => page <= count)
}

/** Finds a page's ink from its brightness, row by row. */
export function inkBox(light: Uint8Array | Uint8ClampedArray, width: number, height: number): InkBox {
  const counts = new Array<number>(256).fill(0)
  for (const v of light) counts[v]++
  // Most of a page is paper, whatever its shade.
  let paper = 0
  for (let v = 1; v < 256; v++) if (counts[v] > counts[paper]) paper = v
  let plain = 0
  for (let v = Math.max(0, paper - 12); v <= Math.min(255, paper + 12); v++) plain += counts[v]
  if (plain < light.length * 0.35) return 'whole'
  /** Marks in each row and column of a part of the page. */
  const count = (x0: number, y0: number, x1: number, y1: number) => {
    const rows = new Array<number>(height).fill(0), columns = new Array<number>(width).fill(0)
    for (let y = y0; y < y1; y++) {
      for (let x = x0; x < x1; x++) {
        if (Math.abs(light[y * width + x] - paper) <= 40) continue
        rows[y]++
        columns[x]++
      }
    }
    return { rows, columns }
  }
  // Up to a twentieth of the page may be a scanner's dark edge, which isn't text.
  const page = count(0, 0, width, height)
  const edge = (lines: number[], across: number, from: number, step: number) => {
    const most = Math.floor(lines.length / 20)
    let n = 0
    while (n < most && lines[from + n * step] > across * 0.6) n++
    return n === most ? 0 : n
  }
  const x0 = edge(page.columns, height, 0, 1), x1 = width - edge(page.columns, height, width - 1, -1)
  const y0 = edge(page.rows, width, 0, 1), y1 = height - edge(page.rows, width, height - 1, -1)
  const { rows, columns } = count(x0, y0, x1, y1)
  // Two marks in a line are text, one is dust.
  const top = rows.findIndex((n) => n > 1), left = columns.findIndex((n) => n > 1)
  if (top < 0 || left < 0) return undefined
  const bottom = rows.findLastIndex((n) => n > 1) + 1, right = columns.findLastIndex((n) => n > 1) + 1
  const near = [left / width, top / height, 1 - right / width, 1 - bottom / height].filter((gap) => gap < 0.02).length
  if (near >= 3) return 'whole'
  return { left: left / width, top: top / height, right: right / width, bottom: bottom / height }
}

const round = (n: number) => Math.round(n * 10000) / 10000

/** One crop for the odd pages and one for the even, big enough for all the ink read and the same size, so the text
 * doesn't change size from page to page. */
export function bookCrop(pages: ReadonlyMap<number, InkBox>): PdfCrop {
  const whole = [...pages].filter(([, box]) => box === 'whole').map(([page]) => page)
  const around = (odd: boolean) => {
    let crop: Crop | undefined
    for (const [page, box] of pages) {
      if (!box || box === 'whole' || (page % 2 === 1) !== odd) continue
      crop = crop ? {
        left: Math.min(crop.left, box.left), top: Math.min(crop.top, box.top),
        right: Math.max(crop.right, box.right), bottom: Math.max(crop.bottom, box.bottom),
      } : box
    }
    return crop && {
      left: Math.max(0, crop.left - air), top: Math.max(0, crop.top - air),
      right: Math.min(1, crop.right + air), bottom: Math.min(1, crop.bottom + air),
    }
  }
  const odd = around(true) ?? around(false) ?? uncropped
  const even = around(false) ?? odd
  const width = Math.max(cropLeast, odd.right - odd.left, even.right - even.left)
  const height = Math.max(cropLeast, odd.bottom - odd.top, even.bottom - even.top)
  const grown = (crop: Crop): Crop => {
    const place = (from: number, to: number, size: number) => {
      const start = Math.min(1 - size, Math.max(0, (from + to - size) / 2))
      return [round(start), round(start + size)]
    }
    const [left, right] = place(crop.left, crop.right, width), [top, bottom] = place(crop.top, crop.bottom, height)
    return { left, top, right, bottom }
  }
  return { odd: grown(odd), even: grown(even), whole }
}

/** What's shown of a page, or undefined for all of it. */
export function pageCrop(crop: PdfCrop | undefined, page: number): Crop | undefined {
  if (!crop || crop.whole.includes(page)) return undefined
  return page % 2 === 1 ? crop.odd : crop.even
}

/** Moves one side by hand; the opposite side stays, and at least `cropLeast` is left between them. */
export function moveSide(crop: Crop, side: keyof Crop, to: number): Crop {
  const at = side === 'left' ? Math.min(to, crop.right - cropLeast) : side === 'top' ? Math.min(to, crop.bottom - cropLeast)
    : side === 'right' ? Math.max(to, crop.left + cropLeast) : Math.max(to, crop.top + cropLeast)
  return { ...crop, [side]: round(Math.min(1, Math.max(0, at))) }
}

/** A book's cropping, remembered on this device: whether it's on, and the crop found or set by hand. */
export type SavedCrop = { on: boolean; byHand: boolean; crop: PdfCrop }
const key = (id: string) => `monterrey.pdf.crop.${id}`

const isCrop = (raw: unknown): raw is Crop => {
  if (!raw || typeof raw !== 'object') return false
  const { left, top, right, bottom } = raw as Record<keyof Crop, unknown>
  const sides = [left, top, right, bottom]
  if (!sides.every((v): v is number => typeof v === 'number' && v >= 0 && v <= 1)) return false
  const [l, t, r, b] = sides as number[]
  return r - l >= cropLeast - 0.001 && b - t >= cropLeast - 0.001
}

export function savedCrop(id: string): SavedCrop | undefined {
  try {
    const raw = JSON.parse(localStorage.getItem(key(id)) ?? 'null') as SavedCrop | null
    if (!raw || !isCrop(raw.crop?.odd) || !isCrop(raw.crop.even) || !Array.isArray(raw.crop.whole)) return undefined
    return { on: raw.on === true, byHand: raw.byHand === true,
      crop: { odd: raw.crop.odd, even: raw.crop.even, whole: raw.crop.whole.filter((page) => Number.isInteger(page)) } }
  } catch { return undefined }
}

export function saveCrop(id: string, value: SavedCrop) {
  try { localStorage.setItem(key(id), JSON.stringify(value)) } catch { /* This visit only. */ }
}
