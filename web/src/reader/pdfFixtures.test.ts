/// <reference types="node" />

import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { getDocument, InvalidPDFException, PasswordException } from 'pdfjs-dist/legacy/build/pdf.mjs'
import { describe, expect, it } from 'vitest'
import { readPdfOutline, pdfDestination } from './pdfOutline'
import { pdfMatches, pdfText } from './pdfText'

const fixtures = new URL('../../../desktop/core/tests/fixtures/', import.meta.url)
const locked = new URL('../../../desktop/spike/pdf/testdata/locked.pdf', import.meta.url)

function fixture(name: string) {
  return new Uint8Array(readFileSync(new URL(name, fixtures)))
}

describe('desktop PDF fixtures', () => {
  it('exposes selectable text and a nested outline in the field guide', async () => {
    const standardFontDataUrl = fileURLToPath(new URL('../../node_modules/pdfjs-dist/standard_fonts/', import.meta.url))
    const task = getDocument({ data: fixture('field-guide.pdf'), standardFontDataUrl })
    try {
      const document = await task.promise
      expect(document.numPages).toBe(12)
      const outline = await readPdfOutline(document, new AbortController().signal)
      expect(outline[1]).toMatchObject({ title: 'Part One', page: 2, children: [
        { title: 'Chapter 1: Hedgerows', page: 3 }, { title: 'Chapter 2: Moss', page: 5 },
      ] })
      const contents = await (await document.getPage(1)).getTextContent()
      expect(contents.items).toContainEqual(expect.objectContaining({ str: 'A Small Field Guide' }))
      expect(pdfMatches(pdfText(contents), 'small field', 1, 10)).toEqual([
        expect.objectContaining({ page: 1, text: 'Small Field' }),
      ])
    } finally {
      await task.destroy()
    }
  })

  it('falls back to page numbers when a PDF has no outline', async () => {
    const task = getDocument({ data: fixture('untitled.pdf') })
    try {
      const document = await task.promise
      expect(document.numPages).toBe(3)
      expect(await readPdfOutline(document, new AbortController().signal)).toEqual([])
    } finally {
      await task.destroy()
    }
  })

  it('resolves named, referenced and numeric destinations without following external URLs', async () => {
    const doc = { numPages: 5, getDestination: async (name: string) => name === 'start' ? [{ num: 4, gen: 0 }] : null,
      getPageIndex: async () => 2, cachedPageNumber: () => null }
    expect(await pdfDestination(doc, 'start')).toBe(3)
    expect(await pdfDestination(doc, [0, { name: 'Fit' }])).toBe(1)
    expect(await pdfDestination(doc, [5])).toBeUndefined()
    expect(await pdfDestination(doc, 'https://example.invalid/')).toBeUndefined()
  })

  it('returns text run offsets across lines and treats punctuation literally', () => {
    const source = { value: 'Find (moss)\nacross two lines. Find moss', runs: [
      { item: 0, start: 0, end: 11 }, { item: 1, start: 12, end: 38 },
    ] }
    expect(pdfMatches(source, '(moss) across', 4, 5)).toEqual([expect.objectContaining({
      text: '(moss)\nacross', first: { item: 0, offset: 5 }, last: { item: 1, offset: 6 },
    })])
    expect(pdfMatches(source, '(moss)', 4, 5)).toHaveLength(1)
  })

  it('exposes a rotated, cropped image-only page with effective dimensions', async () => {
    const task = getDocument({ data: fixture('rotated-scan.pdf') })
    try {
      const document = await task.promise
      expect(document.numPages).toBe(2)
      const page = await document.getPage(2)
      const viewport = page.getViewport({ scale: 1 })
      expect([page.rotate, viewport.width, viewport.height]).toEqual([90, 960, 800])
      expect((await page.getTextContent()).items).toEqual([])
    } finally {
      await task.destroy()
    }
  })

  it('requires the fixture password to open the locked document', async () => {
    const data = () => new Uint8Array(readFileSync(locked))
    const lockedTask = getDocument({ data: data() })
    try {
      await expect(lockedTask.promise).rejects.toBeInstanceOf(PasswordException)
    } finally {
      await lockedTask.destroy()
    }
    const unlockedTask = getDocument({ data: data(), password: 'fixture' })
    try {
      expect((await unlockedTask.promise).numPages).toBe(1)
    } finally {
      await unlockedTask.destroy()
    }
  })

  it('rejects a truncated PDF even when the file header is intact', async () => {
    const task = getDocument({ data: fixture('field-guide.pdf').slice(0, 24) })
    try {
      await expect(task.promise).rejects.toBeInstanceOf(InvalidPDFException)
    } finally {
      await task.destroy()
    }
  })
})
