import type { KeyboardEvent } from 'react'
import { afterEach, expect, it, vi } from 'vitest'
import { passageKeys } from './passageKeys'

function area(value: string, offset = 0, direction: 'ltr' | 'rtl' = 'ltr') {
  const input = {
    value,
    selectionStart: offset,
    selectionEnd: offset,
    selectionDirection: 'none',
    setSelectionRange(start: number, end: number, selection = 'none') {
      Object.assign(this, { selectionStart: start, selectionEnd: end, selectionDirection: selection })
    },
  }
  vi.stubGlobal('getComputedStyle', () => ({ direction }))
  return {
    key(key: string, modifiers: Record<string, boolean> = {}) {
      return passageKeys({ key, currentTarget: input, preventDefault: () => {}, ...modifiers } as unknown as KeyboardEvent<HTMLTextAreaElement>)
    },
    selected: () => value.slice(input.selectionStart, input.selectionEnd),
  }
}

afterEach(() => vi.unstubAllGlobals())

it('selects a heading without selecting the next paragraph', () => {
  const text = area('Chapter 2\nA paragraph', 17)
  text.key('Home', { ctrlKey: true })
  text.key('End', { shiftKey: true })
  expect(text.selected()).toBe('Chapter 2')
  expect(text.key('c', { ctrlKey: true })).toBe(false)
})

it('does not split emoji or combining letters when extending or shrinking the selection', () => {
  const text = area('e\u0301👋🏽')
  text.key('ArrowRight', { shiftKey: true })
  expect(text.selected()).toBe('e\u0301')
  text.key('ArrowRight', { shiftKey: true })
  expect(text.selected()).toBe('e\u0301👋🏽')
  text.key('ArrowLeft', { shiftKey: true })
  expect(text.selected()).toBe('e\u0301')
})

it('honours horizontal direction in a right-to-left passage', () => {
  const text = area('كتاب', 0, 'rtl')
  text.key('ArrowLeft', { shiftKey: true })
  expect(text.selected()).toBe('ك')
})
