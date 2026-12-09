import type { KeyboardEvent } from 'react'

/** Keyboard behavior for the reader's visual radio buttons. Only the checked
 * option is a Tab stop. Arrows move focus and immediately choose an option. */
export function radioKeys(event: KeyboardEvent<HTMLElement>) {
  if (event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return
  const { currentTarget: group, key } = event
  const options = Array.from(group.querySelectorAll<HTMLButtonElement>('button[role=radio]:not(:disabled)'))
  const current = options.indexOf(event.target as HTMLButtonElement)
  if (current < 0) return
  const rtl = getComputedStyle(group).direction === 'rtl' ? -1 : 1
  const shift = key === 'ArrowLeft' ? -rtl : key === 'ArrowRight' ? rtl : key === 'ArrowUp' ? -1 : key === 'ArrowDown' ? 1 : 0
  const next = shift ? (current + shift + options.length) % options.length : key === 'Home' ? 0 : key === 'End' ? options.length - 1 : -1
  if (next < 0) return
  event.preventDefault()
  options[next].focus()
  options[next].click()
}
