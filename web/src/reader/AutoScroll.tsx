// Scrolls a book by itself (backlog B3.11), with its speed and pause on the page.
import { useEffect, useEffectEvent, useState } from 'react'
import { scrollSpeed, setReadingAids, speeds, useReadingAids } from './readingAids'
import styles from './reader.module.css'

const endWait = 1500 // to read the last lines of a chapter

export function AutoScroll({ target, next }: {
  /** What scrolls now. */
  target: () => Element | null | undefined
  /** Goes on after the end of a chapter. */
  next?: () => void
}) {
  const { speed } = useReadingAids()
  const [playing, setPlaying] = useState(false)
  const now = useEffectEvent(target)
  const pace = useEffectEvent(() => scrollSpeed(speed))
  const onward = useEffectEvent(() => next ? next() : setPlaying(false))

  useEffect(() => {
    if (!playing) return
    let frame = 0, last = 0, place = 0, ended = 0
    let scrolled: Element | null | undefined
    function step(time: number) {
      frame = requestAnimationFrame(step)
      const passed = Math.min(100, time - last)
      last = time
      const element = now()
      if (!element || document.querySelector('dialog[open]')) return
      // The reader scrolled too, or another chapter came: go on from there.
      if (element !== scrolled || Math.abs(element.scrollTop - place) > 2) {
        if (element !== scrolled) ended = 0
        scrolled = element
        place = element.scrollTop
      }
      if (element.scrollTop + element.clientHeight >= element.scrollHeight - 2) {
        ended ||= time
        if (time - ended > endWait) {
          // Once: at the end of the book nothing else comes.
          if (ended !== Infinity) onward()
          ended = Infinity
        }
        return
      }
      ended = 0
      place += pace() * passed / 1000
      element.scrollTop = place
    }
    frame = requestAnimationFrame((time) => { last = time; frame = requestAnimationFrame(step) })
    return () => cancelAnimationFrame(frame)
  }, [playing])

  const toggle = useEffectEvent((event: KeyboardEvent) => {
    if (event.key !== ' ' || event.shiftKey || event.ctrlKey || event.metaKey || event.altKey || event.defaultPrevented) return
    if (document.querySelector('dialog[open]')) return
    if ((event.target as Element | null)?.closest?.('button, a, summary, input, textarea, select, [contenteditable]')) return
    event.preventDefault()
    event.stopPropagation()
    setPlaying((on) => !on)
  })
  useEffect(() => {
    // The reader's own keys come through here from its frames as well (see ReaderShell).
    const key = (event: Event) => toggle((event as CustomEvent<KeyboardEvent>).detail)
    window.addEventListener('monterrey:reader-space', key)
    return () => window.removeEventListener('monterrey:reader-space', key)
  }, [])

  const change = (step: number) => setReadingAids({ speed: Math.min(speeds, Math.max(1, speed + step)) })
  return <div className={styles.autoScroll} role="group" aria-label="Automatic scrolling">
    <button type="button" aria-label={playing ? 'Pause' : 'Scroll'} title={`${playing ? 'Pause' : 'Scroll'} (Space)`}
      onClick={() => setPlaying(!playing)}>
      <svg width="16" height="16" viewBox="0 0 16 16" aria-hidden="true">
        <path d={playing ? 'M4 2h3v12H4zM9 2h3v12H9z' : 'M4 2l10 6-10 6z'} fill="currentColor" />
      </svg>
    </button>
    <button type="button" aria-label="Slower" disabled={speed === 1} onClick={() => change(-1)}>−</button>
    <span aria-live="polite"><span className="visually-hidden">Speed </span>{speed}</span>
    <button type="button" aria-label="Faster" disabled={speed === speeds} onClick={() => change(1)}>+</button>
  </div>
}
