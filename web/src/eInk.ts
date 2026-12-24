// E-ink screens (B12.7): black on pure white with nothing moving, and the whole page redrawn
// every few turns. Kept in this browser, since the reader's other screens are likely in colour.
import { useLayoutEffect } from 'react'
import { deviceSetting } from './deviceSetting'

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

const setting = deviceSetting(key, parseEInk, JSON.stringify)
export const eInk = setting.get
export const useEInk = setting.use
export const setEInk = (change: Partial<EInk>) => setting.set((current) => ({ ...current, ...change }))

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
