// What the reader calls the highlight colours (B7.3), such as "Definition". They're kept in the
// account, so every client shows them.
import { useEffect, useState } from 'react'
import { highlightNames, saveHighlightNames } from '../personal'

export const highlightColors: Record<string, string> = { paper: 'Paper', rose: 'Rose', sage: 'Sage', lavender: 'Lavender' }

const changed = 'monterrey:color-names'
let kept: Record<string, string> = {}

/** The names given, without the colours that kept their own; an account from before them has none. */
export function useColorNames() {
  const [given, setGiven] = useState(kept)
  useEffect(() => {
    const controller = new AbortController()
    const show = () => setGiven(kept)
    addEventListener(changed, show)
    void highlightNames(controller.signal).then((names) => {
      kept = names
      dispatchEvent(new Event(changed))
    }).catch(() => { /* The colours' own names do. */ })
    return () => {
      controller.abort()
      removeEventListener(changed, show)
    }
  }, [])
  return { given, names: { ...highlightColors, ...given } as Record<string, string> }
}

export async function nameColors(names: Record<string, string>) {
  const given = Object.fromEntries(Object.entries(names).map(([color, name]) => [color, name.trim()])
    .filter(([color, name]) => name && name !== highlightColors[color]))
  await saveHighlightNames(given)
  kept = given
  dispatchEvent(new Event(changed))
}
