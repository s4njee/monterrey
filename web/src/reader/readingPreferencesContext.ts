import { createContext, useContext } from 'react'
import type { useReadingSettings } from './readingSettings'

export const ReadingPreferences = createContext<ReturnType<typeof useReadingSettings> | null>(null)

export function useReadingPreferences() {
  const preferences = useContext(ReadingPreferences)
  if (!preferences) throw new Error('Reading preferences require a provider')
  return preferences
}
