import { useState } from 'react'
import type { ReadingLocator } from '../api'
import type { NoteRecord } from './notes'
import { placeOf, samePassage } from './quotes'
import { draftOf, newDraft, type HighlightsState } from './useHighlights'

/** The desktop's list of quotes: every highlight in the book, newest first. */
export function useQuotes(highlights: HighlightsState) {
  // When the last one was saved, so the sidebar shows it.
  const [saved, setSaved] = useState(0)
  const [removing, setRemoving] = useState<string>()
  const items = highlights.loaded ? [...highlights.live].sort((a, b) => b.updatedAt - a.updatedAt) : undefined

  async function add(locator: ReadingLocator) {
    const words = locator.text?.highlight
    if (!words?.trim()) return false
    const again = highlights.live.some((record) => samePassage(placeOf(record), locator))
    const done = again || await highlights.save(newDraft(locator, words))
    if (done) setSaved((previous) => Math.max(Date.now(), previous + 1))
    return done
  }

  async function remove(record: NoteRecord) {
    if (removing) return
    setRemoving(record.id)
    await highlights.save(draftOf(record), true)
    setRemoving(undefined)
  }

  return { items, error: highlights.error, saved, removing, add, remove }
}
