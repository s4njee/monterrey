import { api } from './api'

/** Whether Monterrey Desktop searches inside books (B17.5), and how many it has read. */
export type TextState = { on: false } | {
  on: true; total: number; ready: number
  unread: { id: string; title: string; why: string }[]
}

const path = '/api/local/text'

export const textState = (signal?: AbortSignal) => api<TextState>('GET', path, undefined, { signal })

/** Turns it on. The core reads EPUBs by itself; PDFs are read by a window (desktopPdfIndex.ts). */
export async function startTextSearch() {
  const state = await api<TextState>('POST', path)
  dispatchEvent(new Event('monterrey:text-search'))
  return state
}
