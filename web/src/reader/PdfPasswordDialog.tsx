import { useRef, useState } from 'react'
import { ReaderDialog } from './ReaderDialog'
import styles from './reader.module.css'

export function PdfPasswordDialog({ incorrect, submit, cancel }: {
  incorrect: boolean; submit: (value: string) => void; cancel: () => void
}) {
  const input = useRef<HTMLInputElement>(null)
  const [waiting, setWaiting] = useState(false)
  return <ReaderDialog title="Unlock PDF" close={cancel} initialFocus="input">
    <form className={styles.pageJump} onSubmit={(event) => {
      event.preventDefault()
      if (waiting || !input.current) return
      const value = input.current.value
      input.current.value = ''
      setWaiting(true)
      submit(value)
    }}>
      <label>Password <input ref={input} autoComplete="off" type="password" readOnly={waiting} required
        aria-invalid={incorrect || undefined} aria-describedby={incorrect ? 'invalid-pdf-password' : undefined} /></label>
      {incorrect && <p id="invalid-pdf-password" role="alert">Incorrect password. Try again.</p>}
      <div className={styles.noticeActions}>
        <button className={styles.control} type="button" onClick={cancel}>Cancel</button>
        <button className={styles.control} type="submit" disabled={waiting}>Unlock</button>
      </div>
    </form>
  </ReaderDialog>
}
