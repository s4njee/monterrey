import { useSyncExternalStore } from 'react'
import { keepSetting } from '../deviceSetting'
import { desktop } from '../platform'
import { applyTypeChange, parsePresentation, type PresentationStore, type ReadingPreset, type TypeChange } from './typography'

const key = 'monterrey.desktop-reading.v1'
const change = 'monterrey:desktop-reading'
const empty = parsePresentation(null)
const getStored = () => {
  try { return desktop ? localStorage.getItem(key) : null } catch { return null }
}
let raw = getStored()
let snapshot = parsePresentation(raw)

function get() {
  const next = getStored()
  if (next !== raw) {
    raw = next
    snapshot = parsePresentation(raw)
  }
  return snapshot
}

function subscribe(listener: () => void) {
  const storage = (event: StorageEvent) => {
    if (event.key === key || event.key === null) listener()
  }
  window.addEventListener(change, listener)
  window.addEventListener('storage', storage)
  return () => {
    window.removeEventListener(change, listener)
    window.removeEventListener('storage', storage)
  }
}

function commit(update: (state: PresentationStore) => PresentationStore) {
  if (!desktop) return
  const next = update(get())
  const json = JSON.stringify({ version: 1, ...next })
  // A failed save leaves the original persisted data intact. The current window can
  // still use preferences even when the profile cannot write webview storage.
  if (keepSetting(key, json)) raw = json
  snapshot = next
  window.dispatchEvent(new Event(change))
}

export function changePresentation(book: string | undefined, patch: TypeChange) {
  commit((state) => {
    if (!book) return { ...state, defaults: applyTypeChange(state.defaults, patch) }
    const books = { ...state.books }
    const next = applyTypeChange(books[book] ?? {}, patch)
    if (Object.keys(next).length) books[book] = next
    else delete books[book]
    return { ...state, books }
  })
}

export function resetPresentation(book?: string) {
  commit((state) => {
    if (!book) return { ...state, defaults: {} }
    const books = { ...state.books }
    delete books[book]
    return { ...state, books }
  })
}

export function saveReadingPreset(preset: ReadingPreset) {
  commit((state) => {
    const existing = state.presets.some((p) => p.id === preset.id)
    if (!existing && state.presets.length >= 48) return state
    return { ...state, presets: existing ? state.presets.map((p) => p.id === preset.id ? preset : p) : [...state.presets, preset] }
  })
}

export function removeReadingPreset(id: string) {
  commit((state) => ({ ...state, presets: state.presets.filter((p) => p.id !== id) }))
}

export function usePresentation() {
  return useSyncExternalStore(subscribe, desktop ? get : () => empty, () => empty)
}
