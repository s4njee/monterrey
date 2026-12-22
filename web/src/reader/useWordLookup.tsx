import { useCallback, useRef, useState } from 'react'
import { desktop, openTranslation, openWiktionary, systemDictionary } from '../platform'
import { keepsWords, keepWord } from '../words'
import { useDictionaries } from './dictionaries'
import { acceptedLookupNotice, acceptLookupNotice, lookupTerm, wiktionaryEdition, wiktionaryUrl } from './lookup'
import { ReaderDialog } from './ReaderDialog'
import { chooseService, chosenService, translateText, translateTo, translateUrl, type TranslateService } from './translate'
import { TranslateDialog } from './TranslateDialog'
import { WordLookupMenu } from './WordLookupMenu'
import { WordPanel, type WordHit } from './WordPanel'
import { selectedRangeAt, wordLookupHit, type LookupHit } from './wordLookup'
import styles from './reader.module.css'

type Lookup = WordHit & { focus?: HTMLElement }
type SelectionActions = { quote?: () => void; note?: () => void }
type MenuHit = LookupHit & SelectionActions & { selected?: string }

const elsewhere = systemDictionary ?? 'Wiktionary'

/** Looking words up and translating (B4.6): in the installed dictionaries, else
 *  the system's dictionary on macOS or Wiktionary. [bookId] is where words are kept (B4.7). */
export function useWordLookup(language?: string, bookId?: string) {
  const dictionaries = useDictionaries()
  const [menu, setMenu] = useState<MenuHit>()
  const [panel, setPanel] = useState<Lookup>()
  const [prompt, setPrompt] = useState<Lookup>()
  const [translating, setTranslating] = useState<{ text: string; focus?: HTMLElement }>()
  const [error, setError] = useState('')
  const [busy, setBusy] = useState(false)
  const running = useRef(false)
  const dismiss = useCallback(() => setMenu(undefined), [])
  const restore = (target?: HTMLElement) => requestAnimationFrame(() => {
    if (target?.isConnected) target.focus({ preventScroll: true })
  })
  const keep = (hit: Lookup) => {
    // Best effort: a word that can't be kept shouldn't stop the look-up. The
    // panel, which can say so, keeps its own.
    if (bookId && keepsWords()) void keepWord(bookId, hit).catch(() => {})
  }
  /** Runs one request to the desktop shell at a time; false when it failed. */
  const run = async (request: () => Promise<unknown>) => {
    if (running.current) return false
    running.current = true
    setBusy(true)
    setError('')
    try {
      await request()
      return true
    } catch (cause) {
      setError((cause as Error).message)
      return false
    } finally {
      running.current = false
      setBusy(false)
    }
  }
  const launch = async (hit: Lookup) => {
    if (running.current) return
    if (await run(() => openWiktionary(hit.term, wiktionaryEdition(hit.language)))) {
      keep(hit)
      setPrompt(undefined)
      restore(hit.focus)
    } else setPrompt(hit)
  }
  /** Outside Monterrey: macOS's Dictionary app, or Wiktionary in the browser. */
  const openElsewhere = (hit: Lookup, confirm = false) => {
    setError('')
    if (!desktop) {
      window.open(wiktionaryUrl(hit.term, hit.language), '_blank', 'noopener')
      keep(hit)
    } else if (confirm || (!systemDictionary && !acceptedLookupNotice())) setPrompt(hit)
    else void launch(hit)
  }
  const open = (hit: Lookup, confirm = false) => {
    dismiss()
    if (dictionaries?.length) setPanel(hit)
    else openElsewhere(hit, confirm)
  }
  const lookup = (text: string, sentence?: string) => {
    const term = lookupTerm(text)
    if (term) open({ term, language, sentence, focus: document.activeElement as HTMLElement | undefined })
  }
  const send = async (service: TranslateService, text: string, focus?: HTMLElement) => {
    if (!desktop) {
      window.open(translateUrl(service, text, navigator.language)!, '_blank', 'noopener')
    } else if (!await run(() => openTranslation(service, translateText(text), translateTo(navigator.language)))) {
      setTranslating({ text, focus })
      return
    }
    chooseService(service)
    setTranslating(undefined)
    restore(focus)
  }
  const translate = (text: string, focus = document.activeElement as HTMLElement | undefined) => {
    dismiss()
    setError('')
    if (!translateText(text)) return
    const service = chosenService()
    if (service) void send(service, text, focus)
    else setTranslating({ text, focus })
  }
  const context = (event: MouseEvent, root: Element, prepare?: (range: Range) => SelectionActions | undefined) => {
    if (event.shiftKey || prompt || panel || translating || running.current) return
    const selection = prepare && selectedRangeAt(event, root)
    const actions = selection ? prepare?.(selection.range) : undefined
    const hit = wordLookupHit(event, root, language) ?? (actions && selection ? { ...selection.hit, term: '' } : undefined)
    if (!hit) { dismiss(); return }
    event.preventDefault()
    event.stopPropagation()
    setMenu({ ...hit, ...actions, selected: selection ? selection.range.toString() : hit.term })
  }
  const double = (event: MouseEvent, root: Element) => {
    if (event.button !== 0 || event.shiftKey || event.ctrlKey || event.metaKey || event.altKey ||
      prompt || panel || translating || running.current) return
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
    context, double, dismiss, lookup, translate, busy, elsewhere: dictionaries?.length ? undefined : elsewhere,
    overlay: <>
      {menu && <WordLookupMenu hit={menu} close={(focus) => { dismiss(); if (focus) restore(menu.focus) }}
        quote={menu.quote && (() => { dismiss(); menu.quote?.(); restore(menu.focus) })}
        note={menu.note && (() => { dismiss(); menu.note?.() })}
        translate={menu.selected?.trim() ? () => translate(menu.selected!, menu.focus) : undefined}
        choose={() => open(menu)} />}
      {panel && <WordPanel key={panel.term} hit={panel} bookId={bookId} elsewhere={elsewhere}
        openElsewhere={() => { setPanel(undefined); openElsewhere(panel) }}
        translate={() => { setPanel(undefined); translate(panel.term, panel.focus) }}
        close={() => { setPanel(undefined); restore(panel.focus) }} />}
      {translating && <TranslateDialog text={translating.text} error={error} busy={busy}
        open={(service) => { void send(service, translating.text, translating.focus) }}
        close={() => { setTranslating(undefined); restore(translating.focus) }} />}
      {prompt && (systemDictionary
        ? <ReaderDialog title={`Look up in ${systemDictionary}`} close={closePrompt} initialFocus="[data-cancel]">
          <p>Look up <strong>{prompt.term}</strong> in the {systemDictionary} app?</p>
          {error && <p role="alert">{error}</p>}
          <div className={styles.noticeActions}>
            <button className={styles.control} type="button" data-cancel disabled={busy} onClick={closePrompt}>Cancel</button>
            <button className={styles.control} type="button" disabled={busy} onClick={() => { void launch(prompt) }}>
              {busy ? 'Opening…' : `Open ${systemDictionary}`}</button>
          </div>
        </ReaderDialog>
        : <ReaderDialog title="Look up in Wiktionary" close={closePrompt} initialFocus="[data-cancel]">
          <p>Look up <strong>{prompt.term}</strong> in your default browser? Only this text is sent to Wiktionary.</p>
          {error && <p role="alert">{error}</p>}
          <div className={styles.noticeActions}>
            <button className={styles.control} type="button" data-cancel disabled={busy} onClick={closePrompt}>Cancel</button>
            <button className={styles.control} type="button" disabled={busy} onClick={() => {
              acceptLookupNotice()
              void launch(prompt)
            }}>{busy ? 'Opening…' : 'Open browser'}</button>
          </div>
        </ReaderDialog>)}
    </>,
  }
}
