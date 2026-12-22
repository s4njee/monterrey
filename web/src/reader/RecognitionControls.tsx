// Reading a scan's text on the server (backlog B6.8): started, watched, stopped and deleted under Page text.
import { useState } from 'react'
import type { Recognition } from './recognition'
import styles from './reader.module.css'

const names = typeof Intl.DisplayNames === 'function' ? new Intl.DisplayNames(['en'], { type: 'language' }) : undefined
/** Tesseract's names are mostly ISO 639 codes, which browsers can name. */
function languageName(code: string) {
  try { return names?.of(code.replace('_', '-').split('-')[0]) ?? code } catch { return code }
}

export function RecognitionControls({ recognition, act, failed, isAdmin, pageHasText }: {
  recognition: Recognition; act: (action: 'start' | 'stop' | 'delete', language?: string) => void
  failed: boolean; isAdmin: boolean; pageHasText: boolean
}) {
  const { state, page, pages, found, available, languages } = recognition
  const [language, setLanguage] = useState('')
  // Books with text of their own have no use for it.
  if (state === 'none' && pageHasText) return null
  if (!isAdmin) return state === 'waiting' ? <p role="status">The server is reading this scan’s text: page {page} of {pages}.</p>
    : state === 'none' && available ? <p>An admin can have the server read this scan’s text.</p> : null
  return <div className={styles.recognition} data-recognition={state}>
    <h3>Text from this scan</h3>
    {state === 'none' && (available
      ? <p>The server can read the text on scanned pages with Tesseract, so you can search it and read it here. It runs
        on the server only, and the file stays as it is.</p>
      : <p>To read text from scans, install Tesseract on the server.</p>)}
    {state === 'waiting' && <p role="status">Reading page {Math.min(page + 1, pages)} of {pages}. Text found on {found} so far.</p>}
    {state === 'stopped' && <p role="status">Stopped at page {page} of {pages}. Text found on {found}.</p>}
    {state === 'done' && <p role="status">All {pages} pages read. Text found on {found}.</p>}
    {state === 'failed' && <p role="alert">{recognition.error || 'The pages could not be read.'}</p>}
    {failed && <p role="alert">The server could not do that. Try again.</p>}
    {available && (state === 'none' || state === 'failed') && languages.length > 1 && <label>Language{' '}
      <select value={language} onChange={(event) => setLanguage(event.target.value)}>
        <option value="">The book’s own</option>
        {languages.map((code) => <option key={code} value={code}>{languageName(code)}</option>)}
      </select>
    </label>}
    <div className={styles.zoomButtons}>
      {available && state !== 'waiting' && state !== 'done' && <button type="button" className={styles.control}
        onClick={() => act('start', state === 'stopped' ? recognition.language : language)}>
        {state === 'none' ? 'Read the text' : state === 'stopped' ? 'Go on reading' : 'Try again'}</button>}
      {state === 'waiting' && <button type="button" className={styles.control} onClick={() => act('stop')}>Stop</button>}
      {(state !== 'none' && state !== 'waiting' || found > 0) && <button type="button" className={styles.control}
        onClick={() => act('delete')}>Delete the text</button>}
    </div>
  </div>
}
