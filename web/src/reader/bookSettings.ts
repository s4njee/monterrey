// Reading settings of one book (backlog B3.6), over the reader's own. Cached in this browser and
// kept on the server as an item of kind "reading" named after the book, the newest edit winning.
// Mirrors the book settings of app/lib/data/session.dart. Monterrey Desktop has its own, which
// also hold what only that computer knows (usePresentation).
import { useCallback, useEffect, useState } from 'react'
import { api } from '../api'
import { keepSetting } from '../deviceSetting'
import { desktop } from '../platform'
import { inEffect, sanitize, type ChosenSettings, type ReadingSettings } from './readingSettings'

/** `settings` is missing when the book has none of its own, and empty when it has but none were changed. */
type Own = { settings?: ChosenSettings; updatedAt: number; dirty: boolean }
type Item = { id: string; updatedAt: number; value: Record<string, unknown> }

const none: Own = { updatedAt: 0, dirty: false }
const storageKey = (user: number, book: string) => `monterrey.reading.${user}.book.${book}`
/** Settings the book keeps: the schedule stays with the reader's own. */
const forBook = (raw: Record<string, unknown>): ChosenSettings => sanitize({ ...raw, themeSchedule: undefined })

function load(key: string): Own {
  try {
    const own = JSON.parse(localStorage.getItem(key) ?? 'null') as Own | null
    if (own) return { settings: own.settings && forBook(own.settings), updatedAt: own.updatedAt || 0, dirty: !!own.dirty }
  } catch { /* storage may be blocked */ }
  return none
}

/** Nothing is kept for a book without settings, once the server knows. */
const store = (key: string, own: Own) => keepSetting(key, own.settings || own.dirty ? JSON.stringify(own) : null)
const newest = (key: string, shown: Own) => {
  const saved = load(key)
  return saved.updatedAt > shown.updatedAt ? saved : shown
}

export function useBookSettings(user: number, book: string) {
  const key = storageKey(user, book)
  const [own, setOwn] = useState(() => desktop ? none : load(key))

  const exchange = useCallback(async (current: Own, signal?: AbortSignal) => {
    // Pages streamed from another catalog have ids the server doesn't know.
    if (!/^[A-Za-z0-9_-]{1,80}$/.test(book)) return
    try {
      const remote = current.dirty
        ? await api<Item>('PUT', `/api/me/items/reading/${book}`,
          { value: current.settings, deleted: !current.settings, updatedAt: current.updatedAt }, { signal })
        : (await api<Item[]>('GET', `/api/me/items?kind=reading&deleted=1&id=${book}`, undefined, { signal }))[0]
      if (!remote) return
      setOwn((shown) => {
        const now = newest(key, shown)
        // A change made since is sent on its own; an older one is behind it.
        if (current.dirty ? now.updatedAt !== current.updatedAt : remote.updatedAt <= now.updatedAt) return now
        const next = { settings: remote.value.deleted ? undefined : forBook(remote.value), updatedAt: remote.updatedAt, dirty: false }
        store(key, next)
        return next
      })
    } catch { /* offline: kept for the next exchange */ }
  }, [book, key])

  useEffect(() => {
    if (desktop) return
    const controller = new AbortController()
    const sync = () => { if (!document.hidden) void exchange(load(key), controller.signal) }
    const other = (event: StorageEvent) => { if (event.key === key) setOwn((shown) => newest(key, shown)) }
    sync()
    addEventListener('focus', sync)
    addEventListener('storage', other)
    document.addEventListener('visibilitychange', sync)
    return () => {
      controller.abort()
      removeEventListener('focus', sync)
      removeEventListener('storage', other)
      document.removeEventListener('visibilitychange', sync)
    }
  }, [exchange, key])

  const save = useCallback((change: (settings: ChosenSettings) => ChosenSettings | undefined) => {
    const current = newest(key, own)
    const settings = change(current.settings ?? {})
    const next = { settings: settings && forBook(settings), updatedAt: Math.max(Date.now(), current.updatedAt + 1), dirty: true }
    store(key, next)
    setOwn(next)
    void exchange(next)
  }, [exchange, key, own])

  return {
    /** The book's own settings, or undefined when it follows the reader's. */
    own: own.settings,
    /** Changes some; one set to undefined follows the reader's again. */
    update: useCallback((change: ChosenSettings) => save((settings) => ({ ...settings, ...change })), [save]),
    /** Starts settings for this book, or with false goes back to the reader's. */
    keep: useCallback((on: boolean) => save((settings) => on ? settings : undefined), [save]),
    /** Back to the reader's settings, still for this book only. */
    reset: useCallback(() => save(() => ({})), [save]),
  }
}

/** The settings a book is read with now: its own page colour and warmth come before a schedule's. */
export function bookInEffect(settings: ReadingSettings, own: ChosenSettings | undefined, now: Date): ReadingSettings {
  return { ...inEffect(settings, now), ...own }
}
