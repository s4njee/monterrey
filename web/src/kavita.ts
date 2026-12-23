// Moving from Kavita (B11.7): what the server says it would bring, and in words.
import { api } from './api'
import { sendBytes, startUpload, type OnUpload } from './uploadParts'

/** Where one of Kavita's readers goes: someone here, a new reader, or nowhere. */
export type MoveTo = { user?: number; create?: string; skip?: boolean }

export type MoveCounts = { places: number; finished: number; want: number; ratings: number; notes: number; collections: number; lists: number }

export type MovedReader = {
  id: number
  name: string
  admin: boolean
  to: MoveTo
  adds: MoveCounts
  notHere: number
  notice?: string
  problem?: string
  invite?: string
}

export type Move = {
  readers: MovedReader[]; files: number; matched: number; missing: string[]; written: boolean
  /** Files in another series here than in Kavita: how many, and the first of them. */
  differ: number; differences: { path: string; kavita: string; here: string }[]
}

/** Sends the database, and returns the upload to move from. */
export async function sendKavita(file: File, onProgress: OnUpload, signal?: AbortSignal) {
  const upload = await startUpload(file, undefined, signal)
  try {
    await sendBytes(upload, file, onProgress, signal)
  } catch (error) {
    void forgetKavita(upload.id)
    throw error
  }
  return upload.id
}

/** The database holds everyone's email address, so it isn't left on the server. */
export const forgetKavita = (upload: string) => api('DELETE', `/api/admin/uploads/${upload}`).catch(() => {})

export const moveKavita = (upload: string, readers: Record<string, MoveTo>, write = false, signal?: AbortSignal) =>
  api<Move>('POST', '/api/admin/kavita', { upload, readers, write }, { signal })

/** The choices to send: only what the admin settled, or what the server suggested. */
export const choicesOf = (move: Move): Record<string, MoveTo> => Object.fromEntries(move.readers.map((r) => [r.id, r.to]))

const count = (n: number, one: string, many = `${one}s`) => (n ? [`${n.toLocaleString()} ${n === 1 ? one : many}`] : [])

/** "12 places (3 finished), 2 ratings", or that there is nothing new. */
export function addsText(a: MoveCounts) {
  const parts = [
    ...count(a.places, 'place').map((s) => (a.finished ? `${s} (${a.finished.toLocaleString()} finished)` : s)),
    ...count(a.want, 'book to read', 'books to read'),
    ...count(a.ratings, 'rating'),
    ...count(a.notes, 'note'),
    ...count(a.collections, 'book in collections', 'books in collections'),
    ...count(a.lists, 'reading list'),
  ]
  return parts.join(', ') || 'Nothing new'
}

/** Whether every reader who isn't left out can be moved, and someone is. */
export const canMove = (move: Move) => move.readers.some((r) => !r.to.skip) && move.readers.every((r) => r.to.skip || !r.problem)
