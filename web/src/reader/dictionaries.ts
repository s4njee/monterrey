// Installed dictionaries (backlog B4.6): an admin adds them to the server for
// everyone, and the desktop installs its own. Both answer the same requests.
import { useEffect, useState } from 'react'
import { api } from '../api'

export type Dictionary = { id: string; name: string; entries: number; size: number; createdAt: number }
export type LookupResult = { dictionary: string; entries: { word: string; text: string }[] }

let cached: Dictionary[] | undefined
const listeners = new Set<(list: Dictionary[]) => void>()

export function refreshDictionaries() {
  return api<{ dictionaries: Dictionary[] }>('GET', '/api/dictionaries').then(({ dictionaries }) => {
    cached = dictionaries
    listeners.forEach((listener) => listener(dictionaries))
    return dictionaries
  }).catch(() => cached ?? [])
}

/** The installed dictionaries; undefined until the list has loaded. */
export function useDictionaries() {
  const [list, setList] = useState(cached)
  useEffect(() => {
    listeners.add(setList)
    void refreshDictionaries()
    return () => { listeners.delete(setList) }
  }, [])
  return list
}

export const lookUp = (term: string, signal?: AbortSignal) =>
  api<{ results: LookupResult[] }>('GET', `/api/dictionaries/lookup?${new URLSearchParams({ term })}`, undefined, { signal })
    .then(({ results }) => results)

/** The first dictionary's text, to keep with a word. */
export const meaningOf = (results: LookupResult[]) => results[0]?.entries.map((entry) => entry.text).join('\n\n') ?? ''
