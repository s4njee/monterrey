import { useCallback, useRef, useState } from 'react'
import { desktop, openWiktionary } from '../platform'
import { acceptedLookupNotice, acceptLookupNotice, lookupTerm, wiktionaryEdition, wiktionaryUrl } from './lookup'
import { ReaderDialog } from './ReaderDialog'
import { WordLookupMenu } from './WordLookupMenu'
import { selectedRangeAt, wordLookupHit, type LookupHit } from './wordLookup'
import styles from './reader.module.css'

type Lookup = { term: string; language?: string; focus?: HTMLElement }
type SelectionActions = { quote?: () => void; note?: () => void }

export function useWordLookup(language?: string) {
  const [menu, setMenu] = useState<LookupHit & SelectionActions>()
  const [prompt, setPrompt] = useState<Lookup>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const running = useRef(false)
  const dismiss = useCallback(() => setMenu(undefined), [])
  const restore = (target?: HTMLElement) => requestAnimationFrame(() => {
    if (target?.isConnected) target.focus({ preventScroll: true })
  })
  const launch = async (hit: Lookup) => {
    if (running.current) return
    running.current = true
    setBusy(true)
    setError('')
    try {
      await openWiktionary(hit.term, wiktionaryEdition(hit.language))
      setPrompt(undefined)
      restore(hit.focus)
    } catch (cause) {
      setPrompt(hit)
      setError((cause as Error).message)
    } finally {
      running.current = false
      setBusy(false)
    }
  }
  const open = (hit: Lookup, confirm = false) => {
    dismiss()
    setError('')
    if (!desktop) window.open(wiktionaryUrl(hit.term, hit.language), '_blank', 'noopener')
    else if (confirm || !acceptedLookupNotice()) setPrompt(hit)
    else void launch(hit)
  }
  const lookup = (text: string) => {
    const term = lookupTerm(text)
    if (term) open({ term, language, focus: document.activeElement as HTMLElement | undefined })
  }
  const context = (event: MouseEvent, root: Element, prepare?: (range: Range) => SelectionActions | undefined) => {
    if (event.shiftKey || prompt || running.current) return
    const selection = prepare && selectedRangeAt(event, root)
    const actions = selection ? prepare?.(selection.range) : undefined
    const hit = wordLookupHit(event, root, language) ?? (actions && selection ? { ...selection.hit, term: '' } : undefined)
    if (!hit) { dismiss(); return }
    event.preventDefault()
    event.stopPropagation()
    setMenu({ ...hit, ...actions })
  }
  const double = (event: MouseEvent, root: Element) => {
    if (event.button !== 0 || event.shiftKey || event.ctrlKey || event.metaKey || event.altKey || prompt || running.current) return
    const hit = wordLookupHit(event, root, language)
    if (!hit) return
    // A double-click commonly selects a word. Show the lookup without sending
    // it to an external service until the user chooses Open browser.
    open(hit, true)
  }
  const closePrompt = () => {
    if (running.current) return
    const focus = prompt?.focus
    setPrompt(undefined)
    restore(focus)
  }
  return {
    context, double, dismiss, lookup, busy,
    overlay: <>
      {menu && <WordLookupMenu hit={menu} close={(focus) => { dismiss(); if (focus) restore(menu.focus) }}
        quote={menu.quote && (() => { dismiss(); menu.quote?.(); restore(menu.focus) })}
        note={menu.note && (() => { dismiss(); menu.note?.() })}
        choose={() => open(menu)} />}
      {prompt && <ReaderDialog title="Look up in Wiktionary" close={closePrompt} initialFocus="[data-cancel]">
        <p>Look up <strong>{prompt.term}</strong> in your default browser? Only this text is sent to Wiktionary.</p>
        {error && <p role="alert">{error}</p>}
        <div className={styles.noticeActions}>
          <button className={styles.control} type="button" data-cancel disabled={busy} onClick={closePrompt}>Cancel</button>
          <button className={styles.control} type="button" disabled={busy} onClick={() => {
            acceptLookupNotice()
            void launch(prompt)
          }}>{busy ? 'Opening…' : 'Open browser'}</button>
        </div>
      </ReaderDialog>}
    </>,
  }
}
