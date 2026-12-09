import type { ReactNode } from 'react'
import { ReadingPreferences } from './readingPreferencesContext'
import { useReadingSettings } from './readingSettings'

export function ReadingPreferencesProvider({ user, children }: { user: number; children: ReactNode }) {
  const preferences = useReadingSettings(user)
  return <ReadingPreferences value={preferences}>{children}</ReadingPreferences>
}
