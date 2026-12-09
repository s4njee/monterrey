import { useEffect, useState } from 'react'
import { desktop } from '../platform'
import { sanitize, type PageTheme } from './readingSettings'

/** A desktop override changes only page colour, never the profile defaults. */
export function usePageThemeOverride(bookId: string) {
  const key = `monterrey.page-theme.${bookId}`
  const load = () => {
    if (!desktop) return
    try { return sanitize({ pageTheme: localStorage.getItem(key) }).pageTheme } catch { return undefined }
  }
  const [override, setOverride] = useState(load)
  useEffect(() => {
    if (!desktop) return
    const sync = (event: StorageEvent) => {
      if (event.key === key || event.key === null) {
        setOverride(sanitize({ pageTheme: event.key === null ? null : event.newValue }).pageTheme)
      }
    }
    window.addEventListener('storage', sync)
    return () => window.removeEventListener('storage', sync)
  }, [key])

  return {
    override,
    choose: (theme?: PageTheme) => {
      if (!desktop) return
      try {
        if (theme) localStorage.setItem(key, theme)
        else localStorage.removeItem(key)
      } catch { /* keep this book's choice in the current reader */ }
      setOverride(theme)
    },
  }
}
