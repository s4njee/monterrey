// Words you looked up (backlog B4.7), kept with their sentence and book if you
// turn it on, reviewed as flash cards and exported for Anki. The rules and
// their cases are shared with the app: design/words.json. On a server they sync
// between your devices; the desktop keeps its own.
import { useEffect, useState } from 'react'
import { api, bookPath } from './api'

export const BOX_DAYS = [0, 1, 3, 7, 16, 35, 90]
const day = 24 * 60 * 60 * 1000

export type Card = { box: number; due: number }
export type KeptWord = {
  bookId: string; bookTitle: string; id: string; updatedAt: number
  value: Card & { word: string; meaning: string; sentence: string; language: string; createdAt: number }
}

/** Where a card goes after a review. */
export function review(box: number, known: boolean, now: number): Card {
  if (!known) return { box: 0, due: now }
  const next = Math.min(Math.max(box, 0) + 1, BOX_DAYS.length - 1)
  return { box: next, due: now + BOX_DAYS[next] * day }
}

/** How a word is filed: lower case, straight apostrophes, single spaces. */
export const wordKey = (word: string) => word.toLowerCase().replace(/[’‘]/g, "'").replace(/\s+/g, ' ').trim()

function fnv(bytes: Uint8Array, hash: number) {
  for (const byte of bytes) hash = Math.imul(hash ^ byte, 0x01000193)
  return (hash >>> 0).toString(16).padStart(8, '0')
}

/** The word's id within its book: the same on every device. */
export function wordId(word: string) {
  const bytes = new TextEncoder().encode(wordKey(word))
  return fnv(bytes, 0x811c9dc5) + fnv(bytes, 0x9e3779b9)
}

export const CSV_HEADER = '#separator:Comma\n#html:false\n#columns:Word,Meaning,Sentence,Book\n'

/** A CSV cell, kept from being read as a formula by a spreadsheet. */
export function csvField(text: string) {
  const safe = /^[=+\-@\t]/.test(text) ? `'${text}` : text
  return /[",\r\n]/.test(safe) ? `"${safe.replaceAll('"', '""')}"` : safe
}

export const csvRow = (word: string, meaning: string, sentence: string, book: string) =>
  [word, meaning, sentence, book].map(csvField).join(',')

export const wordsCsv = (words: KeptWord[]) => CSV_HEADER +
  words.map(({ value: v, bookTitle }) => csvRow(v.word, v.meaning, v.sentence, bookTitle) + '\n').join('')

const keepKey = 'monterrey.words.keep'
const keepChanged = 'monterrey:keep-words'
let keeping: boolean | undefined

/** Whether looked-up words are kept: off until the reader turns it on. */
export function keepsWords() {
  try { return keeping ?? localStorage.getItem(keepKey) === '1' }
  catch { return keeping ?? false }
}

export function setKeepsWords(on: boolean) {
  keeping = on
  try { localStorage.setItem(keepKey, on ? '1' : '0'); keeping = undefined }
  catch { /* Kept for this session only. */ }
  dispatchEvent(new Event(keepChanged))
}

export function useKeepsWords() {
  const [on, setOn] = useState(keepsWords)
  useEffect(() => {
    const load = () => setOn(keepsWords())
    addEventListener(keepChanged, load)
    addEventListener('storage', load)
    return () => { removeEventListener(keepChanged, load); removeEventListener('storage', load) }
  }, [])
  return on
}

export const listWords = () => api<{ words: KeptWord[] }>('GET', '/api/words').then(({ words }) => words)

const save = (bookId: string, id: string, value: object) =>
  api('PUT', `${bookPath(bookId)}/words/${encodeURIComponent(id)}`, { ...value, updatedAt: Date.now() })

export type FoundWord = { term: string; meaning?: string; sentence?: string; language?: string }

/** Keeps a word once for its book: a card being learnt isn't started again. */
export async function keepWord(bookId: string, found: FoundWord) {
  const id = wordId(found.term)
  const old = (await listWords()).find((w) => w.bookId === bookId && w.id === id)
  if (old && (old.value.meaning || !found.meaning)) return
  const now = Date.now()
  await save(bookId, id, {
    box: 0, due: now, createdAt: now, ...old?.value,
    word: found.term, meaning: (found.meaning ?? '').slice(0, 4000), sentence: old?.value.sentence || found.sentence || '',
    language: found.language ?? '',
  })
}

export const updateWord = (word: KeptWord, change: Partial<KeptWord['value']>) =>
  save(word.bookId, word.id, { ...word.value, ...change })
export const forgetWord = (bookId: string, id: string) => save(bookId, id, { deleted: true })
