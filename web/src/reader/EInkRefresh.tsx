// Redraws the whole screen every few page turns (B12.7). An e-ink screen keeps traces of
// earlier pages; all black, then all white, clears them.
import { useEffect, useRef, useState } from 'react'
import { useEInk } from '../eInk'
import styles from './reader.module.css'

/** Long enough for a slow screen to show each of the two. */
const step = 150

export function EInkRefresh({ page }: { page: number }) {
  const { on, every } = useEInk()
  const [colour, setColour] = useState<string>()
  const last = useRef({ page, turns: 0 })

  useEffect(() => {
    if (last.current.page === page) return
    last.current = { page, turns: last.current.turns + 1 }
    if (!on || every === 0 || last.current.turns < every) return
    last.current.turns = 0
    setColour('#000')
    const white = setTimeout(() => setColour('#fff'), step)
    const done = setTimeout(() => setColour(undefined), 2 * step)
    return () => {
      clearTimeout(white)
      clearTimeout(done)
      setColour(undefined)
    }
  }, [page, on, every])

  return colour ? <div className={styles.eInkRefresh} data-e-ink-refresh="" style={{ background: colour }} aria-hidden="true" /> : null
}
