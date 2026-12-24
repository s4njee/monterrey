// Settings kept in this browser, or on this computer in Monterrey Desktop. Every open window shows
// a change, windows changing different settings keep both, and a save that fails is said (B17.4).
import { useSyncExternalStore } from 'react'

export const settingSaved = 'monterrey:setting-saved'
const unsaved = new Set<string>()

/** Saves one setting (null removes it). One that can't be saved lasts until the window closes. */
export function keepSetting(key: string, value: string | null) {
  let kept = true
  try {
    if (value === null) localStorage.removeItem(key)
    else localStorage.setItem(key, value)
    unsaved.delete(key)
  } catch {
    kept = false
    unsaved.add(key)
  }
  // Not at once: settings can be saved while React is drawing.
  queueMicrotask(() => window.dispatchEvent(new Event(settingSaved)))
  return kept
}

function onSaved(listener: () => void) {
  window.addEventListener(settingSaved, listener)
  return () => window.removeEventListener(settingSaved, listener)
}

/** Whether a change made in this window is still only in this window. */
export const useUnsavedSettings = () => useSyncExternalStore(onSaved, () => unsaved.size > 0)

/** A setting under a key of its own. `parse` reads what was saved, or null for nothing. */
export function deviceSetting<T>(key: string, parse: (saved: string | null) => T, format: (value: T) => string) {
  const read = () => { try { return localStorage.getItem(key) } catch { return null } }
  let raw = read()
  let value = parse(raw)
  const listeners = new Set<() => void>()

  /** What's in effect: the newest saved value, whichever window saved it. */
  function get() {
    const now = read()
    if (now !== raw) {
      raw = now
      value = parse(raw)
    }
    return value
  }
  function set(change: (current: T) => T) {
    const next = change(get())
    const text = format(next)
    if (keepSetting(key, text)) raw = text
    value = next
    for (const listener of listeners) listener()
  }
  function subscribe(listener: () => void) {
    const other = (event: StorageEvent) => { if (event.key === key || event.key === null) listener() }
    listeners.add(listener)
    window.addEventListener('storage', other)
    return () => {
      listeners.delete(listener)
      window.removeEventListener('storage', other)
    }
  }
  return { get, set, use: () => useSyncExternalStore(subscribe, get) }
}

/** `saved` as an object of settings, or an empty one. */
export function savedObject(saved: string | null): Record<string, unknown> {
  try {
    const value: unknown = JSON.parse(saved ?? '{}')
    return value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {}
  } catch { return {} }
}
