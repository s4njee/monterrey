import { useState } from 'react'

// Cover width in px. Keep the original shelf key and defaults.
export const coverMin = 90
export const coverMax = 280
const key = 'monterrey.coverWidth'

export function useCoverWidth() {
  const [width, setWidth] = useState(() => {
    try {
      const saved = Number(localStorage.getItem(key))
      if (saved >= coverMin && saved <= coverMax) return saved
    } catch { /* storage may be blocked */ }
    return window.innerWidth <= 600 ? 100 : 150
  })
  return [width, (next: number) => {
    setWidth(next)
    try { localStorage.setItem(key, String(next)) } catch { /* optional */ }
  }] as const
}
