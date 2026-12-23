// E-ink screens (B12.7): black on pure white with nothing moving, and the whole page redrawn
// every few turns. Kept in this browser, since the reader's other screens are likely in colour.
import { useLayoutEffect, useSyncExternalStore } from 'react'

const key = 'monterrey.e-ink'
/** Page turns between two redraws; 0 is never. */
export const refreshChoices = [0, 1, 5, 10, 20]

export type EInk = { on: boolean; every: number }

export function parseEInk(saved: string | null): EInk {
  try {
    const value = JSON.parse(saved ?? '') as Partial<EInk> | null
    return { on: value?.on === true, every: refreshChoices.includes(value?.every as number) ? value!.every! : 5 }
  } catch {
    return { on: false, every: 5 }
  }
}

function load() {
  try { return parseEInk(localStorage.getItem(key)) } catch { return parseEInk(null) }
}

let current = load()
const listeners = new Set<() => void>()
function show(next: EInk) {
  current = next
  for (const listener of listeners) listener()
}

export const eInk = () => current
export function setEInk(change: Partial<EInk>) {
  const next = { ...current, ...change }
  try { localStorage.setItem(key, JSON.stringify(next)) } catch { /* until this page closes */ }
  show(next)
}

function subscribe(listener: () => void) {
  const other = (event: StorageEvent) => { if (event.key === key || event.key === null) show(load()) }
  listeners.add(listener)
  window.addEventListener('storage', other)
  return () => {
    listeners.delete(listener)
    window.removeEventListener('storage', other)
  }
}
export const useEInk = () => useSyncExternalStore(subscribe, eInk)

/** Turns the whole app black on white; styles/eInk.css has the colours. */
export function useEInkPage() {
  const { on } = useEInk()
  useLayoutEffect(() => {
    document.documentElement.toggleAttribute('data-e-ink', on)
  }, [on])
  return on
}

/** What a page theme becomes on an e-ink screen. */
export const eInkLook = { pageTheme: 'custom', pageColors: { bg: '#FFFFFF', ink: '#000000' }, warmth: 0, themeSchedule: undefined } as const
