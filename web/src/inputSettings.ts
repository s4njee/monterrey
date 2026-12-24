// What the wheel and the arrow keys do where a book has pages to turn, and whether anything moves
// (B17.2). Kept on this device: a mouse and a trackpad want different things.
import { useLayoutEffect } from 'react'
import { deviceSetting, savedObject } from './deviceSetting'
import { useMedia } from './reader/useMedia'

export const wheelChoices = { turn: 'Turns the page', reverse: 'Turns the page the other way', off: 'Does nothing' } as const
export const arrowChoices = {
  sides: 'Left and right turn the page',
  all: 'All four turn the page',
  forward: 'Right and down always go forward',
  off: 'Don’t turn the page',
} as const
export const motionChoices = { system: 'Follow the system', reduced: 'Always reduce' } as const

export type InputSettings = {
  wheel: keyof typeof wheelChoices
  arrows: keyof typeof arrowChoices
  motion: keyof typeof motionChoices
}

const oneOf = <T extends object>(value: unknown, choices: T, fallback: keyof T) =>
  typeof value === 'string' && Object.hasOwn(choices, value) ? value as keyof T : fallback

export function parseInput(saved: string | null): InputSettings {
  const value = savedObject(saved)
  return {
    wheel: oneOf(value.wheel, wheelChoices, 'turn'),
    arrows: oneOf(value.arrows, arrowChoices, 'sides'),
    motion: oneOf(value.motion, motionChoices, 'system'),
  }
}

const setting = deviceSetting('monterrey.input', parseInput, JSON.stringify)
export const inputSettings = setting.get
export const useInputSettings = setting.use
export const setInputSettings = (change: Partial<InputSettings>) => setting.set((current) => ({ ...current, ...change }))

/** Pages an arrow key moves by, 0 for none, or undefined when the key isn't for turning pages. */
export function arrowStep(key: string, arrows: InputSettings['arrows'], rtl: boolean): number | undefined {
  const across = key === 'arrowright' ? 1 : key === 'arrowleft' ? -1 : 0
  const down = key === 'arrowdown' ? 1 : key === 'arrowup' ? -1 : 0
  if (!across && !down) return undefined
  if (arrows === 'off') return across ? 0 : undefined
  if (arrows === 'sides' && down) return undefined
  return down || (rtl && arrows !== 'forward' ? -across : across)
}

const query = '(prefers-reduced-motion: reduce)'
export const reducedMotion = () => setting.get().motion === 'reduced' || matchMedia(query).matches

/** Marks the page while motion is reduced by choice; index.css stops what moves. */
export function useReducedMotion() {
  const { motion } = useInputSettings()
  const system = useMedia(query)
  useLayoutEffect(() => {
    document.documentElement.toggleAttribute('data-reduce-motion', motion === 'reduced')
  }, [motion])
  return motion === 'reduced' || system
}
