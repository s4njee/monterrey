import type { KeyboardEvent } from 'react'

/** WebKit can ignore caret keys on a readonly field. Move its selection
 * explicitly without enabling edits or hijacking copy and other commands. */
export function passageKeys(event: KeyboardEvent<HTMLTextAreaElement>) {
  const input = event.currentTarget
  const text = input.value
  const key = event.key
  if (event.altKey || !['ArrowLeft', 'ArrowRight', 'Home', 'End'].includes(key)) return false
  const { selectionStart: start, selectionEnd: end, selectionDirection: direction } = input
  const extend = event.shiftKey
  const focus = direction === 'backward' ? start : end
  const anchor = direction === 'backward' ? end : start
  const whole = event.ctrlKey || event.metaKey
  let next: number
  if (key === 'Home') next = whole || focus === 0 ? 0 : text.lastIndexOf('\n', focus - 1) + 1
  else if (key === 'End') {
    const lineEnd = text.indexOf('\n', focus)
    next = whole || lineEnd < 0 ? text.length : lineEnd
  } else {
    if (whole) return false
    const left = (key === 'ArrowLeft') !== (getComputedStyle(input).direction === 'rtl')
    if (!extend && start !== end) next = left ? start : end
    else if (typeof Intl.Segmenter === 'function') {
      const graphemes = new Intl.Segmenter(undefined, { granularity: 'grapheme' }).segment(text)
      const character = graphemes.containing(left ? focus - 1 : focus)
      next = character ? character.index + (left ? 0 : character.segment.length) : left ? 0 : text.length
    } else {
      next = left ? Math.max(0, focus - 1) : Math.min(text.length, focus + 1)
      // Don't split a Unicode code point in older webviews.
      if (next > 0 && next < text.length && /[\uDC00-\uDFFF]/.test(text[next])) next += left ? -1 : 1
    }
  }
  event.preventDefault()
  if (extend) input.setSelectionRange(Math.min(anchor, next), Math.max(anchor, next), next < anchor ? 'backward' : 'forward')
  else input.setSelectionRange(next, next)
  return true
}
