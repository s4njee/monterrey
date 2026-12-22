import type { PDFDocumentProxy } from 'pdfjs-dist'
import { bookCrop, cropReadWidth, cropSample, inkBox, type InkBox } from './pdfCrop'

/** Draws a page `width` pixels wide to a new canvas. */
export async function drawPage(doc: PDFDocumentProxy, number: number, width: number) {
  const page = await doc.getPage(number)
  const viewport = page.getViewport({ scale: width / page.getViewport({ scale: 1 }).width })
  const canvas = document.createElement('canvas')
  canvas.width = Math.max(1, Math.round(viewport.width))
  canvas.height = Math.max(1, Math.round(viewport.height))
  await page.render({ canvas, viewport }).promise
  return canvas
}

/** Reads a sample of the pages for their text area (B6.4). A page that can't be drawn is passed over. */
export async function findPdfCrop(doc: PDFDocumentProxy, signal: AbortSignal) {
  const boxes = new Map<number, InkBox>()
  for (const number of cropSample(doc.numPages)) {
    signal.throwIfAborted()
    try {
      const canvas = await drawPage(doc, number, cropReadWidth)
      const { width, height } = canvas
      const pixels = canvas.getContext('2d', { willReadFrequently: true })?.getImageData(0, 0, width, height).data
      if (!pixels) continue
      const light = new Uint8Array(width * height)
      for (let i = 0; i < light.length; i++) light[i] = (pixels[i * 4] + pixels[i * 4 + 1] + pixels[i * 4 + 2]) / 3
      boxes.set(number, inkBox(light, width, height))
      canvas.width = canvas.height = 0
    } catch (error) {
      if (signal.aborted) throw error
    }
  }
  signal.throwIfAborted()
  return bookCrop(boxes)
}
