import { useEffect, useLayoutEffect, useState } from 'react'
import { useEInkPage } from './eInk'
import { useMedia } from './reader/useMedia'
import {
  appIsDark, checkedDraft, newPaletteId, PALETTE_LIMIT, PALETTES_KEY, paletteVariables, parsePalettes,
  readThemeChoice, THEME_KEY, type CustomTheme, type PaletteDraft, type ThemeChoice,
} from './theme'

function load() {
  try {
    const palettes = parsePalettes(localStorage.getItem(PALETTES_KEY))
    return { choice: readThemeChoice(localStorage.getItem(THEME_KEY), palettes), palettes }
  } catch {
    return { choice: 'system' as ThemeChoice, palettes: [] }
  }
}

export function useAppAppearance() {
  const [{ choice, palettes }, set] = useState(load)
  const systemDark = useMedia('(prefers-color-scheme: dark)')
  const moreContrast = useMedia('(prefers-contrast: more)')
  const active = palettes.find(({ id }) => id === choice)
  const eInk = useEInkPage()
  const dark = !eInk && appIsDark(choice, palettes, systemDark)
  useLayoutEffect(() => {
    const root = document.documentElement
    if (choice === 'system') delete root.dataset.theme
    else root.dataset.theme = active?.base ?? choice
    if (!active) return
    const variables = paletteVariables(active.colors, moreContrast)
    for (const [name, value] of Object.entries(variables)) root.style.setProperty(name, value)
    root.style.colorScheme = dark ? 'dark' : 'light'
    return () => {
      for (const name of Object.keys(variables)) root.style.removeProperty(name)
      root.style.removeProperty('color-scheme')
    }
  }, [choice, active, dark, moreContrast])

  useEffect(() => {
    const sync = (event: StorageEvent) => {
      if (event.key === THEME_KEY || event.key === PALETTES_KEY || event.key === null) set(load())
    }
    window.addEventListener('storage', sync)
    return () => window.removeEventListener('storage', sync)
  }, [])

  function choose(next: ThemeChoice) {
    try { localStorage.setItem(THEME_KEY, next) } catch { /* available in this window */ }
    set((current) => ({ ...current, choice: next }))
  }

  function save(draft: PaletteDraft, editing?: CustomTheme) {
    const data = checkedDraft(draft)
    const id = editing ?? newPaletteId()
    const latest = load().palettes
    if (!latest.some((p) => p.id === id) && latest.length >= PALETTE_LIMIT) {
      throw new Error('Delete an existing palette before adding another.')
    }
    const next = [...latest.filter((p) => p.id !== id), { ...data, id }]
    localStorage.setItem(PALETTES_KEY, JSON.stringify({ version: 1, palettes: next }))
    try { localStorage.setItem(THEME_KEY, id) } catch { /* available in this window */ }
    set({ choice: id, palettes: next })
  }

  function remove(id: CustomTheme) {
    const latest = load()
    const next = latest.palettes.filter((p) => p.id !== id)
    const nextChoice = latest.choice === id || choice === id ? 'paper' : latest.choice
    localStorage.setItem(PALETTES_KEY, JSON.stringify({ version: 1, palettes: next }))
    try { localStorage.setItem(THEME_KEY, nextChoice) } catch { /* stale custom IDs load as Paper */ }
    set({ choice: nextChoice, palettes: next })
  }

  return { choice, palettes, systemDark, moreContrast, dark, choose, save, remove }
}

export type AppAppearance = ReturnType<typeof useAppAppearance>
