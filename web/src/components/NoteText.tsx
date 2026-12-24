import { useId, useLayoutEffect, useRef, type ReactNode } from 'react'
import { markNote, noteBlocks, type NoteMark, type NoteRun } from '../reader/noteText'
import styles from './noteText.module.css'

function Run({ run, links }: { run: NoteRun; links: boolean }) {
  let shown: ReactNode = run.text
  if (run.italic) shown = <em>{shown}</em>
  if (run.bold) shown = <strong>{shown}</strong>
  if (!run.link) return shown
  return links ? <a href={run.link} target="_blank" rel="noreferrer noopener">{shown}</a> : <u>{shown}</u>
}

/** A note as it was meant (B7.2). Without `links`, for a note that is itself a button, a link is only underlined. */
export function NoteText({ note, links = true, className = '' }: { note: string; links?: boolean; className?: string }) {
  // Only what may be inside a button: spans, which say what they are.
  return <span className={`${styles.note} ${className}`}>
    {noteBlocks(note).map((block, at) => <span key={at} className={styles.block} role={block.kind === 'text' ? undefined : 'list'}>
      {block.lines.map((line, n) => <span key={n} className={styles[block.kind]} role={block.kind === 'text' ? undefined : 'listitem'}
        data-sign={block.kind === 'bullets' ? '•' : block.kind === 'numbers' ? `${(block.start ?? 1) + n}.` : undefined}>
        {line.map((run, i) => <Run key={i} run={run} links={links} />)}
      </span>)}
    </span>)}
  </span>
}

const buttons: [NoteMark, string, ReactNode][] = [
  ['bold', 'Bold', <b key="b">B</b>], ['italic', 'Italic', <i key="i">I</i>], ['list', 'List', '•'], ['link', 'Link', '↗'],
]

/** The box a note is written in, with buttons for what it can hold. */
export function NoteField({ label, value, change, rows = 4, maxLength = 4000, disabled, autoFocus }: {
  label: string; value: string; change: (value: string) => void; rows?: number; maxLength?: number; disabled?: boolean; autoFocus?: boolean
}) {
  const id = useId()
  const box = useRef<HTMLTextAreaElement>(null)
  const choose = useRef<[number, number]>(undefined)
  useLayoutEffect(() => {
    if (!choose.current) return
    box.current?.setSelectionRange(...choose.current)
    choose.current = undefined
  }, [value])
  function mark(kind: NoteMark) {
    const { selectionStart, selectionEnd } = box.current!
    const next = markNote(value, selectionStart, selectionEnd, kind)
    box.current!.focus()
    if (next.text.length > maxLength) return
    choose.current = [next.start, next.end]
    change(next.text)
  }
  return <div className={styles.field}>
    <div className={styles.head}>
      <label htmlFor={id}>{label}</label>
      <span role="group" aria-label="Formatting">
        {buttons.map(([kind, name, sign]) => <button key={kind} type="button" aria-label={name} title={name} disabled={disabled}
          onMouseDown={(event) => event.preventDefault()} onClick={() => mark(kind)}>{sign}</button>)}
      </span>
    </div>
    <textarea id={id} ref={box} rows={rows} maxLength={maxLength} autoFocus={autoFocus} value={value} disabled={disabled}
      onChange={(event) => change(event.currentTarget.value)}
      onKeyDown={(event) => {
        const kind = (event.ctrlKey || event.metaKey) && !event.altKey && !event.shiftKey && ({ b: 'bold', i: 'italic' } as const)[event.key]
        if (!kind) return
        event.preventDefault()
        event.stopPropagation()
        mark(kind)
      }} />
  </div>
}
