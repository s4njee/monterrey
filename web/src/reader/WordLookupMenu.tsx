import { useEffect, useLayoutEffect, useRef } from 'react'
import type { LookupHit } from './wordLookup'
import styles from './reader.module.css'

export function WordLookupMenu({ hit, close, choose, quote, note, translate }: {
  hit: LookupHit; close: (restoreFocus: boolean) => void; choose: () => void; quote?: () => void; note?: () => void
  translate?: () => void
}) {
  const ref = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => {
    const menu = ref.current
    if (!menu) return
    const bounds = menu.getBoundingClientRect()
    menu.style.left = `${Math.max(4, Math.min(innerWidth - bounds.width - 4, hit.x))}px`
    menu.style.top = `${Math.max(4, Math.min(innerHeight - bounds.height - 4, hit.y))}px`
    menu.querySelector('button')?.focus({ preventScroll: true })
  }, [hit])
  useEffect(() => {
    const outside = (event: PointerEvent) => { if (!ref.current?.contains(event.target as Node)) close(false) }
    const moved = () => close(false)
    document.addEventListener('pointerdown', outside, true)
    window.addEventListener('blur', moved)
    window.addEventListener('resize', moved)
    document.addEventListener('scroll', moved, true)
    return () => {
      document.removeEventListener('pointerdown', outside, true)
      window.removeEventListener('blur', moved)
      window.removeEventListener('resize', moved)
      document.removeEventListener('scroll', moved, true)
    }
  }, [close])
  return <div ref={ref} className={styles.wordMenu} role="menu" aria-label="Word actions"
    onKeyDown={(event) => {
      if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); close(true) }
      if (event.key === 'Tab') close(false)
      if (['ArrowUp', 'ArrowDown', 'Home', 'End'].includes(event.key)) {
        event.preventDefault()
        const items = [...event.currentTarget.querySelectorAll('button')]
        const current = items.indexOf(document.activeElement as HTMLButtonElement)
        const index = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1
          : (current + items.length + (event.key === 'ArrowUp' ? -1 : 1)) % items.length
        items[index]?.focus()
      }
    }}>
    {quote && <button type="button" role="menuitem" className={styles.control} onClick={quote}>Quote</button>}
    {note && <button type="button" role="menuitem" className={styles.control} onClick={note}>Add note</button>}
    {hit.term && <button type="button" role="menuitem" className={styles.control} onClick={choose}>Look up “{hit.term}”</button>}
    {translate && <button type="button" role="menuitem" className={styles.control} onClick={translate}>Translate</button>}
  </div>
}
