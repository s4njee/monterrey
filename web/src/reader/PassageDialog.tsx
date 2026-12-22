import { useId, useRef, useState } from 'react'
import { lookupTerm } from './lookup'
import { passageKeys } from './passageKeys'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

export type PassageAction = 'highlight' | 'note' | 'search' | 'lookup' | 'translate'

/** Text to pick from, and what a part of it is in the book. */
export type Passage<Anchor> = { label: string; text: string; locatorAt: (start: number, end: number) => Anchor | undefined }

export function PassageDialog<Anchor>({ passages, close, apply }: {
  passages: Passage<Anchor>[]; close: () => void; apply: (action: PassageAction, anchor: Anchor) => void
}) {
  const text = useRef<HTMLTextAreaElement>(null)
  const help = useId()
  const label = useId()
  const [index, setIndex] = useState(0)
  const [selected, setSelected] = useState('')
  const [paragraph, setParagraph] = useState('')
  const [failure, setFailure] = useState('')
  const captured = useRef<{ page: number; from: number; to: number; locator: Anchor } | undefined>(undefined)
  const passage = passages[index]
  const paragraphs = [...(passage?.text ?? '').matchAll(/[^\n]+/g)].filter(match => match[0].trim()).slice(0, 80)
  function locatorFor(from: number, to: number) {
    const snapshot = captured.current
    if (snapshot?.page === index && snapshot.from === from && snapshot.to === to) return snapshot.locator
    const locator = passage?.locatorAt(from, to)
    if (locator) captured.current = { page: index, from, to, locator }
    return locator
  }
  function readSelection() {
    const input = text.current
    if (input) {
      const { selectionStart, selectionEnd } = input
      const selection = input.value.slice(selectionStart, selectionEnd).trim()
      // Resolve while the source iframe is still mounted. A reflow can
      // replace it while the user is deciding what to do with this excerpt.
      if (selection) locatorFor(selectionStart, selectionEnd)
      else captured.current = undefined
      if (selection !== selected) { setSelected(selection); setParagraph('') }
    }
  }
  function chooseParagraph(value: string) {
    setParagraph(value)
    const input = text.current
    const part = value && paragraphs[Number(value)]
    if (input && part) {
      const end = part.index + part[0].length
      input.setSelectionRange(part.index, end)
      locatorFor(part.index, end)
    }
    setSelected(part ? part[0].trim() : '')
  }
  function submit(action: PassageAction) {
    const input = text.current
    if (!input) return
    const anchor = locatorFor(input.selectionStart, input.selectionEnd)
    if (anchor) apply(action, anchor)
    else setFailure('Could not locate that selection. Select the text again.')
  }
  return <ReaderDialog title="Select passage" close={close} initialFocus={passage ? 'textarea' : undefined}>
    {passage ? <div className={styles.noteForm}>
      {passages.length > 1 && <label>Page in spread
        <select value={index} onChange={(event) => {
          captured.current = undefined
          setIndex(Number(event.target.value)); setSelected(''); setParagraph(''); setFailure('')
        }}>
          {passages.map((part, i) => <option key={i} value={i}>{part.label}</option>)}
        </select>
      </label>}
      <p id={help}>Hold Shift and use the arrow keys to select words, or Tab to the paragraph picker. Then Tab to an action.</p>
      <label><span id={label}>Book passage</span>
        <textarea key={index} ref={text} readOnly rows={7} dir="auto" aria-labelledby={label} aria-describedby={help} value={passage.text}
          onKeyDown={(event) => { if (passageKeys(event)) readSelection() }} onSelect={readSelection} onKeyUp={readSelection} />
      </label>
      <label>Paragraph
        <select value={paragraph} onChange={(event) => chooseParagraph(event.target.value)}>
          <option value="" disabled>Choose a paragraph</option>
          {paragraphs.map((part, i) => {
            const summary = part[0].trim()
            return <option key={part.index} value={i}>{i + 1}. {summary.length > 80 ? `${summary.slice(0, 80)}…` : summary}</option>
          })}
        </select>
      </label>
      {failure && <p role="alert">{failure}</p>}
      <div className={styles.noticeActions}>
        <button type="button" className={styles.control} disabled={!selected} onClick={() => submit('highlight')}>Highlight</button>
        <button type="button" className={styles.control} disabled={!selected} onClick={() => submit('note')}>Note</button>
        <button type="button" className={styles.control} disabled={!selected} onClick={() => submit('search')}>Search this book</button>
        <button type="button" className={styles.control} disabled={!lookupTerm(selected)} onClick={() => submit('lookup')}>Look up</button>
        <button type="button" className={styles.control} disabled={!selected} onClick={() => submit('translate')}>Translate</button>
      </div>
    </div> : <p>No selectable text on this page.</p>}
  </ReaderDialog>
}
